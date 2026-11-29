# C64 RAM loop speed test

Copy `ram-speed.prg` to `multitini/cores/c64/media/` on the SD card. In
the C64, select the CPU speed to test. Open **F12 → Media → Program** and
choose the PRG. Type `RUN` at the BASIC prompt if the loader leaves it at
`READY.`. The program prints the raster standard, number of completed
blocks, and sustained 6510-equivalent MHz. Run it again with `RUN`.
The updated program opens with `C64 RAM LOOP SPEED V2.0`. Leave the test in
the foreground until the result appears.

**PASS: OVER 100 MHZ ON THIS LOOP** means the board completed more than
100 million classic 6510 cycles of register-loop work per second. The PRG
leaves the CPU mode, badline setting, sprites and display enabled state as
it found them. The result applies to this RAM-resident loop. Code that
streams data, touches I/O, or waits for the drive can deliver a different rate.

## Running MemTest64 from drive 8

Robert Olessak's MemTest64 v1.11 also displays effective CPU speed. Copy
`memtest.d64` from the original ZIP to `multitini/cores/c64/media/`. Mount
it with **F12 → Media → Drive 8** and return to BASIC. Enter each command
at its own `READY.` prompt.

```basic
LOAD"MEMTEST.PRG",8,1
SYS 5133
```

Read **CPU SPEED AT … MHZ** in the initial system information. This loop
includes indirect reads, writes and a VIC register read every 99 nominal
cycles, so it can score lower than the RAM loop. MemTest's subsequent RAM
tests overwrite expansion memory.
[Original download](https://istennyila.hu/stuff/memtest.zip) ·
[Author's manual](https://istennyila.hu/dox/memtest.pdf)

## Measurement

The program identifies the video standard by observing whether the VIC
raster reaches line 272. A direct PRG launch resets the guest. The test
waits 160 native frames (about 3.19 seconds PAL or 2.67 seconds NTSC),
allowing for the two-second reset window and the half-second IEC holdoff
following a completed load. It starts counting on the next rising edge of bit 7 in `$D012`
(raster line 128). It stops on the 128th following rising edge. For each
sample it executes two loops in main RAM. Each loads X with zero and
executes 256 DEX instructions, 255 taken branches, and one untaken branch.
Both backward branches stay in the same page as their destination.

```text
cycles per block = 2 × (2 + 256×2 + 255×3 + 2) = 2,562
equivalent MHz   = complete blocks × 2,562 / elapsed seconds / 1,000,000
```

| C906 timebase | PAL | NTSC |
|---|---:|---:|
| Native cycles per frame | 63 × 312 | 65 × 263 |
| Native cycles per second, nominal | 985,147.665 | 1,022,727.273 |
| Seconds in 128 native frames | 2.553899 | 2.139534 |

The program counts blocks that fit completely within the interval. It
discards the final block and gives no cycle credit to raster reads,
jumps between the loops, or bookkeeping. Its displayed hundredths use
`floor(blocks × 6574 / 65536)` on PAL and `floor(blocks × 7847 / 65536)`
on NTSC. Both coefficients are rounded down. A displayed 100.00 does
not pass the strict threshold. These timebases assume the nominal C906
board clocks. The program reads the VIC without writing any registers.
It masks IRQs during the timed interval and restores the interrupt state
before printing. BASIC's software clock can lose the jiffies from that interval.

## Build

Run these commands from the repository root with ACME installed.

```powershell
New-Item -ItemType Directory -Force build/c64-board-speed
acme -f cbm -o build/c64-board-speed/ram-speed.prg -l build/c64-board-speed/ram-speed.sym tests/c64_6510_timing/board/ram-speed.asm
```

With py65 installed, `python tests/c64_6510_timing/board/verify_speed.py build/c64-board-speed/ram-speed.prg PAL 100`
executes the PRG against a simulated native raster and an ideal 100 MHz CPU.
The modeled 100 MHz case falls below the pass threshold because polling and
bookkeeping consume time. The model also accepts `NTSC` and other CPU rates.
