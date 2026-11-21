#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Audit and package explicit PHO1 firmware and all machine cores; never flash."""
from pathlib import Path
from datetime import datetime, timezone
from dataclasses import asdict
import argparse
import json
import re
import tempfile
import zipfile

import package_cpu1_video_test as package
import audit_vectrex_package as payload
import image_manifest
import core_artifacts
import private_core_roms
import release_archives
from build_phos1 import MATRIX, BUILD_ID

ROOT = package.ROOT
ABI_MINOR = 19
AMIGA_CORE_SPEC = ("amiga", "Amiga", "0x414D4947",
                   [("pal", "Amiga 600 ECS PAL", "amiga")])
AMIGA_AGA_VARIANT = ("aga-pal", "Amiga 1200 AGA PAL", "amiga-aga")
AMIGA_040_VARIANT = ("aga-040-pal", "Amiga 1200 AGA + 68040", "amiga-aga-040")
AMIGA_ROM_README = Path("sd/multitini/cores/amiga/roms/readme.txt")
SPECTRUM_CORE_SPEC = ("zx-spectrum", "ZX Spectrum", "0x5A585350",
                      [("pal", "ZX Spectrum 48K / 128K PAL", "zx-spectrum")])
ATARI_XT_CORE_SPEC = ("atari-800xl", "Atari 800XL", "0x41383030",
                     [("ntsc", "Atari 800XL NTSC", "atari-800xl")])
ATARI_320XE_VARIANT = ("320xe-ntsc", "Atari Compy Shop NTSC (320 KiB)", "atari-320xe")
ATARI_320XE_COMPAT_VARIANT = ("320xe-ntsc-compat", "Atari Compy Shop (VCOUNT compatible)", "atari-320xe-compat")
GS_GUIDES = ("APPLE_IIGS_HARDWARE_TEST.md", "APPLE_IIGS_CPU_VALIDATION.md",
             "APPLE_IIGS_PLAN.md", "APPLE_IIGS_ACCELERATION.md", "APPLE_IIGS_SMARTPORT.md",
             "APPLE_IIGS_LEGACY_VIDEO.md",
             "APPLE_IIGS_M053_BUILD.md", "APPLE_IIGS_M052_BUILD.md",
             "CORE_ARTIFACT_REUSE.md", "USB_SD_MOUNT.md")


def verify_source_tar(directory, record):
    archive = record.get("archive", {})
    package.require(archive.get("name") == "source-inputs.sources.tar.gz",
                    "Unexpected FPGA source TAR archive name")
    path = directory / archive["name"]
    package.require(path.is_file() and package.sha(path) == archive.get("sha256"),
                    "FPGA source TAR archive missing or changed: " + str(path))
    return path


def image_selections(args, matrix):
    """Resolve explicit paths only; a selection file never discovers an image."""
    reuse = core_artifacts.parse_reuse_images(args.reuse_image, matrix)
    directories, build_ids, pinned = {}, {}, {}
    if args.selection_manifest:
        selected = json.loads(args.selection_manifest.read_text())
        package.require(selected.get("schema_version", selected.get("schema")) == 1,
                        "Unsupported image selection manifest")
        for name, entry in selected.get("images", {}).items():
            package.require(name in matrix, "Unknown selected image: " + name)
            package.require(entry.get("machine") == matrix[name][0], "Selected image machine differs: " + name)
            directory = Path(entry["directory"]).resolve()
            package.require(entry.get("action") in {"reuse", "build"}, "Unknown image selection action")
            if entry["action"] == "reuse":
                package.require(name not in reuse, "Duplicate explicit reuse selection: " + name)
                package.require(isinstance(entry.get("artifact"), dict), "Reuse selection lacks pinned artifact audit")
                reuse[name] = directory
                pinned[name] = entry["artifact"]
            else:
                package.require(name not in reuse, "Conflicting image build/reuse selection: " + name)
                directories[name] = directory
                build_ids[name] = entry.get("build_id", selected.get("requested_build_id", args.build_id))
                if isinstance(entry.get("artifact"), dict):
                    pinned[name] = entry["artifact"]
    package.require(not (args.supervisor_dir and "supervisor" in reuse), "Conflicting supervisor selections")
    package.require(not (args.supervisor_dir and "supervisor" in directories), "Conflicting supervisor selections")
    for name in matrix:
        if name not in directories:
            directories[name] = (reuse.get(name) or
                (args.supervisor_dir if name == "supervisor" and args.supervisor_dir else args.hardware / name)).resolve()
        build_ids.setdefault(name, args.build_id)
        build_ids[name] = str(build_ids[name]).removeprefix("0x").upper()
        package.require(re.fullmatch(r"[0-9A-F]{8}", build_ids[name]), "Invalid per-image build ID")
    return reuse, directories, build_ids, pinned


def match_pinned_artifact(expected, actual, name):
    for field in ("build_id", "abi", "artifact_sha256", "source_zip", "source_tar", "source_manifest"):
        package.require(expected.get(field) == actual.get(field), "Selected artifact changed: " + name + " " + field)


