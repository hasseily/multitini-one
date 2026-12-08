#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Stage, qualify and archive the complete standalone A3/B1 development release."""
import argparse
from dataclasses import asdict
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tarfile
import tempfile
import zipfile
import zlib

import audit_vectrex_package as boot
import build_a3b1_cores as matrix
import core_artifacts as cores
import image_manifest
import package_cpu1_video_test as p
import package_firmware_release as release
import release_archives
import test_standalone_slot

ROOT = p.ROOT
RUNTIME_SHA = "dac0207796440de26853195c1327427529717a580cc390b19b3df19c5354672f"
OLD_FIRMWARE_SHA = "89eb0230f4479e5cf1661d789baafab16fbb2b5d11f3dec674c6452784e1b7c0"
BIT = Path("multitini_one.runs/impl_1/multitini_one_top.bit")
SD = {
    "amiga": {"pal": "amiga", "aga-pal": "amiga-aga", "aga-040-pal": "amiga-aga-040"},
    "apple-iigs": {"native": "apple-iigs"},
    "atari-800xl": {"ntsc": "atari-800xl", "320xe-ntsc": "atari-320xe",
                    "320xe-ntsc-compat": "atari-320xe-compat"},
    "c64": {"pal": "c64-pal", "ntsc": "c64-ntsc"},
    "gbc": {"native": "gbc"}, "genesis": {"ntsc": "genesis-ntsc", "pal": "genesis-pal"},
    "nes": {"ntsc": "nes"}, "vectrex": {"native": "vectrex"},
    "zx-spectrum": {"pal": "zx-spectrum"},
}
ALL = {"supervisor"} | {n for variants in SD.values() for n in variants.values()}


def command_log(command, output):
    result = subprocess.run(list(map(str, command)), capture_output=True, text=True, errors="replace")
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(result.stdout + result.stderr, encoding="utf-8")
    result.check_returncode()


