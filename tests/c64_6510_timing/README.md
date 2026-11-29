# C64 6510 CPU and RAM timing study

The `0.9.0` branch includes the C906 four-clock design in the production
HDL. The [board benchmark](board/README.md) runs directly from this
revision. The experiments below start from the earlier two-clock design.
Their complete source, fixtures and reconstruction scripts are pinned at
`42a16dc422e7739348d11583e79bc165db504cc8`.

To reproduce those experiments, export the study to a fresh directory.
Run the remaining commands in this document from that directory. The Git
ceiling lets `git apply` work on the exported files independently of the
outer checkout.

```powershell
git archive --format=zip -o build/c64-study.zip 42a16dc422e7739348d11583e79bc165db504cc8
python -m zipfile -e build/c64-study.zip build/c64-study
Set-Location build/c64-study
$env:GIT_CEILING_DIRECTORIES = (Get-Item ..).FullName
```

Both designs connect the production 6510 core to 64 KiB of private RAM. The
`word` design predicts the next aligned 32-bit word on a sequential read.
The `cache` design adds a 256-byte direct-mapped write-through cache. Each
design uses a single rising-edge clock and a byte-wide external load port.

Run from the repository root with Vivado 2025.2 and Python 3. Each invocation
writes its reports under a fresh child of `build/`. Use `XILINX_VIVADO` to
select the Vivado installation. On Windows the tool runner also needs the
MSYS2 UCRT64 runtime libraries `libgcc_s_seh-1.dll`, `libstdc++-6.dll`
and `libwinpthread-1.dll`. The runner looks in `C:/msys64/ucrt64/bin` by
default. Set `MULTITINI_UCRT_BIN` to use a different runtime directory.

```powershell
python tests/c64_6510_timing/run.py sim word --build-dir build/6510-word-sim
python tests/c64_6510_timing/run.py sim cache --build-dir build/6510-cache-sim
python tests/c64_6510_timing/run.py route word --period-ns 8.0 --build-dir build/6510-word-125
python tests/c64_6510_timing/run.py route cache --period-ns 7.929 --build-dir build/6510-cache-7929ps
```

XSim compares the retired address and direction, every write byte, and each
ordinary RAM read with a second 6510 reading an independent byte array.
The two cores receive the same interrupt inputs. They exercise the 6510
port, self-modifying code, an NMOS read-modify-write, stack operations,
IRQ and NMI. Two external writes patch a resident word and an outstanding
read. The bench checks both replacement bytes. The workloads include an
indexed 256-byte copy, CRC-8 and a sieve counting the primes below 128.
After the measured workloads the bench holds `run` high, asserts reset on a
pending CPU store and reads the target byte after restart to verify it survived
unchanged. It also asserts reset on a read hit in the word containing the CPU's
reset bus address and checks that the CPU retires no cycle during reset.
The runner checks the final pass marker and all seven workload intervals.

`WORD_GROUP` lines in `simulate.log` give the number of classic CPU bus cycles
and elapsed clocks between opcode fetches at the workload boundaries.
Multiply cycles per elapsed clock by a separately routed clock frequency to
obtain the workload's estimated equivalent MHz. Setup and hold checks apply
to the routed CPU/RAM circuit on XC7Z020-2 with 0.200 ns setup uncertainty.
`route_status.rpt` must show every routable net complete and zero routing
errors. The complete C64 includes additional timing and arbitration costs
from address mapping, I/O, VIC, and DMA.

## Measured results

The following figures cover the isolated CPU and RAM, including the production
6510 port and the common X/Y indexed-adder change. Both designs retain all
64 KiB of RAM in 16 RAMB36 blocks. The cache consumes another 190 LUTs and
80 flip-flops at the reported implementation settings.

| Routed design | Clock period | Setup slack | Hold slack | LUTs | Flip-flops |
| --- | ---: | ---: | ---: | ---: | ---: |
| Sequential word | 8.000 ns | +0.173 ns | +0.232 ns | 727 | 201 |
| Cache | 7.929 ns | +0.162 ns | +0.165 ns | 917 | 281 |

