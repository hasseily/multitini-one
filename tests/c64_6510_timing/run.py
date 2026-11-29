#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Measure two isolated RAM paths with the C64's production CPU."""
from pathlib import Path
import argparse
import math
import os
import re
import shutil
import subprocess
import sys

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
PORT = ROOT / "hdl/core/c64"


def fixture(out):
    memory = bytearray([0xea]) * 65536
    pc = 0x1000
    labels = {}
    fixups = []
    groups = []

    def label(name):
        labels[name] = pc

    def emit(*data):
        nonlocal pc
        memory[pc:pc + len(data)] = bytes(data)
        pc += len(data)

    def absolute(opcode, target, offset=0):
        fixups.append((pc + 1, target, offset, False))
        emit(opcode, 0, 0)

    def branch(opcode, target):
        fixups.append((pc + 1, target, 0, True))
        emit(opcode, 0)

    def start(group):
        groups.append((group, pc))

    emit(0x78, 0xd8, 0xa2, 0xff, 0x9a)  # SEI, CLD, LDX #$ff, TXS
    start("coherence")
    emit(0xa9, 0x5a)
    absolute(0x8d, "selfmod", 1)  # STA operand of the next LDA
    label("selfmod")
    emit(0xa9, 0xcc, 0x8d, 0x00, 0x60)  # signature must become $5a
    emit(0xa9, 0x29, 0x8d, 0x01, 0x60, 0xee, 0x01, 0x60)  # INC $6001: old and new writes
    emit(0xad, 0x01, 0x60, 0x48, 0xa9, 0x00, 0x68, 0x8d, 0x02, 0x60)
    emit(0xa9, 0x2f, 0x85, 0x00, 0xa9, 0x35, 0x85, 0x01, 0xa5, 0x01)
    absolute(0x20, "subroutine")
    emit(0x8d, 0x03, 0x60)
    start("interrupts")
    emit(0x58, 0xea, 0xa9, 0x80, 0x8d, 0x00, 0xf1)  # assert IRQ
    label("wait_irq")
    emit(0xad, 0x10, 0x60)
    branch(0xf0, "wait_irq")
    emit(0x8d, 0x02, 0xf1)  # assert NMI
    label("wait_nmi")
    emit(0xad, 0x11, 0x60)
    branch(0xf0, "wait_nmi")
    emit(0x78)
    start("immediates")
    for i in range(128):
        emit(0xa9, i)
    start("register_loop")
    emit(0xa2, 0)
    label("dloop")
    emit(0xca)  # DEX/BNE loops 256 times
    branch(0xd0, "dloop")
    start("memcpy")
    emit(0xa2, 0)
    label("copy")
    emit(0xbd, 0xf1, 0x32, 0x9d, 0x00, 0x42, 0xe8)  # LDA $32f1,X; STA $4200,X; INX
    branch(0xd0, "copy")
    start("crc8")
    emit(0xa2, 0, 0xa9, 0)
    label("crc_byte")
    emit(0x5d, 0x00, 0x42, 0xa0, 0x08)  # EOR $4200,X; LDY #8
    label("crc_bit")
    emit(0x0a)
    branch(0x90, "crc_skip")
    emit(0x49, 0x07)  # feedback for CRC-8 polynomial x^8 + x^2 + x + 1
    label("crc_skip")
    emit(0x88)
    branch(0xd0, "crc_bit")
    emit(0xe8)
    branch(0xd0, "crc_byte")
    emit(0x8d, 0x04, 0x60)
    start("prime_sieve")
    emit(0xa9, 1, 0xa2, 127)
    label("fill")
    emit(0x9d, 0, 0x40, 0xca)  # sieve flags $4000..$407f start at one
    branch(0x10, "fill")
    emit(0xa9, 0, 0x8d, 0, 0x40, 0x8d, 1, 0x40, 0xa2, 2)
    label("outer")
    emit(0xbd, 0, 0x40)
    branch(0xf0, "next")
    emit(0x86, 0x24, 0x8a)  # save the prime in $24; A tracks the multiple
    label("multiple")
    emit(0x18, 0x65, 0x24, 0xc9, 128)
    branch(0xb0, "next")
    emit(0xa8, 0x48, 0xa9, 0, 0x99, 0, 0x40, 0x68)  # clear sieve[A], preserving A
    absolute(0x4c, "multiple")
    label("next")
    emit(0xe8, 0xe0, 12)  # sqrt(127) < 12
    branch(0xd0, "outer")
    emit(0xa2, 127, 0xa0, 0)
    label("count")
    emit(0xbd, 0, 0x40)
    branch(0xf0, "skip")
    emit(0xc8)
    label("skip")
    emit(0xca)
    branch(0x10, "count")
    emit(0x8c, 0x05, 0x60)
    start("finished")
    emit(0xad, 0x82, 0x51, 0x8d, 0x06, 0x60)  # bench patches RAM after first read
    emit(0xad, 0x82, 0x51, 0x8d, 0x07, 0x60)
    emit(0xad, 0xc1, 0x56, 0x8d, 0x08, 0x60)  # patched while first miss is pending
    emit(0xa9, 0xa5, 0x8d, 0xff, 0x60)
    label("stop")
    absolute(0x4c, "stop")

    label("subroutine")
    emit(0xa9, 0x17, 0x60)
    label("irq")
    emit(0x48, 0xa9, 1, 0x8d, 1, 0xf1, 0xee, 0x10, 0x60, 0x68, 0x40)
    label("nmi")
    emit(0x48, 0xa9, 1, 0x8d, 3, 0xf1, 0xee, 0x11, 0x60, 0x68, 0x40)
    # After the measured workloads the bench redirects reset here and
    # interrupts the store. The first instruction reads the byte back.
    pc = 0x7000
    emit(0xad, 0x00, 0x61, 0xa5, 0x02, 0xa9, 0x3c, 0x8d, 0x00, 0x61, 0x4c, 0x00, 0x70)
    for at, name, offset, relative in fixups:
        value = labels[name] + offset
        if relative:
            delta = value - at - 1
            assert -128 <= delta < 128
            memory[at] = delta & 255
        else:
            memory[at:at + 2] = value.to_bytes(2, "little")
    for at, target in ((0xfffa, labels["nmi"]), (0xfffc, 0x1000), (0xfffe, labels["irq"])):
        memory[at:at + 2] = target.to_bytes(2, "little")
    payload = bytes((n * 41 + (n >> 2) * 19 + 23) & 255 for n in range(256))
    memory[0x32f1:0x33f1] = payload
    memory[0x6010:0x6012] = b"\x00\x00"
    crc = 0
    for value in payload:
        crc ^= value
        for _ in range(8):
            crc = ((crc << 1) ^ (7 if crc & 128 else 0)) & 255
    (out / "memory.hex").write_text("".join(f"{b:02x}\n" for b in memory))
    (out / "groups.txt").write_text(f"{len(groups)} {crc:02x}\n" +
                                    "".join(f"{name} {addr:04x}\n" for name, addr in groups))


