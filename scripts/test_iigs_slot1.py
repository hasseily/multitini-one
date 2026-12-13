#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Test the IIgs card with asynchronous clocks and a W5100S parallel bus model."""
import os
from pathlib import Path
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
CARD = ROOT / "hdl/core/apple_iigs"
SOURCES = [
    "hdl/sim/xilinx_primitives.sv",
    "third_party/appletini/hdl/cdc_bit_sync.sv",
    "hdl/common/multitini_async_mailbox.sv",
    "hdl/board/multitini_w5100s_bridge.sv",
    "hdl/core/apple_iigs/multitini_iigs_slot1.sv",
    "hdl/sim/tb_iigs_slot1.sv",
]


def run(tool, *args):
    command = [tool, *args]
    if os.name == "nt":
        runtime = Path(os.environ.get("MULTITINI_UCRT_BIN", "C:/msys64/ucrt64/bin"))
        binary = shutil.which(tool) or runtime / (tool + ".exe")
        command = [sys.executable, ROOT / "scripts/run_native_tool.py", "--", binary, *args]
    subprocess.run(command, cwd=CARD, check=True, timeout=60)


if __name__ == "__main__":
    sim = ROOT / "build/iigs-slot1/slot1.vvp"
    sim.parent.mkdir(exist_ok=True, parents=True)
    run("iverilog", "-g2012", "-s", "tb_iigs_slot1", "-o", sim, *(ROOT / src for src in SOURCES))
    run("vvp", sim)
