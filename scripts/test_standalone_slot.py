#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Simulate the production shell's complete slot port declarations and drivers."""
import argparse
from pathlib import Path
import re
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def simulation_source(top):
    ports = re.search(r"    output logic +a2ctrl_irq_n,.*?a2fpga_devsel_n,", top, re.S)[0]
    drivers = top[top.index("    assign a2ctrl_irq_n"):top.index("    assign dvi_scl")]
    return ("`timescale 1ns/1ps\nmodule slot(\n" + ports[:-1] + "\n);\n" + drivers + "\nendmodule\n" +
            (ROOT / "hdl/sim/tb_standalone_slot.sv").read_text())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    top = (ROOT / "hdl/board/multitini_one_top.sv").read_text()
    (out / "slot.sv").write_text(simulation_source(top))
    glbl = Path(shutil.which("xvlog.bat")).resolve().parents[1] / "data/verilog/src/glbl.v"
    for cmd in (["xvlog.bat", "-sv", "slot.sv", str(glbl)],
                ["xelab.bat", "tb_standalone_slot", "glbl", "-L", "unisims_ver",
                 "-s", "slot_test"], ["xsim.bat", "slot_test", "-runall"]):
        run = subprocess.run(cmd, cwd=out, stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT, text=True, errors="replace")
        print(run.stdout, end="")
        run.check_returncode()
    if "PASS standalone slot" not in run.stdout or "Fatal:" in run.stdout:
        raise SystemExit("slot simulation did not pass")


if __name__ == "__main__":
    main()
