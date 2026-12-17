#!/usr/bin/env python3
"""Check source provenance, HDL license coverage and restricted content."""

from __future__ import annotations

import csv
import fnmatch
import hashlib
import json
import re
import subprocess
import sys
import zlib
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
RESTRICTED_SUFFIXES = {
    ".2mg", ".adf", ".bin", ".bit", ".crt", ".d64", ".d81", ".elf", ".g64", ".hdf",
    ".fds", ".gen", ".hex", ".img", ".mem", ".mif", ".nes", ".po", ".prg", ".rbf", ".reu", ".smd",
    ".rom", ".tap", ".t64", ".woz",
}
SOURCE_SUFFIXES = {".c", ".cpp", ".h", ".hpp", ".py", ".sv", ".tcl", ".v", ".vhd", ".vhdl", ".xdc"}
GENERATED_PREFIXES = ("build/", "build-", "project/", "vitis_workspace/", ".Xil/")
FONT_PATH = "hdl/common/multitini_font7x8.mem"
FONT_SHA256 = "27d38dc375d1c660cb3ecb249be01c44aa43db9bb3029cf2de82600d753af23a"
ATARI_NTSC_PALETTE_PATH = "third_party/atari-xt/upstream/hdl/palette/atari_ntsc.hex"
ATARI_NTSC_PALETTE_SHA256 = "cc19ac71e8c9b2e8fcca9f1eb2e909d2255573edbab1a84e4e6e47faa256a3bf"
C64_ROM_PATHS = (
    "third_party/c64/ROMs/basic.901226-01.bin",
    "third_party/c64/ROMs/kernal.901227-03.bin",
    "third_party/c64/ROMs/characters.901225-01.bin",
)
AMIGA_CPU_TABLES = {
    # CPU implementation data, not Amiga system ROMs. Imports are pinned in
    # amiga.import.json; port_amiga_core.py reproduces the two .hex files.
    "third_party/amiga/upstream/rtl/fx68k/microrom.mem": "9d13082be0cf4b04bff887e6da23de84f9f2ee4321f3a2576b4f9540615dece6",
    "third_party/amiga/upstream/rtl/fx68k/nanorom.mem": "b3998009fb10605e8468cddf22fdd799a9792ba86f449de2e30615cfcefbeece",
    "third_party/amiga/upstream/rtl/tg68k/m68k_cyc_idx.mif": "cd8dadfcd7dc879320a46ea849aa7724792d71bbab59e378058ea243926be3b5",
    "third_party/amiga/upstream/rtl/tg68k/m68k_ea_idx.mif": "6b83022a0c93c1eb76b6f22756377f673afac8779044c3dcd966db84c2ab5078",
    "hdl/core/amiga/ports/m68k_cyc_idx.hex": "b5820dbf511611f47c9cc277605055c173903ffd3b289ef41564c504520c7657",
    "hdl/core/amiga/ports/m68k_ea_idx.hex": "c22e171419a5a56e640c9d3b41692ff3df4571994bad185406b62e9028c261fa",
}
ALLOWED_RESTRICTED_FILES = {
    # Open-source SameBoy-derived bootstrap, plus its deterministic Vivado/
    # readmemh representation. Both are pinned and covered by the MIT notice.
    "third_party/gameboy/upstream/BootROMs/cgb_boot.mif",
    "hdl/core/gameboy/boot/cgb_boot.mem",
    # GPL font derived from Appletini fb16 with the Multitini read-only icon.
    FONT_PATH,
    # The two readmemh pages for the IIgs slot 1 Super Serial Card.
    "hdl/core/apple_iigs/ssc_slot1_c100.mem",
    "hdl/core/apple_iigs/ssc_c800.mem",
    # Licensed Atari-XT color lookup table pinned in atari-xt.import.json.
    ATARI_NTSC_PALETTE_PATH,
    *AMIGA_CPU_TABLES,
}


def candidate_files() -> list[str]:
    result = subprocess.run(
        ["git", "ls-files", "--cached", "--others", "--exclude-standard", "-z"],
        cwd=ROOT,
        check=True,
        stdout=subprocess.PIPE,
    )
    # git ls-files keeps tracked paths in its output until a deletion is
    # committed. Policy applies to files present in the candidate tree, not
    # obsolete paths that this change intentionally removes.
    return sorted(
        path
        for path in result.stdout.decode().split("\0")
        if path and (ROOT / path).is_file()
    )


