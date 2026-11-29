#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Execute the assembled C64 speed PRG with a py65 CPU and a native VIC raster.

The VIC model supplies register reads for the C906 PAL and NTSC timings. The
CPU is an ideal NMOS 6502 with a separately selectable rate. This exercises
the program's edge counting, cycle accounting and display arithmetic. The
model has no bus steals or KERNAL; CHROUT is captured at its jump vector.
"""
import argparse
from fractions import Fraction
from pathlib import Path
import re

from py65.devices.mpu6502 import MPU


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


class Memory:
    def __init__(self, standard, mhz, start_line):
        # C906 clock-generator division and the 32:1 native C64 tick divider.
        if standard == 'PAL':
            phi2 = Fraction(150_000_000 * 153, 4 * 7) / Fraction(13, 2) / 128
            self.lines = 312
            line_ticks = 63
        else:
            phi2 = Fraction(150_000_000 * 24, 5) / Fraction(11, 2) / 128
            self.lines = 263
            line_ticks = 65
        self.frame_seconds = self.lines * line_ticks / phi2
        ratio = phi2 / (mhz * 1_000_000 * line_ticks)
        self.ratio_n, self.ratio_d = ratio.as_integer_ratio()
        self.start_line = start_line
        self.ram = bytearray(65536)
        self.ram[0xffd2] = 0x60  # RTS from the intercepted CHROUT vector

    def __getitem__(self, addr):
        if 0xd000 <= addr <= 0xdfff:
            require(addr in (0xd011, 0xd012), f'unexpected I/O read ${addr:04x}')
            # The operand read on LDA/BIT absolute is the last of four cycles.
            line = (self.start_line + (self.cpu.processorCycles + 3) * self.ratio_n // self.ratio_d) % self.lines
            return ((line >> 1) & 128) | 0x1b if addr == 0xd011 else line & 255
        return self.ram[addr]

    def __setitem__(self, addr, value):
        require(addr > 1 and not 0xd000 <= addr <= 0xdfff, f'unexpected machine register write ${addr:04x}')
        self.ram[addr] = value

    def stable_polls(self, register, negative):
        """How many consecutive seven-cycle BIT/branch polls see the same bit?"""
        cycle = self.cpu.processorCycles + 3
        full_line = cycle * self.ratio_n // self.ratio_d
        raster = (self.start_line + full_line) % self.lines
        mask = 128 if register == 0xd012 else 256
        if bool(raster & mask) != negative:
            return 0
        if raster < mask:
            lines_left = mask - raster
        elif raster < 2 * mask:
            lines_left = min(2 * mask, self.lines) - raster
        else:
            lines_left = self.lines - raster + mask
        # First CPU cycle whose final BIT bus read sees the new raster bit.
        transition = ((full_line + lines_left) * self.ratio_d + self.ratio_n - 1) // self.ratio_n
        return (transition - cycle) // 7


def count_loop(memory, addr):
    # Execute a whole DEX / BNE -3 block using py65 once. Reuse exactly its
    # resulting X, Z, N and cycle count on subsequent identical entries.
    reference = MPU(memory=memory.ram, pc=addr)
    require(reference.x == 0, 'test initialization')
    for _ in range(512):
        reference.step()
    require(reference.pc == addr + 3 and reference.x == 0, 'unexpected register loop')
    require(reference.processorCycles == 1279, 'register-loop branch crosses a page')
    return reference.processorCycles


def execute(program, standard, mhz, start_line, all_steps=False):
    load = int.from_bytes(program[:2], 'little')
    require(load == 0x0801, 'missing BASIC PRG load address')
    first_line = program[6:program.index(0, 6)]
    sys_token = re.fullmatch(rb'\x9e\s*(\d+)\s*', first_line)
    require(sys_token, 'expected a BASIC SYS entry point')
    entry = int(sys_token.group(1))
    memory = Memory(standard, mhz, start_line)
    memory.ram[load:load + len(program) - 2] = program[2:]
    cpu = memory.cpu = MPU(memory=memory, pc=entry)
    # The entry and exit go through a BASIC SYS-like call boundary. Exercise
    # preservation even with the caller's decimal and carry flags set.
    cpu.a, cpu.x, cpu.y = 0x45, 0x72, 0x9a
    cpu.p |= cpu.DECIMAL | cpu.CARRY
    saved_registers = (cpu.a, cpu.x, cpu.y, cpu.p)
    return_to = 0x0400
    cpu.stPushWord(return_to - 1)
    loops = {addr: count_loop(memory, addr)
             for addr in range(entry, load + len(program) - 4)
             if memory.ram[addr:addr + 3] == bytes.fromhex('ca d0 fd')}
    require(loops, 'no DEX/BNE block in PRG')
    first_loop = min(loops)
    measurement_started = False
    polls = {}
    for addr in range(entry, load + len(program) - 6):
        op, low, high, branch, displacement = memory.ram[addr:addr + 5]
        if (op == 0x2c and high == 0xd0 and low in (0x11, 0x12) and branch in (0x10, 0x30)
                and displacement == 0xfb and addr >> 8 == (addr + 5) >> 8):
            polls[addr] = (0xd000 + low, branch == 0x30)
    if all_steps:
        loops.clear()
        polls.clear()
    text = []
    cycle_limit = int(mhz * 10_000_000)
    while cpu.pc != return_to:
        if not measurement_started and cpu.pc == first_loop:
            require(cpu.processorCycles >= mhz * 2_500_000,
                    'first timed loop entered before reset and IEC holdoffs can expire')
            measurement_started = True
        if cpu.pc == 0xffd2:
            text.append(chr(cpu.a))
        elif cpu.pc in loops and cpu.x == 0:
            cpu.pc += 3
            cpu.p = (cpu.p & ~cpu.NEGATIVE) | cpu.ZERO
            cpu.processorCycles += loops[cpu.pc - 3]
            continue
        elif cpu.pc in polls:
            repeats = memory.stable_polls(*polls[cpu.pc])
            if repeats:
                cpu.processorCycles += 7 * repeats
                # BIT rewrites N, V and Z on the first non-skipped poll.
                continue
        else:
            require(entry <= cpu.pc < load + len(program) - 2, f'unexpected PC ${cpu.pc:04x}')
        require(cpu.processorCycles < cycle_limit, 'program timed out after ten emulated seconds')
        cpu.step()
    require(measurement_started, 'timed loop never entered')
    require(cpu.sp == 255, 'unbalanced stack')
    require((cpu.a, cpu.x, cpu.y, cpu.p) == saved_registers, 'caller state changed')
    output = ''.join(text).replace('\r', '\n')
    require(f'\n{standard} / 128 VIC FRAMES' in output, 'detected wrong video standard')
    blocks = int(re.search(r'2562-CYCLE BLOCKS: (\d+)', output).group(1))
    measured = Fraction(re.search(r'SUSTAINED AT LEAST (\d+\.\d{2}) MHZ', output).group(1))
    # Calculate directly from independently known elapsed time. Allow one
    # truncated fixed-point coefficient LSB per block plus one truncated digit.
    exact = Fraction(blocks * 2562, 128_000_000) / memory.frame_seconds
    require(0 <= exact - measured < Fraction(blocks, 6_553_600) + Fraction(1, 100), 'fixed-point conversion')
    require(exact <= mhz and measured >= mhz * Fraction(97, 100) - Fraction(1, 100), 'measured rate outside ideal loop bounds')
    require(('PASS: OVER 100 MHZ' in output) == (measured > 100), 'invalid threshold verdict')
    return output


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('prg', type=Path)
    parser.add_argument('standard', choices=['PAL', 'NTSC'])
    parser.add_argument('mhz', type=Fraction)
    parser.add_argument('--start-line', type=int, default=116)
    parser.add_argument('--all-steps', action='store_true', help='run every instruction, including all delay loops')
    args = parser.parse_args()
    require(args.mhz > 0, 'expected a positive CPU rate')
    print(execute(args.prg.read_bytes(), args.standard, args.mhz, args.start_line, args.all_steps))


if __name__ == '__main__':
    main()
