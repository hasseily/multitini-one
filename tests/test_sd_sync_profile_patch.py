# SPDX-License-Identifier: GPL-3.0-only
"""Diagnostic BSP patch gates, including an optional real FatFs integration run."""
import argparse
import ast
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import patch_sd_sync_profile as patch


class PatchTest(unittest.TestCase):
    def test_exact_idempotent_transforms_reject_missing_or_stale_hooks(self):
        for edits in (patch.fatfs_edits(), patch.sdps_edits(), patch.command_edits(), patch.card_edits(), patch.diskio_edits()):
            # Minimal source containing just the matched vendor contexts. The
            # --bsp run below also checks against the actual generated sources.
            source = "\n".join(old for old, new in edits)
            result = patch.patched(source, edits)
            self.assertEqual(result, patch.patched(result, edits))
            with self.assertRaises(ValueError):
                patch.patched(source.replace(edits[-1][0], "unknown vendor context"), edits)
            with self.assertRaises(ValueError):
                patch.patched(result.replace("void mt_profile_event", "void stale_probe"), edits)

    def test_explicit_profile_selection_and_reused_bsp_validation(self):
        script = (ROOT / "scripts/create_vitis_workspace.py").read_text()
        funcs = ("require", "sd_sync_profile_requested", "validate_reused_sd_sync_profile")
        tree = ast.Module([n for n in ast.parse(script).body
                           if isinstance(n, ast.FunctionDef) and n.name in funcs], [])
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            env = {}
            ns = dict(ROOT=root, Path=Path, sd_sync_profile_patch=lambda: patch,
                      os=type("Environment", (), {"environ": env}))
            exec(compile(tree, "<Vitis profile selection>", "exec"), ns)
            self.assertFalse(ns["sd_sync_profile_requested"]())
            exported = root / "test.xpfm"
            with self.assertRaises(FileNotFoundError):
                ns["validate_reused_sd_sync_profile"](exported)
            (root / patch.DATA_STAMP).write_text("old")
            with self.assertRaises(RuntimeError):
                ns["validate_reused_sd_sync_profile"](exported)
            (root / patch.DATA_STAMP).write_text(patch.DATA_DESCRIPTION)
            ns["validate_reused_sd_sync_profile"](exported)
            env["MULTITINI_SD_SYNC_PROFILE"] = "1"
            self.assertTrue(ns["sd_sync_profile_requested"]())
            with self.assertRaises(FileNotFoundError):
                ns["validate_reused_sd_sync_profile"](exported)
            (root / patch.STAMP).write_text("old")
            with self.assertRaises(RuntimeError):
                ns["validate_reused_sd_sync_profile"](exported)
            (root / patch.STAMP).write_text(patch.DESCRIPTION)
            ns["validate_reused_sd_sync_profile"](exported)
            env["MULTITINI_SD_SYNC_PROFILE"] = "0"
            with self.assertRaisesRegex(RuntimeError, "without SD profiling"):
                ns["validate_reused_sd_sync_profile"](exported)
            env["MULTITINI_SD_SYNC_PROFILE"] = "yes"
            with self.assertRaises(ValueError):
                ns["sd_sync_profile_requested"]()

    def test_data_only_patch_is_idempotent_and_rejects_partial_patches(self):
        source = "FRESULT f_sync (\n"
        transformed = patch.data_sync_fatfs(source)
        self.assertEqual(transformed, patch.data_sync_fatfs(transformed))
        with self.assertRaises(ValueError):
            patch.data_sync_fatfs(transformed.replace("if (fp->err)", "if (0)"))
        with self.assertRaises(ValueError):
            patch.data_sync_fatfs("missing anchor")


def vendor_gate(bsp, compiler):
    xilffs = bsp / "libsrc/xilffs/src"
    platform = ROOT / "firmware/platform/xilinx"
    with tempfile.TemporaryDirectory() as temp:
        out = Path(temp)
        ff = out / "libsrc/xilffs/src/ff.c"
        sdps = out / "libsrc/sdps/src"
        ff.parent.mkdir(parents=True)
        sdps.mkdir(parents=True)
        shutil.copyfile(xilffs / "ff.c", ff)
        shutil.copyfile(xilffs / "diskio.c", ff.parent / "diskio.c")
        for name in ("xsdps.c", "xsdps_host.c", "xsdps_card.c"):
            shutil.copyfile(bsp / "libsrc/sdps/src" / name, sdps / name)
        # Use the BSP's actual production FatFs configuration and headers.
        for name in ("ff.h", "ffconf.h", "xilffs.h", "xilffs_config.h", "diskio.h"):
            shutil.copyfile(bsp / "include" / name, out / name)
        for name, value in {
            "xparameters.h": "#define XPAR_XSDPS_0_BASEADDR 1U",
            "xil_types.h": "#include <stdint.h>\ntypedef uint8_t u8; typedef uint16_t u16; "
                           "typedef uint32_t u32; typedef uint64_t u64;",
            "xil_cache.h": "#include <stdint.h>\n#define INTPTR intptr_t\n"
                           "#define Xil_DCacheFlushRange(p,n) ((void)(p),(void)(n))",
            "xil_util.h": "#define INLINE inline\n#define XIL_BUILD_VERSION(a,b) (((a)<<16)|(b))",
            "xil_printf.h": "", "xil_io.h": "", "xstatus.h": ""
        }.items():
            (out / name).write_text(value + "\n")
        outputs = []
        for enabled, data_sync in ((0, 0), (0, 1), (1, 1)):
            if enabled:
                patch.apply(out)
                patch.apply(out)
            if data_sync:
                patch.apply_data_sync(out)
                patch.apply_data_sync(out)
            exe = out / ("profile.exe" if os.name == "nt" else "profile")
            subprocess.run([compiler, "-std=c11", "-O2", "-DSDT", f"-DINSTRUMENTED={enabled}",
                            f"-DDATA_SYNC={data_sync}",
                            "-I"+str(out), "-I"+str(platform), str(ff),
                            str(xilffs / "ffunicode.c"), str(xilffs / "ffsystem.c"),
                            str(ROOT / "tests/fixtures/sd_sync_profile.c"), "-o", str(exe)], check=True)
            output = subprocess.check_output([str(exe)], text=True)
            print(f"profile={enabled} data_sync={data_sync}", output.strip(), flush=True)
            if data_sync:
                print("FAT32 and exFAT data-only: zero directory writes, checked device barrier, "
                      "buffer write and barrier failure/retry, power-loss remount verified", flush=True)
            outputs.append(output)
        if len(set(outputs)) != 1:
            raise RuntimeError("Filesystem transaction counts changed")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bsp", type=Path, help="also exercise the production CPU0 BSP FatFs")
    parser.add_argument("--cc", default="gcc")
    args = parser.parse_args()
    suite = unittest.defaultTestLoader.loadTestsFromTestCase(PatchTest)
    if not unittest.TextTestRunner().run(suite).wasSuccessful():
        sys.exit(1)
    if args.bsp:
        vendor_gate(args.bsp.resolve(), args.cc)
