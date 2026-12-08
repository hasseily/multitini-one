# Amiga hardfile writes

When you first write to an HDF, the ARM firmware creates a 66 KiB file next
to it. For `Workbench.hdf`, the file is `Workbench.hdf.amwal`. A single-sector
write goes straight to the journal. During a multi-sector ATA command the ARM
can request the next sector while it is collecting up to 64 sectors in RAM.
It reports final command success only after every sector is durable. A later
read sees the newest data, even before the ARM copies it into the HDF.

The journal holds 64 sectors. When the next write needs a slot, the ARM
copies the pending sectors to the HDF, groups consecutive sectors into a
single write, and syncs the HDF before reusing the slots. An ATA cache flush,
eject, or handoff to USB SD mode also writes out pending sectors.

**To copy an HDF to another card or go back to older firmware, first eject
the hardfile in Multitini and wait for success.** You can then copy the HDF
on its own. After an unexpected power loss, leave both files at their original
location on the same SD card. Mount the HDF writable with the updated
firmware so it can recover any acknowledged writes still in the journal.

## Copy measurements

During a large HDF-to-HDF copy on A946, the USB profiler counted 242 sectors
written in 28.76 seconds, about 4.2 KiB/s. The ARM spent 28.59 seconds in
ATA command handling and write journaling combined. SD reads took 10 ms and
FIFO transfers in both directions took 22 ms.

With the new firmware, a host test sent one 128-sector ATA write followed
by a flush. It counted 128 durable journal records and two 32 KiB writes to
the HDF, then checked every word in all 128 sectors. A separate restart test
recovered an acknowledged write from the journal before the HDF had been
updated.

On the board, the tester repeated the copy from the OutRun HDF to the
ClassicWB HDF using the A947 core at 85.125 MHz with 256 MiB Fast RAM.
The destination counter advanced from 11,532 to 23,004 sectors. The IDE
profiler independently counted 28,255 FIFO transfers including 16,783 read
sectors, giving the same 11,472 writes. The full 65.98-second capture
included the wait to start and the interval before the profiler was stopped.
It therefore gives a lower bound of 86.9 KiB/s for destination writes, or
20.7 times the 4.2 KiB/s observed in the A946 sample. These rates include
filesystem writes. Workbench file-payload throughput was not timed separately.

The A947 capture recorded 25.35 seconds in ATA handling and write journaling,
1.38 seconds reading the SD card, and 1.04 seconds in FIFO transfers.
The drive service reported no fault. Both the ARM firmware and the FPGA core
had changed between the two runs.

## SysInfo DH0 read speed

SysInfo 4.5b12 reported 1,913,459 bytes/s on A946 with 16 MiB Fast RAM
and 2,108,396 bytes/s on A947 with 256 MiB. Both ran at 85.125 MHz.
That is a 10.2% increase in sequential read throughput on DH0.

## Timing a write workload over USB

On ARM firmware A947P, start a capture with `:amigaideprof start` before
running the drive test. Use `:amigaideprof stop` after the test to print
the totals. Each stage reports elapsed time, call count and the longest
call. The counters cover both hardfiles.

| USB counter | Operation timed |
| --- | --- |
| `journal_append` | Encode and durably store one 1 KiB journal record for a 512-byte guest sector. |
| `HDF_checkpoint` | Apply pending sectors to the HDF, sync the image and publish the checkpoint header. |
| `checkpoint_image_write` | Write one contiguous run of pending sectors to the HDF. |
| `checkpoint_image_sync` | Sync the HDF after all runs have been written. |
| `checkpoint_header_sync` | Encode, write and sync the checkpoint header. |
| `journal_prepare` | Create the journal on first use or reopen and scan it after an uncertain I/O result. |
| `legacy_journal` | Service a hardfile write using the older per-sector journal. |
| `ATA_control` | Remaining ATA work, including command handling, polling and cache bookkeeping. |

`ATA_other` retains the combined total for comparisons with A947. It is
the sum of control, prepare, append, checkpoint and legacy journal time.
The three `checkpoint_*` entries give detail inside `HDF_checkpoint`.
Their maxima can come from different checkpoints. An empty flush counts
as ATA control work. Successful append bytes count journal record bytes,
while checkpoint bytes count guest data committed to the HDF.

### SysSpeed v2.6 on A947P

The board ran the A947 68040 core at 85.125 MHz with 256 MiB Fast RAM.
On the repeat DH0 drive test, ClassicWB sustained 261 KiB/s of writes
across a 40.8-second interval. The full capture also includes Workbench
startup activity, use of the Apps HDF, and idle time around the test.

| Measured stage | Calls | Total | Longest |
| --- | ---: | ---: | ---: |
| Journal append | 23,654 | 35.024 s | 148.823 ms |
| HDF checkpoint | 369 | 4.956 s | 313.523 ms |
| Remaining ATA control and polling | 9,542,667 polls | 3.297 s | 0.014 ms |