def firmware(args):
    cpu = p.verify_cpu_images(args.arm, build_id="4D00A3B1", abi_minor=28,
                              identity_source=ROOT / "firmware/include/multitini_version.h")
    p.require(cpu["xsa"].resolve() == (args.supervisor / "multitini_one.xsa").resolve(),
              "Vitis must use this rebuilt supervisor XSA")
    out = args.stage
    inputs = out / "inputs"
    evidence = out / "evidence/vitis"
    for key, filename in release.CPU_INPUTS.items():
        p.copy(cpu["paths"][key], inputs / filename)
    p.copy(cpu["fsbl"], inputs / "fsbl.elf")
    p.copy(args.arm / "cpu1_manifest.json", evidence / "cpu1_manifest.json")
    p.copy(args.checks / "vitis.log", evidence / "vitis.log")
    for app in ("diagnostic", "video_worker"):
        for file in ("build/compile_commands.json", "src/lscript.ld"):
            p.copy(args.arm / app / file, evidence / app / file)
    p.copy(args.arm / "diagnostic/src/video_core1_blob.S", evidence / "diagnostic/video_core1_blob.S")
    dest = out / p.FIRMWARE_NAME
    if not dest.exists():
        p.run([ROOT / "scripts/make_firmware_bin.bat", dest, cpu["fsbl"],
               args.supervisor / BIT, cpu["paths"]["cpu0_elf"]], vitis=args.vitis)
    p.stage_firmware(out, dest)
    update = image_manifest.verify_image(dest, expected_role=image_manifest.ROLE_FIRMWARE,
                                         expected_recovery=True, expected_product="multitini")
    partitions = boot.parse_firmware(dest.read_bytes()[:update.payload_size])
    p.require(len(partitions) == 3, "Expected FSBL, supervisor PL, ARM app")
    with tempfile.TemporaryDirectory(dir=args.checks) as directory:
        temp = Path(directory)
        processed, _ = boot.process_bit(args.vitis / "bin/bootgen.bat", args.supervisor / BIT, temp, "supervisor")
        pl = partitions[1]
        p.require(len(pl) == 1 and pl[0]["attributes"] == 0x20 and pl[0]["payload"] == processed
                  and pl[0]["load_address"] == pl[0]["entry_address"] == 0, "Supervisor partition mismatch")
        p.run([args.vitis / "gnu/aarch32/nt/gcc-arm-none-eabi/bin/arm-none-eabi-objcopy.exe",
               "-O", "binary", cpu["paths"]["cpu1_elf"], temp / "worker.bin"])
        p.require((temp / "worker.bin").read_bytes() == cpu["paths"]["cpu1_binary"].read_bytes(),
                  "Embedded video worker differs from selected executable")
    arm_data = b"".join(part["payload"] for part in partitions[2])
    for literal in (b"MULTITINI-MULTIBOOT-V1", b"APPLETINI-A3B1-COMPAT-V1", b"M0.9.0-devA3B1"):
        p.require(literal in arm_data, "Missing loaded ARM identity: " + literal.decode())
    report = {"firmware": p.describe(dest), "manifest": asdict(update),
              "fsbl": boot.verify_elf(partitions[0], cpu["fsbl"]),
              "cpu0": boot.verify_elf(partitions[2], cpu["paths"]["cpu0_elf"]),
              "cpu1_embedded_sha256": p.sha(cpu["paths"]["cpu1_binary"]),
              "pl_payload_sha256": p.digest(processed), "ps7_init_sha256": cpu["ps7_init_sha256"]}
    p.write_json(evidence / "boot-partitions.json", report)
    command_log([args.checks / "mbcap.exe", "compatible", dest], evidence / "capability-new.txt")
    p.require(p.sha(args.legacy_firmware) == OLD_FIRMWARE_SHA, "Expected rejected A947B updater")
    command_log([args.checks / "mbcap.exe", "legacy", args.legacy_firmware], evidence / "capability-old.txt")
    command_log([args.checks / "loader.exe", "legacy", args.legacy_core], evidence / "loader-old.txt")
    old_cores = {}
    with zipfile.ZipFile(args.baseline_runtime) as archive, tempfile.TemporaryDirectory(dir=args.checks) as scratch:
        fixture = Path(scratch) / "old-core.bin"
        for name in archive.namelist():
            if not name.startswith("sd/multitini/cores/") or not name.endswith(".bin"):
                continue
            fixture.write_bytes(archive.read(name))
            cfg = Path(scratch) / "core.cfg"
            cfg.write_bytes(archive.read(name.rsplit("/", 1)[0] + "/core.cfg"))
            result = subprocess.run([args.checks / "loader.exe", "legacy", fixture, cfg, Path(name).name], check=True,
                                    capture_output=True, text=True)
            old_cores[name] = dict(sha256=p.sha(fixture), result=result.stdout.strip())
    p.require(len(old_cores) == 15, "Incomplete published legacy core test")
    p.write_json(evidence / "loader-M083.json", old_cores)
    print("PASS firmware", p.sha(dest), flush=True)


def capture_sources(project, evidence):
    """Make the portable source ZIP from bytes sealed by the actual Vivado run."""
    for name in ("build.tcl", "generate.tcl"):
        p.copy(project / name, evidence / name)
    record = json.loads((project / "reports/build_inputs.json").read_text())
    if (project / "source-inputs.json").exists():
        for name in ("source-inputs.json", "source-inputs.zip", "source-inputs.sources.tar.gz"):
            p.copy(project / name, evidence / name)
        return
    sealed = project / "reports/build_inputs.sources.tar.gz"
    p.require(record["archive"]["sha256"] == p.sha(sealed), "Vivado source archive changed")
    tarname = "source-inputs.sources.tar.gz"
    p.copy(sealed, evidence / tarname)
    record["archive"]["name"] = tarname
    p.write_json(evidence / "source-inputs.json", record)
    with tarfile.open(sealed, "r:gz") as src, zipfile.ZipFile(
            evidence / "source-inputs.zip", "w", zipfile.ZIP_DEFLATED) as dst:
        for item in src.getmembers():
            p.require(item.isfile() and item.name in record["files"], "Unexpected consumed source")
            data = src.extractfile(item).read()
            p.require(p.digest(data) == record["files"][item.name], "Consumed source mismatch")
            dst.writestr(item.name, data)
        for name in cores.CONFIG_NAMES:
            dst.write(evidence / name, "build-config/" + name)


