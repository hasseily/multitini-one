#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Reproduce the experimental 4x C64 CPU island without changing the product sources."""
import argparse
import csv
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
PORT = ROOT / "hdl/core/c64"
CORE_FILES = ("ports/T65.vhd", "ports/cpu_6510.vhd", "multitini_c64_cpu_island.sv",
              "multitini_c64_island_governor.sv", "multitini_c64_island_map.sv",
              "multitini_c64_island_memory.sv")
sys.path.insert(0, str(HERE.parent))
sys.path.insert(0, str(ROOT / "scripts"))
from run import run
import test_c64_machine_schedule as machine
import test_c64_turbo_ordering as ordering
import test_c64_turbo_rates as rates


def prepare(out, cache_prefetch=False, board_source=None):
    """Apply the experimental changes to build-local copies of the current RTL."""
    for name in ("T65.vhd", "cpu_6510.vhd"):
        shutil.copyfile(PORT / "ports" / name, out / name)
    for block in ("cpu_island", "island_governor", "island_map", "island_memory"):
        name = f"multitini_c64_{block}.sv"
        shutil.copyfile(PORT / name, out / name)
    shutil.copyfile(ROOT / "hdl/sim/tb_c64_turbo_rates.sv", out / "tb_c64_turbo_rates.sv")
    (out / "c64_turbo_exact_lane.sv").write_text(ordering.make_lane())
    prefix = out.relative_to(ROOT).as_posix()
    patches = ["island.patch"]
    if cache_prefetch:
        patches.append("cache_prefetch.patch")
    for patch in patches:
        subprocess.run(["git", "apply", "--no-index", "--whitespace=nowarn", f"--directory={prefix}",
                        HERE / patch], cwd=ROOT, check=True)
    if board_source:
        for rel in (*CORE_FILES, "multitini_c64_sid_array.sv"):
            shutil.copyfile(board_source / "hdl/core/c64" / rel, out / Path(rel).name)
    inputs = {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in out.iterdir() if p.is_file()}
    (out / "inputs.json").write_text(json.dumps(inputs, indent=2) + "\n")


def machine_sources(out):
    vhdl = []
    verilog = []
    section = ""
    needed = {"mos6526", "sid_dac", "sid_filter", "sid_envelope", "sid_tables", "sid_voice",
              "sid_top", *(f"multitini_c64_{block}" for block in
              ("sid_array", "local_ram", "fio_port", "cpu_island", "cpu_proxy", "island_governor",
               "island_map", "island_memory", "nmi_delivery", "turbo_regs"))}
    for line in (ROOT / "hdl/hdl_sources.txt").read_text().splitlines():
        line = line.strip()
        if line.startswith("["):
            section = line
        elif section == "[c64]" and line and not line.startswith("#"):
            source = (ROOT / "hdl" / line.split("|")[0].strip()).resolve()
            local = out / source.name
            if source.suffix == ".vhd":
                if source.stem in ("fpga64_sid_iec", "cpu_6510"):
                    local = out / (source.stem + "_observed.vhd")
                vhdl.append(local if local.exists() else source)
            elif source.stem in needed:
                verilog.append(local if local.exists() else source)
    return vhdl, verilog


def prepare_observers(out):
    top = machine.instrument((PORT / "ports/fpga64_sid_iec.vhd").read_text())
    anchor = "ext_cpu_di <= cpuDi;"
    if top.count(anchor) != 1:
        raise ValueError("native CPU observation point changed")
    (out / "fpga64_sid_iec_observed.vhd").write_text(top.replace(anchor, anchor +
        "\nexternal_observation: if EXTERNAL_CPU generate observedCpuRead <= cpuDi; end generate;"))
    wrapper = machine.instrument_wrapper((out / "cpu_6510.vhd").read_text())
    (out / "cpu_6510_observed.vhd").write_text(wrapper)


