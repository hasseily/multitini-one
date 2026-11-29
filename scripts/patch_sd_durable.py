"""Add the SmartPort write verification to the CPU0 Xilinx disk driver."""

from pathlib import Path


def patch_diskio(source: str) -> str:
    include = (Path(__file__).resolve().parents[1] / "firmware/platform/xilinx/sd_durable_write.inc").read_text().strip()
    init = "DSTATUS disk_initialize ("
    card = "Status = XSdPs_CardInitialize(&SdInstance[pdrv]);"
    write = "XSdPs_WritePolled(&SdInstance[pdrv], (u32)LocSector, count, buff)"
    checked = "mt_sd_write_checked(pdrv, (u32)LocSector, count, buff)"
    replacements = (
        (init, include + "\n\n" + init),
        (card, "mt_sd_cache_verified[pdrv] = 0U;\n\t\t" + card),
        (write, checked),
    )
    if checked in source:
        if any(source.count(new) != 1 for _, new in replacements):
            raise ValueError("incomplete SmartPort SD durability patch")
        return source
    for old, new in replacements:
        if source.count(old) != 1 or new in source:
            raise ValueError(f"unexpected xilffs diskio.c at {old}")
        source = source.replace(old, new)
    return source
