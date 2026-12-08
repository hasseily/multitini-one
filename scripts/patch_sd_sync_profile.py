# SPDX-License-Identifier: GPL-3.0-only
"""Apply the optional SmartPort timing probes to a generated CPU0 BSP."""
import argparse
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
STAMP = ".multitini-sd-sync-profile"
DESCRIPTION = "sd-sync-profile=2\n"
MARKER = "/* Multitini SD sync diagnostic v1 */"
DATA_STAMP = ".multitini-fatfs-data-sync"
DATA_DESCRIPTION = "fatfs-data-sync=1\n"


def hooks(component):
    platform = ROOT / "firmware/platform/xilinx"
    header = (platform / "sd_bsp_profile.h").read_text(encoding="utf-8")
    version = f"unsigned multitini_{component}_profile_abi(void) {{ return 1U; }}\n"
    return MARKER + "\n#define MT_SD_BSP_COMPONENT\n" + header + "\n" + version + """
extern void multitini_sd_profile_event(unsigned, unsigned, unsigned) __attribute__((weak));
static inline void mt_profile_event(unsigned event, unsigned begin, unsigned sectors)
{
    if (multitini_sd_profile_event)
        multitini_sd_profile_event(event, begin, sectors);
}
"""


def replace_unique(source, old, new):
    if source.count(old) != 1:
        raise ValueError(f"Expected one vendor patch anchor, found {source.count(old)}: {old[:90]}")
    return source.replace(old, new, 1)


def fatfs_edits():
    include = '#include <string.h>\n'
    helper = (ROOT / "firmware/platform/xilinx/sd_fatfs_profile.inc").read_text(encoding="utf-8")
    exfat = "mem_cpy(dp->dir, dirb, SZDIRE);\n\t\tdp->obj.fs->wflag = 1;"
    fat = "st_word(dir + DIR_LstAccDate, 0);\n\t\t\t\t\tfs->wflag = 1;"
    return [
        (include, include + "\n" + hooks("fatfs") + "\n" + helper + "\n"),
        ("if (disk_write(fs->pdrv, fs->win, fs->winsect, 1) == RES_OK)",
         "if (mt_profile_window_write(fs) == RES_OK)"),
        ("disk_ioctl(fs->pdrv, CTRL_SYNC, 0) != RES_OK", "mt_profile_ctrl_sync(fs->pdrv) != RES_OK"),
        (exfat, exfat + "\n\t\tmt_profile_directory_dirty(dp->obj.fs);"),
        (fat, fat + "\n\t\t\t\t\tmt_profile_directory_dirty(fs);")
    ]


def sdps_edits():
    # Leave command submission and its response outside the completion-poll
    # interval. Failed setup commands never reach this existing wait.
    include = '#include "xsdps_core.h"\n'
    edits = [(include, include + "\n" + hooks("sdps") + "\n")]
    for name in ("Read", "Write"):
        old = (f"Status = XSdPs_{name}(InstancePtr, Arg, BlkCnt, Buff);\n"
               "\tif (Status != XST_SUCCESS) {\n\t\tStatus = XST_FAILURE;\n\t\tgoto RETURN_PATH;\n\t}\n\n"
               "\t/* Check for transfer done */\n\tStatus = XSdps_CheckTransferDone(InstancePtr);")
        wait = "Status = XSdps_CheckTransferDone(InstancePtr);"
        event = f"MT_SD_BSP_{name.upper()}_WAIT"
        replacement = f"mt_profile_event({event}, 1, BlkCnt);\n\t{wait}\n\tmt_profile_event({event}, 0, BlkCnt);"
        edits.append((old, old.replace(wait, replacement)))
    return edits