def stage_image(args, name):
    project = args.supervisor if name == "supervisor" else args.projects / name
    evidence = args.stage / "evidence" / name
    log = project / args.build_log
    p.require("Timing gates passed and XSA exported:" in log.read_text(errors="replace"),
              "Build has no successful signoff and export: " + name)
    dcp = project / "multitini_one_impl.dcp"
    checkpoint_hash = p.sha(dcp)
    pad_log = args.checks / (name + "-slot.txt")
    environment = dict(os.environ, XILINX_TCLSTORE_USERAREA=str(args.checks / ("store-" + name)))
    cmd = [args.vivado, "-mode", "batch", "-source", ROOT / "scripts/audit_slot_checkpoint.tcl",
           "-log", args.checks / (name + "-checkpoint.log"), "-nojournal", "-tclargs", dcp, pad_log]
    with (args.checks / (name + "-checkpoint-console.log")).open("w") as stream:
        subprocess.run(list(map(str, cmd)), cwd=args.checks, env=environment,
                       stdout=stream, stderr=subprocess.STDOUT, check=True)
    p.require(pad_log.read_text().splitlines()[-1] == "PASS routed standalone slot",
              "Missing independent final checkpoint audit: " + name)
    capture_sources(project, evidence)
    shutil.copytree(project / "reports", evidence / "reports", dirs_exist_ok=True, copy_function=shutil.copy2)
    for src, dst in ((log, evidence / "build.log"), (project / "generate.log", evidence / "generate.log"),
                     (project / BIT, evidence / BIT),
                     (project / (str(BIT) + ".kind"), evidence / (str(BIT) + ".kind")),
                     (project / "multitini_one.xsa", evidence / "multitini_one.xsa")):
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(src, dst)
    p.copy(pad_log, evidence / "checkpoint-slot.txt")
    record = json.loads((evidence / "source-inputs.json").read_text())
    options = dict(ntsc=name == "c64-ntsc", gbc_psram=name == "gbc",
                   genesis_pal=name == "genesis-pal", amiga_aga_pal=name in {"amiga-aga", "amiga-aga-040"},
                   amiga_ap68040=name == "amiga-aga-040", atari_320xe=name.startswith("atari-320xe"),
                   atari_vcount_compat=name == "atari-320xe-compat")
    audit = cores.inspect_artifact(evidence, record["machine"], **options)
    with zipfile.ZipFile(args.baseline_sources) as archive:
        old = json.loads(archive.read("manifest.json"))["images"][name]
    wanted_id = matrix.CURRENT.get(name, old["build_id"][2:])
    wanted_abi = "0.28" if name in matrix.CURRENT else old["abi"]
    p.require(audit["build_id"] == "0x" + wanted_id and audit["abi"] == wanted_abi,
              "FPGA identity does not match the variant's source generation")
    cores.require_runtime_abi(audit, 0, 28)
    firmware_proof = json.loads((args.stage / "evidence/vitis/boot-partitions.json").read_text())
    audit["platform_contract"] = cores.platform_contract(audit["ps7_init_sha256"], firmware_proof["ps7_init_sha256"])
    p.require(p.sha(dcp) == checkpoint_hash, "Routed checkpoint changed during audit")
    audit["routed_checkpoint_sha256"] = checkpoint_hash
    audit["source_status"] = "rebuilt-current" if name in matrix.CURRENT else "rebuilt-from-M0.8.3-image-sources"
    audit["directory"] = "evidence/" + name
    if name != "supervisor":
        group, variant = next((g, key) for g, variants in SD.items() for key, image in variants.items() if image == name)
        base = "sd/multitini/cores/" + group + "/"
        with zipfile.ZipFile(args.baseline_runtime) as archive:
            cfg = archive.read(base + "core.cfg").decode().splitlines()
        row, = [line.split("|") for line in cfg if line.startswith("variant=" + variant + "|")]
        target = args.stage / release.safe(base + row[2])
        target.parent.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=args.checks) as tmp:
            data, _ = boot.process_bit(args.vitis / "bin/bootgen.bat", project / BIT, Path(tmp), name)
        target.write_bytes(data)
        command_log([args.checks / "loader.exe", "compatible", target], evidence / "loader.txt")
        audit["sd"] = dict(path=target.relative_to(args.stage).as_posix(), **p.describe(target))
    p.write_json(evidence / "qualification.json", audit)
    print("PASS", name, audit["build_id"], audit["abi"], audit["timing"]["timing_ns"], flush=True)