def verify_image_set(args, cpu):
    reuse, directories, build_ids, pinned = image_selections(args, MATRIX)
    builds = {}
    for name, (machine, psram, pal) in MATRIX.items():
        build = package.verify_hardware(directories[name], machine, build_id=build_ids[name],
                                        gbc_psram=psram, genesis_pal=pal, ntsc=name == "c64-ntsc",
                                        amiga_aga_pal=name in {"amiga-aga", "amiga-aga-040"},
                                        amiga_ap68040=name == "amiga-aga-040", reuse=name in reuse)
        if machine == "ATARI_XT":
            atari_vcount_compat = name == "atari-320xe-compat"
            atari_320xe = name == "atari-320xe" or atari_vcount_compat
            core_artifacts.verify_atari_variant(directories[name], build["record"],
                                                atari_320xe=atari_320xe,
                                                atari_vcount_compat=atari_vcount_compat)
            if atari_320xe:
                build["identity"]["atari_320xe"] = True
            if atari_vcount_compat:
                build["identity"]["atari_vcount_compat"] = True
        build["source_tar"] = verify_source_tar(directories[name], build["record"])
        core_artifacts.require_runtime_abi(build["identity"], 0, args.abi_minor)
        if machine == "APPLE_IIGS":
            package.require(build["identity"]["abi_minor"] >= 21, "IIgs transport requires ABI 0.21")
        if machine == "NES":
            package.require(build["identity"]["abi_minor"] >= 22, "NES package requires ABI 0.22")
        build["platform_contract"] = core_artifacts.platform_contract(build["ps7_init_sha256"], cpu["ps7_init_sha256"])
        if name in pinned:
            match_pinned_artifact(pinned[name], build["identity"], name)
        builds[name] = build
    return builds


def image_records(builds):
    return {name: dict(build["identity"], selection="reuse" if build["reused"] else "new-build",
                       bit=package.describe(build["bit"]), xsa=package.describe(build["xsa"]),
                       platform_contract=build["platform_contract"],
                       original_sources={"zip": f"evidence/{name}/source-inputs.zip",
                                         "tar": f"evidence/{name}/source-inputs.sources.tar.gz",
                                         "manifest": f"evidence/{name}/source-inputs.json"})
            for name, build in builds.items()}


def copy_delivery_guides(out):
    guides = {}
    for name in GS_GUIDES:
        target = out / "docs" / name
        package.copy(ROOT / "docs" / name, target)
        guides["docs/" + name] = package.describe(target)
    return guides


def verify_iigs_bootstrap(asset):
    provenance = json.loads((asset.parent / "provenance.json").read_text())
    package.require(asset.is_file() and asset.stat().st_size == 2304, "Missing source-built IIgs SmartPort ROM")
    package.require(provenance.get("license") == "GPL-3.0-only" and
                    provenance.get("size") == 2304 and provenance.get("sha256") == package.sha(asset),
                    "IIgs SmartPort ROM provenance differs")
    sources = provenance.get("source_inputs", {})
    assembly = "hdl/core/apple_iigs/roms/smartport.a65"
    expected = {assembly, "scripts/build_apple_iigs_smartport_rom.py"}
    package.require(set(sources) == expected and all(package.sha(ROOT / name) == digest
                    for name, digest in sources.items()) and
                    provenance.get("source") == assembly and sources[assembly] == provenance.get("source_sha256"),
                    "IIgs SmartPort ROM was built from different source inputs")
    return provenance


def prepare_iigs_content(out, hdd_bootstrap):
    """Keep both sibling directories present after a fresh ZIP extraction."""
    core = out / "sd/multitini/cores/apple-iigs"
    package.copy(hdd_bootstrap, core / "roms/hdd.rom")
    media = core / "media"
    media.mkdir(parents=True, exist_ok=True)
    (media / "README.txt").write_text(
        "Apple IIgs media and persistent state\n\n"
        "Eight SmartPort hard disks accept .hdv, .po or ProDOS .2mg.\n"
        "The 3.5-inch drive accepts 800 KiB .po/.2mg and matching WOZ2 images.\n"
        "The 5.25-inch drive accepts 140 KiB DOS-order .dsk and matching WOZ2 images.\n"
        "The firmware saves pram.bin, gs-settings.bin and recovery journals here.\n"
        "Keep recovery journals and raw-floppy .gsraw sidecars with their media.\n"
        "Eject disks before removing power.\n"
        "System, character and ADB ROMs belong in the sibling ../roms/ folder,\n"
        "alongside the included licensed hdd.rom bootstrap.\n"
        "No games or operating-system disk images are supplied.\n", encoding="utf-8")


def prepare_public_content(out, rom_cores):
    """Preserve the user ROM and media directories without reading private inputs."""
    for core in sorted(rom_cores):
        directory = out / "sd/multitini/cores" / core
        roms = directory / "roms"
        roms.mkdir(parents=True, exist_ok=True)
        if core == "apple-iigs":
            instructions = (
                "Supply char.rom (4096 bytes) and the matching system and ADB ROM pair.\n"
                "For ROM 3 use rom3.rom (262144 bytes) and adb3.rom (4096 bytes).\n"
                "For ROM 1 use rom1.rom (131072 bytes) and adb1.rom (4096 bytes).\n"
                "Keep the included hdd.rom. See docs/APPLE_IIGS_HARDWARE_TEST.md.\n")
        elif core in private_core_roms.NO_EXTERNAL:
            instructions = private_core_roms.NO_EXTERNAL[core]
        else:
            instructions = "Supply these system ROMs in this folder:\n" + "".join(
                f"{name} ({size} bytes)\n" for name, size in private_core_roms.REQUIRED[core].items())
        (roms / "README.txt").write_text(instructions, encoding="utf-8")
        if core != "apple-iigs":
            media = directory / "media"
            media.mkdir(parents=True, exist_ok=True)
            (media / "README.txt").write_text("Place user-owned media here.\n", encoding="utf-8")


