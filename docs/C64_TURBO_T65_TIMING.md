# C64 turbo evidence: T65 against block RAM, out-of-context timing

## Rebuilding the accepted C64

The FPGA build ID for both standards is `4D00C906`. ARM firmware
`M0.8.3-devC907` selects the 128× top setting for that ID and enables
idle release when disk auto-slow is on. The normal Vivado project reads
the four-clock implementation directly from the production HDL.

To build both standards with their +0.050 ns CPU setup floor, run this
from the repository root in the Vivado 2025.2 environment.

```powershell
python scripts/build_core_gs.py --image c64-pal --image c64-ntsc --build-id 4D00C906 --output build/c906
```

## November 28 follow-up

At the existing PAL clock, three matched out-of-context routes included
the production 6510, governor, mapper and shared memory. The original CPU
setup margin was +0.585 ns. Selecting X or Y directly in the indexed-address
adder improved the falling-to-rising BRAM data path by 0.683 ns. The overall
CPU margin rose to +0.669 ns as the rising-to-falling read selector became
critical. Decoding that selector directly from the mapped memory type and
fast-I/O region brought CPU setup margin to +1.252 ns and CPU hold margin
to +0.193 ns. Total LUT use in the three routes was 986, 965 and 963.
The full machine adds the native devices and shared FPGA shell.

The full C64 images with the loader, X/Y adder and one-hot read-selector
changes passed the default routing policy at the existing CPU clocks.
The comparison below uses the M0.8.3 release capture `4D00C714` and
the new source capture `4D00C902`.

| Standard | CPU clock | Release LUTs | New LUTs | Release CPU setup | New CPU setup | New overall setup / hold |
|---|---:|---:|---:|---:|---:|---:|
| PAL | 63.05 MHz | 42,697 | 41,763 | +0.187 ns | +0.759 ns | +0.177 / +0.056 ns |
| NTSC | 65.45 MHz | 42,479 | 42,047 | +0.275 ns | +0.402 ns | +0.177 / +0.045 ns |

The release and current full-image source captures also contain different
shared-shell revisions. In a matched, isolated cartridge-loader route,
removing the two bank-history maps reduced usage from 1,194 to 657 LUTs
and from 786 to 402 flip-flops. Packet validation still rejects overlaps,
including a second bank-zero packet after a first 16 KiB packet.

The original experiment below used a half-cycle RAM round trip. A later
experiment connected the production 6510 to 64 KiB of byte-writable RAM
on the rising clock edge. Its 256-byte write-through cache routed at
7.929 ns on the XC7Z020-2, with +0.162 ns setup and +0.165 ns hold.
The circuit used 917 LUTs and 16 RAMB36 blocks. The CPU can advance on
each cache hit. A miss holds its current bus cycle while the RAM supplies
the word.

At that clock, the simulated retired bus cycles and elapsed clocks give
125.06 million 6510 cycles/s for CRC-8, 123.51 million for a prime sieve
and 96.55 million for a page-crossing copy. The harness covers the CPU
and private memory. The released C64's governor, memory map, VIC, SID,
DMA and native memory port require separate integration and timing tests.
The [timing study](../tests/c64_6510_timing/README.md) includes the HDL,
the differential workload, and commands to reproduce simulation and routing.

### C64 adapter at four times the native FPGA clock

The experimental PAL clock plan takes 150 MHz into an MMCM with a divide
of 7 and a multiplier of 38.25. Output divides of 6.5 and 26 supply the
6510 at 126.10 MHz and the machine at 31.52 MHz. The native VIC, SID, CIA
and external I/O retain their original cadence. The CPU can take a cache hit
on any fast edge. Stores wait for a safe shared-memory slot. On a local store
the island records the actual write before it can retire the instruction's
bus cycle. A write to `$FF00` also waits for its native snoop.

The full diagnostic adapter loaded a guest program and ran the same INX/store
loop at two speeds in XSim. In 32,768 fast clocks the normal 64× row delivered
16,384 6510 cycles. The experimental row delivered 32,399. At the PAL clock
these are **63.05 and 124.68 million 6510 cycles/s**. The test checked the
alternating guest store values and verified that changing the diagnostic
arm during execution took effect only after reset.