In an earlier cache variant, the tag check enabled the backing BRAM only on a
miss. That version closed at 8.500 ns with +0.260 ns setup and +0.180 ns
hold. At 7.929 ns it had one failing setup endpoint at −0.024 ns. The current
cache reads BRAM on every non-writing lane and consumes the data only on a
refill. That removes the tag check from the BRAM enable path. Both versions
took the same number of clocks on all seven workloads.

| Workload | Classic cycles | Word clocks | Cache clocks | Word equivalent MHz at 125 MHz | Cache equivalent MHz at 126.12 MHz |
| --- | ---: | ---: | ---: | ---: | ---: |
| Self-modification, RMW, port, stack | 72 | 93 | 104 | 96.77 | 87.31 |
| Interrupts | 106 | 141 | 138 | 93.97 | 96.87 |
| Sequential immediate loads | 256 | 256 | 384 | 125.00 | 84.08 |
| Register and branch loop | 1,281 | 1,536 | 1,283 | 104.25 | 125.92 |
| Page-crossing memcpy | 3,826 | 5,346 | 4,998 | 89.46 | 96.55 |
| CRC-8 | 24,031 | 27,655 | 24,235 | 108.62 | 125.06 |
| Prime sieve | 7,390 | 9,573 | 7,546 | 96.50 | 123.51 |

The two XSim runs each compared 37,002 retired bus cycles, including 733
writes. Both produced CRC `$94`, counted 31 primes, and preserved the copied
page. A negative control that omitted cache invalidation on external writes
failed at address `$5182` on its first stale read.

## Experimental 4× CPU island

The island study adds the C64 memory map, turbo governor, forwarded I/O,
dual-port main RAM and native memory arbitration. It runs the 6510 at four
times the native FPGA clock. The PAL clock is 126.10 MHz and the NTSC clock
is 130.91 MHz. The two clocks in each pair come from one MMCM. CPU-side
BRAM accesses use the quarter and three-quarter edges of the native clock.
A 256-byte write-through cache and a one-word read-ahead buffer serve hot
CPU reads between those BRAM accesses. A native store invalidates CPU copies.

The runner copies the current RTL and applies the experimental changes under
the chosen build directory. The normal C64 build uses its production source
files. Run these commands from the repository root with Git on the path.

```powershell
python tests/c64_6510_timing/island/run_island.py sim --build-dir build/6510-island-sim
python tests/c64_6510_timing/island/run_safety.py --build-dir build/6510-island-safety
python tests/c64_6510_timing/island/run_island.py route-pal --build-dir build/6510-island-pal
python tests/c64_6510_timing/island/run_island.py route-ntsc --build-dir build/6510-island-ntsc
```

The safety test compares retired bus cycles with the native C64 across 68
fixed settings and 12 live-switch cases. It holds native RAM and colour RAM
writes over granted CPU stores, checks the pending CPU writes commit once,
and reads both bytes back through the guest map. A write to `$FF00` must
reach the native snoop once and leave the expected byte in underlying RAM.
The live cases toggle boost on native rising edges during reads, writes, or
both. `ordering_trace.csv` contains the two bus traces and
`safety_results.json` records the verified case and cycle counts. Add
`--cache-prefetch` with a fresh build directory to run the same test on
the design that writes read-ahead data into the cache.

The simulation runs ten groups on a native VIC/SID/CIA C64 for every existing
speed index and one experimental setting in both standards. It compares the
320 existing measurements with a fresh stock-speed simulation, checks CPU
bus counts and native I/O cadence, and writes the 20 boost measurements to
`results.json`. This rate fixture disables video DMA. The router includes
the real CPU, governor, memory map and RAM with registered native boundary
signals. It checks setup and hold after restoring the nominal 0.200 ns
CPU setup uncertainty. The full-image results are recorded in the
[C64 timing report](../../docs/C64_TURBO_T65_TIMING.md).

`--cache-prefetch` installs read-ahead responses directly in the same cache
as demand reads. This reuses the existing tag and data write port and removes
the separate 32-bit look-ahead data register. The option applies to both the
rate simulation and the PAL and NTSC routes.

