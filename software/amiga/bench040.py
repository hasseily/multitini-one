"""Build a Workbench shell benchmark disk for the AP68040 board baseline.

SPDX-License-Identifier: GPL-3.0-only
"""
import argparse
from pathlib import Path
import struct

from adf import data_disk
from m68k import Assembler, hunk


COUNTERS = ("pclk", "retired_uops", "store_wb_wait", "dc2_mem_wait", "dc1_mem_hold",
            "ag_interlock", "issue_empty", "service", "clock_held", "fast_read_wait",
            "fast_write_wait", "chip_write_wait", "chip_read_wait", "store_queue_no_room",
            "store_fill_busy", "cpu_ddr_no_data")


def executable(profile=False):
    a = Assembler()
    i = a.ins
    i("save")
    i("move.l", "4.w", "a6")  # ExecBase
    i("lea", "dos(pc)", "a1")
    i("moveq", "#37", "d0")
    i("jsr", "-552(a6)")  # OpenLibrary
    i("move.l", "d0", "a5")
    i("tst.l", "d0")
    i("beq", "error")
    # Two distinct 64 KiB Fast RAM regions and one 64 KiB Chip RAM region.
    for size, flags, reg, failed in ((131072, 0x10005, "a4", "close"),
                                     (65536, 0x10003, "a3", "free_fast")):
        i("move.l", f"#{size}", "d0")
        i("move.l", f"#{flags}", "d1")  # MEMF_CLEAR | PUBLIC | FAST/CHIP
        i("jsr", "-198(a6)")  # AllocMem
        i("move.l", "d0", reg)
        i("tst.l", "d0")
        i("beq", failed)
    i("move.l", "a5", "a6")
    if profile:
        i("cmpi.w", "#$5741", "$de0f40.l")
        i("beq", "supported")
        i("lea", "unsupported(pc)", "a0")
        i("move.l", "a0", "d1")
        i("jsr", "-948(a6)")  # PutStr
        i("moveq", "#20", "d7")
        i("bra", "cleanup")
        a.label("supported")
    for phase, case in enumerate(("integer", "read", "copy", "chip")):
        i("bsr", "ticks")
        i("move.l", "d0", "d5")
        if profile:
            i("move.w", f"#${0xa400 + phase:x}", "$de0f40.l")
        # Run the tiny integer loop longer than the DOS 20 ms timer quantum.
        i("move.w", "#1023" if case == "integer" else "#63", "d7")
        a.label(case + "_pass")
        i("move.l", "a4", "a0")
        i("move.l", "a3", "a1")
        if case == "copy":
            i("move.l", "a4", "d0")
            i("addi.l", "#65536", "d0")
            i("move.l", "d0", "a1")
        i("move.w", "#2047", "d6")
        a.label(case + "_loop")
        for _ in range(8):
            if case == "integer":
                i("addq.l", "#1", "d3")
            elif case == "read":
                i("move.l", "(a0)+", "d3")
            else:
                i("move.l", "(a0)+", "(a1)+")
        i("dbra", "d6", case + "_loop")
        i("dbra", "d7", case + "_pass")
        if profile:
            i("move.w", "#$a4ff", "$de0f40.l")
        i("bsr", "ticks")
        i("sub.l", "d5", "d0")
        i("bpl", case + "_print")
        i("addi.l", "#4320000", "d0")  # DOS ticks per day
        a.label(case + "_print")
        i("move.l", "d0", "-(sp)")
        i("move.l", "sp", "d2")
        i("lea", case + "_msg(pc)", "a0")
        i("move.l", "a0", "d1")
        i("jsr", "-954(a6)")  # VPrintf
        i("addq.l", "#4", "sp")
        if profile:
            i("move.w", "#4095", "d6")
            a.label(case + "_freeze")
            i("move.w", "$de0f42.l", "d0")
            i("andi.w", f"#{1 << phase}", "d0")
            i("bne", case + "_frozen")
            i("dbra", "d6", case + "_freeze")
            i("moveq", "#20", "d7")
            i("bra", "cleanup")
            a.label(case + "_frozen")
            # VPrintf takes a contiguous argument array. Read each latched
            # register as two word cycles (the guest mailbox is 16 bits).
            for index in reversed(range(len(COUNTERS))):
                addr = 0xde0f80 + 4*index
                i("move.w", f"${addr+2:x}.l", "-(sp)")
                i("move.w", f"${addr:x}.l", "-(sp)")
            i("move.l", "sp", "d2")
            i("lea", "counters(pc)", "a0")
            i("move.l", "a0", "d1")
            i("jsr", "-954(a6)")
            i("lea", "64(a7)", "a7")
    i("moveq", "#0", "d7")
    a.label("cleanup")
    i("move.l", "4.w", "a6")
    i("move.l", "a3", "a1")
    i("move.l", "#65536", "d0")
    i("jsr", "-210(a6)")  # FreeMem
    i("bra", "release_fast")
    a.label("free_fast")
    i("moveq", "#20", "d7")
    a.label("release_fast")
    i("move.l", "a4", "a1")
    i("move.l", "#131072", "d0")
    i("jsr", "-210(a6)")
    i("bra", "release_dos")
    a.label("close")
    i("moveq", "#20", "d7")
    a.label("release_dos")
    i("move.l", "a5", "a1")
    i("jsr", "-414(a6)")  # CloseLibrary
    i("move.l", "d7", "d0")
    i("bra", "done")
    a.label("error")
    i("moveq", "#20", "d0")
    a.label("done")
    i("restore")
    i("rts")
    a.label("ticks")
    i("lea", "-12(a7)", "a7")
    i("move.l", "sp", "d1")
    i("jsr", "-192(a6)")  # DateStamp, minutes since midnight and ticks within minute
    i("move.l", "4(a7)", "d0")
    a.word(0xc0fc)  # MULU.W #3000,D0
    a.word(3000)
    i("add.l", "8(a7)", "d0")
    i("lea", "12(a7)", "a7")
    i("rts")
    a.label("dos")
    a.data(b"dos.library\0")
    if profile:
        a.label("unsupported")
        a.data(b"Bench040 needs the CPU wait profile core.\n\0")
        a.label("counters")
        a.data((" ".join(name + "=%ld" for name in COUNTERS) + "\n\0").encode("ascii"))
    for case, description in (("integer", "16777216 register adds"), ("read", "4 MiB Fast read"),
                              ("copy", "4 MiB Fast to Fast"), ("chip", "4 MiB Fast to Chip")):
        a.label(case + "_msg")
        a.data(f"{description}: %ld ticks (50 ticks/s)\n\0".encode("ascii"))
    return hunk(a.finish(), fast_memory=True)