The machine rate fixture checks all 320 existing PAL and NTSC measurements
against a stock run. All matched in guest cycles, elapsed time and forwarded
I/O spacing. With the display and sprites disabled, the experimental PAL row
delivered 104.81 million cycles/s for repeated RAM reads, 106.19 million
for alternating RAM loads and stores, and 123.78 million for indirect-indexed
reads. Main-RAM read-modify-write delivered 87.72 million. The forwarded
`$DE80` loop still performed one native access per phi2 and delivered
3.89 million classic bus cycles/s. These are simulated workload rates.

The longer PAL workload exposed a cost of keeping each prefetched word in
a separate buffer. Looped code could fetch that word repeatedly after the
next prefetch displaced it. Installing each response in the same 256-byte
cache as a demand read preserves it until eviction. Both implementations
produced CRC `$94`, a count of 31 primes and the same classic bus-cycle
counts. The following rates use the actual C64 machine fixture with the
screen disabled, measured between opcode fetches in millions of 6510 cycles/s.

| PAL workload | Existing 64× | Separate read-ahead word | Read-ahead installed in cache |
|---|---:|---:|---:|
| Sequential immediate loads | 63.05 | 84.07 | 84.07 |
| Register and branch loop | 63.05 | 125.71 | 125.90 |
| Page-crossing indexed copy | 63.05 | 78.42 | 78.24 |
| CRC-8 | 63.05 | 96.04 | 125.36 |
| Prime sieve | 63.05 | 111.43 | 116.75 |

With the VIC display and sprites enabled, CRC-8 encountered 5,504 fast
clocks with BA low. The cache-fill variant delivered 102.11 million cycles/s
PAL and 106.01 million NTSC during that interval. The bench synchronizes
the workload to the raster and verifies the CRC and prime count after each run.

The following routes include the two MMCM outputs, 6510, governor, mapper,
64 KiB main RAM, ROM and colour RAM. Native-device pins terminate in registers
in this harness. Each case uses 21 RAMB36 blocks and one RAMB18. LUT and
flip-flop totals include the harness registers. All four routes have zero
setup and hold violations with the nominal 0.200 ns CPU setup uncertainty.

| CPU island | Clock | LUTs | Flip-flops | Setup slack | Hold slack |
|---|---:|---:|---:|---:|---:|
| PAL, separate word | 126.10 MHz | 1,363 | 945 | +0.167 ns | +0.055 ns |
| PAL, prefetch into cache | 126.10 MHz | 1,349 | 884 | +0.191 ns | +0.090 ns |
| NTSC, separate word | 130.91 MHz | 1,401 | 945 | +0.163 ns | +0.073 ns |
| NTSC, prefetch into cache | 130.91 MHz | 1,367 | 884 | +0.162 ns | +0.074 ns |

### Full PAL diagnostic

Both experimental full-board images missed the 126.10 MHz target during
placement. The CPU-only harness registers its native inputs. In the actual
machine, the decision that permits a fast memory access includes the loader,
cartridge and REU write decode. In the `4D00C903` post-optimization timing
report, the native-to-CPU path had 23 logic levels and −6.491 ns of setup
slack at the 7.929 ns requirement.

The `4D00C904` placed checkpoint measured −4.532 ns from native reset through
write arbitration to the fast RAM write enable. Within the CPU clock domain,
the microcycle-to-VIC/SID read path measured −2.165 ns. The worst path from
the CPU back to the native domain had +1.446 ns. Both diagnostic builds were
stopped before final routing.

### C905 timing changes and simulation

The fast CPU now takes its write reservation from the CPU proxy, REU and
loader write requests. The cartridge and colour decoders still qualify
the native memory write. The CPU samples the fast VIC/SID read address
inside the existing read gap, preserving the original device sampling
edge. The 6510 reuses the PC low byte for a branch dummy read, and the
fast I/O queue computes the incoming entry's dependencies separately from
the occupied entries. The governor uses a registered native phase for
its stock-rate grant lookup.

