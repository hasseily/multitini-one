#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Check the staged C64 scanout bank mapping and raster edges in PAL and NTSC."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
BOARD_FILES = (
    "hdl/common/multitini_display_pkg.sv", "hdl/common/multitini_display_geometry.sv",
    "hdl/common/multitini_async_mailbox.sv", "hdl/common/multitini_video_frame_reader.sv",
)
FIXTURES = (
    "hdl/sim/xilinx_primitives.sv", "hdl/sim/tb_video_frame_reader.sv",
    "tests/c64_6510_timing/island/tb_scanout_cache.sv",
)


def sha256(path, normalize=False):
    data = path.read_bytes()
    return hashlib.sha256(data.replace(b"\r\n", b"\n") if normalize else data).hexdigest()


def run_case(out, sources, case):
    label, top, parameters = case
    folder = out / label
    folder.mkdir()
    runtime = Path(os.environ.get("MULTITINI_UCRT_BIN", "C:/msys64/ucrt64/bin"))
    compiler = str(runtime / "iverilog.exe") if os.name == "nt" else "iverilog"
    simulator = str(runtime / "vvp.exe") if os.name == "nt" else "vvp"
    command = [compiler, "-g2012", "-s", top]
    for key, value in parameters.items():
        command.extend(["-P", f"{top}.{key}={value}"])
    steps = (("compile", [*command, "-o", "test.vvp", *sources]), ("run", [simulator, "test.vvp"]))
    for action, args in steps:
        result = subprocess.run([sys.executable, ROOT / "scripts/run_native_tool.py", "--cwd", folder, "--", *args],
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=600)
        (folder / f"{action}.log").write_text(result.stdout)
        if result.returncode or re.search(r"\b(?:FAIL|FATAL|ERROR)\b", result.stdout):
            raise RuntimeError(f"{label} {action} failed\n{result.stdout[-1400:]}")
    lines = [line for line in result.stdout.splitlines() if line.startswith("PASS ")]
    expected = ("PASS address range",) if top.endswith("addresses") else ("PASS video frame reader", "PASS scanout coverage")
    for prefix in expected:
        if sum(line.startswith(prefix) for line in lines) != 1:
            raise RuntimeError(f"{label} missing {prefix}")
    return {"case": label, "parameters": parameters, "summaries": lines}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source-dir", required=True, type=Path, help="staged C906 board source tree")
    parser.add_argument("--build-dir", required=True, type=Path)
    args = parser.parse_args()
    board, out = args.source_dir.resolve(), args.build_dir.resolve()
    if out.exists() or ROOT / "build" not in out.parents:
        parser.error("use a fresh directory below build")
    receipt = json.loads((board.parent / "board_inputs.json").read_text())
    sources, hashes = [], {}
    out.mkdir(parents=True)
    for rel in (*BOARD_FILES, *FIXTURES):
        source = (board if rel in BOARD_FILES else ROOT) / rel
        if rel in BOARD_FILES and sha256(source, normalize=True) != receipt["implementation_files_lf_sha256"][rel]:
            raise RuntimeError(f"Staged source fingerprint differs for {rel}")
        target = out / "sources" / rel
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source, target)
        sources.append(target)
        hashes[rel] = sha256(target)
    cases = []
    for standard, width, height in (("pal", 382, 270), ("ntsc", 404, 250)):
        cases.append((standard+"-addresses", "tb_c64_scanout_addresses", {"WIDTH": width, "HEIGHT": height}))
        cases.append((standard+"-full", "tb_c64_scanout_cache", {"WIDTH": width}))
        cases.append((standard+"-crop", "tb_c64_scanout_cache", {"WIDTH": width, "SCALE": 4,
                      "VIEW_X": 88-4*width, "VIEW_Y": -3, "H_ACTIVE": 96, "V_ACTIVE": 25}))
    record = {"status": "FAIL", "board_implementation_sha256": receipt["implementation_sha256"], "source_sha256": hashes,
              "runner_sha256": sha256(Path(__file__)), "launcher_sha256": sha256(ROOT/"scripts/run_native_tool.py")}
    try:
        with ThreadPoolExecutor(max_workers=4) as pool:
            jobs = [pool.submit(run_case, out, sources, case) for case in cases]
            record["results"] = [job.result() for job in jobs]
        record["status"] = "PASS"
    except (OSError, RuntimeError, subprocess.SubprocessError) as exc:
        record["error"] = str(exc)
    (out / "validation.json").write_text(json.dumps(record, indent=2) + "\n")
    for case in record.get("results", []):
        print(case["case"], *case["summaries"], sep="\n")
    print(record.get("error", record["status"]))
    return record["status"] != "PASS"


if __name__ == "__main__":
    raise SystemExit(main())