def sd_tree(args, images):
    with zipfile.ZipFile(args.baseline_runtime) as ref:
        for name in ref.namelist():
            path = args.stage / release.safe(name)
            if name.endswith((".BIN", ".bin", "core.cfg")):
                continue
            data = ref.read(name)
            p.require(name.startswith("sd/multitini/cores/") and
                      (path.suffix.lower() == ".txt" or name.endswith("apple-iigs/roms/hdd.rom")),
                      "Unexpected SD asset: " + name)
            if name.endswith(".rom"):
                p.require(data == (args.checks / "smartport/hdd.rom").read_bytes(),
                          "SmartPort asset differs from the source build")
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)
        for group, variants in SD.items():
            name = "sd/multitini/cores/" + group + "/core.cfg"
            out = args.stage / name
            lines = []
            seen = set()
            abi, = {images[image]["abi"] for image in variants.values()}
            for line in ref.read(name).decode().splitlines():
                if not line or re.match(r"^# .*\.sha256=", line):
                    continue
                if line.startswith("variant="):
                    key, label, file, _, _ = line[8:].split("|")
                    p.require(key not in seen and key in variants, "Unexpected variant: " + key)
                    seen.add(key)
                    path = out.parent / file
                    sd = images[variants[key]]["sd"]
                    p.require(path.relative_to(args.stage).as_posix() == sd["path"] and
                              p.sha(path) == sd["sha256"], "Wrong SD payload: " + file)
                    data = path.read_bytes()
                    lines.append(f"# {key}.sha256={p.digest(data)}")
                    line = f"variant={key}|{label}|{file}|{len(data)}|0x{zlib.crc32(data):08X}"
                lines.append("abi=" + abi if line.startswith("abi=") else line)
            p.require(seen == set(variants), "Incomplete core manifest")
            out.write_bytes(("\n".join(lines) + "\n").encode())
            p.verify_core(out.parent, variants, abi=abi)
        p.require({p.FIRMWARE_NAME} | {f.relative_to(args.stage).as_posix() for f in
                  (args.stage / "sd").rglob("*") if f.is_file()} == set(ref.namelist()),
                  "Package inventory differs from the complete nine-machine runtime")


def source_delivery(args):
    out = args.stage
    src = json.loads((args.arm / "cpu1_manifest.json").read_text())["build_inputs"]
    inventory = p.source_inventory(src["files"])
    files = {name: p.source_path(name) for name in inventory}
    # Include the Vitis-generated source and build settings for the patched
    # BSPs and FSBL. Vendor source retains the license headers supplied by Vitis.
    platform = args.arm / "multitini_platform"
    extensions = {".c", ".h", ".cpp", ".s", ".inc", ".ld", ".cmake", ".yaml", ".mss", ".dts", ".dtsi"}
    for folder in ("ps7_cortexa9_0", "ps7_cortexa9_1", "zynq_fsbl"):
        for path in (platform / folder).rglob("*"):
            parts = path.relative_to(platform).parts
            if ("CMakeFiles" in parts or not path.is_file() or
                (path.suffix.lower() not in extensions and path.name not in
                 {"CMakeLists.txt", "Makefile", "compile_commands.json", "LICENSE", "COPYING", "NOTICE"})):
                continue
            files["vitis-platform/" + path.relative_to(platform).as_posix()] = path
    for path in (args.checks / "production-validator").iterdir():
        files["qualification/appletini/" + path.name] = path
    with zipfile.ZipFile(out / "source.zip", "w", zipfile.ZIP_DEFLATED) as z:
        for name, path in sorted(files.items()):
            z.write(path, name)
    p.write_json(out / "source-manifest.json", {name: p.sha(path) for name, path in sorted(files.items())})
    release.verify_source_archive(out)