Both standards used the same 144 implementation inputs, fingerprint
`dc285ff371d470e5b8ea139ebc64d58af72b72be2541d69e72d69d415c48794e`.
Simulation matched 68,320 retired cycles in 80 ordering cases. All 340 rate
measurements and 40 VIC-on/off workload intervals matched C904 exactly,
including wait clocks. With the VIC active, CRC-8 still delivered 102.11
million 6510 cycles/s PAL and 106.01 million NTSC.

The routed C905 NTSC CPU met the default +0.100 ns floor in all three
groups at 130.91 MHz. The full image missed video setup by 0.210 ns on
the framebuffer line-buffer address. The PAL CPU missed setup by 0.009 ns.
The table uses the final routed checkpoints with nominal constraints.

| C905 board | LUTs | Flip-flops | CPU to CPU | Native to CPU | CPU to native | Video setup | Worst hold |
|---|---:|---:|---:|---:|---:|---:|---:|
| PAL, 126.10 MHz | 42,367 | 36,246 | −0.009 ns | +0.009 ns | +1.081 ns | +0.230 ns | +0.030 ns |
| NTSC, 130.91 MHz | 42,123 | 36,246 | +0.157 ns | +0.107 ns | +0.965 ns | −0.210 ns | +0.029 ns |

### C906 full-board result

Both full C64 boards closed timing at four times the native clock. The
required setup floor for the CPU domain and its two crossings is
**+0.050 ns inclusive**. Both original runs also cleared the +0.100 ns
floor in effect when they launched. The table uses the final routed device
with the nominal CPU setup uncertainty of 0.200 ns.

| Board | 6510 clock | CPU to CPU | Native to CPU | CPU to native | Whole-board setup | Whole-board hold | Total LUTs | Flip-flops |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| PAL | 126.10 MHz | +0.116 ns | +0.125 ns | +2.172 ns | +0.116 ns | +0.050 ns | 42,308 | 36,047 |
| NTSC | 130.91 MHz | +0.270 ns | +0.336 ns | +1.296 ns | +0.177 ns | +0.045 ns | 42,373 | 36,051 |

Compared with the starting production boards, C906 uses 389 fewer LUTs
on PAL and 106 fewer on NTSC. The four-clock designs use 545 and 326
more LUTs than the optimized normal-speed C902 builds. Each C906 board
uses 118 RAMB36s, 23 RAMB18s and 189 DSP blocks.

The CPU decodes main RAM and I/O directly from the sampled bank state,
allows the branch carry to calculate in parallel with opcode decode, and
selects the SID register within each chip before choosing the chip. The
framebuffer reader places each C64 line in a 128-word bank, wiring the
bank bits directly to its existing block RAM. The shared scanout test
checked 80,318 pixels, including every visible row boundary in its cases.

The 340 speed rows, 68,320 retired bus cycles and 40 workload intervals
matched C905 exactly. The full-adapter tests covered 2,048 REU bytes and
all 1,920 native RAM and colour writes across both standards. With the
VIC active, the guest CRC loop delivered 102.11 million cycles/s on PAL
and 106.01 million on NTSC in simulation.

After promotion to the normal build path, all 340 measured rate rows
matched the frozen C906 run. The production bus-ordering fixture checked
32,708 bus cycles across 68 cases, including the 64× and 128× settings.
The standalone VICE comparison passed 688 PAL and NTSC cases covering
91,904 memory accesses.

On November 29, the board operator reported **124.14 million 6510-equivalent
cycles/s** on the PAL RAM loop at the 126.1 MHz setting, with badline timing
and disk auto-slow both off. The [benchmark](../tests/c64_6510_timing/board/README.md)
timed register loops over 128 native VIC frames. The tested PRG had SHA-256
`89df07443026912dc329438676b01289aa91bf3792e293e8b5226c33899c7f17`.
An earlier run completed 917 blocks and displayed 0.91 MHz. The menu then
reported an active rate of 1 MHz. Both options changed between runs, so
the individual effects were not measured. NTSC board measurement is pending.

### Disk auto-slow after a load

On the same PAL C906 card, the IEC guard reported a held serial line after
loading `ram-speed.prg`. Disk auto-slow was on, Manual speed was at index 15,
and badline timing was disabled in both runs. Changing only CPU configuration
bit 11 isolated the cause.

