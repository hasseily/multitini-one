# Apple IIgs SmartPort

M0.6.0 adds eight virtual SmartPort disk drives in slot 7. The slot ROM
provides the ProDOS entry point and standard and extended IIgs SmartPort
calls. Existing 3.5-inch and 5.25-inch floppy emulation remains separate.

## Storage and compatibility

The eight disk units have stable numbers 1 through 8. An empty drive remains
a device with no media; it does not renumber the later drives. Controller
status reports eight devices. Each drive reports its own capacity, online
state and write protection through status and the device information block.
The controller stays visible with all eight drives empty whenever the IIgs
maps slot 7 to the card. Empty drives report zero capacity and return
`$2F` (offline) for block transfers.

Disk images use 512-byte blocks. Raw HDV and ProDOS-order PO images and
ProDOS-order 2MG containers are supported. SmartPort addressing does not
change the limits of the filesystem inside an image. In particular, a larger
virtual device does not enlarge a ProDOS volume.

Standard calls use a bank-zero parameter list and buffer and a 24-bit block
number. Extended calls use four-byte parameter/buffer pointers and a 32-bit
block number; the memory address must fit the IIgs 24-bit address space.
Both call forms follow Apple's emulation-mode convention: E=1, direct page
zero and data bank zero. Native GS software switches to this convention
before calling the slot firmware. The inline parameter-pointer size is two
bytes for standard calls and four bytes for extended calls.
Standard block buffers must fit wholly within bank zero. Extended buffers
may cross banks, but must fit wholly within the 24-bit address space.
Calls use at most 35 stack bytes, including the caller's JSR and helper frames.

ReadBlock and WriteBlock transfer one block through the existing fast DMA
engine. Status returns controller/device status or the device information
block. Init and Control reset are supported. Format validates mounted,
writable media and returns success for the already formatted block store;
it does not erase the image or create a filesystem. Unsupported character
device commands and device-specific control/status codes return an error.

The Multitini media menu mounts the eight hard disks. Old saved settings
retain their two hard disks, both floppy drives and CPU/mouse options when
upgraded. The new firmware writes the expanded settings format after saving.
Keep ROMs in `apple-iigs/roms` and media in `apple-iigs/media` under the core
directory. The generated `hdd.rom` is part of the matching package.

## Appletini detection and floppy boot

With slot 7 mapped to the card, both detection methods work without an HDD.

- For the read-only probe, compare offsets `$01 $03 $05 $07 $0B $0C $FE`
  in the `$C700` page against `$20 $00 $03 $00 $23 $C7 $D7`. On a match,
  read `$C7B8`. ONE returns `$10`, ONE+ returns `$11` and zero means unknown.
  The ARM loader reads the board ID it sampled at startup and sets this byte
  in the RAM copy of a slot ROM marked `MTSPID01` at `$C7B0`. The SD file
  stays unchanged.
- For the Total Replay probe, use SmartPort STATUS on unit 0 with selector
  `$03` (GETDIB). The standard and extended calls return 29 bytes. The first
  eight match controller STATUS, including the eight stable virtual units.
  Byte 8 gives the name length (12). Bytes 9–24 contain `Appletini SP`
  padded with spaces. The last four bytes give the controller type, subtype
  and interface version (`00 00 01 00`). Unit 1–8 names remain `Multitini HDD`.

The boot entry checks the mounted count in bits 7–4 of `$C0FF` before
starting a block read. With no HDD, it skips the C800 call and disk DMA.
During a slot scan, the pointer at `$00/$01` still holds `$C700`. A jump
to SLOOP at `$FABA` lets the IIgs decrement the slot and continue the scan.
A failed drive 1 read takes the same path. If the pointer does not identify
a scan of slot 7, the ROM returns to BASIC at `$E000`.

Install the matching IIgs FPGA image, ARM firmware and `roms/hdd.rom`
together. The FPGA exposes the empty controller, the ARM supplies the board
ID and the slot ROM handles detection and boot.

## Implementation

The card occupies C700-C7FF and claims its C800-CFFF expansion ROM through
the IIgs slot-ROM selection rules. Accessing CFFF releases that ownership.
The source-built ROM contains a 256-byte slot page followed by a 2 KiB
expansion ROM. It is loaded with IIgs stream kind 0x49; an older FPGA image
cannot accept this stream and must be updated with the firmware.