def simulate(out):
    image, groups = rates.fixture()
    (out / "rate_memory.hex").write_text("".join(f"{b:02x}\n" for b in image))
    (out / "rate_groups.txt").write_text(str(len(groups)) + "\n" + "".join(
        f"{g['name']} {g['start']:04x} {g['end']:04x}\n" for g in groups))
    prepare_observers(out)
    vhdl, verilog = machine_sources(out)
    run(out, "compile-sv", "xvlog", ["--sv", "--relax", *verilog, out / "c64_turbo_exact_lane.sv",
                                      out / "tb_c64_turbo_rates.sv"])
    run(out, "compile-vhdl", "xvhdl", ["--2008", *vhdl])
    run(out, "elaborate", "xelab", ["--relax", "--mt", "off", "--timescale", "1ns/1ps",
                                    "-s", "rates", "tb_c64_turbo_rates"])
    log = run(out, "simulate", "xsim", ["--nolog", "rates", "--runall"])
    if "TURBO_RATES PASS cases=34 groups=10" not in log:
        raise ValueError("incomplete whole-machine simulation")
    expected = {g["name"]: g["cpu_cycles"] for g in groups}
    with (out / "rates.csv").open() as stream:
        rows = [{k: v.strip() if k == "group" else int(v) for k, v in row.items()}
                for row in csv.DictReader(stream)]
    keys = {(r["ntsc"], r["index"], r["group"]) for r in rows}
    if len(rows) != 340 or keys != {(s, i, g) for s in range(2) for i in range(17) for g in expected}:
        raise ValueError("missing PAL/NTSC rate measurements")
    control = out / "stock"
    with (out / "stock-results.log").open("w") as log:
        subprocess.run([sys.executable, ROOT / "scripts/test_c64_turbo_rates.py", "--build-dir", control],
                       cwd=ROOT, check=True, stdout=log)
    result = json.loads((control / "validation.json").read_text())
    if result["status"] != "PASS" or result["measured_groups"] != 320:
        raise ValueError("stock-speed control did not complete")
    stock = {(r["ntsc"], r["index"], r["group"]): r for r in result["cases"]}
    measurements = []
    for r in rows:
        interval = 128 * (4 if r["index"] == 0 else 2 if r["index"] <= 3 else 1)
        if (r["cpu_enables"] != expected[r["group"]] or r["de_reads"] != 32 or
                r["de_min"] != interval or r["de_max"] != interval or r["de_span"] != 31 * interval):
            raise ValueError(f"CPU or native I/O cadence changed in {r}")
        if r["index"] < 16:
            ref = stock[r["ntsc"], r["index"], r["group"]]
            if r["fast_clocks"] != 2 * ref["fast_clocks"]:
                raise ValueError(f"stock-speed guest elapsed time changed in {r}")
            continue
        freq = 150 * 24 / 5 / 5.5 if r["ntsc"] else 150 * 38.25 / 7 / 6.5
        mhz = freq * r["cpu_enables"] / r["fast_clocks"]
        measurements.append({**r, "cpu_clock_mhz": freq, "millions_of_6510_cycles_per_second": mhz})
        print(f"{'NTSC' if r['ntsc'] else 'PAL'} {r['group']} {mhz:.2f} million 6510 cycles/s")
    (out / "results.json").write_text(json.dumps({"matched_stock_groups": 320, "boost": measurements}, indent=2) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["sim", "route-pal", "route-ntsc"])
    parser.add_argument("--build-dir", type=Path, required=True)
    parser.add_argument("--cache-prefetch", action="store_true", help="install read-ahead words in the demand cache")
    parser.add_argument("--board-source", type=Path, help="take the final island RTL from a staged four-clock board")
    args = parser.parse_args()
    out = args.build_dir.resolve()
    if out.exists() or (ROOT / "build").resolve() not in out.parents:
        parser.error("use a fresh build directory inside the repository's build folder")
    out.mkdir(parents=True)
    prepare(out, cache_prefetch=args.cache_prefetch, board_source=args.board_source)
    if args.action == "sim":
        simulate(out)
    else:
        ntsc = int(args.action == "route-ntsc")
        log = run(out, "implementation", "vivado", ["-mode", "batch", "-nojournal", "-source",
                  HERE / "route_island.tcl", "-tclargs", ROOT, out, str(ntsc)])
        print(next(line for line in log.splitlines() if line.startswith("C64_ISLAND_ROUTE ")))


if __name__ == "__main__":
    main()