| Idle release | CPU config | Settled guard status | Completed blocks | Displayed MHz |
|---|---|---|---:|---:|
| Off | `0018151f` | IEC held, fast off, index 0 | 917 | 0.91 |
| On | `00181d1f` | Clear, fast on, index 15 | 123,764 | 124.14 |

During the second direct PRG load, UART status returned to index 0 and
reported IEC held. After the load it returned to index 15 automatically.
The counts came from the benchmark's guest RAM and cover 128 PAL frames.
This board test used the installed C906 firmware's diagnostic control.

The operator also ran Robert Olessak's MemTest64 v1.11 on the Appletini
ONE with the 16 MiB REU enabled. All displayed tests passed. MemTest
reported `normal 282` and `reu 1502` in PAL CIA timer ticks per KiB.
Those values correspond to 3.58 MB/s for the CPU copy and 0.67 MB/s for
REU DMA. Native REU transfers share C64 bus cycles with the VIC-II.
The operator did not report an elapsed test time or an ARM build ID for
this run. [MemTest64 manual](https://istennyila.hu/dox/memtest.pdf)

The original guard restarted its 500 ms timer on every native clock while
any monitored line was low. The stock KERNAL can park IEC CLK low at BASIC.
The fast drive ROM can also leave its parallel strobe low after a successful
native load. Both idle patterns occurred in PAL and NTSC ROM simulation.
The physical guard status identifies a held serial line but does not
identify the individual wire.

ARM test firmware `M0.8.3-devC907` enables the existing idle-release
capability whenever disk auto-slow is on. If every line is released, the
ordinary 500 ms holdoff applies. If a line stays low without any serial or
parallel transitions for two seconds, turbo resumes. The next transition
immediately re-arms the guard. The C906 FPGA images already implement both
timers.

The source reconstruction, build and regression commands are in the
[timing test kit](../tests/c64_6510_timing/README.md).
The 144-input fingerprint of the routed builds was
`c95b08a4e750ee34421d99b247987304d09f13550c4be7308bbee023804f5e4b`.
The recipe for the +0.050 ns policy changes only the signoff policy and
its capture script, giving
`472fbabb7030c9f06f2767d71ec6439b52052ef19a297a50e7a5d728a2f51f62`.

Vivado exported both XSAs. The embedded bitstreams matched the implemented
files byte for byte. The fast mode samples CPU configuration bit 19 during
guest reset and applies to turbo index 15 with the C64U top-speed flag clear.

| C906 artifact | PAL SHA-256 | NTSC SHA-256 |
|---|---|---|
| XSA | `e79657211dfd56595f4913efbd8a93b04a828d503bd0762998fcb6b67e9b72b7` | `6a6e654a4af0d9b84c46490ca415ce1247c686b205832a17d268400e9274bbc8` |
| Bitstream | `47d8626b97825699fdb11942a23dd5ed653ae1d3051bd1cda81e35864916866d` | `8f39dbd2c2392b56ff3da50e747b6476aee60fb41a25aa484ae04393a9277344` |

## Original October 23 experiment

Investigation report written on 2026-10-23 for the design in [C64_TURBO_DESIGN.md](C64_TURBO_DESIGN.md), against commit 5341812 (branch c64-turbo). It is design-stage evidence: no repository file was changed and nothing here is board-tested. Paths to throwaway session files were removed; those files are not kept.

Original title: T65 one-bus-cycle-per-clock vs block RAM: OOC timing experiment on xc7z020clg484-2 (Vivado 2025.2)

**Answer:** 64x works out of context. The real cpu_6510/T65 wrapper runs one 6502 bus cycle per clock against block RAM at 63.06 MHz (64x PAL) and 65.45 MHz (64x NTSC) in every harness configuration I tried. The best plain-T65 result met 85 MHz. One small T65 change, not yet simulated, raises the ceiling to about 95 MHz. 128x single-cycle is not reachable with T65. The limit is the memory round trip (address logic, then the BRAM, then data logic, inside one clock), not the T65 itself. Use BRAM port A on the inverted CPU clock (V1). A phase-shifted BRAM clock (V2) gave no gain.

All numbers below are out-of-context results: there is no surrounding design, so no congestion. Nothing in the repository was edited. 43 implementation runs plus one synthesis check, all fully routed (0 routing errors) with hold ≥ +0.056 ns.

## 1. Harness design (verified)

**Sources.** Copies of the repository files at commit 534181278ee46da97999d660544973d5ca604c4d:
- T65_Pack.vhd, T65_ALU.vhd, T65_MCode.vhd from `third_party/c64/upstream/rtl/t65/`
- `hdl/core/c64/ports/T65.vhd`
- `hdl/core/c64/multitini_c64_6510_port.vhd`
- `hdl/core/c64/ports/cpu_6510.vhd`

All compiled as VHDL-2008. The top level is plain Verilog-2001 because the VHDL port is named `do`, which is a SystemVerilog keyword.

**CPU connections.**
- `enable` and `bus_start` come from a registered input pin. Tying enable to a constant 1 made no material difference (+0.106 vs +0.046 ns at 75 MHz).
- `SEPARATE_BUS_START` is left at its default. The local T65 declares `SeparateBusStart`/`BusStart` but never reads them (`T65.vhd:144,151`).
- rdy, irq_n, nmi_n, reset, port_tick and diIO all come from registered inputs.

**Memory map.** A C64-style PLA decode uses the live CPU address and the 6510 port pins LORAM/HIRAM/CHAREN:
- BASIC at $A000–$BFFF, KERNAL at $E000–$FFFF, $D000 as I/O or CHAR ROM.
- Writes go to RAM except in the I/O area.

**Memories.**
- RAM: 64Kx8 true dual-port. Port A is the CPU. Port B is an external read/write port on clk with a registered output, so it cannot be optimized away.
- ROM: 16Kx8. Port A is the CPU read; port B is a loader write port.
- io_sel, rom_sel and A15 are registered on the BRAM edge. The return mux picks the I/O byte register, ROM or RAM. All outputs are registered.

**Options.**
- `BRAM_CLOCKING`:
  - 0 = negedge clk (V1)
  - 1 = posedge of a phase-shifted clk_b (V2)
  - 2 = same rising edge (V4, the two-clocks-per-cycle comparison)
  - 3 = DI from a register, no BRAM in the CPU loop (V3)
- `RAM_SPLIT=1`: two 32Kx8 arrays instead of one 64Kx8.
- EXTRAS file adds:
  - a registered DMA address/data/WE mux in front of RAM port A
  - a 16 KiB cartridge ROM (ROML/ROMH) in BRAM
  - 1Kx4 color RAM in LUT RAM
  - GAME/EXROM in the decode
  - a wider registered-select return mux

**Utilization (base, 64K).** 729 LUTs (T65 647, 6510 port 82), 336 FFs (T65 167, which matches the 167 in the full build `build/c705r2/c64-pal/reports/utilization.rpt:67`), 20 RAMB36. EXTRAS: 24 RAMB36 and 64 LUT-RAM.

**Constraints and flow.**
- `create_clock` on the clock ports, with `HD.CLK_SRC` set to BUFGCTRL sites.
- `set_clock_uncertainty -setup 0.150`, giving 0.185 ns total per path. The real MMCM path has 0.103 ns.
- Flow mirrors the repository profile: synth OOC, `opt_design` Explore, `place_design` Default, `phys_opt_design` Explore, `route_design` Explore.
- The "explore" flow uses synth PerformanceOptimized, place ExtraTimingOpt, phys_opt AggressiveExplore, and a post-route phys_opt.

**Path classes.**
- addr = CPU registers → BRAM, or → bank-select register
- data = BRAM or select register → CPU registers
- int = register → register, not through BRAM
- "need" = requirement − slack

## 2. Results (WNS in ns; ≥ 0 means met)

Native CPU rate: PAL = 31.527954/32 = 0.98525 MHz; NTSC = 1.02273 MHz.

| Config | 63.06 MHz | 65.45 | 70 | 75 | 76.9 | 80 | 85 | 90 | 95 | 100 |
|---|---|---|---|---|---|---|---|---|---|---|
| V1, 64K RAM (cascaded) | +0.672 | +0.489 | +0.099 | −0.186 (explore +0.041) | | | | | | |
| V1, split RAM | | | | +0.046 | +0.050 | +0.033 (explore −0.124) | +0.008 (explore −0.120) | −0.283 (explore −0.323) | −0.722 | |
| V1, EXTRAS, 64K | +0.090 | | | | | | | | | |
| V1, EXTRAS, split | +0.388 | | | +0.052 | | −0.213 | −0.556 | | | |
| V1, split, modified T65 | | | | | | | +0.234 | +0.071 | −0.065 | −0.097 |
| V1, EXTRAS + modified T65, 64K | +0.597 | | | | | | | | | |
| V1, EXTRAS + modified T65, split | | | | | | +0.120 | | | | |

**V2, phase-shifted BRAM clock:**

| Config | Phase | WNS (addr / data) |
|---|---|---|
| 64K at 65.45 MHz | 90° | −1.109 (addr) |
| 64K at 65.45 MHz | 120° | −0.045 (addr) |
| 64K at 65.45 MHz | 150° | +0.259 |
| split at 75 MHz | 150° | −0.006 |
| split at 75 MHz | 165° | +0.268 / +0.445 |
| split at 75 MHz | 180° | +0.098 |
| split at 75 MHz | 195° | +0.026 |

The best phase is about 165–195°, which is effectively 180°, the same as V1.

**V3, T65 internal ceiling (no BRAM in the loop):**

| Period | WNS |
|---|---|
| 10 ns | +0.541 |
| 9 ns | +0.924 |
| 8 ns | +0.028 |
| 7 ns | −0.041 (explore −0.055) |

So the T65 alone reaches about 140 MHz.

**V4, BRAM on the same rising edge (needs two clocks per 6502 cycle):**

| Config | Clock | WNS |
|---|---|---|
| 64K | 100 MHz | +0.746 |
| 64K | 125 MHz | +0.171 |
| split | 125 MHz | +0.166 |
| split | 142.9 MHz | −0.238 |
| EXTRAS, split | 126.1 MHz (= 64x at two clocks per cycle) | +0.270 |

V4 times internal paths single-cycle, so it is pessimistic.

Run-to-run and flow noise is about ±0.15 ns. Explore was not better than the default flow here.

## 3. What limits it (verified from path reports)

**Address half** (`runs/v1_p15858`, 7 levels, 6.29 ns): `MCycle_reg` → microcode decode (LUT3, LUT6) → PCAdder/branch adder (two CARRY4) → `pc_bus_addr` / A mux (`T65.vhd:480,679,683`) → `cpu_addr` net with fanout 22 (1.2–1.75 ns of routing) → BRAM address setup 0.490 ns.
- With EXTRAS, the worst address path becomes the write-enable decode: address → io_sel → DMA mux → WEBWE (setup 0.476 ns).

**Data half** (64K, 6.80 ns, 9 levels): BRAM CLK→CASCADEOUT 2.504 + CASCADEIN→DO 0.376 → about 1.2 ns of routing → bank mux LUT → `localDi` mux LUT (`cpu_6510.vhd:92-93`, which uses `accessIO`) → BusA mux → BAL adder (three CARRY4, `T65.vhd:593`) → `BAL_reg[8]`.
- A non-cascaded BRAM has CLK→DO of 2.125 ns. Cascading costs about 0.8 ns.

**Internal** (V3 at 7 ns, 6.87 ns, 13 levels): `instruction_reg` → microcode Set_BusA_To → BusA mux (MUXF7) → BAL adder → BAL.

**Repository RAM.** I ran `hdl/core/c64/multitini_c64_local_ram.sv` through OOC synthesis: it builds 16 RAMB36, all cascaded (RAM_EXTENSION_A=LOWER/UPPER), with no DO register. So the current RAM pays the cascade penalty.

**Modified T65 experiment** (`src_mod/T65.vhd`, scratch only): the BAL adder takes `Y when Set_BusA_To = Set_BusA_To_Y else X` instead of BusA.
- Every microcode state with `BAAdd = "10"` sets Set_BusA_To to X or Y (`T65_MCode.vhd:853-854, 969-970, 1019-1020, 1060-1064`). So the change should preserve behavior. **Not simulated.**
- It takes DI out of the adder cone and is worth about 1 ns.
- The next data-half limiters are the BusB_r `DI+1` incrementer (`T65.vhd:583`) and the bank/localDi/BusA mux chain.

## 4. Inference and recommendation

- **Target 63.06 / 65.45 MHz (64x)**, one 6502 cycle per CPU clock, BRAM port A on the inverted CPU clock (V1). The BRAM's built-in clock inversion is used: the timing report shows "CLKBWRCLK (IS_INVERTED)", so there is no extra clock buffer or MMCM output. It met timing in every configuration, with +0.090 ns worst case (EXTRAS with cascaded RAM). Expect the in-context margin to be smaller.
- **Split the RAM** (two 32K arrays, A15 registered with the bank select) to avoid the cascade. Consider the BA-add operand change after it passes the VICE CPU tests. Together these give roughly 1.5–2 ns of headroom at 64x.
- **80x (78.82 MHz PAL)** met OOC only with the modified T65 and split RAM (+0.120 with EXTRAS). There is no realistic in-context margin, so it should not be the first target.
- **Practical ceiling** for any T65-based single-cycle design is about 85 MHz unmodified and about 95–100 MHz with targeted T65 or mux work. 128x would need a different CPU microarchitecture that computes the address a cycle early (pipelined); I did not explore that.
- **V2 brings nothing.** The address half needs at least about 5.1–5.8 ns, roughly as much as the data half, so moving the BRAM edge away from 180° only fails one side. It also adds an inter-clock relationship and phase-error uncertainty.
- **V4** (a 126.1 MHz clock, two clocks per 6502 cycle) gives the same per-half budget as V1 at 63 MHz and also met 64x. But it doubles the clock rate for everything on that clock and needs enable logic, and possibly multicycle constraints. V1 is simpler.

## 5. Caveats and risks

- **No surrounding design.** The full C64 image uses 24,763 LUTs (47%) and 114/140 RAMB36 (81%). The harness uses about 900 LUTs and 20–24 RAMB36. Scattered BRAM sites will lengthen the address fan-out and BRAM→LUT routes, which are already 1.2–1.75 ns.
- **Clock modeling.** OOC port clocks use estimated insertion delay (reports show "net ... unset"); real BUFG/MMCM skew and duty cycle will differ. I used 0.185 ns uncertainty per path versus 0.103 ns for the real MMCM.
- **The real data path is heavier.** The worst c64_clk path in `build/c705r2` (address → cartridge mapping → cart_memory cache hit → ramDin → `BAL_reg`, 24.5 ns, 27 levels) cannot stay combinational at 63 MHz. Cartridge ROM must come from BRAM with a registered select, or stall on a registered miss. VIC, CIA and SID I/O must stall to native timing; effective speed will be below the clock ratio for I/O-heavy code.
- **V3 and V4 are timing-only constructs.** V4 reads data one clock late; V3 ignores memory.

## 6. Open questions

- **Clock plan.** The current MMCM is VCO = 150 × 43.875 / 5 = 1316.25 MHz with a fractional CLKOUT0 divide of 41.750 (`build/c705r2/.../zynq_ps_bd_clk_wiz_c64_0_clk_wiz.v:126-134`). A 2x output would need 20.875, and only CLKOUT0 can take a fractional divide, so a synchronous 2x clock cannot come from the same VCO. Arithmetic search (not run through the clock wizard):
  - PAL: D=9, M=56.75, VCO 945.83 MHz → /30 = 31.5278 MHz (−5.6 ppm; the current setting is −32 ppm), /15 = 63.056 MHz, /12 = 78.82 MHz (80x).
  - NTSC: D=5, M=24, VCO 720 MHz → /22 = 32.7273 MHz, /11 = 65.4545 MHz.
- **Cross-port collisions.** The CPU on port A (inverted 2x clock) and VIC/DMA on port B (c64_clk) need a collision analysis for same-address accesses. With clocks from one MMCM, the edges sit at least about 7.9 ns apart.
- **In-context confirmation.** Confirm in a full build with the real cartridge, color RAM and DMA muxes.

## Files

The harness, run scripts and Vivado reports were throwaway session files and are not kept. Experiment E1 in the design rebuilds an out-of-context harness from the real island RTL.
