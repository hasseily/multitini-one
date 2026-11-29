#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Exercise the experimental board's early native-write reservation in both clock standards."""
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
sys.path.insert(0, str(ROOT / "scripts"))
from test_c64_uci_machine import kernal


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def board_fingerprint(source):
    receipt = source.parent / "board_inputs.json"
    if not receipt.is_file():
        return None
    record = json.loads(receipt.read_text())
    entries = record["implementation_files_lf_sha256"]
    lines = []
    for name, expected in sorted(entries.items()):
        actual = hashlib.sha256((source / name).read_bytes().replace(b"\r\n", b"\n")).hexdigest()
        if actual != expected:
            raise RuntimeError(f"Frozen board source changed: {name}")
        lines.append(f"{name}\t{actual}\n")
    actual = hashlib.sha256("".join(lines).encode()).hexdigest()
    if actual != record["implementation_sha256"]:
        raise RuntimeError("Frozen board input fingerprint mismatch")
    return actual


def guest_rom(stash):
    image = kernal(stash)
    # The real PRG receiver resets the guest and waits for KERNAL entry $FFCF.
    # Exercise the native colour write before the shortened turbo boot guard expires.
    image[0x1fcf:0x1fd2] = bytes.fromhex("4c a0 e9")
    setup = bytes.fromhex("78 a9 2f 85 00 a9 37 85 01 a9 0b 8d 00 d8 4c 00 e0")
    image[0x9a0:0x9a0+len(setup)] = setup
    image[0x1ffc:0x1ffe] = bytes.fromhex("cf ff")
    return image


def stage(args, out):
    src = out / "sources"
    chosen = [Path(p) for p in ("hdl/generated/multitini_regs_pkg.sv", "third_party/appletini/hdl/cdc_bit_sync.sv",
                                "hdl/common/multitini_async_mailbox.sv")]
    board = args.source_dir.resolve()
    section = ""
    for line in (board / "hdl/hdl_sources.txt").read_text().splitlines():
        line = line.strip()
        if line.startswith("["):
            section = line
        elif line and not line.startswith("#") and section == "[c64]":
            path = (board / "hdl" / line.split("|")[0].strip()).resolve()
            if path.suffix in (".sv", ".v", ".vhd"):
                chosen.append(path.relative_to(board))
    chosen.append(Path("hdl/sim/tb_c64_uci_machine.sv"))
    for path in chosen:
        target = src / path
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(board / path, target)
    patches = ["native_reservation_test.patch"]
    if args.apply_guard:
        patches.insert(0, "native_write_reservation.patch")
    for patch in patches:
        subprocess.run(["git", "apply", "--no-index", "--whitespace=nowarn",
                        f"--directory={src.relative_to(ROOT).as_posix()}", HERE / patch], cwd=ROOT, check=True)
    adapter = src / "hdl/core/c64/multitini_c64_adapter.sv"
    if ".USE_NATIVE_WRITE_RESERVATION(1'b1)" not in adapter.read_text():
        raise RuntimeError("The selected board does not enable the native write reservation")
    if args.negative:
        text = adapter.read_text()
        if args.negative == "drop-reu":
            old, new = "ext_cpu_we || reu_dma_write", "ext_cpu_we"
        else:
            old, new = "prg_ram_wr || uci_ram_write;", "prg_ram_wr;"
        if text.count(old) != 1:
            raise RuntimeError("Negative-control anchor is missing or ambiguous")
        adapter.write_text(text.replace(old, new))
    return [src / p for p in chosen]