def run(outdir, name, tool, args):
    name_on_disk = tool + (".bat" if os.name == "nt" else "")
    if "XILINX_VIVADO" in os.environ:
        executable = Path(os.environ["XILINX_VIVADO"]) / "bin" / name_on_disk
    else:
        executable = shutil.which(name_on_disk)
        if not executable:
            raise SystemExit(f"Cannot locate {name_on_disk}. Set XILINX_VIVADO to the Vivado installation.")
    cmd = [sys.executable, ROOT / "scripts/run_native_tool.py", "--cwd", outdir,
           "--", executable, *args]
    result = subprocess.run(cmd, capture_output=True, text=True, errors="replace")
    out = result.stdout + result.stderr
    (outdir / (name + ".log")).write_text(out, encoding="utf-8")
    if result.returncode or re.search(r"\b(fatal|error):", out, re.I):
        print(out)
        raise SystemExit(1)
    return out


def simulate(out, design):
    fixture(out)
    # Expose SYNC only on the reference CPU. It identifies the exact first opcode
    # fetch of each workload so a dummy access to that address cannot start a timer.
    wrapper = (PORT / "ports/cpu_6510.vhd").read_text()
    wrapper = re.sub(r"\bcpu_6510\b", "cpu_6510_reference", wrapper, flags=re.I)
    for original, replacement in (
        ("store_port : out", "test_sync : out std_logic;\n        store_port : out"),
        ("Store_Port =>", "Sync => test_sync,\n        Store_Port =>"),
    ):
        if wrapper.count(original) != 1:
            raise RuntimeError(f"cannot expose reference SYNC at {original!r}")
        wrapper = wrapper.replace(original, replacement)
    (out / "cpu_6510_reference.vhd").write_text(wrapper)
    t65 = ROOT / "third_party/c64/upstream/rtl/t65"
    run(out, "compile-vhdl", "xvhdl", ["--2008", *(t65 / name for name in ("T65_Pack.vhd", "T65_ALU.vhd", "T65_MCode.vhd")),
                  PORT / "ports/T65.vhd", PORT / "multitini_c64_6510_port.vhd",
                  PORT / "ports/cpu_6510.vhd", out / "cpu_6510_reference.vhd"])
    run(out, "compile-ram", "xvlog", [design / "c64_word_cpu.v"])
    run(out, "compile-bench", "xvlog", ["--sv", HERE / "tb_c64_word.sv"])
    run(out, "elaborate", "xelab", ["--relax", "--mt", "off", "--timescale", "1ns/1ps",
                  "-s", "word_bench", "tb_c64_word"])
    log = run(out, "simulate", "xsim", ["--nolog", "word_bench", "--runall"])
    print("\n".join(line for line in log.splitlines() if line.startswith(("WORD_", "PASS "))))
    if len(re.findall(r"^WORD_GROUP ", log, re.M)) != 7 or "PASS word CPU" not in log:
        raise SystemExit("XSim did not complete all differential and workload checks")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=("sim", "route"))
    parser.add_argument("design", choices=("word", "cache"))
    parser.add_argument("--build-dir", type=Path, required=True)
    parser.add_argument("--period-ns", type=float, help="OOC CPU clock period in ns (default 8)")
    args = parser.parse_args()
    if args.mode == "sim" and args.period_ns is not None:
        parser.error("--period-ns applies only to the route")
    period = 8 if args.period_ns is None else args.period_ns
    if not math.isfinite(period) or period <= 0:
        parser.error("clock period must be positive and finite")
    out = args.build_dir.resolve()
    root = (ROOT / "build").resolve()
    if out.exists() or root not in out.parents:
        parser.error("--build-dir must be a fresh directory under the repository's build directory")
    out.mkdir(parents=True)
    design = HERE / args.design
    if args.mode == "sim":
        simulate(out, design)
    else:
        log = run(out, "implementation", "vivado", ["-mode", "batch", "-nojournal",
                  "-source", HERE / "route.tcl", "-tclargs", design, str(period)])
        marker = re.search(r"^OOC_ROUTE_PASS .*$", log, re.M)
        if not marker:
            raise SystemExit("Vivado did not pass the post-route timing and routing checks")
        print(marker.group(0))


if __name__ == "__main__":
    main()