The longer workload bench runs the indexed copy, CRC and sieve on the machine
at the existing top speed and at the experimental speed, with the VIC display
disabled and enabled. It measures real opcode-fetch boundaries, checks the
guest CRC and prime count, and records cycles with BA low so that display
stalls are visible in `workloads.json`.

```powershell
python tests/c64_6510_timing/island/run_workloads.py --build-dir build/6510-island-workloads
python tests/c64_6510_timing/island/run_workloads.py --cache-prefetch --build-dir build/6510-island-cache-workloads
```

### Experimental C904 PAL board

Reconstruct the C904 full-board diagnostic from a Git checkout with the
following command. It writes physical source copies under the chosen build
directory and verifies 144 implementation inputs against the independent
C904 freeze, normalizing CRLF to LF for comparison.

```powershell
python tests/c64_6510_timing/island/run_board.py --build-dir build/904
```

The recipe combines the cache-prefetch island with the C904 board wiring,
clock constraints, six-bit status change detector and original implementation
Tcl. It samples diagnostic arm bit 19 during guest reset. `board_inputs.json`
records the verified hashes and settings. The original 847-file source archive
has SHA-256 `42847f0e2857aee409aabea55303c224d228bf0c143ee0ebde786252e7158bff`.
The exporter also requires `scripts/report_c903.tcl`. The recipe supplies that
file in `extra_flow.tar.gz` alongside the source build.

Adding `--implement` with a fresh build directory invokes Vivado 2025.2
project generation and implementation for build ID `4D00C904`, PAL,
the default timing policy and two jobs. The implementation gate and its
diagnostic timing reports cover the full board. See the
[C64 timing report](../../docs/C64_TURBO_T65_TIMING.md) for the routed results.

### C905 PAL and NTSC timing changes

The C905 builds use the same board and cache as C904. The shared RAM
reserves native write slots before cartridge decoding. The CPU registers
the fast I/O read address during the existing read gap and reuses the
program counter's low byte on branch dummy cycles. The governor indexes
its slot table with the previously sampled native phase. The I/O queue
tracks dependencies for existing entries and the newly issued entry in
parallel.

```powershell
python tests/c64_6510_timing/island/run_board.py --fixed --standard PAL --build-dir build/95p --implement
python tests/c64_6510_timing/island/run_board.py --fixed --standard NTSC --build-dir build/95n --implement
```

Omit `--implement` to reconstruct the same RTL for simulation. The source
receipt in each build directory identifies the exact files and clock standard.
Use a fresh output directory for each command.

```powershell
python tests/c64_6510_timing/island/run_safety.py --cache-prefetch --board-source build/95p/src --build-dir build/95-order
python tests/c64_6510_timing/island/run_native_reservation.py --source-dir build/95p/src --build-dir build/95-reserve
python tests/c64_6510_timing/island/run_island.py sim --cache-prefetch --board-source build/95p/src --build-dir build/95-rates
python tests/c64_6510_timing/island/run_workloads.py --cache-prefetch --board-source build/95p/src --build-dir build/95-work
```

### C906 full-board timing

C906 shortens the RAM and I/O address decode, computes the branch target
alongside the opcode decode, and selects the requested SID register within
each chip before choosing the chip. The PAL and NTSC framebuffer line
buffers use 128-word bank spacing, allowing two registered bank bits to
drive the block RAM directly. Both use the same single RAMB36 as C905.
The C906 timing policy requires at least +0.050 ns of setup slack from CPU
to CPU, CPU to native, and native to CPU. The board-wide timing and hold
checks and the nominal CPU setup uncertainty also apply.

```powershell
python tests/c64_6510_timing/island/run_board.py --revision C906 --standard PAL --build-dir build/96p --implement
python tests/c64_6510_timing/island/run_board.py --revision C906 --standard NTSC --build-dir build/96n --implement
python tests/c64_6510_timing/island/run_scanout_cache.py --source-dir build/96n/src --build-dir build/96-scanout
```

The same bus ordering, native reservation, speed and workload commands
above accept the C906 source directory.
