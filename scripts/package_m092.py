#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Package M0.9.2 with the released M0.9.1 supervisor, GS934 and its SmartPort ROM."""
import argparse
import json
from pathlib import Path
import tempfile
import zipfile

import audit_vectrex_package as boot
import core_artifacts as cores
import image_manifest
import package_a3b1 as board
import package_cpu1_video_test as p
import package_firmware_release as release
from package_m091 import BUILD, GOLDEN, GS_ROOT, extract
import release_archives
import test_standalone_slot

VERSION, BUILD_ID = "M0.9.2", "4D000902"
BASE = "Multitini-091-sources-and-build-evidence.zip"
GS = "Multitini-IIgs-4D000934-sources-and-build-evidence.zip"
GS_RUNTIME = "Multitini-IIgs-4D000934.zip"
ROM = GS_ROOT + "roms/hdd.rom"
PINS = {
    BASE: "3c550dc1dab0a6f22afc9fdf6dd7c12243b7d8c82fb6c5c4b3497f427c291b6f",
    GS: "c6d64e885e4f9e351af5b73ac9b4ae70eb7ae8bdb5e58193388b1e4904a9b116",
    GS_RUNTIME: "9b0ada8f4d8c7a9b1fc7bf4e98669557fbf408b4596e0a35073ccc2950812b9a",
    GOLDEN: "2cd0bde411c82e36442ecac00560778399b144f9746dc0800be6353f7f4c3af4",
    ROM: "8d76c1c9b1582613aaf0b1d0a486495ad41306d555a1733c5f11e9573516b2df",
}


