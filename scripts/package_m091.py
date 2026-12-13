#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Assemble M0.9.1 from the published M0.9.0 and the board-tested GS925."""
import argparse
import json
from pathlib import Path
import shutil
import zipfile

import core_artifacts as cores
import image_manifest
import package_a3b1 as board
import package_cpu1_video_test as p
import package_firmware_release as release
import release_archives
import test_standalone_slot

VERSION, BUILD_ID = "M0.9.1", "4D000901"
BASE = "Multitini-090-sources-and-build-evidence.zip"
GS = "Multitini-GS925-slot1-evidence.zip"
GS_RUNTIME = "Multitini-GS925-slot1.zip"
GOLDEN = "BOOT.BIN"
PINS = {
    BASE: "3951143c1617c54760e1be6b2ed2a737aa32845faf7aada75dba614fb09a4759",
    GS: "b92a0b94c078c10a3fc194b36d3f185ae127cccb58aac36a002cfc9386945955",
    GS_RUNTIME: "167ec3079fc71351890c312fd20acc5696a42a1770f94688b3a74f724b306437",
    GOLDEN: "2cd0bde411c82e36442ecac00560778399b144f9746dc0800be6353f7f4c3af4",
}
GS_ROOT = "sd/multitini/cores/apple-iigs/"
BUILD = p.ROOT / "build"


def extract(archive, member, target):
    target.parent.mkdir(parents=True, exist_ok=True)
    with archive.open(member) as source, target.open("wb") as destination:
        shutil.copyfileobj(source, destination)


