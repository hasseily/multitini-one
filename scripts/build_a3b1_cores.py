#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Rebuild the release variants with their own HDL/ABI and the standalone pad fix."""
import argparse
import concurrent.futures
import hashlib
import io
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import zipfile

ROOT = Path(__file__).resolve().parents[1]
RELEASE_SHA = "06e5fe8e0c82cd7c86e777005d920337017027bafc1b8984c67ac05e728abe32"
# These four machines have newer production or development sources on 0.9.0.
CURRENT = {"supervisor": "4D009946", "c64-pal": "4D00C906",
           "c64-ntsc": "4D00C906", "apple-iigs": "4D000919",
           "amiga-aga-040": "4D00A947", "amiga": "4D000871", "amiga-aga": "4D000871"}
TOP = Path("hdl/board/multitini_one_top.sv")


def replace_once(path, old, new):
    source = path.read_text(encoding="utf-8")
    if source.count(old) != 1:
        raise ValueError(f"{path}: expected one occurrence of {old!r}")
    path.write_text(source.replace(old, new), encoding="utf-8")


def archived_sources(release, name, dst):
    base = "evidence/" + name + "/"
    record = json.loads(release.read(base + "source-inputs.json"))
    with zipfile.ZipFile(io.BytesIO(release.read(base + "source-inputs.zip"))) as inputs:
        for file, digest in record["files"].items():
            path = (dst / file).resolve()
            if not path.is_relative_to(dst):
                raise ValueError(file)
            data = inputs.read(file)
            if hashlib.sha256(data).hexdigest() != digest:
                raise ValueError("Archived source mismatch: " + file)
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)
    current = (ROOT / TOP).read_text()
    old = (dst / TOP).read_text()
    for port in ("a2fpga_oe_n", "a2fpga_oe_n_aux"):
        before = re.search(r"^    output logic +"+port+r",$", old, re.M)[0]
        after = re.search(r"^    input  wire +"+port+r",$", current, re.M)[0]
        replace_once(dst / TOP, before, after)
    replace_once(dst / TOP, "    assign a2fpga_oe_n    = 1'b1;\n    assign a2fpga_oe_n_aux = 1'b0;",
                 current[current.index("    // The resistor idle levels"):current.index("    assign a2fpga_dir_a")].rstrip())
    pin_file = "../third_party/appletini/constraints/multitini_pins.xdc"
    replace_once(dst/"hdl/hdl_sources.txt", pin_file, pin_file+"\nboard/multitini_slot.xdc")
    for file in ("hdl/board/multitini_slot.xdc", "scripts/check_standalone_slot.tcl"):
        shutil.copyfile(ROOT/file, dst/file)
    replace_once(dst/"scripts/build_and_export_xsa.tcl", "open_run impl_1\n",
                 "open_run impl_1\nsource [file join $script_dir check_standalone_slot.tcl]\ncheck_standalone_slot $report_dir\n")
    replace_once(dst/"scripts/capture_vectrex_build_inputs.py", 'ROOT / "scripts/build_and_export_xsa.tcl",',
                 'ROOT / "scripts/build_and_export_xsa.tcl",\n        ROOT / "scripts/check_standalone_slot.tcl",')
    return dst


def build(args, name):
    project = args.projects.resolve() / name
    with zipfile.ZipFile(args.baseline) as archive:
        manifest = json.loads(archive.read("manifest.json"))
        selected = manifest["images"][name]
        config = archive.read(f"evidence/{name}/generate.tcl").decode()
        settings = dict(re.findall(r"^set ::env\((\w+)\) \{([^}]+)\}", config, re.M))
        if settings["MULTITINI_BUILD_ID"].lower() != selected["build_id"][2:].lower():
            raise ValueError("Conflicting original build IDs: " + name)
        if name in CURRENT:
            src = ROOT
            settings["MULTITINI_BUILD_ID"] = CURRENT[name]
        else:
            src = (args.sources / name).resolve()
            src.mkdir(parents=True, exist_ok=False)
            archived_sources(archive, name, src)
    project.mkdir(parents=True, exist_ok=False)
    temp = project / "temp"
    temp.mkdir()
    settings.update(MULTITINI_VIVADO_DIR=project.as_posix(), TEMP=temp.as_posix(),
                    TMP=temp.as_posix(), MULTITINI_VIVADO_JOBS="2",
                    MULTITINI_PYTHON=Path(sys.executable).as_posix())
    if name.startswith("c64-"):
        settings["MULTITINI_C64_TIMING_POLICY"] = "c64-4x-0.050"
    env = {k:v for k,v in os.environ.items() if not k.startswith("MULTITINI_") or k=="MULTITINI_UCRT_BIN"}
    env.update(settings)
    env["XILINX_TCLSTORE_USERAREA"] = (project/"tclstore").as_posix()
    for phase, script in (("generate","create_project"), ("build","build_and_export_xsa")):
        driver = project/(phase+".tcl")
        driver.write_text("".join(f"set ::env({k}) {{{v}}}\n" for k,v in settings.items()) +
                          f"source {{{(src/'scripts'/(script+'.tcl')).as_posix()}}}\n")
        cmd = [sys.executable, ROOT/"scripts/run_native_tool.py", "--", args.vivado,
               "-mode", "batch", "-source", driver, "-log", phase+".log", "-journal", phase+".jou"]
        print(phase, name, flush=True)
        with (project/(phase+"-console.log")).open("w") as log:
            subprocess.run(cmd, env=env, cwd=project, stdout=log, stderr=subprocess.STDOUT, check=True)
    if not (project/"multitini_one.xsa").is_file() or not (project/"reports/slot_pads.rpt").is_file():
        raise RuntimeError("Missing signed-off export: " + name)
    print("PASS", name, flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", type=Path, required=True)
    parser.add_argument("--projects", type=Path, required=True)
    parser.add_argument("--sources", type=Path, required=True)
    parser.add_argument("--vivado", required=True, type=Path)
    parser.add_argument("--jobs", type=int, default=2)
    parser.add_argument("images", nargs="*", help="Image names; defaults to every published SD variant")
    args = parser.parse_args()
    if hashlib.sha256(args.baseline.read_bytes()).hexdigest() != RELEASE_SHA:
        parser.error("Expected the published M0.8.3 source/evidence archive")
    with zipfile.ZipFile(args.baseline) as archive:
        available = json.loads(archive.read("manifest.json"))["images"]
    if not args.images:
        args.images = [name for name in available if name != "supervisor"]
    if len(args.images) != len(set(args.images)) or not set(args.images) <= available.keys():
        parser.error("Expected distinct published image names")
    failures = []
    with concurrent.futures.ThreadPoolExecutor(args.jobs) as pool:
        pending = {pool.submit(build, args, image): image for image in args.images}
        for task in concurrent.futures.as_completed(pending):
            try:
                task.result()
            except Exception as exc:
                failures.append(pending[task])
                print("FAIL", pending[task], repr(exc), flush=True)
    return bool(failures)


if __name__ == "__main__":
    sys.exit(main())
