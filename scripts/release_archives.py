#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Write the installer and source/evidence archives from an audited stage.

The staged directory remains complete. The primary download contains only
the named firmware and SD tree. Its companion retains every staged file.
"""
from __future__ import annotations

import argparse
from dataclasses import dataclass
import hashlib
import json
from pathlib import Path, PurePosixPath
import stat
import sys
import zipfile


FIRMWARE_NAME = "FIRMWARE-MULTITINI.BIN"
SD_FIRMWARE_NAME = "sd/" + FIRMWARE_NAME
_BLOCK_BYTES = 1024 * 1024


@dataclass(frozen=True)
class ReleaseArchivePaths:
    primary: Path
    companion: Path
    primary_checksum: Path
    companion_checksum: Path


def _is_link(path: Path) -> bool:
    return path.is_symlink() or (hasattr(path, "is_junction") and path.is_junction())


def _directory(directory, *, require_exists: bool) -> Path:
    path = Path(directory).expanduser().absolute()
    for component in (path, *path.parents):
        if _is_link(component):
            raise ValueError("Release paths must not contain links: " + str(component))
    path = path.resolve()
    if not path.name:
        raise ValueError("Release directory must have a name")
    if require_exists and not path.is_dir():
        raise ValueError("Missing release directory: " + str(path))
    return path


def plan_paths(directory) -> ReleaseArchivePaths:
    """Return absolute sibling archive/sidecar paths without creating files."""
    directory = _directory(directory, require_exists=False)
    primary = Path(str(directory) + ".zip")
    companion = directory.with_name(directory.name + "-sources-and-build-evidence.zip")
    _safe_name(primary.name)
    _safe_name(companion.name)
    return ReleaseArchivePaths(primary, companion, Path(str(primary) + ".sha256"),
                               Path(str(companion) + ".sha256"))


def _safe_name(name: str) -> None:
    path = PurePosixPath(name)
    if (not name or "\\" in name or ":" in name or path.is_absolute() or
            name != path.as_posix() or any(part in {"", ".", ".."} for part in path.parts) or
            any(ord(char) < 32 or ord(char) == 127 for char in name)):
        raise ValueError("Unsafe release member: " + repr(name))
    devices = {"CON", "PRN", "AUX", "NUL"} | {
        prefix + str(index) for prefix in ("COM", "LPT") for index in range(1, 10)}
    for part in path.parts:
        if part.rstrip(" .") != part or part.split(".", 1)[0].upper() in devices:
            raise ValueError("Unsafe release member: " + repr(name))


def _regular_file(path: Path) -> None:
    if _is_link(path) or not stat.S_ISREG(path.lstat().st_mode):
        raise ValueError("Release input must be a regular file: " + str(path))


def _digest_stream(stream) -> tuple[int, str]:
    digest, count = hashlib.sha256(), 0
    while chunk := stream.read(_BLOCK_BYTES):
        count += len(chunk)
        digest.update(chunk)
    return count, digest.hexdigest()


def _describe(path: Path) -> dict:
    _regular_file(path)
    with path.open("rb") as stream:
        count, digest = _digest_stream(stream)
    return {"bytes": count, "sha256": digest}


def _snapshot(directory: Path, paths: ReleaseArchivePaths) -> dict:
    for required in ("manifest.json", "source-manifest.json", "source.zip", "SHA256SUMS.txt",
                     FIRMWARE_NAME, SD_FIRMWARE_NAME):
        path = directory / required
        if not path.is_file():
            raise ValueError("Missing staged release input: " + required)
        _regular_file(path)
    if not (directory / "sd").is_dir() or _is_link(directory / "sd"):
        raise ValueError("Missing regular SD directory")
    output_names = {paths.primary.name, paths.companion.name,
                    paths.primary_checksum.name, paths.companion_checksum.name}
    files, normalized = {}, set()
    for path in sorted(directory.rglob("*")):
        if _is_link(path):
            raise ValueError("Release stage contains a link: " + str(path))
        mode = path.lstat().st_mode
        if stat.S_ISDIR(mode):
            continue
        _regular_file(path)
        if not path.resolve().is_relative_to(directory):
            raise ValueError("Release input escapes the stage: " + str(path))
        name = path.relative_to(directory).as_posix()
        _safe_name(name)
        if path.name in output_names:
            raise ValueError("Release archive/sidecar was placed inside the stage: " + name)
        if name.casefold() in normalized:
            raise ValueError("Release member names collide: " + name)
        normalized.add(name.casefold())
        files[name] = _describe(path)
    if files[FIRMWARE_NAME] != files[SD_FIRMWARE_NAME]:
        raise ValueError("Root and SD firmware copies differ")
    return files


def _primary_files(files: dict) -> dict:
    return {name: record for name, record in files.items()
            if name == FIRMWARE_NAME or name.startswith("sd/")}


def _verify_zip(path: Path, expected: dict) -> dict:
    _regular_file(path)
    with zipfile.ZipFile(path) as archive:
        entries = archive.infolist()
        names = [entry.filename for entry in entries]
        if len(names) != len(set(names)) or set(names) != set(expected):
            raise ValueError("Release ZIP membership differs: " + str(path))
        for entry in entries:
            _safe_name(entry.filename)
            kind = stat.S_IFMT(entry.external_attr >> 16)
            if (entry.orig_filename != entry.filename or entry.is_dir() or
                    entry.external_attr & 0x10 or kind not in (0, stat.S_IFREG)):
                raise ValueError("Release ZIP member is not a regular file: " + entry.filename)
            # Reading to EOF also verifies each member's CRC32.
            with archive.open(entry) as stream:
                count, digest = _digest_stream(stream)
            if {"bytes": count, "sha256": digest} != expected[entry.filename]:
                raise ValueError("Release ZIP member differs: " + entry.filename)
    return {"path": str(path), **_describe(path), "members": len(expected)}


def _checksum_bytes(archive: Path, record: dict) -> bytes:
    return (record["sha256"] + "  " + archive.name + "\n").encode("utf-8")


def _verify(directory) -> dict:
    directory = _directory(directory, require_exists=True)
    paths = plan_paths(directory)
    files = _snapshot(directory, paths)
    primary = _verify_zip(paths.primary, _primary_files(files))
    companion = _verify_zip(paths.companion, files)
    for sidecar, archive, record in ((paths.primary_checksum, paths.primary, primary),
                                     (paths.companion_checksum, paths.companion, companion)):
        _regular_file(sidecar)
        if sidecar.read_bytes() != _checksum_bytes(archive, record):
            raise ValueError("Release checksum sidecar differs: " + str(sidecar))
    return {"status": "PASS", "primary": primary, "companion": companion,
            "primary_checksum": str(paths.primary_checksum),
            "companion_checksum": str(paths.companion_checksum)}


def verify_release_archives(directory) -> dict:
    """Audit both archives and SHA256 sidecars against the complete stage.

    Invalid stage inputs, ZIPs and checksum sidecars raise ``ValueError``.
    """
    try:
        return _verify(directory)
    except (OSError, zipfile.BadZipFile, RuntimeError, NotImplementedError) as error:
        raise ValueError("Cannot verify release archives: " + str(error)) from error


def write_release_archives(directory) -> dict:
    """Create both ZIPs and sidecars, then return their verified audit.

    Existing outputs are never overwritten. If writing or verification fails,
    remove only files created by this call and leave the stage unchanged.
    """
    created, completed = [], False
    try:
        directory = _directory(directory, require_exists=True)
        paths = plan_paths(directory)
        outputs = (paths.primary, paths.companion, paths.primary_checksum, paths.companion_checksum)
        if any(path.exists() or _is_link(path) for path in outputs):
            raise ValueError("Release archive or checksum output already exists")
        files = _snapshot(directory, paths)
        for path, selected, sidecar in ((paths.primary, _primary_files(files), paths.primary_checksum),
                                        (paths.companion, files, paths.companion_checksum)):
            with path.open("xb") as stream:
                created.append(path)
                with zipfile.ZipFile(stream, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as archive:
                    for name in sorted(selected):
                        archive.write(directory / name, name)
            record = _verify_zip(path, selected)
            with sidecar.open("xb") as stream:
                created.append(sidecar)
                stream.write(_checksum_bytes(path, record))
        result = verify_release_archives(directory)
        completed = True
        return result
    except (OSError, zipfile.BadZipFile, RuntimeError, NotImplementedError) as error:
        raise ValueError("Cannot write release archives: " + str(error)) from error
    finally:
        # A successful return has all four outputs. Any failed call owns only
        # the paths recorded after exclusive creation above.
        if created and not completed:
            for path in reversed(created):
                path.unlink(missing_ok=True)


def main(argv=None) -> int:
    """Finalize an audited release stage, or verify its existing downloads."""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, help="Complete audited release staging directory")
    parser.add_argument("--check-only", action="store_true", help="Verify existing archives and sidecars")
    args = parser.parse_args(argv)
    try:
        result = verify_release_archives(args.directory) if args.check_only else write_release_archives(args.directory)
    except ValueError as error:
        print(json.dumps({"status": "FAIL", "error": str(error)}), file=sys.stderr)
        return 1
    print(json.dumps(result, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
