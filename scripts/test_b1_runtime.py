#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Build host checks from the shipping loader and the companion's production validator."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def build(output, appletini, cc):
    output.mkdir(parents=True, exist_ok=True)
    validator = output / "production-validator"
    validator.mkdir(exist_ok=True)
    hashes = {}
    for name in ("multiboot.c", "multiboot.h", "crc32.c", "crc32.h"):
        src = appletini / "ps_sources/lib" / name
        shutil.copyfile(src, validator / name)
        hashes[name] = hashlib.sha256(src.read_bytes()).hexdigest()
    common = [cc, "-std=c11", "-O2", "-Wall", "-Wextra", "-Werror"]
    cap = common + ["-I", validator, ROOT / "scripts/fixtures/b1_firmware_capability.c",
                    validator / "multiboot.c", validator / "crc32.c", "-o", output / "mbcap.exe"]
    loader = common + ["-DSDT", "-I", "tests/fixtures/pcap", "-I", "tests/xilinx_stubs",
                       "-I", "firmware/include", "-I", "firmware/platform/xilinx",
                       "tests/fixtures/b1_pl_loader.c", "firmware/platform/xilinx/pl_loader.c",
                       "firmware/common/core_package.c", "firmware/common/supervisor.c", "-o", output / "loader.exe"]
    for cmd in (cap, loader):
        subprocess.run(cmd, check=True, cwd=ROOT)
    (validator / "source.json").write_text(json.dumps({
        "source": str(appletini / "ps_sources/lib"), "sha256": hashes,
        "compiler": subprocess.check_output([cc, "--version"], text=True).splitlines()[0],
        "commands": [list(map(str, cmd)) for cmd in (cap, loader)]}, indent=2) + "\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--appletini", type=Path, default=ROOT.parent / "appletini-one")
    parser.add_argument("--cc", default="gcc")
    args = parser.parse_args()
    build(args.out.resolve(), args.appletini.resolve(), args.cc)