The [hardware-reference MMU audit](APPLE_IIGS_MMU_AUDIT.md) adds internal C800
ownership. Its matching `hdd.rom` releases that latch through CFFF in C7
before entering expansion ROM, preserving the published C70A/C70D/C757
entries and caller registers. Install the rebuilt slot ROM with the corrected
IIgs FPGA: the previous slot ROM can fail after the system boot scan selects
internal C800. This change does not inherently require an ARM rebuild.

### IRQ-safe expansion-ROM calls

The slot ROM records `$C7` in `MSLOT` (`$0007F8`) before entering C800. It
keeps IRQs masked throughout C800 execution and restores the caller's I flag
in the C7 slot page. Boot setup and its continuation also execute in C7.
The ROM remains 2,304 bytes; C70A, C70D and C757 retain their published entries.
The earlier IRQ fix changed only the slot ROM.

The previous ROM could lose C800 ownership if an IRQ restored another slot
during its entry or return. A GS/OS-style call reproducer loses the mapping
with initial MSLOT values `$00` and `$C3`, while `$C7` is a passing control.
The corrected ROM passes all six entry/return cases, the existing 171 ROM
cases, and all 19 production-adapter groups. The same regression rejects the
previous ROM. The maximum measured stack use remains 35 bytes.

The reported ROM01 hardware BRK at `00:3DFB` has a pending return to the
GS/OS SmartPort continuation. Its relationship to this reproduced defect
still requires a hardware retest; the full baseline ROM01 simulation reached
Finder. ROM01 and ROM03 use the same C800-restoration sequence, so ROM03 or
accelerated boot success does not isolate the cause by itself. Monitor input
can alter live MSLOT, and later interrupts can overwrite its saved copy.