def load_license_patterns() -> list[str]:
    with (ROOT / "licenses" / "files.csv").open(newline="", encoding="utf-8") as stream:
        rows = list(csv.DictReader(stream))
    required = {"path", "origin", "commit", "license", "status", "notes"}
    if not rows or set(rows[0]) != required:
        raise ValueError("licenses/files.csv has the wrong columns")
    return [row["path"] for row in rows if row["path"].startswith("hdl/")]


def sha256(path: Path) -> str:
    result = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(65536), b""):
            result.update(block)
    return result.hexdigest()


def covered(path: str, patterns: list[str]) -> bool:
    return any(fnmatch.fnmatchcase(path, pattern) for pattern in patterns)


def check_amiga_cpu_tables(errors: list[str]) -> None:
    for relative, expected in AMIGA_CPU_TABLES.items():
        target = ROOT / relative
        if not target.is_file():
            errors.append("Amiga CPU source table is absent: " + relative)
        else:
            # Generated readmemh text has portable LF/CRLF representations;
            # imported control stores retain their exact upstream bytes.
            actual = hashlib.sha256(target.read_text().encode()).hexdigest() if target.suffix == ".hex" else sha256(target)
            if actual != expected:
                errors.append("Amiga CPU source table differs from pinned bytes: " + relative)


def check_c64_rom_provenance(errors: list[str]) -> None:
    for folder in ("third_party/c64/ROMs", "c64fast/bin", "c64fast/build"):
        for path in (ROOT / folder).rglob("*.bin"):
            errors.append("Private/generated ROM binary in source directory: " + path.relative_to(ROOT).as_posix())
    try:
        record = json.loads(
            (ROOT / "provenance" / "c64_roms.json").read_text(encoding="utf-8")
        )
    except (OSError, ValueError) as exc:
        errors.append(f"invalid C64 ROM provenance: {exc}")
        return

    if record.get("schema_version") != 2 or record.get("source_policy") != "external-only":
        errors.append("C64 ROM provenance has unsupported schema")

    roms = record.get("roms")
    if not isinstance(roms, list) or not all(isinstance(item, dict) for item in roms):
        errors.append("C64 ROM provenance has no valid ROM list")
        return
    if [item.get("path") for item in roms] != list(C64_ROM_PATHS):
        errors.append("C64 ROM provenance paths or order do not match the allowlist")

    for item in roms:
        relative = item.get("path")
        if not isinstance(relative, str) or not relative:
            errors.append("C64 ROM provenance contains an invalid path")
            continue
        target = ROOT / relative
        expected_digest = item.get("sha256")
        if target.exists():
            errors.append(f"external-only C64 ROM reintroduced into source: {relative}")
        if (
            not isinstance(expected_digest, str)
            or re.fullmatch(r"[0-9a-f]{64}", expected_digest) is None
        ):
            errors.append(f"C64 ROM provenance has invalid digest: {relative}")
        if not isinstance(item.get("size"), int) or item["size"] <= 0:
            errors.append(f"historical C64 ROM has invalid size: {relative}")
        if not str(item.get("external_path", "")).startswith("c64/roms/"):
            errors.append(f"historical C64 ROM lacks external runtime path: {relative}")

    bundle = record.get("bundle")
    if not isinstance(bundle, dict):
        errors.append("C64 ROM provenance has no valid bundle record")
        return
    if bundle.get("order") != list(C64_ROM_PATHS):
        errors.append("C64 ROM bundle order does not match the allowlist")
    if bundle.get("size") != 20480 or re.fullmatch(r"0x[0-9A-F]{8}", str(bundle.get("crc32"))) is None or \
            re.fullmatch(r"[0-9a-f]{64}", str(bundle.get("sha256"))) is None:
        errors.append("Historical C64 ROM bundle identity is invalid")


