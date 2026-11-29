#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Reconstruct and optionally implement the C64 four-clock board variants."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile

from run_island import CORE_FILES, HERE, ROOT, prepare
from capture_vectrex_build_inputs import inputs


# The original full-board input capture and its supplemental reporting script.
CAPTURE_SHA256 = "42847f0e2857aee409aabea55303c224d228bf0c143ee0ebde786252e7158bff"
IMPLEMENTATION_SHA256 = "97e5fae55c7c0b859e9fc7f827181f24766620d96a0ad2048803b222d33ce675"
REPORT = Path("scripts/report_c903.tcl")


def implementation_hashes(source, selected):
    """Hash manifest sources, HDL includes, board constraints and implementation flow with LF endings."""
    manifest = source / "hdl/hdl_sources.txt"
    paths = {manifest}
    section = "[common]"
    for row in manifest.read_text().splitlines():
        row = row.strip()
        if row.startswith("["):
            section = row
        elif row and not row.startswith("#") and section in ("[common]", "[c64]"):
            paths.add((manifest.parent / row.split("|")[0].strip()).resolve())
    paths.update(source / rel for rel in selected if rel.suffix in (".tcl", ".xdc", ".svh", ".vh"))
    paths.update(source / rel for rel in (REPORT, "scripts/run_native_tool.py",
                                         "scripts/capture_vectrex_build_inputs.py"))
    return {p.relative_to(source).as_posix(): hashlib.sha256(
        p.read_bytes().replace(b"\r\n", b"\n")).hexdigest() for p in sorted(paths)}


def fingerprint(hashes):
    records = "".join(f"{name}\t{hashes[name]}\n" for name in sorted(hashes))
    return hashlib.sha256(records.encode("utf-8")).hexdigest()


def apply_patch(source, filename):
    subprocess.run(["git", "apply", "--no-index", "--whitespace=nowarn",
                    f"--directory={source.relative_to(ROOT).as_posix()}", HERE / filename],
                   cwd=ROOT, check=True)


def stage(out, revision="C904", standard="PAL"):
    source = out / "src"
    selected = [p.relative_to(ROOT) for p in inputs("C64")]
    for rel in selected:
        dest = source / rel
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(ROOT / rel, dest)
    core = out / "core"
    core.mkdir()
    prepare(core, cache_prefetch=True)
    for name in CORE_FILES:
        shutil.copyfile(core / Path(name).name, source / "hdl/core/c64" / name)
    apply_patch(source, "c904_board.patch")
    shutil.copyfile(HERE / REPORT.name, source / REPORT)
    hashes = implementation_hashes(source, selected)
    signature = fingerprint(hashes)
    if signature != IMPLEMENTATION_SHA256:
        raise ValueError(f"C904 implementation input fingerprint differs from the frozen diagnostic: {signature}")
    added_patches = {}
    if revision != "C904":
        changes = ["c905_clocks.patch", "native_write_reservation.patch",
                   "fio_read_address.patch", "governor_phase.patch", "fast_datapath.patch"]
        if revision == "C906":
            changes.extend(("ram_eligibility.patch", "io_page.patch", "branch_sum.patch",
                            "sid_read_mux.patch", "scanout_cache_stride.patch", "c906_setup_margin.patch"))
        for name in changes:
            apply_patch(source, name)
            added_patches[name] = hashlib.sha256((HERE / name).read_bytes()).hexdigest()
        hashes = implementation_hashes(source, selected)
        signature = fingerprint(hashes)
    receipt = {"build_id": "4D00" + revision, "machine": "C64", "standard": standard,
               "vivado": "2025.2", "part": "xc7z020clg484-2", "jobs": 2,
               "timing_policy": "c64-4x-0.050" if revision == "C906" else "default",
               "original_capture_sha256": CAPTURE_SHA256, "implementation_sha256": signature,
               "implementation_files_lf_sha256": hashes, "patches_sha256": added_patches}
    (out / "board_inputs.json").write_text(json.dumps(receipt, indent=2) + "\n")
    # The normal capture contains the other implementation Tcl. Ship the
    # diagnostic report helper alongside it, even when a timing gate stops export.
    with tarfile.open(out / "extra_flow.tar.gz", "w:gz") as archive:
        archive.add(source / REPORT, arcname=REPORT.as_posix())
    print(f"{receipt['build_id']} {standard}, {len(hashes)} implementation inputs ({signature})", flush=True)
    return source


def implement(out, source):
    receipt = json.loads((out / "board_inputs.json").read_text())
    project = out / "p"
    temp = project / "temp"
    temp.mkdir(parents=True)
    env = {k: v for k, v in os.environ.items() if not k.upper().startswith("MULTITINI_")}
    if "MULTITINI_UCRT_BIN" in os.environ:
        env["MULTITINI_UCRT_BIN"] = os.environ["MULTITINI_UCRT_BIN"]
    env.update(TEMP=str(temp), TMP=str(temp), MULTITINI_PYTHON=sys.executable,
               MULTITINI_VIVADO_DIR=project.as_posix(), MULTITINI_VIVADO_JOBS="2",
               MULTITINI_MACHINE="C64", MULTITINI_C64_VIDEO_STANDARD=receipt["standard"],
               MULTITINI_BUILD_ID=receipt["build_id"], MULTITINI_C64_TIMING_POLICY=receipt["timing_policy"])
    tool = "vivado.bat" if os.name == "nt" else "vivado"
    executable = Path(env["XILINX_VIVADO"]) / "bin" / tool if "XILINX_VIVADO" in env else shutil.which(tool)
    if not executable:
        raise SystemExit("Set XILINX_VIVADO to the Vivado 2025.2 installation")
    scripts = source / "scripts"
    for phase, name in (("generate", "create_project"), ("build", "build_and_export_xsa")):
        subprocess.run([sys.executable, scripts / "run_native_tool.py", "--", executable,
                        "-mode", "batch", "-source", scripts / f"{name}.tcl",
                        "-log", f"{phase}.log", "-journal", f"{phase}.jou"],
                       cwd=project, env=env, check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build-dir", type=Path, required=True)
    variants = parser.add_mutually_exclusive_group()
    variants.add_argument("--fixed", dest="revision", action="store_const", const="C905",
                          help="select the initial C905 timing changes")
    variants.add_argument("--revision", choices=("C904", "C905", "C906"))
    parser.set_defaults(revision="C904")
    parser.add_argument("--standard", choices=("PAL", "NTSC"), default="PAL")
    parser.add_argument("--implement", action="store_true", help="also run both original Vivado build phases")
    args = parser.parse_args()
    if args.standard == "NTSC" and args.revision == "C904":
        parser.error("the original C904 used PAL, select a later revision for NTSC")
    out = args.build_dir.resolve()
    if out.exists() or (ROOT / "build").resolve() not in out.parents:
        parser.error("use a fresh directory under the repository's build directory")
    out.mkdir(parents=True)
    source = stage(out, args.revision, args.standard)
    if args.implement:
        implement(out, source)


if __name__ == "__main__":
    main()