These three totals account for all 43.276 seconds in the previous
`ATA_other` counter. An append averaged 1.48 ms per guest sector and
accounted for 81% of that time. The longest single operation was a
checkpoint. Across all checkpoints, image writes took 2.766 seconds, image
syncs took 0.724 seconds and publishing checkpoint headers took 1.465 seconds.
The append timer covers record encoding, the journal write and its durability
sync together.

### Measuring an operation on A947D

Start a capture on the USB console with `:amigaideprof start`. Run the drive
test, then use `:amigaideprof stop` to print the report. The regular `s`
command can sample drive sector counters during the run. The profiler's
`status` command freezes the capture.

The report groups storage activity by journal preparation, append, image
write, image sync, checkpoint header and HDF read. Within each group, FatFs
seeks, reads, writes and syncs include the disk operations they trigger.
Disk writes in turn include the controller's DMA setup, command and transfer
waits. CMD13 status checks contain their own command timings. Compare sibling
stages or calculate a share of the parent. Adding all rows counts the same
time several times.

The latency histogram counts appends and checkpoints separately. The
`worst_append` and `worst_checkpoint` sections record the events that happened
during those particular operations, together with the drive, first HDF sector
and offset from capture start. Their event totals can be compared with the
elapsed time for that operation. The SD transfer-complete timer includes the
controller's wait for the card to release busy. Only the combined interval
is visible to the ARM. The card's internal flash operations are opaque.

### SysSpeed v2.6 on A947D

The same A947 FPGA core ran at 85.125 MHz with 256 MiB Fast RAM. The drive
counters and the ARM profiler both counted 23,656 guest sector writes. Of
these, 23,642 went to ClassicWB and 14 to Apps. Across 40.14 seconds of
sustained DH0 writes, the ClassicWB counter rose by 21,754 sectors, or
271 KiB/s. The full 168.61-second capture includes Workbench and idle time.
The Amiga reported ready with zero faults at the end.

| Timed operation | Calls | Total | Longest |
| --- | ---: | ---: | ---: |
| Journal append | 23,656 | 34.123 s | 181.069 ms |
| SD write transfer and busy wait inside append | 23,656 | 31.213 s | 180.946 ms |
| Payload and journal-record CRCs inside append | 70,968 | 2.201 s | 31 µs per CRC |
| FatFs data sync after the journal write | 23,656 | 0.032 s | 2 µs |
| HDF checkpoint | 369 | 4.403 s | 319.049 ms |
| ARM service of HDF reads | 2,912 | 4.180 s | 9.438 ms |
| FatFs seek inside those reads | 2,912 | 2.588 s | 7.324 ms |

Each 512-byte guest write triggered a separate 1 KiB journal write. The
controller's transfer-complete wait consumed 91.5% of append time, including
180.946 ms of the 181.069 ms worst append. Every journal write passed its
final card status check on the first attempt. Those checks took 111 ms total.
Of 23,656 appends, 22,556 took between 1 and 5 ms.

The slowest checkpoint wrote 64 separate HDF sectors and one journal header.
Its 65 FatFs seeks took 226.641 ms, the 65 writes took 88.450 ms and the two
full syncs took 3.827 ms. Across this checkpoint the driver issued 591
single-sector reads. The longest of those reads took 0.690 ms. Many small
reads accumulated during the checkpoint. The BSP built for this test has
FatFs fast seek disabled.

The 706 ATA write commands included 102 requesting at least 65 sectors.
These accounted for over 97% of the written sectors. Batching journal records
within a multi-sector command would reduce the number of SD transfer waits.
Any such design needs to distinguish an ATA request for the next sector from
final command success and preserve recovery of completed commands. A FatFs
cluster map for each fixed-size HDF would target the separate seek cost on
reads and scattered checkpoint writes. Neither change was in this diagnostic
build.

### A947B journal batching and HDF seeks

A group occupies consecutive slots in the existing journal. The ARM writes
the second through last records together and checks their durability. It
then writes and checks the first record. Each record carries the group size
and its position under the existing checksum. Recovery ignores orphaned
followers and replays complete groups. A reset during a long ATA command can
leave earlier complete groups on disk. A successful command has made every
group durable. Existing single-sector journals remain readable.

Mounting a fixed-size HDF builds a FatFs cluster map in RAM. The USB status
line reports the number of mapped extents for each mounted HDF. A file with
more than 2,048 extents uses ordinary FatFs seeks. Each HDF gets its own map
and mounting again rebuilds it after any external changes.

Host tests cut power during both writes and both durability barriers of a
group. They also interrupted a guest command, retried a failed group without
reading the FIFO twice, and rebooted after final success. The vendor FatFs
test covered fragmented FAT32 and exFAT files, a deliberately undersized map,
reverse-order reads and overwrites checked after closing and reopening.