def stage_images(args):
    out = args.stage
    evidence = out / "evidence"
    tests = evidence / "tests"
    with (zipfile.ZipFile(args.base) as old, zipfile.ZipFile(args.gs) as gs,
          zipfile.ZipFile(args.gs.with_name(GS_RUNTIME)) as runtime):
        images = json.loads(old.read("manifest.json"))["images"]
        p.require(set(images) == board.ALL, "Unexpected M0.9.0 image census")
        images["apple-iigs"] = json.loads(gs.read("evidence/apple-iigs/qualification.json"))
        for name in old.namelist():
            if name.startswith("sd/") and not name.endswith(p.FIRMWARE_NAME):
                source = runtime if name in (GS_ROOT + "core.cfg", images["apple-iigs"]["sd"]["path"]) else old
                extract(source, name, out / release.safe(name))
            elif name in ("evidence/smartport.json", "evidence/tests/standalone-slot-simulated.sv",
                          "evidence/tests/standalone-slot-xsim.log"):
                extract(old, name, out / release.safe(name))
        for name in ("fifo.log", "finalcpu/validation.json", "finalcpu/simulate.log"):
            extract(gs, "qualification/" + name, tests / "gs925" / name)
        for name, image in images.items():
            source = gs if name == "apple-iigs" else old
            prefix = "evidence/" + name + "/"
            for member in source.namelist():
                if member.startswith(prefix):
                    extract(source, member, out / release.safe(member))
            folder = evidence / name
            checkpoint = folder / "multitini_one_impl.dcp"
            if name == "apple-iigs":
                p.copy(args.checkpoint, checkpoint)
            p.require(p.sha(checkpoint) == image["routed_checkpoint_sha256"], "Wrong DCP for " + name)
            for file, expected in image["artifact_sha256"].items():
                p.require(p.sha(folder / release.safe(file)) == expected, "Changed artifact in " + name)
            with zipfile.ZipFile(folder / "source-inputs.zip") as sources:
                top = sources.read("hdl/board/multitini_one_top.sv").decode().replace("\r\n", "\n")
            simulated = tests / "standalone-slot-simulated.sv"
            p.require(test_standalone_slot.simulation_source(top) == simulated.read_text(),
                      "Slot logic differs from XSim input for " + name)
            image["slot_simulation_sha256"] = p.sha(simulated)
            image["source_status"] = "retained-GS925" if name == "apple-iigs" else "retained-M0.9.0"
            record = json.loads((folder / "source-inputs.json").read_text())
            image.update(cores.compare_current_inputs(record, image["machine"]))
            cores.require_runtime_abi(image, 0, 28)
            if name != "supervisor":
                p.require(p.sha(out / image["sd"]["path"]) == image["sd"]["sha256"], "Wrong SD core " + name)
            p.write_json(folder / "qualification.json", image)
    for group, variants in board.SD.items():
        abi, = {images[image]["abi"] for image in variants.values()}
        p.verify_core(out / "sd/multitini/cores" / group, variants, abi=abi)
    current = cores.inspect_artifact(evidence / "apple-iigs", "APPLE_IIGS")
    p.require(current["build_id"] == "0x4D000925" and current["timing"] == images["apple-iigs"]["timing"]
              and current["timing"]["timing_ns"]["WNS"] >= 0.050, "GS925 timing or identity mismatch")
    # The slot test was extended after routing. Git can also change line endings on checkout.
    tests_only = {"hdl/sim/tb_apple_iigs_mmu_slots.sv", "scripts/test_apple_iigs_mmu_slots.py"}
    text_inputs = {"hdl/hdl_sources.txt", "hdl/core/apple_iigs/ssc_c800.mem",
                   "hdl/core/apple_iigs/ssc_slot1_c100.mem"}
    with zipfile.ZipFile(evidence / "apple-iigs/source-inputs.zip") as sources:
        for name in set(current["changed_required"]) - tests_only:
            p.require(name in text_inputs and
                      sources.read(name).replace(b"\r\n", b"\n") ==
                      (p.ROOT / name).read_bytes().replace(b"\r\n", b"\n"),
                      "GS925 synthesis input changed: " + name)
    for file in (board.BIT, "multitini_one.xsa"):
        p.require(p.sha(args.supervisor / file) == p.sha(evidence / "supervisor" / file),
                  "ARM platform differs from the released supervisor")
    return images


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("step", choices=("firmware", "finalize", "audit"))
    cli.add_argument("--stage", type=Path, default=BUILD / "Multitini-091")
    cli.add_argument("--arm", type=Path, default=BUILD / "r91v")
    cli.add_argument("--supervisor", type=Path, default=BUILD / "r90p/supervisor")
    cli.add_argument("--checks", type=Path, default=BUILD / "r91q")
    cli.add_argument("--base", type=Path, default=BUILD / BASE)
    cli.add_argument("--gs", type=Path, default=BUILD / "s1" / GS)
    cli.add_argument("--checkpoint", type=Path, default=BUILD / "s1/p/apple-iigs/multitini_one_impl.dcp")
    cli.add_argument("--vitis", type=Path, default=Path("C:/Xilinx/2025.2/Vitis"))
    args = cli.parse_args()
    for key, value in vars(args).items():
        if isinstance(value, Path):
            setattr(args, key, value.resolve())
    args.baseline_runtime = BUILD / "Multitini-083.zip"
    p.require(p.sha(args.baseline_runtime) == board.RUNTIME_SHA, "Unexpected B1 control archive")
    golden = args.checks / "golden" / GOLDEN
    for name, path in ((BASE, args.base), (GS, args.gs), (GS_RUNTIME, args.gs.with_name(GS_RUNTIME)),
                       (GOLDEN, golden)):
        p.require(p.sha(path) == PINS[name], "Unexpected input " + name)
    image_manifest.verify_image(golden, expected_role=image_manifest.ROLE_GOLDEN, expected_recovery=True)
    p.require(b"B2.0.8" in golden.read_bytes(), "Unexpected Golden version")
    golden.with_suffix(".BIN.sha256").write_bytes((PINS[GOLDEN] + "  BOOT.BIN\n").encode())
    out = args.stage
    if args.step == "firmware":
        out.mkdir(parents=True, exist_ok=True)
        board.firmware(args, version=VERSION, build_id=BUILD_ID)
    elif args.step == "finalize":
        images = stage_images(args)
        proof = json.loads((out / "evidence/vitis/boot-partitions.json").read_text())
        p.require(p.sha(out / p.FIRMWARE_NAME) == proof["firmware"]["sha256"] ==
                  p.sha(out / p.SD_FIRMWARE_NAME), "Firmware changed after verification")
        for image in images.values():
            cores.platform_contract(image["ps7_init_sha256"], proof["ps7_init_sha256"])
        board.sd_capability_controls(args, images)
        board.source_delivery(args)
        p.copy(p.ROOT / "docs/A3_B1_STANDALONE.md", out / "README.md")
        log = args.checks / "host-regressions.log"
        p.require("100% tests passed, 0 tests failed" in log.read_text(encoding="utf-8", errors="replace"),
                  "Host regression failure")
        p.copy(log, out / "evidence/tests/host-regressions.log")
        rows = board.timing_table(images)
        rows.extend(["", "## M0.9.1 validation", "",
                     "The supervisor and 14 SD variants retain their M0.9.0 builds. The IIgs image is GS925.",
                     "The owner verified Uthernet II networking and printing on Appletini ONE with GS925.",
                     "The release ARM firmware passed host and package checks. Board testing of that update remains pending.",
                     "See evidence/tests and evidence/vitis for simulation, loader and boot partition checks."])
        (out / "qualification.md").write_text("\n".join(rows) + "\n", encoding="utf-8")
        board.archive_release(args, images, VERSION, BUILD_ID, retained_inputs=PINS)
    else:
        manifest = release.verify_directory(out)
        p.require(manifest["retained_inputs"] == PINS and manifest["firmware_version"] == VERSION,
                  "Release metadata mismatch")
        release.verify_source_archive(out)
        audit = release_archives.verify_release_archives(out)
        audit["packaged_bytes"] = board.archive_payload_checks(args)
        p.write_json(args.checks / "release-audit.json", audit)
        print("PASS M0.9.1 archives, firmware copies, 15 SD payloads and Golden B2.0.8")


if __name__ == "__main__":
    main()