Apple assigns MSLOT maintenance to the peripheral card in the Firmware
Reference, chapter 8, page 182, "Restoring the original environment":
[Apple IIgs Firmware Reference](https://manuals.plus/m/270296c2f198557cb885e31b31dd2b06504e099af985e68f26b5fe3c70953a01).

Media kind 0x43 carries a 32-bit block count in the existing media-size
argument. This preserves the common shell ABI and avoids changing the other
cores. Wire slots 0 and 1 retain the original HDDs; slots 2 and 3 remain
floppies and slot 4 remains PRAM. The six added HDDs use slots 5 through 10.

The DMA engine retains the accelerated memory path and cache invalidation.
Disk data does not pass through a byte-at-a-time SmartPort software FIFO.
Banked transfers, completion errors and resets must preserve the CPU and
posted-write ordering. ARM retains write journals and the existing paced USB
service callback.

## Reusable SmartPort write journal (GS921J)

The first write to a raw HDV, ProDOS-order PO or sector-aligned SmartPort
2MG creates a 66 KiB `.gswal` beside the image. Allow room for this file.
The ARM initializes the file once and reuses 64 record slots. It returns
SmartPort write success after syncing the complete record. Reads of a
pending block return its most recent acknowledged contents.

When all 64 slots are in use, the next write checkpoints the pending blocks.
The ARM writes the blocks into the image in order, syncs the image, then
syncs an alternate checkpoint header before reusing any slot. Eject, core
switch and USB handoff also drain writes and checkpoint the image. Ordinary
2MGs with a 64-byte header retain their existing sector journal. Floppy
writes retain their existing sector and track recovery paths.

After a power interruption, keep the image and its sidecar together at the
same location on the same SD card. Mount the image writable in GS921J to
replay it. Each record has a sequence number and checksums for both halves
and the complete payload. Recovery validates the backing allocation, path,
size and data offset before applying records. A write still in flight at
power loss can appear on reboot if the complete record reached the card.
Recovery assumes the FAT or exFAT volume remains readable and the SD card
preserves data through a successful sync.

**Before copying the image to another card or starting older firmware, eject
the hard disk in the GS921J Multitini menu and wait for success.** The image
then contains all acknowledged blocks and can be copied on its own. A dirty
image needs its original sidecar. Leave it in place when recovering.

### Data-only sync for journal records (GS923DS)

GS923DS writes the existing 1 KiB checksummed record into its assigned slot
in the published, fixed-size `.gswal`. The ARM flushes any buffered file data
and checks device completion before reporting success to SmartPort. Ordinary
record writes can therefore finish without rewriting the SD filesystem's
directory sector. The next full sync publishes the journal's modification
time. The file format is compatible with GS921J and GS922IO.

Journal creation and publication use full filesystem syncs. At each checkpoint
the firmware makes the image durable, then makes the alternate checkpoint
header durable, before recycling any records. A failed record write or barrier
returns an error to the guest and requires the journal to be checked again.
Recovery assumes a readable filesystem and a card that honors completed writes.

On the first protected write after SD initialization, the driver checks the
card's volatile write-cache capability. For a cache-capable card it reads the
actual enable bit. An enabled cache or an inconclusive check returns a write
error before sending journal data. For each protected physical write, the
driver waits for transfer completion, checks the write and any automatic stop
response, then asks the card for its final programming status with CMD13.

## Measuring BenchmarkeD writes

On the Appletini ONE, BenchmarkeD on Hard disk 2 reported 256 KB/s for
512K, 204 KB/s for both 1M and 2M, and 186 KB/s for 4M with GS923DS.

Starting with GS924, the default firmware builds the data-only journal sync
and card completion checks with the SmartPort profiler compiled out. For
a diagnostic build, set `MULTITINI_SD_SYNC_PROFILE=1` when generating the
Vitis platform and building the firmware. A reused platform must match the
selected profiling mode. Diagnostic firmware provides the `:gswrite` command
and timing counters described below.

GS920IO, GS921J, GS922IO and `M0.9.0-devGS923DS` (build `4D00A923`)
use the GS919 FPGA and the same capture commands. Mount the
writable benchmark volume as Hard disk 2, open BenchmarkeD from that volume,
and leave it at the test selection screen.
On the PC, open the ARM UART at 921600 baud, 8N1, or use the Python helper
from the repository root with pyserial installed.

1. Send `:gswrite start 2` just before pressing **1** for the file write test.
   Starting a capture resets the counters. Omit the unit to measure all hard disks.
2. After the result appears, send `:gswrite stop`. Use `:gswrite status`
   to read the counters and continue collecting.
3. Keep the reported throughput, file size, and the serial report together.
   The HDD write count includes ProDOS filesystem bookkeeping on the selected
   volume. BenchmarkeD also measures guest work between sector requests.

The PC helper displays total milliseconds, mean milliseconds per call and
the percentage of measured ARM write-service time for each phase. It saves
the original report under `build/gswrite-reports/`. Substitute your ARM
console port for COM13.

```powershell
python scripts/iigs_write_profile.py start --port COM13 --unit 2
python scripts/iigs_write_profile.py stop --port COM13
```

With GS921J, `journal_write` and `journal_sync` include record appends and
checkpoint headers. First-use preallocation and verification also appear in
the journal buckets if they occur during a capture. Normal record appends
have zero temporary-file writes and deletions. Compare `image_sync` calls
as well as time per successful block. A partly filled batch at the end of
the test checkpoints on eject or when later writes fill the journal. The
capture measures checkpoints performed inside selected SmartPort writes.
For the GS920IO baseline the two temporary-file phases and both deletions
occurred once per successful block.
`completion` measures the initial completion submission. `other_service`
is the remaining time inside selected writes. Time spent between those
writes, including reads and the wait for user input, appears separately
in the raw report as `outside_service_ticks`.

GS922IO also reports where time goes inside `f_sync`. For the reusable
journal, read the **Inside journal_sync** table. It includes record and
checkpoint-header syncs. **Inside image_sync** covers the disk image.
GS923DS counts data-only syncs in the same journal bucket. On an existing
journal, ordinary writes should add one device sync and zero directory writes.
Checkpoint headers and provisioning can still produce directory writes.
For a comparable 512K capture, stop BenchmarkeD with Ctrl-C as soon as the
512K result appears. Record its displayed speed and stop the profiler.

- **Directory writes** counts physical writes of the FatFs window containing
  updated directory entries. On exFAT the entry set can span multiple sectors.
  **Total ms** includes the SD controller wait on those operations.
- The report times the Xilinx driver's command-response poll and subsequent
  transfer-completion poll separately for each I/O category. Write completion
  includes release of the card's busy signal. The latter counter also includes
  any remaining data transfer and polling overhead. A request that fails at
  the command stage can have a command wait and zero transfer waits. DMA
  setup and the controller's pre-command bus-availability check remain in
  the surrounding I/O time. These measurements describe the SD interface.
- **Other writes**, **Disk reads** and **CTRL_SYNC** account for the remaining
  disk requests inside the measured sync. Sector counts are requested sectors,
  including requests that fail. CTRL_SYNC is a control operation with zero
  sectors.

The **Exclusive share of f_sync** table counts the waits once and shows the
remaining directory-write, other I/O and FatFs time. Use the per-sync means
to compare with GS921J's measured 1.39 ms per journal sync call on Hard disk
2. The original 1.41 ms per guest block also includes checkpoint-header syncs.

## Validation and hardware test

Use `scripts/test_apple_iigs_boot.py` with `--require-scan`, a private
`--rom-source` directory containing the rebuilt `hdd.rom`, and a matching
`--raw-floppy` and `--floppy-woz` pair. Run both `--rom 1` and `--rom 3`
with each disk size. The runner maps 140 KiB to the 5.25-inch drive and
800 KiB to the 3.5-inch drive. Use `--max-primary-ticks 440000000` to
allow for motor startup and seeks. Each run needs its own `--build-dir`.

The test checks the empty controller read, scan handoff, native floppy
entry, IWM activity and execution of the disk's first opcode at `$0801`.
It runs five million more primary clocks after that fetch within the
given budget. The adapter test runs the discovery calls at stock and
maximum speed. These tests do not establish physical board behavior.

With fresh PRAM and ZipGS speed 7, both ROM 01 and ROM 03 reached
`$0801` from a 5.25-inch ProDOS 2.4.3 disk and a 3.5-inch Xmas Demo 1990
disk. Each run mounted just one floppy and left all eight HDD units empty.
Both 3.5-inch runs matched all 512 boot block bytes in RAM. Both 5.25-inch
runs matched the first sector except for `$0800`, where the boot code at
`$0823` stores `$03`. Both ROMs also reached `$0801` from a mounted HDD
in separate runs.

The M0.6.0 source passes 93 host tests, 171 production-CPU ROM cases,
six controller groups, 19 full-adapter groups, and cache/loader/DDR tests.
ROM cases include 51 DMA initiations and a measured 35-byte maximum stack.
Coverage includes all eight units, unmounted gaps, invalid calls, bank and
address-limit crossings, high block numbers, write protection, failed I/O,
and reset/eject during transfers. The Clang run passes 87 tests with the common
and supervisor-settings host libraries instrumented by ASan/UBSan.

The owner's System 6.0.1 HDD image also passes a 180-million-tick simulation
at Stock and 57 MHz using the final ROM and adapter: 222 and 1,756 disk
requests complete respectively, with disk boot and native IRQ dispatch in
both runs. These bounded simulations establish storage/bootstrap progress;
they do not establish a usable Finder desktop or board performance.
Exact inputs and results are in the package's validation evidence.

The same release restores the native IIgs border around SHR. NTSC/PAL VGC
simulations preserve every active pixel in 320, 640 and fill modes. The full
724x496 frame passes the DDR effects oracle in 658,398 clocks against a
2,216,666-clock processing budget. These simulation checks do not establish
board timing or physical display acceptance.

For the board test, install the complete matching M0.6.0 package, including
`FIRMWARE-MULTITINI.BIN`, the IIgs FPGA file, `core.cfg` and `roms/hdd.rom`.
Preserve existing media. Confirm the new firmware/core identities in About.

1. Boot the existing System 6.0.1 image from hard disk 1 at Stock and 57 MHz.
   Check Finder, mouse/keyboard and the expected acceleration.
2. Mount distinct test images in all eight hard disks. Confirm that GS/OS
   finds each one and that writes return to the intended image.
3. Leave a gap in the mounted drives and mount an image in hard disk 8.
   Confirm the higher drive remains visible.
4. Exercise a protected image and a larger non-ProDOS image supported by the
   guest filesystem. Verify reads, writes and capacity through GS/OS.
5. Eject and remount images, restart the core and reboot the board. Verify
   saved mounts and that both floppy drives still work.
6. Check all four native SHR borders, guest border-color changes, display
   sizing and screenshots using the [IIgs hardware guide](APPLE_IIGS_HARDWARE_TEST.md).

The package is for hardware testing until these checks pass on the board.

## Reference

The call layouts and return conventions follow Apple's
[Apple IIgs Firmware Reference, SmartPort chapter](https://www.brutaldeluxe.fr/documentation/cortland/v2_01_AppleIIGSFirmwareReferenceManual.pdf).
Appletini One at commit `7b972bfda432657444d55a3eaaccf4b1d8e06699` provides
the existing SmartPort behavior used as a reference. Source provenance and
license records identify any imported or adapted material separately.