def command_edits():
    include = '#include "xsdps_core.h"\n'
    prefix = ("if ((Cmd == CMD21) || (Cmd == CMD19)) {\n"
              "\t\tMask |= XSDPS_INTR_BRR_MASK;\n\t}\n\n\t")
    poll = ("Status = Xil_WaitForEvents(InstancePtr->Config.BaseAddress + XSDPS_NORM_INTR_STS_OFFSET,\n"
            "\t\t\t\t   Mask, Mask, Timeout, &StatusReg);")
    edits = [
        (include, include + "\n" + hooks("sdps_command") + "\n"),
        (prefix + poll, prefix + "mt_profile_event(MT_SD_BSP_COMMAND_WAIT, 1, BlkCnt);\n\t" + poll +
         "\n\tmt_profile_event(MT_SD_BSP_COMMAND_WAIT, 0, BlkCnt);")
    ]
    for call, event in (("XSdPs_SetupCmd(InstancePtr, Arg, BlkCnt)", "CMD_SETUP"),
                        ("XSdPs_SendCmd(InstancePtr, Cmd)", "CMD_SEND")):
        line = f"Status = {call};"
        edits.append((line, f"mt_profile_event(MT_SD_BSP_{event}, 1, BlkCnt);\n\t" + line +
                      f"\n\tmt_profile_event(MT_SD_BSP_{event}, 0, BlkCnt);"))
    return edits


def card_edits():
    include = '#include "xsdps_core.h"\n'
    edits = [(include, include + "\n" + hooks("sdps_dma") + "\n")]
    for direction in ("Read", "Write"):
        call = f"XSdPs_Setup{direction}Dma(InstancePtr, (u16)BlkCnt, (u16)InstancePtr->BlkSize, Buff);"
        edits.append((call, "mt_profile_event(MT_SD_BSP_DMA_SETUP, 1, BlkCnt);\n\t\t" + call +
                      "\n\t\tmt_profile_event(MT_SD_BSP_DMA_SETUP, 0, BlkCnt);"))
    return edits


def diskio_edits():
    include = '#include "diskio.h"'
    return [(include, include + "\n" + hooks("diskio"))]


def patched(source, edits):
    if MARKER in source:
        # Verify every complete replacement (including the canonical helper).
        # Reverse in patch order reversed so a second run proves all anchors
        # still match. Never silently layer a new patch on a partial one.
        for old, new in reversed(edits):
            source = replace_unique(source, new, old)
    for old, new in edits:
        source = replace_unique(source, old, new)
    return source


def apply(bsp):
    paths = [(bsp / "libsrc/xilffs/src/ff.c", fatfs_edits()),
             (bsp / "libsrc/sdps/src/xsdps.c", sdps_edits()),
             (bsp / "libsrc/sdps/src/xsdps_host.c", command_edits()),
             (bsp / "libsrc/sdps/src/xsdps_card.c", card_edits()),
             (bsp / "libsrc/xilffs/src/diskio.c", diskio_edits())]
    changes = []
    for path, edits in paths:
        source = path.read_text(encoding="utf-8")
        output = patched(source, edits)
        if source != output:
            changes.append((path, output))
    for path, output in changes:
        path.write_text(output, encoding="utf-8")


def data_sync_fatfs(source):
    # Install inside the writable FatFs implementation, after the internal
    # window and object-validation helpers. This works with or without probes.
    anchor = "FRESULT f_sync (\n"
    helper = (ROOT / "firmware/platform/xilinx/sd_fatfs_data_sync.inc").read_text(encoding="utf-8")
    body = helper + "\n" + anchor
    if "FRESULT mt_fatfs_sync_data(" in source:
        source = replace_unique(source, body, anchor)
    return replace_unique(source, anchor, body)


def apply_data_sync(bsp):
    from patch_sd_durable import patch_diskio

    src = bsp / "libsrc/xilffs/src"
    changes = []
    for name, transform in (("ff.c", data_sync_fatfs), ("diskio.c", patch_diskio)):
        path = src / name
        source = path.read_text(encoding="utf-8")
        output = transform(source)
        if source != output:
            changes.append((path, output))
    for path, output in changes:
        path.write_text(output, encoding="utf-8")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("bsp", type=Path)
    parser.add_argument("--data-sync", action="store_true",
                        help="also install the journal data barrier and SD write completion checks")
    args = parser.parse_args()
    apply(args.bsp)
    if args.data_sync:
        apply_data_sync(args.bsp)
