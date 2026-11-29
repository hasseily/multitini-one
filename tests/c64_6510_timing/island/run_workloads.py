#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Count classic 6510 cycles and elapsed fast clocks on the C64 machine fixture."""
import argparse
import json
from pathlib import Path
import re

import run_island as island
from run import fixture

NAMES = ("immediates", "register_loop", "memcpy", "crc8", "prime_sieve")
CYCLES = (256, 1281, 3826, 24031, 7390)


def make_program(out):
    fixture(out)
    memory = bytearray(int(line, 16) for line in (out / "memory.hex").read_text().splitlines())
    boundaries = dict(line.split() for line in (out / "groups.txt").read_text().splitlines()[1:])
    # The ROM reset vector points to $0700. Bank out KERNAL, leave I/O visible,
    # then arm the VIC before line $30 and start the workload on line $32.
    boot = bytes.fromhex("78 D8 A2 FF 9A A9 2F 85 00 A9 35 85 01 A9 00 8D 1A D0 "
                         "A9 00 8D 15 D0 A9 00 8D 11 D0 "
                         "2C 11 D0 30 FB AD 12 D0 C9 20 D0 F4 "
                         "AD 12 D0 C9 32 D0 F9 4C")
    memory[0x0700:0x0700 + len(boot) + 2] = boot + int(boundaries[NAMES[0]], 16).to_bytes(2, "little")
    end = int(boundaries["finished"], 16)
    memory[end:end + 5] = bytes.fromhex("A9 A5 8D 05 21")
    (out / "work.hex").write_text("".join(f"{b:02x}\n" for b in memory))
    (out / "boundaries.hex").write_text("\n".join(boundaries[n] for n in (*NAMES, "finished")) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build-dir", required=True, type=Path)
    parser.add_argument("--cache-prefetch", action="store_true", help="install read-ahead words in the demand cache")
    parser.add_argument("--board-source", type=Path, help="take the final island RTL from a staged four-clock board")
    args = parser.parse_args()
    out = args.build_dir.resolve()
    if out.exists() or (island.ROOT / "build").resolve() not in out.parents:
        parser.error("use a fresh directory under the repository's build folder")
    out.mkdir(parents=True)
    island.prepare(out, cache_prefetch=args.cache_prefetch, board_source=args.board_source)
    island.prepare_observers(out)
    # Mark workload boundaries at real opcode fetches, including during stalls.
    wrapper = out / "cpu_6510_observed.vhd"
    cpu = wrapper.read_text()
    if cpu.count("store_port : out std_logic;") != 1 or cpu.count("Store_Port =>") != 1:
        raise ValueError("6510 observation points changed")
    wrapper.write_text(cpu.replace("store_port : out std_logic;", "store_port : out std_logic;\n        test_sync : out std_logic;")
                          .replace("Store_Port =>", "Sync => test_sync,\n        Store_Port =>"))
    path = out / "multitini_c64_cpu_island.sv"
    rtl = path.read_text()
    if rtl.count("wire cpu_store_port;") != 1 or rtl.count(".store_port(cpu_store_port),") != 1:
        raise ValueError("CPU island observation points changed")
    path.write_text(rtl.replace("wire cpu_store_port;", "wire test_sync, cpu_store_port;")
                        .replace(".store_port(cpu_store_port),", ".store_port(cpu_store_port), .test_sync(test_sync),"))
    make_program(out)
    vhdl, sv = island.machine_sources(out)
    island.run(out, "compile-sv", "xvlog", ["--sv", "--relax", *sv, out / "c64_turbo_exact_lane.sv",
                                            island.HERE / "tb_island_workloads.sv"])
    island.run(out, "compile-vhdl", "xvhdl", ["--2008", *vhdl])
    island.run(out, "elaborate", "xelab", ["--relax", "--mt", "off", "--timescale", "1ns/1ps",
                                            "-s", "workloads", "tb_island_workloads"])
    log = island.run(out, "simulate", "xsim", ["--nolog", "workloads", "--runall"])
    pattern = r"^WORK standard=(\d+) video=(\d+) boost=(\d+) group=(\d+) cycles=(\d+) clocks=(\d+) ba=(\d+)"
    measured = []
    seen = set()
    for row in re.findall(pattern, log, re.M):
        ntsc, video, boost, group, cycles, clocks, ba = map(int, row)
        if cycles != CYCLES[group] or clocks < cycles or ba > clocks:
            raise ValueError(f"invalid guest-cycle interval {row}")
        key = (ntsc, video, boost, group)
        if key in seen:
            raise ValueError(f"duplicate measurement {key}")
        seen.add(key)
        freq = 150 * 24 / 5 / 5.5 if ntsc else 150 * 38.25 / 7 / 6.5
        measured.append(dict(ntsc=ntsc, video=video, boost=boost, workload=NAMES[group], cycles=cycles,
                             fast_clocks=clocks, ba_low_clocks=ba, equivalent_mhz=freq * cycles / clocks))
    inventory = {(s, v, b, g) for s in range(2) for v in range(2) for b in range(2) for g in range(5)}
    if seen != inventory or "WORK_PASS" not in log:
        raise ValueError("incomplete workload run")
    (out / "workloads.json").write_text(json.dumps(measured, indent=2) + "\n")
    print(f"Passed {len(measured)} workload intervals. Results in {out / 'workloads.json'}")


if __name__ == "__main__":
    main()
