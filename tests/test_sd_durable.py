"""Exercise the CPU0 SD write verification with card/controller fault injection."""

from pathlib import Path
import argparse
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
from patch_sd_durable import patch_diskio


class TestDurablePatch(unittest.TestCase):
    def test_pinned_anchors_and_idempotence(self):
        source = """DSTATUS disk_initialize (
Status = XSdPs_CardInitialize(&SdInstance[pdrv]);
XSdPs_WritePolled(&SdInstance[pdrv], (u32)LocSector, count, buff)"""
        patched = patch_diskio(source)
        self.assertEqual(patched, patch_diskio(patched))
        with self.assertRaises(ValueError):
            patch_diskio(patched.replace("mt_sd_cache_verified[pdrv] = 0U;", ""))
        with self.assertRaises(ValueError):
            patch_diskio(source.replace("LocSector", "other"))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cc", default="cc")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as directory:
        scratch = Path(directory)
        (scratch / "xsdps_core.h").write_text("/* Driver fixture defines the required types. */\n")
        binary = scratch / "sd-durable-test.exe"
        subprocess.run([args.cc, "-std=c11", "-Wall", "-Wextra", "-Werror", "-I", str(scratch),
                        str(ROOT / "tests/fixtures/sd_durable_write.c"), "-o", str(binary)], check=True)
        subprocess.run([str(binary)], check=True)
    unittest.main(argv=[sys.argv[0]])