def simulate(standard, out, sources, negative):
    folder = out / ("ntsc" if standard else "pal")
    folder.mkdir()
    for stash in (0, 1):
        (folder / f"kernal-{stash}.hex").write_text("".join(f"{b:02x}\n" for b in guest_rom(stash)))
    top = folder / "profile.sv"
    top.write_text(f"module profile; tb_c64_uci_machine #(.NTSC({standard})) test(); endmodule\n")
    executable = Path(os.environ.get("XILINX_VIVADO", "C:/Xilinx/2025.2/Vivado")) / "bin"
    # Keep the Windows batch launch below cmd.exe's command-line length limit.
    steps = (("xvlog", ["--nolog", "--sv", "--relax",
                        *(os.path.relpath(p, folder) for p in sources if p.suffix != ".vhd"), top.name]),
             ("xvhdl", ["--nolog", "--2008", *(os.path.relpath(p, folder) for p in sources if p.suffix == ".vhd")]),
             ("xelab", ["--nolog", "--relax", "--mt", "off", "--timescale", "1ns/1ps", "-s", "reservation", "profile"]),
             ("xsim", ["--nolog", "reservation", "--runall"]))
    for name, options in steps:
        tool = executable / (name + (".bat" if os.name == "nt" else ""))
        logfile = folder / (name + ".log")
        with logfile.open("w") as log:
            result = subprocess.run([sys.executable, ROOT / "scripts/run_native_tool.py", "--cwd", folder,
                                     "--", tool, *options], stdout=log, stderr=subprocess.STDOUT, timeout=900)
        output = logfile.read_text(errors="replace")
        if name == "xsim" and negative:
            flags = "reu=1 prg=0 uci=0" if negative == "drop-reu" else "reu=0 prg=0 uci=1"
            marker = next((line for line in output.splitlines() if
                           "Fatal: Native write missed reservation ram=1 colour=0 ext=0" in line and flags in line), "")
            if marker:
                return marker
        if result.returncode or re.search(r"\b(?:ERROR|Fatal):", output):
            raise RuntimeError(f"{name} failed in {folder}\n{output[-1800:]}")
    matches = [l for l in output.splitlines() if "RESERVATION PASS" in l]
    if negative or len(matches) != 1 or f"PASS UCI machine cases=8 NTSC={standard}" not in output:
        raise RuntimeError("Missing expected full-adapter coverage or negative control")
    return matches[0]


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--source-dir", type=Path, required=True, help="self-contained staged experimental board sources")
    p.add_argument("--build-dir", type=Path, required=True)
    p.add_argument("--apply-guard", action="store_true", help="apply the reservation patch to a C904 source copy")
    p.add_argument("--negative", choices=("drop-reu", "drop-uci"))
    args = p.parse_args()
    out = args.build_dir.resolve()
    if out.exists() or (ROOT / "build").resolve() not in out.parents:
        p.error("use a fresh directory below build")
    out.mkdir(parents=True)
    source_fingerprint = board_fingerprint(args.source_dir.resolve())
    sources = stage(args, out)
    hashes = {p.relative_to(out / "sources").as_posix(): digest(p) for p in sources}
    fixture_paths = [Path(__file__), HERE / "native_reservation_test.patch", HERE / "native_write_reservation.patch",
                     ROOT / "scripts/test_c64_uci_machine.py", ROOT / "scripts/run_native_tool.py"]
    result = {"status": "FAIL", "negative": args.negative, "source_sha256": hashes,
              "board_implementation_sha256": source_fingerprint,
              "fixture_sha256": {p.relative_to(ROOT).as_posix(): digest(p) for p in fixture_paths}}
    try:
        with ThreadPoolExecutor(max_workers=2) as pool:
            standards = (0,) if args.negative else (0, 1)
            tasks = [pool.submit(simulate, i, out, sources, args.negative) for i in standards]
            result["summaries"] = [t.result() for t in tasks]
        if any(digest(out / "sources" / p) != h for p, h in hashes.items()):
            raise RuntimeError("Source change during the test")
        result["status"] = "PASS"
    except (OSError, RuntimeError, subprocess.SubprocessError) as err:
        result["error"] = str(err)
    (out / "validation.json").write_text(json.dumps(result, indent=2) + "\n")
    print(result["status"], result.get("summaries", result.get("error")), flush=True)
    return result["status"] != "PASS"


if __name__ == "__main__":
    raise SystemExit(main())