def main() -> int:
    errors: list[str] = []
    files = candidate_files()

    for path in files:
        lowered = path.lower()
        suffix = Path(lowered).suffix
        if suffix in RESTRICTED_SUFFIXES and path not in ALLOWED_RESTRICTED_FILES:
            errors.append(f"restricted content or generated binary: {path}")
        if any(path == prefix.rstrip("/") or path.startswith(prefix) for prefix in GENERATED_PREFIXES):
            errors.append(f"generated directory is tracked: {path}")

    try:
        patterns = load_license_patterns()
    except (OSError, ValueError) as exc:
        errors.append(str(exc))
        patterns = []

    # Only HDL tree sources need CSV coverage. The import lock below
    # tracks third-party sources independently.
    for path in files:
        if not path.startswith("hdl/"):
            continue
        if Path(path).suffix.lower() in SOURCE_SUFFIXES and not covered(path, patterns):
            errors.append(f"source has no license-list row: {path}")

    check_c64_rom_provenance(errors)
    check_amiga_cpu_tables(errors)

    font = ROOT / FONT_PATH
    if not font.is_file():
        errors.append(f"pinned overlay font is absent: {FONT_PATH}")
    elif sha256(font) != FONT_SHA256:
        errors.append(f"pinned overlay font changed: {FONT_PATH}")

    palette = ROOT / ATARI_NTSC_PALETTE_PATH
    if not palette.is_file():
        errors.append(f"pinned Atari-XT NTSC palette is absent: {ATARI_NTSC_PALETTE_PATH}")
    elif sha256(palette) != ATARI_NTSC_PALETTE_SHA256:
        errors.append(f"pinned Atari-XT NTSC palette changed: {ATARI_NTSC_PALETTE_PATH}")

    try:
        lock = json.loads((ROOT / "provenance" / "sources.lock.json").read_text(encoding="utf-8"))
        if lock.get("schema_version") != 1 or not lock.get("sources"):
            errors.append("source lock has no supported schema or sources")
        for source in lock.get("sources", []):
            commit = source.get("commit", "")
            if re.fullmatch(r"[0-9a-f]{40}", commit) is None:
                errors.append(f"source is not pinned to a full commit: {source.get('name')}")
            if not source.get("url") or not source.get("license"):
                errors.append(f"source lacks URL or license record: {source.get('name')}")
    except (OSError, ValueError) as exc:
        errors.append(f"invalid source lock: {exc}")

    try:
        imports_lock = json.loads(
            (ROOT / "provenance" / "imports.lock.json").read_text(encoding="utf-8")
        )
        if imports_lock.get("schema_version") != 1:
            errors.append("import lock has unsupported schema")
        import_paths: set[str] = set()
        for imported in imports_lock.get("imports", []):
            path = imported.get("path", "")
            if path in import_paths:
                errors.append(f"duplicate import-lock path: {path}")
                continue
            import_paths.add(path)
            target = ROOT / path
            expected = imported.get("sha256", "")
            if not target.is_file():
                errors.append(f"locked import is absent: {path}")
            elif re.fullmatch(r"[0-9a-f]{64}", expected) is None:
                errors.append(f"locked import has invalid digest: {path}")
            elif sha256(target) != expected:
                errors.append(f"locked import changed without provenance update: {path}")
            if not imported.get("source") or not imported.get("source_path"):
                errors.append(f"locked import lacks source identity: {path}")
        tracked_imports = {
            path for path in files
            if path.startswith("third_party/appletini/") or
            path.startswith("third_party/c64/upstream/") or
            path.startswith("third_party/mame_reference/upstream/") or
            path.startswith("third_party/vice_reference/upstream/") or
            path.startswith("third_party/gameboy/upstream/") or
            path.startswith("third_party/genesis/upstream/") or
            path.startswith("third_party/apple-iigs/upstream/") or
            path.startswith("third_party/nes/upstream/") or
            path.startswith("third_party/ultimate_reference/upstream/") or
            (path.startswith("third_party/ultimate_firmware_reference/") and
             path != "third_party/ultimate_firmware_reference/import_manifest.json")
        }
        if tracked_imports != import_paths:
            for path in sorted(tracked_imports - import_paths):
                errors.append(f"third-party source is not import-locked: {path}")
            for path in sorted(import_paths - tracked_imports):
                errors.append(f"import lock names an untracked third-party file: {path}")
    except (OSError, ValueError) as exc:
        errors.append(f"invalid import lock: {exc}")

    if errors:
        for error in errors:
            print(f"ERROR: {error}", file=sys.stderr)
        return 1

    print(f"repository policy passed for {len(files)} files")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