def prepare_nes_content(out):
    """Preserve the NES media directory in an extracted ROM-free package."""
    media = out / "sd/multitini/cores/nes/media"
    media.mkdir(parents=True, exist_ok=True)
    (media / "README.txt").write_text(
        "Nintendo Entertainment System cartridges\n\n"
        "Place your iNES (.nes) cartridges here. No system BIOS is required.\n"
        "Only the cartridge formats and mappers listed in docs/NES_PLAN.md are supported.\n"
        "No games or Nintendo firmware are supplied.\n", encoding="utf-8")


def prepare_amiga_content(out):
    """Copy ROM instructions only; users supply Kickstart separately on SD."""
    readme = ROOT / AMIGA_ROM_README
    package.require(readme.is_file() and set(readme.parent.iterdir()) == {readme},
                    "Canonical Amiga ROM data must contain only readme.txt")
    core = out / "sd/multitini/cores/amiga"
    (core / "roms").mkdir(parents=True, exist_ok=True)
    package.require(all(path.name == "readme.txt" and path.is_file()
                        for path in (core / "roms").iterdir()),
                    "Amiga package ROM directory must contain only readme.txt")
    (core / "media").mkdir(parents=True, exist_ok=True)
    package.copy(readme, core / "roms/readme.txt")
    (core / "media/README.txt").write_text(
        "Place user-owned DD floppy images (.adf) and IDE hard disks (.hdf) here.\n"
        "The Amiga core provides DF0:, DF1: and two IDE devices.\n"
        "Keep write recovery journals beside their media.\n",
        encoding="utf-8")


def prepare_spectrum_content(out):
    """Stage instructions for user-supplied ROMs and read-only tapes."""
    core = Path("sd/multitini/cores/zx-spectrum")
    for readme in (core / "roms/readme.txt", core / "media/README.txt"):
        package.copy(ROOT / readme, out / readme)


def prepare_atari_xt_content(out):
    core = Path("sd/multitini/cores/atari-800xl")
    readme = core / "roms/readme.txt"
    package.copy(ROOT / readme, out / readme)
    media = out / core / "media"
    media.mkdir(parents=True, exist_ok=True)
    (media / "README.txt").write_text(
        "Place standard Atari cartridges, ATR disk images and XEX executables here.\n"
        "Use the Media tab to mount a read-only ATR in D1: or launch an XEX.\n",
        encoding="utf-8")
    package.copy(ROOT / "third_party/atari-xt/upstream/LICENSE", out / "licenses/ATARI-XT-LICENSE")
    guides = {}
    for guide in ("docs/ATARI_800XL.md", "docs/ATARI_XEX_BOOT.md", "docs/ATARI_XT.md"):
        package.copy(ROOT / guide, out / guide)
        guides[guide] = package.describe(out / guide)
    return guides