def stage_images(args):
    out = args.stage
    evidence = out / "evidence"
    tests = evidence / "tests"
    proof = json.loads((evidence / "vitis/boot-partitions.json").read_text())
    p.require(p.sha(out / p.FIRMWARE_NAME) == proof["firmware"]["sha256"] ==
              p.sha(out / p.SD_FIRMWARE_NAME), "Firmware changed after verification")
    with (zipfile.ZipFile(args.base) as old, zipfile.ZipFile(args.gs) as gs,
          zipfile.ZipFile(args.gs.with_name(GS_RUNTIME)) as runtime):
        images = json.loads(old.read("manifest.json"))["images"]
        p.require(set(images) == board.ALL, "Unexpected M0.9.1 image census")
        previous = json.loads(old.read("evidence/vitis/boot-partitions.json"))
        p.require(proof["pl_payload_sha256"] == previous["pl_payload_sha256"], "Supervisor changed")
        images["apple-iigs"] = json.loads(gs.read("evidence/apple-iigs/qualification.json"))
        # The stand-alone GS934 ZIP starts at the SD root. It has no slot ROM.
        pair = {GS_ROOT + "core.cfg", images["apple-iigs"]["sd"]["path"]}
        p.require(set(runtime.namelist()) == {name.removeprefix("sd/") for name in pair},
                  "Unexpected GS934 runtime files")
        for name in old.namelist():
            if name in pair:
                extract(runtime, name.removeprefix("sd/"), out / release.safe(name))
            elif name == ROM:
                source = args.checks / "smartport"
                receipt = json.loads((source / "provenance.json").read_text())
                p.verify_sources(receipt["source_inputs"])
                p.require(p.sha(source / "hdd.rom") == receipt["sha256"] == PINS[ROM],
                          "SmartPort ROM differs from the GS934 baseline")
                p.copy(source / "hdd.rom", out / ROM)
                p.copy(source / "provenance.json", evidence / "smartport.json")
            elif (name.startswith("sd/") and name != p.SD_FIRMWARE_NAME) or name in (
                    "evidence/tests/standalone-slot-simulated.sv", "evidence/tests/standalone-slot-xsim.log"):
                extract(old, name, out / release.safe(name))
        for member in gs.namelist():
            if member.startswith("evidence/tests/"):
                extract(gs, member, tests / "gs934" / release.safe(member.removeprefix("evidence/tests/")))
        for name, image in images.items():
            is_gs = name == "apple-iigs"
            source = gs if is_gs else old
            for member in source.namelist():
                if member.startswith("evidence/" + name + "/"):
                    extract(source, member, out / release.safe(member))
            folder = evidence / name
            checkpoint = folder / "multitini_one_impl.dcp"
            if is_gs:
                p.copy(args.checkpoint, checkpoint)
            p.require(p.sha(checkpoint) == image["routed_checkpoint_sha256"], "Wrong checkpoint for " + name)
            for file, expected in image["artifact_sha256"].items():
                p.require(p.sha(folder / release.safe(file)) == expected, "Changed artifact in " + name)
            with zipfile.ZipFile(folder / "source-inputs.zip") as sources:
                top = sources.read("hdl/board/multitini_one_top.sv").decode().replace("\r\n", "\n")
            simulated = tests / "standalone-slot-simulated.sv"
            p.require(test_standalone_slot.simulation_source(top) == simulated.read_text(),
                      "Slot logic differs from XSim input for " + name)
            image["slot_simulation_sha256"] = p.sha(simulated)
            image["source_status"] = "retained-GS934" if is_gs else "retained-M0.9.1"
            record = json.loads((folder / "source-inputs.json").read_text())
            image.update(cores.compare_current_inputs(record, image["machine"]))
            cores.require_runtime_abi(image, 0, 28)
            image["platform_contract"] = cores.platform_contract(image["ps7_init_sha256"], proof["ps7_init_sha256"])
            if name != "supervisor":
                p.require(p.sha(out / image["sd"]["path"]) == image["sd"]["sha256"], "Wrong SD core " + name)
            p.write_json(folder / "qualification.json", image)
    for group, variants in board.SD.items():
        abi, = {images[image]["abi"] for image in variants.values()}
        p.verify_core(out / "sd/multitini/cores" / group, variants, abi=abi)
    folder = evidence / "apple-iigs"
    current = cores.inspect_artifact(folder, "APPLE_IIGS", require_current_inputs=True)
    p.require(current["build_id"] == "0x4D000934" and current["timing"] == images["apple-iigs"]["timing"]
              and current["timing"]["timing_ns"]["WNS"] >= 0.050, "GS934 timing or identity mismatch")
    with tempfile.TemporaryDirectory(dir=args.checks) as tmp:
        data, _ = boot.process_bit(args.vitis / "bin/bootgen.bat", folder / board.BIT, Path(tmp), "gs934")
        p.require(p.digest(data) == images["apple-iigs"]["sd"]["sha256"], "GS934 bitstream differs from SD")
    return images


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("step", choices=("firmware", "finalize", "audit"))
    cli.add_argument("--stage", type=Path, default=BUILD / "Multitini-092")
    cli.add_argument("--arm", type=Path, default=BUILD / "p92v")
    cli.add_argument("--supervisor", type=Path, default=BUILD / "r90p/supervisor")
    cli.add_argument("--checks", type=Path, default=BUILD / "p92q")
    cli.add_argument("--base", type=Path, default=BUILD / BASE)
    cli.add_argument("--gs", type=Path, default=BUILD / GS)
    cli.add_argument("--checkpoint", type=Path, default=BUILD / "g934/p/apple-iigs/multitini_one_impl.dcp")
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
    out = args.stage
    if args.step == "firmware":
        with zipfile.ZipFile(args.base) as old:
            supervisor = json.loads(old.read("manifest.json"))["images"]["supervisor"]["artifact_sha256"]
        for file in (board.BIT, Path(str(board.BIT) + ".kind"), Path("multitini_one.xsa")):
            p.require(p.sha(args.supervisor / file) == supervisor[file.as_posix()], "Wrong supervisor input")
        golden.with_suffix(".BIN.sha256").write_bytes((PINS[GOLDEN] + "  BOOT.BIN\n").encode())
        out.mkdir(parents=True, exist_ok=True)
        board.firmware(args, version=VERSION, build_id=BUILD_ID)
    elif args.step == "finalize":
        images = stage_images(args)
        board.sd_capability_controls(args, images)
        board.source_delivery(args)
        p.copy(p.ROOT / "docs/A3_B1_STANDALONE.md", out / "README.md")
        log = args.checks / "host-regressions.log"
        p.require("100% tests passed, 0 tests failed out of 147" in log.read_text(encoding="utf-8", errors="replace"),
                  "Host regression failure")
        p.copy(log, out / "evidence/tests/host-regressions.log")
        rows = board.timing_table(images)
        rows.extend(["", "## M0.9.2 validation", "",
                     "The supervisor and 14 SD variants retain their M0.9.1 builds. The IIgs image is GS934.",
                     "All 147 host tests passed. The archive checks cover both firmware copies",
                     "and all 15 SD payloads. See evidence/tests/gs934 for the IIgs build and video simulations,",
                     "evidence/smartport.json for the assembled slot ROM and evidence/vitis for boot partitions."])
        (out / "qualification.md").write_text("\n".join(rows) + "\n", encoding="utf-8")
        board.archive_release(args, images, VERSION, BUILD_ID, retained_inputs=PINS, classification="release")
    else:
        manifest = release.verify_directory(out)
        p.require(manifest["retained_inputs"] == PINS and manifest["firmware_version"] == VERSION and
                  manifest["firmware_id"] == "0x" + BUILD_ID and
                  manifest["images"]["apple-iigs"]["build_id"] == "0x4D000934" and p.sha(out / ROM) == PINS[ROM],
                  "Release metadata mismatch")
        p.require(golden.with_suffix(".BIN.sha256").read_bytes() == (PINS[GOLDEN] + "  BOOT.BIN\n").encode(),
                  "Golden Boot checksum mismatch")
        release.verify_source_archive(out)
        audit = release_archives.verify_release_archives(out)
        audit["packaged_bytes"] = board.archive_payload_checks(args)
        p.write_json(args.checks / "release-audit.json", audit)
        print("PASS M0.9.2 archives, firmware copies, 15 SD payloads, SmartPort ROM and Golden B2.0.8")


if __name__ == "__main__":
    main()
