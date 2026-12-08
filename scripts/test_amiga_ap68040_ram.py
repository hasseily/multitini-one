#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Measure AP68040 Fast RAM in simulation and check cache-line wrapping."""

from __future__ import annotations

import argparse
from pathlib import Path
import subprocess
import sys

from test_amiga_ports import ROOT, ap68040_sources

sys.path.insert(0, str(ROOT / "software/amiga"))
from m68k import Assembler


def guest_code(movem_read: bool, fast256: bool, kick_test: bool = False, operands: bool = False) -> bytes:
    asm = Assembler()
    ram_base = 0x40000000 if fast256 else 0
    asm.ins("move.l", "#$80008000", "d0")
    asm.word(0x4e7b)  # MOVEC D0,CACR. Enable both AP68040 caches.
    asm.word(0x0002)
    if kick_test:
        for phase in range(1, 7):
            asm.ins("lea", f"return{phase}(pc)", "a4")
            asm.ins("moveq", "#31", "d0")
            asm.ins("jmp", "$f80100.l" if phase < 6 else "$e00100.l")
            asm.label(f"return{phase}")
            asm.ins("move.l", "d3", "$260000.l")
            # Keep speculative instruction fetch outside ROM while the fixture
            # switches the external mapping in response to the posted marker.
            asm.ins("moveq", "#31", "d2")
            asm.label(f"settle{phase}")
            asm.ins("dbra", "d2", f"settle{phase}")
        asm.label("done")
        asm.ins("bra", "done")
        return asm.finish()
    if operands:
        # A distinct cold line for each case, including operands crossing a
        # longword and the end of a cache line. The DDR model is big-endian.
        for size, width in enumerate(("b", "w", "l")):
            for index, offset in enumerate((0, 1, 2, 3, 7, 13, 14, 15)):
                addr = 0x270000 + (size * 8 + index) * 64 + offset
                expected = 0
                for lane in range(1 << size):
                    byte = 0x10000000 + addr + lane
                    word = 0xb5ca0000 ^ (byte & ~3)
                    expected = (expected << 8) | ((word >> (8 * (3 - byte % 4))) & 255)
                asm.ins("moveq", "#0", "d0")
                asm.ins(f"move.{width}", f"${ram_base + addr:x}.l", "d0")
                asm.ins("cmpi.l", f"#${expected:x}", "d0")
                asm.ins("bne", "bad_operand")
        asm.ins("bra", "operands_ok")
        asm.label("bad_operand")
        asm.ins("move.l", "#45", "$260000.l")
        asm.ins("bra", "bad_operand")
        asm.label("operands_ok")
    for start in range(4):
        asm.ins("move.l", f"${ram_base + 0x210000 + 20 * start:x}.l", "d0")
    asm.ins("move.l", f"#${ram_base + 0x211000:x}", "a0")
    asm.ins("move.l", f"#${ram_base + 0x230000:x}", "a1")
    asm.word(0xf620)  # MOVE16 (A0)+,(A1)+. Check every byte on the DDR side.
    asm.word(0x9000)
    asm.ins("move.l", "#1", "$260000.l")
    if movem_read:
        # The SysInfo 4.5b12 workload reads 261,120 bytes per sweep using MOVEM.
        asm.ins("move.l", f"#${ram_base + 0x220000:x}", "a6")
        asm.ins("move.w", "#815", "d4")
        asm.label("read_loop")
        for _ in range(8):
            asm.word(0x4cde)  # MOVEM.L (A6)+,D0-D3/A0-A5
            asm.word(0x3f0f)
        asm.ins("dbra", "d4", "read_loop")
    else:
        asm.ins("move.l", f"#${ram_base + 0x220000:x}", "a0")
        asm.ins("move.w", "#2047", "d1")
        asm.label("read_loop")
        for _ in range(8):
            asm.ins("move.l", "(a0)+", "d0")
        asm.ins("dbra", "d1", "read_loop")
    asm.ins("move.l", "#2", "$260000.l")
    asm.ins("move.l", f"#${ram_base + 0x220000:x}", "a0")
    asm.ins("move.l", f"#${ram_base + 0x240000:x}", "a1")
    asm.ins("move.w", "#2047", "d1")
    asm.label("copy_loop")
    for _ in range(8):
        asm.ins("move.l", "(a0)+", "(a1)+")
    asm.ins("dbra", "d1", "copy_loop")
    asm.ins("move.l", "#3", "$260000.l")
    asm.label("done")
    asm.ins("bra", "done")
    return asm.finish()


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build-dir", type=Path, default=ROOT / "build/amiga-ap68040-ram-test")
    parser.add_argument("--vivado", type=Path, default=Path("C:/Xilinx/2025.2/Vivado"))
    parser.add_argument("--latency", type=int, default=8, help="Modeled DDR response delay in native clocks")
    parser.add_argument("--expect-burst", action="store_true", help="Require a single TS per AP68040 cache line")
    clocks = parser.add_mutually_exclusive_group()
    clocks.add_argument("--cpu-2x", action="store_true", help="Double PCLK while keeping the native bus speed")
    clocks.add_argument("--cpu-3x", action="store_true", help="Triple PCLK while keeping the native bus speed")
    parser.add_argument("--operands", action="store_true", help="Verify cold Fast256 loads at 24 sizes and offsets")
    parser.add_argument("--movem-read", action="store_true", help="Use the longer SysInfo-style MOVEM read sweep")
    parser.add_argument("--fast256", action="store_true", help="Use the 256 MiB Zorro III bank for the data sweep")
    parser.add_argument("--kick-test", action="store_true", help="Exercise ROM instruction hits, mapping changes and reload")
    args = parser.parse_args()
    build = args.build_dir.resolve()
    if not build.is_relative_to(ROOT / "build") or args.latency < 0:
        parser.error("Use a directory under build/ and a nonnegative latency")
    build.mkdir(parents=True, exist_ok=True)
    if args.fast256 and not args.expect_burst:
        parser.error("--fast256 requires --expect-burst")
    if args.operands and (not args.fast256 or args.kick_test):
        parser.error("--operands requires the Fast256 data sweep")
    program = guest_code(args.movem_read, args.fast256, args.kick_test, args.operands)
    if len(program)>1024:
        raise ValueError("Guest exceeds the fixture ROM")
    (build / "guest.hex").write_text("".join(f"{byte:02x}\n" for byte in program.ljust(1024, b"\x00")))

    def run(tool: str, arguments: list[str]) -> str:
        executable = args.vivado / "bin" / f"{tool}.bat"
        result = subprocess.run(
            [sys.executable, str(ROOT / "scripts/run_native_tool.py"), "--cwd", str(build), "--",
             "cmd.exe", "/d", "/c", str(executable), *arguments],
            cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace",
        )
        (build / f"{tool}.stdout.log").write_text(result.stdout, encoding="utf-8")
        if result.returncode:
            print(result.stdout[-12000:])
            raise SystemExit(result.returncode)
        return result.stdout

    ap_rtl = ROOT / "third_party/amiga/ap68040/rtl"
    sources = ap68040_sources() + [ROOT / "hdl/core/amiga/multitini_amiga_memory.sv",
                                  ROOT / "hdl/sim/tb_amiga_ap68040_ram.sv"]
    top = "tb_amiga_ap68040_ram"
    run("xvlog", ["--sv", "--relax", "-i", str(ap_rtl), "-i", str(ap_rtl / "fpu"),
                  *map(str, sources)])
    run("xelab", ["--relax", "--debug", "typical", "--mt", "auto", f"work.{top}", "-s", top])
    # cmd.exe splits an unquoted equals sign in arguments to the Vivado batch file.
    (build / "xsim.args").write_text(
        f"--testplusarg latency={args.latency}\n--testplusarg expect_burst={int(args.expect_burst)}\n"
        f"--testplusarg cpu_2x={int(args.cpu_2x)}\n--testplusarg movem_read={int(args.movem_read)}\n"
        f"--testplusarg cpu_3x={int(args.cpu_3x)}\n"
        f"--testplusarg fast256={int(args.fast256)}\n--testplusarg kick_test={int(args.kick_test)}\n"
    )
    result = run("xsim", [top, "--runall", "--file", "xsim.args"])
    print(result)
    return int("PASS AP68040 RAM" not in result or "Fatal:" in result)


if __name__ == "__main__":
    raise SystemExit(main())