def boot_disk(profile):
    # Original OFS boot block. Kickstart supplies DOS and the CLI. Ask Exec
    # for the resident's init function and return it to the boot loader.
    a = Assembler()
    a.ins("lea", "dos(pc)", "a1")
    a.ins("jsr", "-96(a6)")  # FindResident
    a.ins("tst.l", "d0")
    a.ins("beq", "missing")
    a.ins("move.l", "d0", "a0")
    a.ins("move.l", "22(a0)", "a0")
    a.ins("moveq", "#0", "d0")
    a.ins("rts")
    a.label("missing")
    a.ins("moveq", "#-1", "d0")
    a.ins("rts")
    a.label("dos")
    a.data(b"dos.library\0")
    files = {"Bench040": executable(profile), "S/Startup-Sequence": b"DF0:Bench040 >DF0:Results.txt\n"}
    image = bytearray(data_disk(files, volume="Bench040"))
    struct.pack_into(">I", image, 8, 880)
    code = a.finish()
    image[12:12+len(code)] = code
    total = sum(struct.unpack_from(">256I", image))
    while total >> 32:
        total = (total & 0xffffffff) + (total >> 32)
    struct.pack_into(">I", image, 4, total ^ 0xffffffff)
    return image


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("--profile", action="store_true", help="Collect FPGA wait counters for each loop")
    parser.add_argument("--boot", action="store_true", help="Boot from DF0 and write Results.txt on this disk")
    args = parser.parse_args()
    output = args.output
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_bytes(boot_disk(args.profile) if args.boot else
                       data_disk({"Bench040": executable(args.profile)}, volume="Bench040"))