def core_capability_template(firmware):
    manifest = image_manifest.decode_manifest(firmware[-image_manifest.MANIFEST_SIZE:])
    payload = firmware[:manifest.payload_size]
    pl, = boot.parse_firmware(payload)[1]
    p.require(pl["attributes"] == 0x20 and len(payload) + image_manifest.MANIFEST_SIZE == len(firmware),
              "Unexpected Bootgen template for the SD capability control")
    return payload, manifest, pl


def check_core_capability(args, template, data, temporary, expectation):
    # mb_require_b1_capability consumes an entire Bootgen image. Give its
    # unchanged production partition parser the exact SD bytes in the PL
    # partition and keep the verified ARM executable for every trial.
    payload, manifest, pl = template
    p.require(len(data) == pl["bytes"], "SD core does not fill the reference PL partition")
    start = pl["offset"]
    probe = payload[:start] + data + payload[start + len(data):]
    footer = image_manifest.encode_manifest(manifest.role, manifest.flags, len(probe),
                                            zlib.crc32(probe), manifest.version)
    temporary.write_bytes(probe + footer)
    result = subprocess.run([args.checks / "mbcap.exe", expectation, temporary], check=True,
                            capture_output=True, text=True)
    return {"core_sha256": p.digest(data), "probe_sha256": p.sha(temporary),
            "expected": expectation, "result": result.stdout.strip()}


def sd_capability_controls(args, images):
    firmware = (args.stage / p.FIRMWARE_NAME).read_bytes()
    template = core_capability_template(firmware)
    controls = {}
    with zipfile.ZipFile(args.baseline_runtime) as old, tempfile.TemporaryDirectory(dir=args.checks) as directory:
        temporary = Path(directory) / "sd-partition-probe.bin"
        for name, image in images.items():
            if name == "supervisor":
                continue
            member = image["sd"]["path"]
            controls[name] = {
                "rebuilt": check_core_capability(args, template, (args.stage / member).read_bytes(),
                                                 temporary, "compatible"),
                "legacy": check_core_capability(args, template, old.read(member), temporary, "legacy")}
    p.require(set(controls) == ALL - {"supervisor"}, "Missing released SD core capability control")
    p.write_json(args.stage / "evidence/vitis/sd-capability.json",
                 {"template_sha256": p.digest(firmware), "pl_offset": template[2]["offset"], "variants": controls})


def archive_payload_checks(args, primary=None):
    primary = primary or release_archives.plan_paths(args.stage).primary
    results = []
    with zipfile.ZipFile(primary) as z, tempfile.TemporaryDirectory(dir=args.checks) as temp:
        path = Path(temp) / "payload.bin"
        template = core_capability_template(z.read(p.FIRMWARE_NAME))
        for name in z.namelist():
            if not name.lower().endswith(".bin"):
                continue
            path.write_bytes(z.read(name))
            executable = "mbcap.exe" if name.endswith(p.FIRMWARE_NAME) else "loader.exe"
            cmd = [args.checks / executable, "compatible", path]
            if executable == "loader.exe":
                cfg = Path(temp) / "core.cfg"
                cfg.write_bytes(z.read(name.rsplit("/", 1)[0] + "/core.cfg"))
                cmd.extend([cfg, Path(name).name])
            result = subprocess.run(cmd, check=True, text=True, capture_output=True)
            results.append({"member": name, "sha256": p.sha(path), "validator": executable,
                            "result": result.stdout.strip()})
            if executable == "loader.exe":
                results[-1]["production_capability"] = check_core_capability(
                    args, template, path.read_bytes(), Path(temp) / "sd-partition-probe.bin", "compatible")
    p.require(len(results) == 17, "Expected two firmware copies and 15 PCAP payloads")
    return results