def main():
    # Large evidence inventories exceed Windows' command-line limit. argparse
    # response files keep each argument on its own line, including spaced paths.
    parser = argparse.ArgumentParser(description=__doc__, fromfile_prefix_chars="@")
    parser.add_argument("--hardware", type=Path, required=True)
    parser.add_argument("--supervisor-dir", type=Path, help="Explicit separately rebuilt supervisor")
    parser.add_argument("--workspace", type=Path, required=True)
    parser.add_argument("--output", type=Path, help="Fresh output directory; default build/firmware-<suffix>")
    parser.add_argument("--build-id", default=BUILD_ID, help="Eight hexadecimal digits identifying the firmware release")
    parser.add_argument("--abi-minor", type=int, default=ABI_MINOR)
    parser.add_argument("--suffix", default="phos1", help="Lowercase filename suffix, without a leading hyphen")
    parser.add_argument("--vitis", type=Path, default=Path("C:/Xilinx/2025.2/Vitis"))
    parser.add_argument("--evidence", action="append", type=Path, default=[])
    parser.add_argument("--check-only", action="store_true")
    parser.add_argument("--include-apple-iigs", action="store_true", help="Include the GS source/machine and runtime HDD boot ROM")
    parser.add_argument("--include-nes", action="store_true", help="Include the NES machine and empty cartridge directory")
    parser.add_argument("--include-zx-spectrum", action="store_true",
                        help="Include the timing-qualified ZX Spectrum image and ROM/tape setup directories")
    parser.add_argument("--include-atari-xt", action="store_true",
                        help="Include the NTSC Atari 800XL and instructions for user ROMs")
    parser.add_argument("--include-atari-320xe", action="store_true",
                        help="Include the 64 KiB Atari 800XL and 320 KiB Compy Shop variants")
    parser.add_argument("--include-atari-320xe-compat", action="store_true",
                        help="Also include the 320 KiB Compy Shop VCOUNT compatibility variant")
    parser.add_argument("--include-amiga", action="store_true", help="Include the timing-qualified Amiga ECS image and empty ROM/media directories")
    parser.add_argument("--include-amiga-aga", action="store_true",
                        help="Include the Amiga 600 ECS PAL and Amiga 1200 AGA PAL variants")
    parser.add_argument("--include-amiga-aga-040", action="store_true",
                        help="Also include the Amiga 1200 AGA + 68040 variant")
    parser.add_argument("--include-c64-ntsc", action="store_true", help="Include independently timed PAL and NTSC C64 variants")
    parser.add_argument("--reuse-image", action="append", default=[], metavar="NAME=DIR",
                        help="Reuse an explicitly selected audited FPGA build with its original identity and sources")
    parser.add_argument("--selection-manifest", type=Path,
                        help="Explicit build/reuse selection manifest emitted by the matrix builder")
    rom_mode = parser.add_mutually_exclusive_group()
    rom_mode.add_argument("--public-release", action="store_true",
                          help="Include user ROM setup instructions and omit private ROM inputs")
    rom_mode.add_argument("--rom-source", type=Path,
                          help="Private boot-ROM collection; defaults to MULTITINI_ROM_SOURCE or the user's OneDrive ROM folder")
    parser.add_argument("--iigs-mame-zip", type=Path,
                        help="Optional user-owned MAME archive within --rom-source for missing prepared IIgs ROMs")
    args = parser.parse_args()
    if args.public_release and args.iigs_mame_zip:
        parser.error("--iigs-mame-zip requires private packaging")
    if args.include_apple_iigs:
        MATRIX['apple-iigs']=('APPLE_IIGS',False,False)
    if args.include_nes:
        MATRIX['nes']=('NES',False,False)
    if args.include_zx_spectrum:
        MATRIX['zx-spectrum'] = ('ZX_SPECTRUM', False, False)
    args.include_atari_320xe = args.include_atari_320xe or args.include_atari_320xe_compat
    args.include_atari_xt = args.include_atari_xt or args.include_atari_320xe
    if args.include_atari_xt:
        MATRIX['atari-800xl'] = ('ATARI_XT', False, False)
    if args.include_atari_320xe:
        MATRIX['atari-320xe'] = ('ATARI_XT', False, False)
    if args.include_atari_320xe_compat:
        MATRIX['atari-320xe-compat'] = ('ATARI_XT', False, False)
    args.include_amiga_aga = args.include_amiga_aga or args.include_amiga_aga_040
    args.include_amiga = args.include_amiga or args.include_amiga_aga
    if args.include_amiga:
        MATRIX['amiga']=('AMIGA',False,False)
    if args.include_amiga_aga:
        MATRIX['amiga-aga']=('AMIGA',False,False)
    if args.include_amiga_aga_040:
        MATRIX['amiga-aga-040']=('AMIGA',False,False)
    if args.include_c64_ntsc:
        MATRIX['c64-ntsc']=('C64',False,False)
    if not re.fullmatch(r"[0-9A-Fa-f]{8}", args.build_id):
        parser.error("--build-id must contain exactly eight hexadecimal digits")
    if not 0 <= args.abi_minor <= 65535:
        parser.error("--abi-minor must be in the range 0..65535")
    if not re.fullmatch(r"[a-z0-9]+(?:-[a-z0-9]+)*", args.suffix) or len(args.suffix) > 64:
        parser.error("--suffix must be a safe lowercase alphanumeric slug, optionally separated by hyphens")
    args.build_id = args.build_id.upper()
    package.ABI = f"0.{args.abi_minor}"
    output = args.output or ROOT / ("build/firmware-" + args.suffix)
    workspace, out, vitis = args.workspace.resolve(), output.resolve(), args.vitis.resolve()
    archive_paths = release_archives.plan_paths(out)
    package.require(out.is_relative_to(ROOT / "build") and out != ROOT / "build", "Output must stay under build/")
    if not args.check_only:
        package.require(not out.exists(), "Output directory already exists: " + str(out))
        for path in (archive_paths.primary, archive_paths.companion,
                     archive_paths.primary_checksum, archive_paths.companion_checksum):
            package.require(not path.exists(), "Release output already exists: " + str(path))
    firmware_name = package.FIRMWARE_NAME
    identity = bytes.fromhex(args.build_id).decode("ascii", errors="replace")
    if not re.fullmatch(r"[A-Z0-9]+", identity):
        identity = "0x" + args.build_id
    if (args.include_apple_iigs or args.include_nes or args.include_amiga or
            args.include_zx_spectrum or args.include_atari_xt):
        version = re.search(r'^#define MT_FIRMWARE_VERSION\s+"([^"]+)"',
                            (ROOT / "firmware/include/multitini_version.h").read_text(), re.M)
        package.require(version is not None, "Missing firmware release version")
        identity = version[1]
    cpu = package.verify_cpu_images(workspace, build_id=args.build_id, abi_minor=args.abi_minor)
    builds = verify_image_set(args, cpu)
    iigs_bootstrap = ROOT / "build/apple-iigs-assets/hdd.rom" if args.include_apple_iigs else None
    iigs_provenance = verify_iigs_bootstrap(iigs_bootstrap) if iigs_bootstrap is not None else None
    rom_cores = {"c64", "gbc", "vectrex", "genesis"} | ({"apple-iigs"} if args.include_apple_iigs else set())
    roms = None
    if not args.public_release:
        roms = private_core_roms.collect(args.rom_source or private_core_roms.default_rom_source(),
            rom_cores, iigs_mame_zip=args.iigs_mame_zip, iigs_hdd_rom=iigs_bootstrap)
    rom_provenance = roms.provenance if roms is not None else None
    required = dict(cpu["record"]["files"])
    for build in builds.values():
        if build["reused"]:
            continue
        for name, digest in build["record"]["files"].items():
            package.require(name not in required or required[name] == digest, "Source conflict: " + name)
            required[name] = digest
    source = package.source_inventory(required)
    for path in args.evidence:
        package.require(path.is_file(), "Missing evidence: " + str(path))
    if args.check_only:
        print(json.dumps({"status": "PASS", "firmware_id": "0x" + args.build_id, "abi": package.ABI,
                          "images": image_records(builds), "private_roms": rom_provenance,
                          "matrix": {n: b["timing"] for n, b in builds.items()}}, indent=2))
        return 0
    out.mkdir(parents=True, exist_ok=False)
    for name, path in cpu["paths"].items():
        package.copy(path, out / "inputs" / {"cpu0_elf": "diagnostic.elf", "cpu1_elf": "video_worker.elf",
                                             "cpu1_binary": "video_core1_blob.bin"}[name])
    package.copy(cpu["fsbl"], out / "inputs/fsbl.elf")
    package.copy(cpu["xsa"], out / "inputs/platform.xsa")
    package.copy(workspace / "cpu1_manifest.json", out / "evidence/vitis/cpu1_manifest.json")
    if args.selection_manifest:
        package.copy(args.selection_manifest, out / "evidence/core-selection.json")
    for app in ("diagnostic", "video_worker"):
        for name in ("CMakeLists.txt", "UserConfig.cmake", "lscript.ld", "app.yaml"):
            package.copy(workspace / app / "src" / name, out / "evidence/vitis" / app / name)
        package.copy(workspace / app / "build/compile_commands.json", out / "evidence/vitis" / app / "compile_commands.json")
    for name, build in builds.items():
        package.copy(build["bit"], out / "inputs" / (name + ".bit"))
        package.copy(Path(str(build["bit"]) + ".kind"), out / "inputs" / (name + ".bit.kind"))
        package.copy(build["xsa"], out / "inputs" / (name + ".xsa"))
        directory = build["bit"].parents[2]
        package.copy(directory / "source-inputs.json", out / "evidence" / name / "source-inputs.json")
        source_tar = out / "evidence" / name / build["source_tar"].name
        package.copy(build["source_tar"], source_tar)
        package.require(package.sha(source_tar) == build["record"]["archive"]["sha256"],
                        "Packaged FPGA source TAR archive changed: " + name)
        for path in build["artifacts"]:
            if path not in (build["bit"], Path(str(build["bit"]) + ".kind"), build["xsa"]):
                package.copy(path, out / "evidence" / name / path.relative_to(directory))
    for i, path in enumerate(args.evidence):
        package.copy(path, out / "evidence/validation" / f"{i:02d}-{path.name}")
    delivery_guides = copy_delivery_guides(out) if args.include_apple_iigs else {}
    release_notes = f"docs/RELEASE_{identity.replace('.', '')}.md"
    if release_notes in source:
        for guide in (release_notes, "docs/golden-update.md", "docs/MULTIBOOT.md", "docs/USB_INPUT.md"):
            package.copy(ROOT / guide, out / guide)
            delivery_guides[guide] = package.describe(out / guide)
    package.archive_files(out / "source.zip", {name: ROOT / name for name in source})
    package.write_json(out / "source-manifest.json", source)
    package.archive_files(out / "inputs/used-vitis-platform.zip",
        {"multitini_platform/" + name: cpu["platform"] / name for name in cpu["record"]["platform_files"]})
    package.write_json(out / "evidence/vitis/platform-manifest.json", cpu["record"]["platform_files"])
    bootgen = vitis / "bin/bootgen.bat"
    (out / "sd").mkdir()
    package.run([ROOT / "scripts/make_firmware_bin.bat", out / firmware_name, out / "inputs/fsbl.elf",
                 out / "inputs/supervisor.bit", out / "inputs/diagnostic.elf"], vitis=vitis)
    package.stage_firmware(out, out / firmware_name)
    c64_variants = [("pal", "PAL", "c64-pal")]
    if args.include_c64_ntsc:
        c64_variants.append(("ntsc", "NTSC", "c64-ntsc"))
    core_specs = (("c64", "Commodore 64", "0x43363420", c64_variants),
                  ("gbc", "Game Boy Color", "0x47424320", [("native", "Game Boy / Game Boy Color", "gbc")]),
                  ("vectrex", "Vectrex", "0x56454358", [("native", "Vectrex / Vectrex32", "vectrex")]),
                  ("genesis", "Genesis / Mega Drive", "0x4D442020", [("ntsc", "NTSC", "genesis-ntsc"), ("pal", "PAL", "genesis-pal")]))
    if args.include_apple_iigs:
        core_specs += (("apple-iigs", "Apple IIgs", "0x49494753", [("native", "Apple IIgs", "apple-iigs")]),)
        prepare_iigs_content(out, iigs_bootstrap)
        package.write_json(out / "evidence/apple-iigs/hdd-rom-provenance.json", iigs_provenance)
    if args.include_nes:
        core_specs += (("nes", "Nintendo Entertainment System", "0x4E455320", [("ntsc", "NTSC", "nes")]),)
        prepare_nes_content(out)
        nes_guides = ("NES_PLAN.md", "NES_HARDWARE_TEST.md")
        if (ROOT / "docs/NES_BUILD.md").is_file():
            nes_guides += ("NES_BUILD.md",)
        for name in nes_guides:
            target = out / "docs" / name
            package.copy(ROOT / "docs" / name, target)
            delivery_guides["docs/" + name] = package.describe(target)
        package.copy(ROOT / "third_party/nes/upstream/COPYING", out / "licenses/nes/COPYING")
        package.copy(ROOT / "third_party/nes/T65-NOTICE.txt", out / "licenses/nes/T65-NOTICE.txt")
    if args.include_zx_spectrum:
        core_specs += (SPECTRUM_CORE_SPEC,)
        prepare_spectrum_content(out)
    if args.include_atari_xt:
        ident, label, core_id, variants = ATARI_XT_CORE_SPEC
        if args.include_atari_320xe:
            variants = [*variants, ATARI_320XE_VARIANT]
        if args.include_atari_320xe_compat:
            variants = [*variants, ATARI_320XE_COMPAT_VARIANT]
        core_specs += ((ident, label, core_id, variants),)
        delivery_guides.update(prepare_atari_xt_content(out))
        for guide in sorted((ROOT / "docs").glob("ZX_SPECTRUM*.md")):
            target = out / "docs" / guide.name
            package.copy(guide, target)
            delivery_guides["docs/" + guide.name] = package.describe(target)
    if args.include_amiga:
        ident, label, core_id, variants = AMIGA_CORE_SPEC
        variants = variants.copy()
        if args.include_amiga_aga:
            variants.append(AMIGA_AGA_VARIANT)
        if args.include_amiga_aga_040:
            variants.append(AMIGA_040_VARIANT)
            package.copy(ROOT / "third_party/amiga/ap68040/LICENSE", out / "licenses/amiga/AP68040-GPL-2.0.txt")
        core_specs += ((ident, label, core_id, variants),)
        prepare_amiga_content(out)
        for source_name, target_name in (
                ("third_party/amiga/upstream/gpl.txt", "GPL-3.0.txt"),
                ("licenses/third_party/LGPL-3.0.txt", "LGPL-3.0.txt"),
                ("third_party/amiga/upstream/rtl/fx68k/fx68k.txt", "FX68K-NOTICE.txt")):
            package.copy(ROOT / source_name, out / "licenses/amiga" / target_name)
        ide_notice = (ROOT / "third_party/amiga/upstream/rtl/ide.v").read_text().split("module ide", 1)[0]
        (out / "licenses/amiga/IDE-BSD-2-Clause.txt").write_text(ide_notice, encoding="utf-8")
        for guide in sorted((ROOT / "docs").glob("AMIGA_*.md")):
            if guide.relative_to(ROOT).as_posix() not in source:
                continue
            target = out / "docs" / guide.name
            package.copy(guide, target)
            delivery_guides["docs/" + guide.name] = package.describe(target)
    if roms is None:
        prepare_public_content(out, rom_cores)
    else:
        private_core_roms.stage(out, roms)
        package.write_json(out / "evidence/private-rom-provenance.json", rom_provenance)
    cores = {}
    with tempfile.TemporaryDirectory(prefix=args.suffix + "-audit-", dir=ROOT / "build") as temporary:
        scratch = Path(temporary)
        objcopy = vitis / "gnu/aarch32/nt/gcc-arm-none-eabi/bin/arm-none-eabi-objcopy.exe"
        package.run([objcopy, "-O", "binary", out / "inputs/video_worker.elf", scratch / "worker.bin"])
        package.require((scratch / "worker.bin").read_bytes() == (out / "inputs/video_core1_blob.bin").read_bytes(), "CPU1 raw image mismatch")
        for ident, label, core_id, variants in core_specs:
            directory = out / "sd/multitini/cores" / ident
            content_root = "0:/multitini/cores/" + ident + "/media"
            abis = {builds[v[2]]["identity"]["abi"] for v in variants}
            package.require(len(abis) == 1, "Core variants need the same actual ABI: " + ident)
            core_abi = abis.pop()
            major, minor = core_abi.split(".")
            command = [package.sys.executable, ROOT / "scripts/make_core_package.py", "--id", ident, "--name", label,
                       "--core-id", core_id, "--abi-major", major, "--abi-minor", minor,
                       "--content-root", content_root, "--output", directory, "--bootgen", bootgen]
            for variant, display, build_name in variants:
                command += ["--variant", f"{variant}|{display}|{out / 'inputs' / (build_name + '.bit')}"]
            package.run(command, vitis=vitis)
            cores[ident] = package.verify_core(directory, {v[0] for v in variants}, abi=core_abi)
            for variant, _, build_name in variants:
                processed, _ = payload.process_bit(bootgen, out / "inputs" / (build_name + ".bit"), scratch, build_name)
                package.require(package.digest(processed) == cores[ident][variant]["sha256"], "SD payload differs from selected bitstream")
        firmware = out / firmware_name
        update_manifest = image_manifest.verify_image(firmware,
            expected_role=image_manifest.ROLE_FIRMWARE, expected_recovery=True)
        package.require(firmware.stat().st_size <= (0x00600000 if args.include_apple_iigs else 0x00DF0000), "Firmware exceeds the active updater slot")
        raw_firmware = scratch / "firmware.raw.bin"
        raw_firmware.write_bytes(firmware.read_bytes()[:update_manifest.payload_size])
        images = payload.parse_firmware(raw_firmware.read_bytes())
        audit = {"status": "PASS", "fsbl": payload.verify_elf(images[0], out / "inputs/fsbl.elf"),
                 "cpu0": payload.verify_elf(images[2], out / "inputs/diagnostic.elf"), "cores": cores,
                 "cpu1_embedded_sha256": package.sha(out / "inputs/video_core1_blob.bin"),
                 "update_manifest": asdict(update_manifest), "raw_bootgen_sha256": package.sha(raw_firmware)}
        processed, log = payload.process_bit(bootgen, out / "inputs/supervisor.bit", scratch, "supervisor")
        package.require(images[1][0]["payload"] == processed and images[1][0]["attributes"] == 0x20 and
                        images[1][0]["load_address"] == images[1][0]["entry_address"] == 0, "Supervisor partition mismatch")
        audit.update(supervisor_processed_sha256=package.digest(processed), bootgen_process_output=log,
                     bootgen_readback=payload.bootgen(bootgen, ["-read", raw_firmware], scratch))
    package.write_json(out / "evidence/payload-audit.json", audit)
    package.write_json(out / "evidence/timing-audit.json", {n: b["timing"] for n, b in builds.items()})
    (out / "README.txt").write_text(
        f"Multitini {identity} / -{args.suffix} / ABI {package.ABI}\n\n"
        "Copy sd/ contents to the SD card, preserving media and settings.\n"
        f"{firmware_name} is identical to sd/{firmware_name}; copy it to the SD root.\n"
        "Use the existing golden updater, then reload cores. Packaging does not install firmware.\n"
        f"Selected cores: C64 {'PAL/NTSC' if args.include_c64_ntsc else 'PAL'}, PSRAM GBC, Vectrex, Genesis NTSC/PAL.\n"
        + ("NES adds iNES cartridge loading through the shared PSRAM service.\n"
           "No NES BIOS or cartridges are included; see docs/NES_PLAN.md.\n" if args.include_nes else "") +
        ("ZX Spectrum provides PAL 48K / 128K modes and TAP/TZX playback at Normal or Fast (8x).\n"
         "TAP also supports Instant with recognized stock ROM loaders.\n"
         "Supply spectrum.rom and tape files separately.\n" if args.include_zx_spectrum else "") +
        ("Atari 800XL provides NTSC video and standard 8 KiB and 16 KiB cartridges.\n"
         "Mount ATR disks read-only in D1: or launch XEX executables through the Media tab.\n"
         "Supply atarixl.rom and ataribas.rom. See docs/ATARI_800XL.md.\n"
         "This release uses and adapts Atari-XT by ThrudTheBarbarian.\n"
         "Original source at https://github.com/ThrudTheBarbarian/fpga-xt\n"
         "See licenses/ATARI-XT-LICENSE and the exact source captures under evidence/.\n"
         if args.include_atari_xt else "") +
        ("Select Atari Compy Shop NTSC (320 KiB) in Cores for expanded RAM. Atari variants share ROMs and media.\n"
         if args.include_atari_320xe else "") +
        ("Select Atari Compy Shop (VCOUNT compatible) for software sensitive to the NTSC scan counter rollover.\n"
         if args.include_atari_320xe_compat else "") +
        ("Amiga: Amiga 600 ECS PAL supplies stock/accelerated CPU modes, 2 MiB chip RAM, 8 MiB fast RAM,\n"
         "two DD floppy drives and two IDE disks. See docs/AMIGA_PLAN.md.\n"
         "Kickstart is a separate user-owned input.\n" if args.include_amiga else "") +
        ("Amiga 1200 AGA PAL provides stock 68EC020 and accelerated 68020 modes.\n"
         "Supply your A1200 Kickstart separately as kick-a1200.rom.\n" if args.include_amiga_aga else "") +
        ("Amiga 1200 AGA + 68040 uses a Workbench disk with 68040 support.\n"
         "Dual-clock AP68040 images offer 28 MHz and 56.75 MHz in Options.\n"
         if args.include_amiga_aga_040 else "") +
        ("Supply your system ROMs using the instructions in each core's roms/ folder.\n"
         if args.public_release else "This is a private local delivery with validated user-supplied boot ROMs.\n")
        + ("Apple IIgs includes selectable stock/accelerated CPU, eight SmartPort HDDs, floppy media and PRAM.\n"
           "Install its matching FPGA image, core.cfg and 2304-byte roms/hdd.rom with this firmware.\n"
           "See docs/APPLE_IIGS_HARDWARE_TEST.md for the matching system, character and ADB ROMs.\n"
           "The new FSBL enables HP3; install matching firmware before selecting the GS core.\n" if args.include_apple_iigs else "") +
        "Appletini F1.2.5-derived Dot bleed, Blur and Glow replace independent axis smoothing.\n"
        + ("Blur uses a 12.5%, 25%, 50% kernel mix and preserves flat colours exactly. Glow is unchanged.\n"
           if args.build_id in ("50484F32", "50484F33", "50484F34", "50484F35") else "") +
        ("Per-core Video size: 1x/2x/3x/4x/Auto; centered oversize images clip.\n"
         "Auto retains current sizing; native source frames remain complete.\n"
           if args.build_id in ("50484F33", "50484F34", "50484F35") else "") +
        ("PHO4 centers the standby artwork in all six output modes.\n"
         "Opaque menus cover every output pixel, including partial cell strips.\n"
         "Screen screenshots use the same edge-cell background/transparency policy.\n"
           if args.build_id == "50484F34" else "") +
        ("PHO5 centers the visible compact MULTITINI/ONE/F12 block; 1080p is unchanged.\n"
         "Video size commits geometry without reprogramming an unchanged pixel clock.\n"
         "Effects-Off status and Genesis transfer phases are explicit.\n"
         "Genesis runtime diagnosis remains open; this package does not establish a cartridge-load fix.\n"
           if args.build_id == "50484F35" else "") +
        "Controls retain Off/Light/Medium/Strong; other picture controls are preserved.\n"
        "The FPGA applies frames in order; CPU1 prepares color tables.\n"
        "source.zip and evidence/ contain exact source inputs, tool settings, timing/CDC,\n"
        "compile records and independent firmware/core payload audits. No games or OS disks are supplied.\n"
        "source.zip is the current firmware/source snapshot; reused images retain their original\n"
        "source ZIP/TAR and settings under evidence/<image>/. manifest.json records each identity.\n"
        + ("See docs/CORE_ARTIFACT_REUSE.md for per-image selection and compatibility limits.\n"
           if args.include_apple_iigs else "") +
        "Vivado/Vitis 2025.2; see the included core documentation and evidence for build and hardware validation status.\n", encoding="utf-8")
    package.verify_sources(source)
    package.verify_cpu_images(workspace, build_id=args.build_id, abi_minor=args.abi_minor)
    for name, build in builds.items():
        package.require(package.sha(build["bit"]) == package.sha(out / "inputs" / (name + ".bit")), "Bitstream changed during packaging")
    final_builds = verify_image_set(args, cpu)
    for name in builds:
        match_pinned_artifact(builds[name]["identity"], final_builds[name]["identity"], name)
    if args.selection_manifest:
        package.require(package.sha(args.selection_manifest) == package.sha(out / "evidence/core-selection.json"),
                        "Image selection manifest changed during packaging")
    if roms is not None:
        private_core_roms.verify_inputs(roms)
        for name, record in rom_provenance["outputs"].items():
            package.require(package.describe(out / name) == {key: record[key] for key in ("bytes", "sha256")},
                            "Staged private ROM differs from its validated input: " + name)
    if iigs_provenance is not None:
        package.require(package.sha(out / "sd/multitini/cores/apple-iigs/roms/hdd.rom") == iigs_provenance["sha256"],
                        "Staged IIgs SmartPort ROM differs from the source-built bootstrap")
    files = {p.relative_to(out).as_posix(): package.describe(p) for p in sorted(out.rglob("*")) if p.is_file()}
    classification = "Public firmware release package" if args.public_release else "Private local ROM delivery"
    if args.public_release and re.fullmatch(r"M\d+\.\d+\.\d+dev\d+", identity):
        classification = "ROM-free development package"
    package.write_json(out / "manifest.json", {"classification": classification + "; board acceptance pending",
        "created_utc": datetime.now(timezone.utc).isoformat(), "firmware_version": identity,
        "firmware_id": "0x" + args.build_id, "suffix": "-" + args.suffix,
        "abi": package.ABI, "git_head": package.git("rev-parse", "HEAD").strip(),
        "dirty_source_snapshot": bool(package.git("status", "--porcelain").strip()),
        "source_files": len(source), "images": image_records(builds),
        "private_roms": rom_provenance,
        "delivery_guide_files": delivery_guides, "files": files})
    files["manifest.json"] = package.describe(out / "manifest.json")
    (out / "SHA256SUMS.txt").write_text("".join(f"{v['sha256']}  {n}\n" for n, v in sorted(files.items())), encoding="ascii")
    archives = release_archives.write_release_archives(out)
    print(json.dumps({"status": "PASS", "firmware": package.describe(out / firmware_name),
                      "bundle": package.describe(archive_paths.primary),
                      "archives": archives, "output": str(out)}, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
