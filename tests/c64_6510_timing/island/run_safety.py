#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Compare static and live-switch 4x CPU bus ordering against the native C64."""
import argparse
import csv
import json
from pathlib import Path
import re
import shutil
import subprocess

from run_island import HERE, ROOT, machine, machine_sources, prepare, prepare_observers, run


def workload():
    image = bytearray(machine.synthetic_memory())
    done = bytes.fromhex("a9 a5 8d 05 21")
    start = image.index(done, 0x0800)
    program = bytearray.fromhex("ad 1e d0 ad 1f d0 a2 80 ca d0 fd")  # Clear VIC collisions and warm up.
    program.extend(bytes.fromhex("a9 0a 8d 20 d0 ad 20 d0"))  # Queued VIC write and direct read.
    program.extend(bytes.fromhex("a9 a6 8d c0 31 ad c0 31 8d 40 21"))  # Contested RAM, result at $2140.
    program.extend(bytes.fromhex("a9 0b 8d c0 d8 ad c0 d8 29 0f 8d 41 21"))  # Colour nibble.
    program.extend(bytes.fromhex("a9 5c 8d 00 ff a9 34 85 01 ad 00 ff 8d 42 21 a9 37 85 01"))
    program.extend(done)  # $FF00 was snooped, then read back with RAM mapped in.
    end = start + len(program)
    program.extend((0x4c, end & 255, end >> 8))
    image[start:start + len(program)] = program
    return image


def check_results(out, log):
    passed = re.search(r"^PASS: accelerated machine ordering cases=80 cycles=(\d+) fio_writes=(\d+)", log, re.M)
    if passed is None:
        raise ValueError("incomplete static and live-switch coverage")
    counts = {}
    with (out / "ordering_trace.csv").open() as stream:
        for row in csv.DictReader(stream):
            key = tuple(int(row[k]) for k in ("ntsc", "badline", "index"))
            sequence = counts.get(key, 0)
            if int(row["sequence"]) != sequence or row["native"] != row["accelerated"]:
                raise ValueError(f"bus mismatch or missing cycle in {key} at {sequence}")
            counts[key] = sequence + 1
    expected = {(s, b, i) for s in range(2) for b in range(2) for i in range(20)}
    if counts.keys() != expected or sum(counts.values()) != int(passed[1]):
        raise ValueError("incomplete PAL/NTSC bus trace")
    results = {"static_cases": 68, "live_switch_cases": 12, "matched_cycles": int(passed[1]),
               "native_fio_writes": int(passed[2])}
    (out / "safety_results.json").write_text(json.dumps(results, indent=2) + "\n")
    print(passed.group())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build-dir", type=Path, required=True)
    parser.add_argument("--cache-prefetch", action="store_true",
                        help="test the design that fills the cache directly from read-ahead")
    parser.add_argument("--board-source", type=Path,
                        help="use the CPU and memory RTL from this staged four-clock board")
    args = parser.parse_args()
    out = args.build_dir.resolve()
    if out.exists() or (ROOT / "build").resolve() not in out.parents:
        parser.error("use a fresh directory under the repository's build folder")
    out.mkdir(parents=True)
    prepare(out, cache_prefetch=args.cache_prefetch, board_source=args.board_source)
    prepare_observers(out)
    bench = out / "tb_c64_turbo_ordering.sv"
    shutil.copyfile(ROOT / "hdl/sim" / bench.name, bench)
    shutil.copyfile(HERE / "safety_checks.svh", out / "safety_checks.svh")
    # Add observations and two competing native writers only to simulation copies.
    subprocess.run(["git", "apply", "--no-index", "--whitespace=nowarn",
                    f"--directory={out.relative_to(ROOT).as_posix()}", HERE / "safety.patch"],
                   cwd=ROOT, check=True)
    (out / "machine_memory.hex").write_text("".join(f"{byte:02x}\n" for byte in workload()))
    vhdl, verilog = machine_sources(out)
    run(out, "compile-sv", "xvlog", ["--sv", "--relax", *verilog, out / "c64_turbo_exact_lane.sv", bench])
    run(out, "compile-vhdl", "xvhdl", ["--2008", *vhdl])
    run(out, "elaborate", "xelab", ["--relax", "--mt", "off", "--timescale", "1ns/1ps",
                                   "-s", "island_safety", "tb_c64_turbo_ordering"])
    log = run(out, "simulate", "xsim", ["--nolog", "island_safety", "--runall"])
    check_results(out, log)


if __name__ == "__main__":
    main()