def archive_evidence(args):
    # The source/evidence archive can carry the checks of the exact runtime
    # ZIP. Freeze them before the stage inventory, then compare the entire ZIP
    # digest with the production archive writer's final output.
    with tempfile.TemporaryDirectory(dir=args.checks) as directory, zipfile.ZipFile(args.baseline_runtime) as ref:
        primary = Path(directory) / release_archives.plan_paths(args.stage).primary.name
        with zipfile.ZipFile(primary, "x", zipfile.ZIP_DEFLATED, compresslevel=9) as archive:
            for name in sorted(ref.namelist()):
                archive.write(args.stage / release.safe(name), name)
        digest = p.sha(primary)
        p.write_json(args.stage / "evidence/tests/runtime-zip-payloads.json",
                     {"runtime_zip_sha256": digest, "packaged_bytes": archive_payload_checks(args, primary)})
    return digest


def qualification_report(out, images):
    rows = ["# Multitini A3 and B1 qualification", "",
            "## Routed FPGA checks", "",
            "The 16 routed designs passed the timing, bus skew, route completion and DRC error gates. "
            "Vivado reports two unloaded input buffers on V18 and Y20. The independent physical audit "
            "checked 47 named slot ports, the three B1-only inputs, internal pulls, and USR_ACCESS in every checkpoint.",
            "", "| Image | FPGA ID | ABI | Setup ns | Hold ns | Pulse width ns | Bus skew slack ns | External PSRAM CDC waivers |",
            "| --- | --- | --- | ---: | ---: | ---: | ---: | ---: |"]
    for name in sorted(images):
        image = images[name]
        timing = image["timing"]
        slack = timing["timing_ns"]
        rows.append(f"| {name} | {image['build_id']} | {image['abi']} | {slack['WNS']:.3f} | "
                    f"{slack['WHS']:.3f} | {slack['WPWS']:.3f} | {timing['minimum_bus_skew_ns']:.3f} | "
                    f"{timing['external_psram_waivers']} |")
    rows.extend(["", "## Simulation and host checks", "",
                 "XSim exercised power-up, the configured supervisor, full reconfiguration and the configured "
                 "machine. Each sealed image contains the slot declarations and drivers used in that simulation. "
                 "The IIgs memory-port, Amiga block IDE and AP68040 RAM simulations passed. Verilator "
                 "reproduced the GS919 traces for all 2,685 ordinary and 2,715 interrupt-test bus cycles. "
                 "The production display renderer passed the pixel and blanking checks in six full video rasters.",
                 "", "The six CTest regressions passed for Amiga read-ahead and service, the IIgs hardfile journal, "
                 "core manifests, the supervisor and SD storage. The C64 DDR-drain and reload fixtures also passed.",
                 "", "The production firmware validator accepted the new Multitini v2 boot image and rejected "
                 "the supplied A947B negative control. The loaded CPU0 partition contains both product and board "
                 "markers. The packaged FSBL, CPU0, embedded CPU1 and supervisor PL match their build inputs.",
                 "", "The same production validator also checked all 15 rebuilt and old SD variants by placing "
                 "each complete raw core in a temporary Bootgen PL partition alongside the verified CPU0 program. "
                 "Every rebuilt core passed and every legacy core returned MB_E_MARKER. The per-core inputs "
                 "and results are in `evidence/vitis/sd-capability.json`.",
                 "", "The production SD loader ran on the host with mocked straps, MMIO and PCAP. All 15 rebuilt "
                 "cores passed on A3 and B1. All 15 M0.8.3 variants and the old A947 Amiga core passed on A3 "
                 "and were rejected on B1 before quiescence, fabric reset or PCAP access. Mixed or unstable straps "
                 "and malformed AXSS headers failed closed.", "",
                 "## Hardware checks", "",
                 "Hardware acceptance is pending on both revisions. The connected B1 was left on Golden B2.0.7 "
                 "and Appletini F1.4.0dev12. Their product-selection gates require companion changes. The W20 "
                 "circuit can assert host RESET during power-up and every full PL reload. The schematics and "
                 "simulation establish the mechanism. The owner accepts a host reset for this standalone deployment.", ""])
    (out / "qualification.md").write_text("\n".join(rows), encoding="utf-8")


