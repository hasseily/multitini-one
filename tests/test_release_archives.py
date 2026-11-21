# SPDX-License-Identifier: GPL-3.0-only
"""Public install ZIP and complete source/evidence companion integrity gates."""
from __future__ import annotations

import hashlib
import json
from pathlib import Path
import sys
import tempfile
import unittest
import warnings
import zipfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import release_archives as release


def sha(data):
    return hashlib.sha256(data).hexdigest()


class ReleaseArchiveTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.directory = self.root / "Multitini-084"
        self.directory.mkdir()
        firmware = b"exact selected firmware\0\xff"
        files = {
            "FIRMWARE-MULTITINI.BIN": firmware,
            "sd/FIRMWARE-MULTITINI.BIN": firmware,
            "sd/multitini/cores/c64/core.cfg": b"id=c64\nabi=0.28\n",
            "sd/multitini/cores/c64/c64-pal.bin": b"selected core image",
            "sd/multitini/cores/c64/roms/readme.txt": b"Supply your own system ROMs.\n",
            "sd/multitini/cores/c64/media/Directory with spaces/readme.txt": b"Nested SD content.\n",
            "README.txt": b"Install instructions and hardware limits.\n",
            "LICENSE": b"GPL-3.0-only\n",
            "licenses/files.csv": b"path,license\nfirmware/main.c,GPL-3.0-only\n",
            "provenance/sources.lock.json": b'{"core":"pinned-commit"}\n',
            "inputs/diagnostic.elf": b"audited CPU executable",
            "inputs/platform.xsa": b"audited platform",
            "evidence/supervisor/reports/timing_summary.rpt": b"retained timing signoff\n",
            "evidence/validation/results.json": b'{"status":"PASS","board_tested":false}\n',
        }
        for name, data in files.items():
            self.put(name, data)
        source = {"firmware/main.c": b"/* exact compiled source */\n", "LICENSE": files["LICENSE"]}
        with zipfile.ZipFile(self.directory / "source.zip", "w", zipfile.ZIP_DEFLATED) as archive:
            for name, data in source.items():
                archive.writestr(name, data)
        self.put("source-manifest.json", json.dumps({name: sha(data) for name, data in source.items()}).encode())
        records = {name: {"bytes": len(data), "sha256": sha(data)} for name, data in self.staged().items()}
        self.put("manifest.json", json.dumps({"files": records, "board_validation": False}).encode())
        self.put("SHA256SUMS.txt", "".join(
            f"{sha(data)}  {name}\n" for name, data in sorted(self.staged().items())).encode("ascii"))

    def put(self, name, data):
        path = self.directory / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)

    def staged(self):
        return {path.relative_to(self.directory).as_posix(): path.read_bytes()
                for path in self.directory.rglob("*") if path.is_file()}

    def checksummed(self, archive_path, checksum_path):
        checksum_path.write_text(f"{sha(archive_path.read_bytes())}  {archive_path.name}\n", encoding="ascii")

    def rewrite(self, archive_path, checksum_path, *, remove=None, change=None, add=None, duplicate=None):
        with zipfile.ZipFile(archive_path) as archive:
            files = {name: archive.read(name) for name in archive.namelist()}
        if remove is not None:
            del files[remove]
        files.update(change or {})
        files.update(add or {})
        with warnings.catch_warnings():
            warnings.simplefilter("ignore", UserWarning)
            with zipfile.ZipFile(archive_path, "w", zipfile.ZIP_DEFLATED) as archive:
                for name, data in files.items():
                    archive.writestr(name, data)
                if duplicate is not None:
                    archive.writestr(duplicate, files[duplicate])
        # Preserve a valid outer checksum so the inner membership/content gate
        # must reject the altered archive independently.
        self.checksummed(archive_path, checksum_path)

    def test_default_names_keep_install_and_source_downloads_separate(self):
        paths = release.plan_paths(self.directory)
        self.assertEqual(paths.primary, self.root / "Multitini-084.zip")
        self.assertEqual(paths.companion, self.root / "Multitini-084-sources-and-build-evidence.zip")
        self.assertEqual(paths.primary_checksum, self.root / "Multitini-084.zip.sha256")
        self.assertEqual(paths.companion_checksum,
                         self.root / "Multitini-084-sources-and-build-evidence.zip.sha256")
        self.assertEqual(set(self.root.iterdir()), {self.directory})

    def test_primary_contains_only_firmware_and_every_sd_file(self):
        expected = self.staged()
        audit = release.write_release_archives(self.directory)
        paths = release.plan_paths(self.directory)
        with zipfile.ZipFile(paths.primary) as archive:
            names = archive.namelist()
            install = {name: data for name, data in expected.items()
                       if name == "FIRMWARE-MULTITINI.BIN" or name.startswith("sd/")}
            self.assertEqual(set(names), set(install))
            self.assertEqual(len(names), len(install))
            self.assertTrue(all(not member.is_dir() for member in archive.infolist()))
            for name, data in install.items():
                self.assertEqual(archive.read(name), data)
        self.assertEqual(self.staged(), expected)
        self.assertEqual(audit["status"], "PASS")
        self.assertEqual(audit["primary"]["members"], len(install))

    def test_companion_preserves_complete_source_evidence_inputs_and_licenses(self):
        expected = self.staged()
        release.write_release_archives(self.directory)
        paths = release.plan_paths(self.directory)
        with zipfile.ZipFile(paths.companion) as archive:
            self.assertEqual(set(archive.namelist()), set(expected))
            for name, data in expected.items():
                self.assertEqual(archive.read(name), data)
        for name in ("source.zip", "source-manifest.json", "LICENSE", "licenses/files.csv",
                     "provenance/sources.lock.json", "inputs/diagnostic.elf", "inputs/platform.xsa",
                     "evidence/supervisor/reports/timing_summary.rpt", "manifest.json", "SHA256SUMS.txt"):
            self.assertIn(name, expected)

    def test_sidecars_name_and_hash_each_complete_archive(self):
        audit = release.write_release_archives(self.directory)
        paths = release.plan_paths(self.directory)
        for key, archive_path, checksum_path in (
                ("primary", paths.primary, paths.primary_checksum),
                ("companion", paths.companion, paths.companion_checksum)):
            data = archive_path.read_bytes()
            self.assertEqual(checksum_path.read_bytes(), f"{sha(data)}  {archive_path.name}\n".encode("ascii"))
            self.assertEqual(audit[key]["sha256"], sha(data))
            self.assertEqual(audit[key]["bytes"], len(data))
            self.assertEqual(audit[key]["path"], str(archive_path))
        self.assertEqual(release.verify_release_archives(self.directory), audit)

    def test_firmware_mismatch_is_rejected_before_creating_outputs(self):
        self.put("sd/FIRMWARE-MULTITINI.BIN", b"different SD firmware")
        with self.assertRaises(ValueError):
            release.write_release_archives(self.directory)
        self.assertEqual(set(self.root.iterdir()), {self.directory})

    def test_missing_required_stage_inputs_are_rejected(self):
        for name in ("FIRMWARE-MULTITINI.BIN", "sd/FIRMWARE-MULTITINI.BIN", "manifest.json", "source.zip"):
            with self.subTest(name=name):
                path = self.directory / name
                data = path.read_bytes()
                path.unlink()
                with self.assertRaises(ValueError):
                    release.write_release_archives(self.directory)
                self.assertEqual(set(self.root.iterdir()), {self.directory})
                path.write_bytes(data)

    def test_writer_does_not_overwrite_existing_release_assets(self):
        paths = release.plan_paths(self.directory)
        for path in (paths.primary, paths.companion, paths.primary_checksum, paths.companion_checksum):
            with self.subTest(path=path.name):
                path.write_bytes(b"existing published asset")
                with self.assertRaises(ValueError):
                    release.write_release_archives(self.directory)
                self.assertEqual(path.read_bytes(), b"existing published asset")
                self.assertEqual(set(self.root.iterdir()), {self.directory, path})
                path.unlink()

    def test_primary_rejects_missing_nested_sd_file_even_with_correct_sidecar(self):
        release.write_release_archives(self.directory)
        paths = release.plan_paths(self.directory)
        self.rewrite(paths.primary, paths.primary_checksum,
                     remove="sd/multitini/cores/c64/media/Directory with spaces/readme.txt")
        with self.assertRaises(ValueError):
            release.verify_release_archives(self.directory)

    def test_primary_rejects_noninstall_member_even_with_correct_sidecar(self):
        release.write_release_archives(self.directory)
        paths = release.plan_paths(self.directory)
        self.rewrite(paths.primary, paths.primary_checksum, add={"source.zip": b"unexpected source payload"})
        with self.assertRaises(ValueError):
            release.verify_release_archives(self.directory)

    def test_companion_rejects_missing_build_evidence_even_with_correct_sidecar(self):
        release.write_release_archives(self.directory)
        paths = release.plan_paths(self.directory)
        self.rewrite(paths.companion, paths.companion_checksum,
                     remove="evidence/supervisor/reports/timing_summary.rpt")
        with self.assertRaises(ValueError):
            release.verify_release_archives(self.directory)

    def test_companion_rejects_foreign_member_even_with_correct_sidecar(self):
        release.write_release_archives(self.directory)
        paths = release.plan_paths(self.directory)
        self.rewrite(paths.companion, paths.companion_checksum, add={"foreign-build.bit": b"unselected image"})
        with self.assertRaises(ValueError):
            release.verify_release_archives(self.directory)

    def test_changed_archive_payloads_are_rejected_after_outer_checksum_is_updated(self):
        release.write_release_archives(self.directory)
        paths = release.plan_paths(self.directory)
        cases = ((paths.primary, paths.primary_checksum, "sd/multitini/cores/c64/c64-pal.bin"),
                 (paths.companion, paths.companion_checksum, "source.zip"))
        for archive_path, checksum_path, member in cases:
            with self.subTest(member=member):
                original_archive, original_checksum = archive_path.read_bytes(), checksum_path.read_bytes()
                self.rewrite(archive_path, checksum_path, change={member: b"tampered bytes"})
                with self.assertRaises(ValueError):
                    release.verify_release_archives(self.directory)
                archive_path.write_bytes(original_archive)
                checksum_path.write_bytes(original_checksum)

    def test_duplicate_archive_members_are_rejected(self):
        release.write_release_archives(self.directory)
        paths = release.plan_paths(self.directory)
        for archive_path, checksum_path in ((paths.primary, paths.primary_checksum),
                                            (paths.companion, paths.companion_checksum)):
            with self.subTest(archive=archive_path.name):
                original_archive, original_checksum = archive_path.read_bytes(), checksum_path.read_bytes()
                self.rewrite(archive_path, checksum_path, duplicate="FIRMWARE-MULTITINI.BIN")
                with self.assertRaises(ValueError):
                    release.verify_release_archives(self.directory)
                archive_path.write_bytes(original_archive)
                checksum_path.write_bytes(original_checksum)

    def test_sidecars_reject_wrong_digest_or_archive_name(self):
        release.write_release_archives(self.directory)
        paths = release.plan_paths(self.directory)
        for archive_path, checksum_path in ((paths.primary, paths.primary_checksum),
                                            (paths.companion, paths.companion_checksum)):
            original = checksum_path.read_bytes()
            for value in (f"{'0' * 64}  {archive_path.name}\n",
                          f"{sha(archive_path.read_bytes())}  other-release.zip\n"):
                with self.subTest(sidecar=checksum_path.name, value=value):
                    checksum_path.write_text(value, encoding="ascii")
                    with self.assertRaises(ValueError):
                        release.verify_release_archives(self.directory)
                    checksum_path.write_bytes(original)

    def test_staged_file_changes_require_regenerating_the_release_archives(self):
        release.write_release_archives(self.directory)
        self.put("evidence/validation/results.json", b'{"status":"changed"}\n')
        with self.assertRaises(ValueError):
            release.verify_release_archives(self.directory)

    def test_invalid_zip_is_rejected_even_with_matching_outer_checksum(self):
        release.write_release_archives(self.directory)
        paths = release.plan_paths(self.directory)
        paths.primary.write_bytes(b"not a ZIP archive")
        self.checksummed(paths.primary, paths.primary_checksum)
        with self.assertRaises(ValueError):
            release.verify_release_archives(self.directory)

    def test_crc_corruption_is_rejected_even_with_matching_outer_checksum(self):
        release.write_release_archives(self.directory)
        paths = release.plan_paths(self.directory)
        with zipfile.ZipFile(paths.primary) as archive:
            files = {name: archive.read(name) for name in archive.namelist()}
        with zipfile.ZipFile(paths.primary, "w", zipfile.ZIP_STORED) as archive:
            for name, data in files.items():
                archive.writestr(name, data)
        with zipfile.ZipFile(paths.primary) as archive:
            member = archive.getinfo("FIRMWARE-MULTITINI.BIN")
            data_offset = member.header_offset + 30 + len(member.filename.encode("utf-8")) + len(member.extra)
        corrupted = bytearray(paths.primary.read_bytes())
        corrupted[data_offset] ^= 1
        paths.primary.write_bytes(corrupted)
        self.checksummed(paths.primary, paths.primary_checksum)
        with self.assertRaises(ValueError):
            release.verify_release_archives(self.directory)

    def test_missing_archive_or_checksum_is_rejected(self):
        release.write_release_archives(self.directory)
        paths = release.plan_paths(self.directory)
        for path in (paths.primary, paths.companion, paths.primary_checksum, paths.companion_checksum):
            with self.subTest(path=path.name):
                original = path.read_bytes()
                path.unlink()
                with self.assertRaises(ValueError):
                    release.verify_release_archives(self.directory)
                path.write_bytes(original)


if __name__ == "__main__":
    unittest.main()