def finalize(args):
    out = args.stage
    images = {name: json.loads((out / "evidence" / name / "qualification.json").read_text())
              for name in sorted(ALL)}
    legacy_changes = {"hdl/board/multitini_one_top.sv", "hdl/board/multitini_slot.xdc",
                      "hdl/hdl_sources.txt", "scripts/build_and_export_xsa.tcl",
                      "scripts/capture_vectrex_build_inputs.py", "scripts/check_standalone_slot.tcl"}
    for name, report in images.items():
        if name in matrix.CURRENT:
            cores.require_compatible_inputs(report)
        else:
            with zipfile.ZipFile(args.baseline_sources) as baseline:
                before = json.loads(baseline.read(f"evidence/{name}/source-inputs.json"))["files"]
            after = report["files"]
            changed = {key for key in before.keys() | after.keys() if before.get(key) != after.get(key)}
            p.require(changed == legacy_changes, "Unexpected change to legacy machine inputs: " + name)
            report["changed_from_published_source"] = sorted(changed)
        project = args.supervisor if name == "supervisor" else args.projects / name
        checkpoint = out / "evidence" / name / "multitini_one_impl.dcp"
        p.copy(project / checkpoint.name, checkpoint)
        p.require(p.sha(checkpoint) == report["routed_checkpoint_sha256"], "Checkpoint differs: " + name)
        for file, digest in report["artifact_sha256"].items():
            p.require(p.sha(out / "evidence" / name / file) == digest, "Changed qualified artifact: " + file)
        with zipfile.ZipFile(out / "evidence" / name / "source-inputs.zip") as sources:
            top = sources.read("hdl/board/multitini_one_top.sv").decode().replace("\r\n", "\n")
        simulated = args.checks / "sim2/slot.sv"
        p.require(test_standalone_slot.simulation_source(top) == simulated.read_text(),
                  "Slot RTL differs from the simulator input: " + name)
        report["slot_simulation_sha256"] = p.sha(simulated)
    sd_tree(args, images)
    sd_capability_controls(args, images)
    source_delivery(args)
    p.copy(ROOT / "docs/A3_B1_STANDALONE.md", out / "README.md")
    for name in ("test_c64_ddr_drain_runtime", "test_c64_reload_runtime", "test_genesis_runtime",
                 "test_multiboot_manifest", "test_release_archives", "supervisor-test",
                 "amiga-ide", "amiga-040", "iigs-ports", "host-regressions", "gs-mixed-trace", "physical-splash"):
        p.copy(args.checks / (name + ".log"), out / "evidence/tests" / (name + ".log"))
    for subdir, files in (("splash", ("compile.log", "run.log", "validation.json")),
                          ("gs-trace", ("generate.log", "compile.log", "host.log", "irq.log",
                                        "host.bus", "irq.bus", "validation.json"))):
        for file in files:
            p.copy(args.checks / subdir / file, out / "evidence/tests" / subdir / file)
    p.copy(args.checks / "sim2/xsim.log", out / "evidence/tests/standalone-slot-xsim.log")
    p.copy(args.checks / "sim2/slot.sv", out / "evidence/tests/standalone-slot-simulated.sv")
    p.copy(args.checks / "smartport/provenance.json", out / "evidence/smartport.json")
    qualification_report(out, images)
    runtime_digest = archive_evidence(args)
    files = release.inventory(out)
    for generated in ("manifest.json", "SHA256SUMS.txt"):
        files.pop(generated, None)
    manifest = {"schema": 1, "classification": "development handoff; hardware acceptance pending",
                "created_utc": datetime.now(timezone.utc).isoformat(),
                "firmware_version": "M0.9.0-devA3B1", "firmware_id": "0x4D00A3B1", "abi": "0.28",
                "images": images, "M0.8.3_source_archive_sha256": matrix.RELEASE_SHA,
                "M0.8.3_runtime_sha256": RUNTIME_SHA, "legacy_A947B_sha256": OLD_FIRMWARE_SHA,
                "legacy_sd_fixture_sha256": p.sha(args.legacy_core), "files": files}
    p.write_json(out / "manifest.json", manifest)
    sums = {name: info["sha256"] for name, info in files.items()}
    sums["manifest.json"] = p.sha(out / "manifest.json")
    (out / "SHA256SUMS.txt").write_text("".join(f"{h}  {n}\n" for n,h in sorted(sums.items())))
    release.verify_directory(out)
    results = release_archives.write_release_archives(out)
    p.require(results["primary"]["sha256"] == runtime_digest, "Runtime ZIP differs from its enclosed evidence")
    results["packaged_bytes"] = archive_payload_checks(args)
    p.write_json(args.checks / "release-audit.json", results)
    print(json.dumps({key: results[key] for key in ("status", "primary", "companion")}, indent=2))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("step", choices=("firmware", "image", "finalize", "audit"))
    parser.add_argument("names", nargs="*", metavar="IMAGE")
    parser.add_argument("--stage", type=Path, default=ROOT / "build/Multitini-090-devA3B1")
    parser.add_argument("--arm", type=Path, default=ROOT / "build/b1v")
    parser.add_argument("--supervisor", type=Path, default=ROOT / "build/b1ss/supervisor")
    parser.add_argument("--projects", type=Path, required=True)
    parser.add_argument("--checks", type=Path, default=ROOT / "build/b1check")
    parser.add_argument("--vitis", type=Path, required=True)
    parser.add_argument("--vivado", type=Path)
    parser.add_argument("--build-log", default="build.log")
    parser.add_argument("--legacy-firmware", type=Path, default=ROOT / "build/a947b/card" / p.FIRMWARE_NAME)
    parser.add_argument("--legacy-core", type=Path, default=ROOT /
                        "build/a947/card/multitini/cores/amiga-040-a947/amiga-040-a947-aga-040-pal.bin")
    args = parser.parse_args()
    for key, value in vars(args).items():
        if isinstance(value, Path):
            setattr(args, key, value.resolve())
    args.vivado = args.vivado or args.vitis.parent / "Vivado/bin/vivado.bat"
    args.baseline_sources = args.checks / "Multitini-083-sources-and-build-evidence.zip"
    args.baseline_runtime = args.checks / "Multitini-083.zip"
    p.require(p.sha(args.baseline_sources) == matrix.RELEASE_SHA and
              p.sha(args.baseline_runtime) == RUNTIME_SHA, "Unexpected release reference input")
    args.stage.mkdir(parents=True, exist_ok=True)
    if args.step == "firmware":
        firmware(args)
    elif args.step == "image":
        p.require(bool(args.names) and set(args.names) <= ALL, "Specify valid release image names")
        for name in args.names:
            stage_image(args, name)
    elif args.step == "finalize":
        finalize(args)
    else:
        release.verify_directory(args.stage)
        release.verify_source_archive(args.stage)
        audit = release_archives.verify_release_archives(args.stage)
        audit["packaged_bytes"] = archive_payload_checks(args)
        p.write_json(args.checks / "release-audit.json", audit)
        print("PASS stage, sources, both release ZIPs and all packaged PCAP/firmware bytes")


if __name__ == "__main__":
    main()
