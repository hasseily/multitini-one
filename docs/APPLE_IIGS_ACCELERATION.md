# Apple IIgs acceleration rework

## 0.9.0 fabric and timing work

### GS919 board-test firmware

The IIgs 65816 in FPGA build `4D000919` meets full-board timing at
100.227273 MHz on the XC7Z020-2. The native peripherals retain their
14.318182 MHz clock. Instruction read-ahead uses the local cache and
preserves the opcode and operand bus cycles.

| GS919 routed signoff | Result |
| --- | ---: |
| Worst setup slack (required ≥ +0.050 ns) | +0.115 ns |
| Worst hold slack | +0.048 ns |
| Worst pulse-width slack | +1.250 ns |
| Failing setup / hold endpoints | 0 / 0 |
| Fully routed nets / routing errors | 57,438 / 0 |
| LUTs / flip-flops | 36,230 / 25,548 |
| RAMB36 / RAMB18 / DSP blocks | 121 / 8 / 24 |

The first GS919 route had +0.000 ns setup and +0.048 ns hold. The
supplemental pass applied 0.115 ns setup uncertainty from the primary
clock to itself and to the native clock during physical optimization.
An independent Vivado run reopened the refined checkpoint and reproduced
the table above with both uncertainties restored to zero.

The pilot pairs FPGA `4D000919`, ABI 0.28, with ARM firmware
`4D00A903`. In **F12 → Options**, select **Accelerator card → ZipGS**
and **CPU acceleration → 100.2 MHz**. The warm 16-bit RAM-store loop
sustained one guest cycle per clock in simulation. Physical IIgs
throughput awaits a board test.

The pilot ZIP's SHA-256 is
`b128cf6197a2dd3a11e4d7f923d711bc33048db9481920f851689c7698675126`.
The packaged IIgs core's SHA-256 is
`71325d55e15ff757f41f1ce55f143a1edb4b3528a5a8c128206a31327fe28c69`.

To reproduce the FPGA build, run
`python scripts/build_core_gs.py --image apple-iigs --build-id 4D000919 --output build/gs919-board --jobs 2`
with Vivado 2025.2. For the original +0.000 ns checkpoint, copy
`multitini_one_top_routed.dcp` from the implementation run to
`original.dcp` in a fresh working directory. Run Vivado there in batch
mode with [the GS919 refinement script](../scripts/refine_apple_iigs_gs919.tcl).
It writes `refined.dcp` and nominal timing and routing reports. After
the pass reports `MARGIN_CANDIDATE_PASS`, preserve the original run,
install the refined checkpoint as `multitini_one_top_routed.dcp` in
the working implementation run, and run
`python scripts/repair_phos1_timing.py build/gs919-board/apple-iigs --signoff-only`
from the repository root to regenerate the bitstream and run the export gates.

### Fabric baseline

The released `4D000878` board uses 42,795 LUTs and 27,541 flip-flops.
Its real-time clock and 256-byte parameter RAM account for 4,806 LUTs
and 2,286 flip-flops. The 65816 runs at up to 57.27 MHz. Its worst
same-clock path has +0.053 ns setup slack and passes from the microcode
ROM through address generation and the cache hit logic to the data-bank
register's clock enable. Whole-board setup and hold slack are +0.007 and
+0.056 ns.

The first candidate gives each parameter RAM writer a distributed RAM
array. The XOR of the two stored values is the guest-visible byte. Each
writer holds the other array's contribution constant when updating its
own. Both ports can write different addresses on one edge. Backup wins
when both write the same address, including a restore during guest reset.
Matched isolated routes with registered interfaces on the XC7Z020-2
measured 5,166 LUTs and 2,271 flip-flops before the change and 347 LUTs
and 148 flip-flops afterward. Both used zero block RAM. At the same
69.834 ns peripheral clock period, setup slack rose from +51.394 to
+62.930 ns and hold slack changed from +0.152 to +0.106 ns. The RTL
comparison matched the released peripheral on 225,090 output samples.
The 65816 verifier compiled the same nine source files as the board.
Across 220,000 instruction vectors it recorded 219,956 exact passes and
44 documented WDC boundary differences, with zero unexpected failures.
Build `4D000901` evaluates the parameter RAM change in the full board
at the existing clock. Its synthesized netlist uses 34,262 LUTs and
25,050 flip-flops, compared with 41,669 LUTs and 27,205 flip-flops after
synthesis of `4D000878`. Both use 128 block RAM tiles and 24 DSPs. The
two board builds also differ in the shared board top, frame reader and
mailbox. The isolated comparison above measures the parameter RAM change
on its own.

An independent 32 KiB cache experiment compared its tag with the
registered lookup address. With identical stimulus, both implementations
completed 86 DDR transactions. The routed live-address-to-stall path
improved from 5.307 to 5.220 ns, but the cache's worst setup slack fell
from +7.689 to +7.563 ns. Both versions used 1,129 LUTs. The board
candidate retains the released cache logic.

### Routed board and 65816 arithmetic

The first nominal route of `4D000901` at the existing IIgs frequency used
34,829 LUTs and 25,309 flip-flops. The clock chip accounted for 344 LUTs
and 148 flip-flops, including 128 LUTs used as distributed RAM. Setup slack
was −0.279 ns and hold slack was +0.059 ns. All 55,595 routable nets were
fully routed. The longest path crossed 30 logic levels from the microcode
ROM through the memory read path and arithmetic to the processor's zero
flag. The worst service-to-native path reached the DOC at +0.083 ns.

The two routed boards both use 128 block RAM tiles, 24 DSPs and 10 global
clock buffers. The loader RTL is byte-identical between them. In the old
routed checkpoint Vivado attributed 3,725 LUT primitives with parameter RAM
leaf names to the loader hierarchy. None appear there in the new checkpoint.
This accounts for the apparent saving in a second hierarchy row. Whole-board
LUT use fell by 7,966 and flip-flop use fell by 2,232. The clock chip still
stores all 256 bytes and still advances on the native clock.

The next 65816 keeps the same microinstructions and clock enables. Vivado
maps the microcode into LUTs with a registered output. The arithmetic unit
computes nibble carries in parallel, including the carry and correction
rules for invalid BCD digits. In matched 100 MHz CPU-only routes the
original CPU had −0.782 ns setup slack. The revised CPU reached +0.208 ns
and used 1,646 LUTs versus 1,112. It released three RAMB36s. The arithmetic
oracle matched 1,179,648 results and the instruction verifier matched the
same 219,956 exact results and 44 documented boundary cases.

Another path in the first route passed from CPU cache stall to the WOZ
track RAM address. Its write strobe now comes directly from the drive.
Every edge on which the backend samples that strobe is already a native
engine edge or a write-drain edge. The adapter regression checks that
condition and exercises real track writes, failed flush and retry.

`4D000902` combines these changes with an experimental 85.909091 MHz
service clock. Six primary cycles generate one 14.318182 MHz native edge.
On the synthetic cache-warm loop both the host setting and the guest
ZipGS maximum completed 145,151 real CPU cycles in 145,151 primary ticks.
Cache bypass delivered 15.779132 MHz on the same loop. The eight speed
settings, architectural registers, final RAM, native WOZ writes and
SmartPort DMA passed in simulation. This board's synthesized design uses
34,972 LUTs, 25,127 flip-flops, 125 block RAM tiles and 24 DSPs.

The 85.91 MHz board finished with −4.205 ns setup, −27,747.709 ns total
negative setup slack and +0.017 ns hold. All 56,275 routable nets were
connected. Its worst path began at opcode bit 0 and ended at the zero
flag, crossing 31 logic levels in 15.554 ns. The placement report also
identified the native HDD buffer address on a path to the CPU enable.
The revised HDD keeps a registered DMA cursor.
It advances on each native byte transfer and returns to the command address
when the 512-byte sector wraps. SmartPort permits a bank crossing, while
legacy ProDOS retains its bank. The two address formulas agreed on every
edge of the controller regression.

Pilot `4D000903` requests 71.590909 MHz. A five-cycle divider preserves
14.318182 MHz for the native devices. The 65816 computes arithmetic for
the L0 byte and the fallback byte in parallel, then selects the result.
It also prepares the stack-page carry before a return-long instruction
needs the address. The complete pilot CPU matched the previous CPU bus
and architectural state on 312,993 edges across all 256 opcodes, including
73,343 held edges.

The nominal `4D000903` full-board route finished at −1.702 ns setup and
+0.045 ns hold. It used 35,792 LUTs, 25,409 flip-flops and 125 block RAM
tiles. Its longest path was 14.897 ns from the 5.25-inch drive's head phase
to the WOZ track RAM address. On the CPU, a path from the stack pointer
to the accumulator ended at −1.674 ns. Both paths guided the next changes.

The drive now computes candidate track positions and read-ahead addresses
in parallel. The two subtractions for rotational wrap used to be in series.
On the 5.25-inch drive with its real track RAM, the matched head-to-RAM
delay fell from 12.025 to 9.315 ns. The drive completed formatted reads,
writes and ejects, with the saved sectors independently decoded afterward.
The native and accelerated 3.5-inch paths also passed the formatted tests.

The nominal route of `4D000904` at 71.590909 MHz reached −0.183 ns setup
and +0.015 ns hold. Setup violations fell from 3,917 endpoints in
`4D000903` to 151. The longest path ran from the 3.5-inch head position
to its track RAM address. The equivalent 5.25-inch path had −0.181 ns
slack. The worst CPU path had −0.137 ns. The CPU-to-cache and cache-to-CPU
paths had +1.152 ns and +0.184 ns respectively.

The two-sided 3.5-inch drive gets its track length from a cached side or
from a pending track load. The next revision selects the cached side,
calculates the cached and pending angular positions in parallel, then
selects the address for the track RAM. In a matched 100.227 MHz route of
the drive and its real track RAM, setup improved from −1.121 to +0.216 ns.
Hold slack was +0.085 ns. The change used 147 more LUTs and one more
flip-flop with the same 32 RAMB36s. The angular positions and addresses
matched the preceding implementation in 6.4 million geometry samples
and throughout formatted 3.5-inch reads, writes and ejects.

Build `4D000905` also generates the same 71.59 MHz service clock from a
787.5 MHz MMCM VCO with a 150 MHz phase detector. The former profile
used a 13.64 MHz phase detector. In matched routed clock circuits with the
board's input jitter, setup uncertainty fell from 0.203 to 0.080 ns while
the three measured hold results stayed equal. The new setting retains the
14.318 MHz native clock and its 6.984 ns high pulse.
The new MMCM connects its feedback output directly to its feedback input.
The whole-board clock utilization reports identify the old IIgs MMCM
feedback buffer as the global buffer that disappeared.

The nominal whole-board `4D000905` checkpoint reached +0.008 ns setup,
+0.044 ns hold and +1.250 ns pulse-width slack. All 56,669 routable nets
were connected. The design used 35,606 LUTs, 25,440 flip-flops, 125
block RAM tiles and nine global clock buffers. It was 0.042 ns short of
the +0.050 ns setup target. The limiting path was the CPU address to the
native SmartPort sector RAM's data input. The slowest path within the
service clock, from the direct-page register back to its enable, had
+0.022 ns slack.

One additional physical optimization targeted those two clock crossings.
After restoring the nominal constraints and reopening the selected checkpoint,
the board had **+0.105 ns setup, +0.044 ns hold and +1.250 ns pulse-width
slack**. All 75,369 setup and 74,314 hold endpoints passed. The change cost
four LUTs, for a final 35,610 LUTs. CPU-to-cache and cache-to-CPU slack
were +0.856 and +2.822 ns. The limiting service-to-native path reached
+0.210 ns. This is the qualified 71.59 MHz checkpoint for `4D000905`.
In this checkpoint the clock chip occupies 349 LUTs, including 128 LUTRAMs,
and 148 flip-flops. Compared with the released board, the complete IIgs
now uses 7,185 fewer LUTs and 2,101 fewer flip-flops.

The corresponding test kit contains the `4D000905` IIgs core and
`4D00A903` ARM firmware. The signed-off board has 56,673 fully routed nets,
zero critical CDC entries, and +5.798 ns minimum bus-skew slack. The warm
register loop executed from writable RAM at 71.59 MHz equivalent in
simulation. The RAM loop with one 16-bit store per iteration reached
67.12 MHz equivalent in this exact pilot.

The next six-times profile, `4D000907`, uses a 945 MHz MMCM VCO divided
by 11 for the CPU and by 33 for the reserved 28.636 MHz output. The CPU
holds an L1 request through lookup, and the SmartPort controller captures
its DMA read byte on a service edge ahead of the native sector RAM write.
The original write strobe and sector RAM address still select each byte.
An independent comparison matched the live bus data on all 13,851 sector
RAM writes exercised by the adapter test. The simulated warm RAM register
loop delivered 85.91 MHz equivalent, and the loop with a 16-bit store
delivered 80.54 MHz. The 16 KiB checksum delivered 78.37 MHz on its first
pass and 81.59 MHz after L1 preload.
Separate runs against each pilot's exact machine HDL selected host speed
code 7 and verified complete formatted writes, rereads and durable eject
for 3.5-inch and 5.25-inch media in both Normal and Fast modes.

The completed `4D000907` board route at 85.909091 MHz measured −1.339 ns
setup, +0.046 ns hold and +1.250 ns pulse-width slack under the nominal
constraints. It used 36,087 LUTs, 25,424 flip-flops and 125 block RAM tiles.
The slowest path took 12.430 ns through 19 logic levels, from address
register AAL bit 2 to the synchronous reset of microcode word bit 18.
Routing accounted for 9.363 ns of that delay. Of the 2,295 distinct setup
violations, 824 ended in the IWM or drive registers, 301 in CPU registers
and 125 in the microcode. The CPU-to-floppy RAM enable measured −1.184 ns.
The earlier 85.91 MHz board missed setup by 4.205 ns across 11,141
endpoints. The 71.59 MHz pilot was the qualified image at this stage.

A separate candidate removes the late CPU stall from the track RAM's
read enable. Each side saves its last accepted byte and the output holds
that byte over a paused bit clock. The original bit-clock qualification
still guards writes. All twelve 10,240-byte read, write and saved-sector
captures from the four code-7 formatted cases matched the frozen
`4D000907` simulation byte for byte. A paired RAM/controller test also
matched 798,720 checks, including inhibited writes and head changes while
paused. Physical timing for this candidate remains unmeasured.

The forced-interrupt fetch is one contributor to the late microcode
control. Three local replacements preserved all 163,841 directed
microcode comparisons. Giving all 53 control-word bits dedicated clock
enables improved the local CPU-to-microcode path by 0.103 ns. In the
larger CPU, MMU and cache test, another CPU enable path became limiting
and 95 MHz setup fell from +0.058 to −0.101 ns. Development retains the
original control-word register implementation.

The 85.91 MHz placement report traced a native path through the serial
controller's read multiplexer and the HDD DMA read-return logic into the
VGC interrupt flags. The I/O write branch already requires an asserted
write strobe. Selecting the existing CPU-or-DMA write byte directly
preserves its value there. In matched routes of the CPU, MMU, HDD, SCC
and VGC, setup from program-counter bit 5 to VGCINT bit 5 improved from
+1.264 ns to +3.057 ns. The change saved 126 LUTs and used 18 more
flip-flops. An independent model matched all 409,601 native test edges,
including 12,288 simultaneous accesses and hardware interrupts.

Two follow-up cache changes were tested separately from that pilot.
The L1 cache masks the victim line from miss launch through the last
replacement beat. This removes the combinational path from the CPU address
to the tag RAM write enable. Other resident lines remain readable during
a fill. In a matched route the address-to-stall delay fell from 5.782 to
5.358 ns. The compared implementations agreed cycle by cycle on all public
cache outputs across 87 DDR transactions.

For plain CPU RAM stores the L0 can retain read-only ROM and RAM words at
other indices. The MMU preserves address bits 11 through 0 for every bank
alias. Loader, DMA and mapping changes retain their full invalidation.
In the 57.27 MHz adapter simulation a native 16-bit loop that crosses an
8-byte word and writes RAM on every iteration improved from 274,174 to
241,919 service ticks for the same 241,919 accepted CPU cycles. That
raises throughput on this loop from 50.53 to 57.27 MHz equivalent.
The alias test warms a read through bank 00, writes the same physical
byte via bank 01, and reads it again. Disabling write invalidation in
the negative control causes the test to observe the stale value.

For code executing from writable RAM, invalidating every same-index RAM
word still discarded instructions on unrelated stores. Each of the eight
lines now compares its own six page-offset tag bits against write address
bits 11 through 6. A RAM line is invalidated only when the index and those
bits match. Writes through another logical bank still invalidate aliases.
At the 100.227 MHz setting the RAM-resident loop storing a 16-bit word on
every iteration improved from 258,046 to 241,919 service ticks for 241,919
guest cycles. Throughput rose from 93.96 to 100.23 MHz equivalent.

### 100 MHz 65816, caches and MMU timing

The next CPU moves stack-address decode ahead of its first use, computes
address increments in parallel and overlaps ALU writeback with the next
opcode fetch. These changes preserve the CPU's external bus cycles and
stalls. The address comparison passed 4,981,192 cases covering all 65,536
addresses, bank rollover and emulation-mode direct-page wrapping.

The complete pinned SingleStepTests suite exercised 5,120,000 instruction
vectors across all 256 opcodes in both modes. It produced 5,119,956 exact
golden results and the same 44 documented WDC boundary differences as the
released CPU. Independent traces of the two implementations agreed on
28,695,395 bus cycles and every final architectural register. The trace
includes address, valid data, read/write, VPA, VDA, VPB and MLB. A
separate test held RDY low for eight cycles during the following opcode
fetch and verified the pending LDA and CMP results and flags throughout.

The XC7Z020-2 test routes the CPU with the seven-times adapter's actual
eight-word L0 data and tags, selective store invalidation, read selection,
CPU enable, L1 address comparison and native bridge logic. Registered
pins supply MMU, cache and peripheral responses. With parallel page-offset
comparisons, the design uses 2,325 LUTs and 788 flip-flops. Reopening the same routed checkpoint at the
nominal periods gave the following worst slack across 1,761 endpoints.

| CPU and L0 service frequency | Setup | Hold |
| --- | ---: | ---: |
| 100.000 MHz | +0.195 ns | +0.105 ns |
| 100.227 MHz (seven times the native clock) | +0.172 ns | +0.105 ns |
| 101.010 MHz | +0.095 ns | +0.105 ns |

The larger routed design includes the production 32 KiB L1 cache with its
eight RAMB36s, tag RAM, burst fills, write buffer, loader arbitration and
DDR handshakes. It uses 3,550 LUTs and 1,762 flip-flops. At 100.227 MHz
its worst setup and hold slack were +0.147 and +0.124 ns across 7,462
endpoints. At 101.010 MHz the same checkpoint measured +0.070 and
+0.124 ns. At the seven-times setting, CPU-to-L1 setup slack was
+0.338 ns and L1-to-CPU slack was +0.273 ns. In this test the MMU and
peripheral responses and DDR return signals enter at registers. Full-board
timing also includes the paths that produce those signals.

Adding both MMUs, the CPU/DMA address multiplexer, device decode and the
accelerator and floppy timing controls exposed a longer path. At 100.227
MHz the live physical-address comparison measured −0.835 ns setup and
+0.132 ns hold. Qualifying an L1 response after the CPU has held a read
removed the ROM-bank comparison from the advance path. The larger design
then reached −0.812 ns setup and +0.124 ns hold. A path from microcode,
through the L0 read selection, to the processor's zero flag limited it.
The held-read test independently checked the resolved physical word and
both CPU and floppy clock enables on the full adapter.

Using the registered read to qualify L0 replacement also shortened the
write-enable path. With both MMUs and both caches present, the resulting
checkpoint reached +0.058 ns setup and +0.096 ns hold at 95.000 MHz.
At 100.227 MHz the same routed design measured −0.491 ns setup. The next
limiter was the 65816 operand register feeding the deferred high-byte
writeback control. The CPU retained its measured guest-cycle count on
both writable-RAM loops.

The next CPU classifies RAM, ROM, Mega II reads and the language-card
window from the logical bank, address and soft switches. The physical MMU
continues to select the RAM address, shadow writes and the DMA transaction.
The logical cache request and the former MMU-based request were equivalent
for every combination in the proof at RAMSIZE 0, 1, 128 and 224.

The staged address experiment gives computed addresses a register before
they reach memory-ready logic. It supplies ordinary program addresses
directly. For consecutive bytes of a long memory operation, the CPU prepares
the adjacent address during the first byte and reuses it when the address
generator holds the same base. The unforwarded version cost the 16-bit
RAM-store loop two ticks per iteration. Forwarding restored all 241,919
guest cycles in 241,919 ticks and the original 7,439-tick Mega II load test.
The coupled CPU, MMUs and cache routed at +0.225 ns setup and +0.096 ns
hold at 100.227 MHz. The same checkpoint gave +0.148 ns and +0.096 ns at
101.010 MHz. The per-variant reports are in
`build/gs908-cpucore/qualification.json`.

A separate trial uses the local L1 read port during an L0 hit to prepare
the next eight bytes within the same 256-byte page. It excludes Cxxx,
page crossings and cache-disabled reads. Only demand misses issue DDR
reads. On a stream of 384 instructions in writable RAM, GS908 took
1,050 ticks cold and 839 warm. GS910 with lookahead took 1,004 and 770.
Both retired 768 guest cycles and produced the same register and memory
signature. All 46 distinct words predicted in the warm pass were consumed.
On the descending 16 KiB data checksum, cold throughput changed from
90.94 to 90.42 MHz equivalent and preloaded throughput remained 94.54 MHz
to two decimal places. These are workload measurements in simulation.

Qualifying the prediction with the 65816 program-address strobe (VPA)
preserved the 770-tick warm instruction result and restored the original
231,082-tick cold data checksum. The 65816 still presents each opcode and
operand read on its original guest bus cycle. Only cache wait time changes.
The separate immediate-load fusion experiment removes an operand cycle and
has a different bus trace. The full-board timing builds retain that cycle.

GS914 and GS915 were also compared on every accepted CPU bus cycle from
reset through a mixed program. GS915 performs instruction lookahead on
the unused L1 write port. Address, VPA, VDA, VPB, MLB, read/write
direction and valid data matched in order on all 2,685 cycles at maximum
speed and all 2,715 cycles with IRQ and NMI. The runs included 104 and
112 writes respectively. The exact traces and source hashes are in each
candidate's `build/mixed-bus-trace` directory.

For an 8-bit `LDA #imm`, the CPU still reads the opcode from PC and the
operand from PC+1 on successive guest cycles. A local prediction can
shorten the wait for the operand. It issues no external memory command
and cannot read a peripheral early. In the separate fusion trial the
mixed program omitted 210 operand reads, so fusion is excluded from the
board candidates.

The GS909 placement report found a 22-level path from PC bit 1 through
the branch page-crossing adder and the CPU's valid-program-address signal
to the track RAM write enable. The registered drive write strobe already
asserts its drive's pending-write indicator, so the adapter can use that
strobe directly on an enabled backend edge. GS911 also passes the
5.25-inch drive's track-length candidates to its rotation logic, as the
3.5-inch drive already does. The directed test compared 5,898,240 track
positions, and the two formatted 5.25-inch tests compared 71,009,107
primary-clock edges against the original geometry.

The CPU can determine its interrupt-time program read from the current
microinstruction. Of the 256 first microinstructions, 52 have both
ordinary address-valid bits clear. Only the 31 implied instructions
with state control 010 finish on that cycle. GS914 uses this existing
control field for VPA, removing the branch adder from memory-ready and
floppy timing. A simulation assertion compares the value against the
original next-state equation.

The selected whole-board routes at 100.227 MHz reached −2.400 ns setup
and +0.051 ns hold for GS908, then −2.103 ns and +0.033 ns for GS909.
GS914's placement still had a path from the 65816 address carry through
the L0 tag comparison to the floppy-drive enable. The 65816 can present
the low 16 bits independently of this carry. On the first edge of a bank
crossing the CPU already holds the bus, so that edge captures the
adjusted bank for the next edge. With this change, the CPU and cache
route has no combinational path from the carry to any of the 24 address
capture registers. All 28,695,395 accepted address comparisons matched
in the full 5,120,000-vector CPU test.

GS919 combines that address change with instruction read-ahead, a
registered selection for serial-controller accesses, and an earlier
capture of the DDR command fields. In the matched CPU, MMU and cache
routes, the DDR change alone raised setup from +0.041 ns to +0.183 ns
at 100.227 MHz. The complete GS919 simulation reproduced both mixed
bus traces above; its 16-bit RAM-store loop completed 241,919 guest
cycles in 241,919 primary ticks. Full-board timing is a separate gate.

The seven-times profile uses a 1,102.5 MHz MMCM VCO. Its integer /11
output clocks the CPU and the HP2 memory interface. Its fractional /38.5
output supplies 28.636 MHz. One of every seven CPU edges advances the
14.318 MHz native clock. The older CPU rates and virtual floppy timing use
four enable pulses every seven CPU clocks. The actual MMCM output mapping
and native gate were checked in the synthesized clock circuit.

At the top setting, a cache-warm loop spanning two L0 words consumed
145,151 service ticks for 145,151 guest cycles. Adding a 16-bit long store
on every iteration consumed 241,919 ticks for 241,919 guest cycles. Both
loops completed 16,128 measured iterations in the adapter simulation at
100.227 MHz equivalent. The measured windows had zero cache misses.

A third guest loop sums overlapping 16-bit words across 16 KiB of RAM
using `ADC $020000,X`. It checks the exact final checksum, registers and
RAM store. The memory model rounds a 100 ns first-response target up to
whole service ticks and supplies subsequent burst beats with gaps. Each run
executed 209,663 measured guest cycles. First passes incurred 504 L1 misses
and preloaded passes incurred one. Results are equivalent MHz in simulation.

| Service clock | First pass | After L1 preload |
| --- | ---: | ---: |
| 57.273 MHz | 52.83 | 54.52 |
| 71.591 MHz | 65.74 | 68.15 |
| 100.227 MHz | 91.44 | 95.40 |

The full-board routes also time the MMU, DDR cache, SmartPort, floppy
and other native peripherals. A board image needs its own routed report
with at least +0.050 ns setup slack.

## FPGA 4D000613 timing fix

FPGA 4D000612 (the physical-ROM03 MMU update) failed setup by 0.225 ns on 39
endpoints, all from the machine clock to CLK14: 32 RTC PRAM bits, 4 SmartPort
sector-RAM data pins and 3 ZipGS registers. 38 of them follow one path that
cannot occur in operation. The CPU address drives the clock divider's
combinational fast-escape guard, then `ph2_en`, then the HDD-DMA branch of
`bus_phi2`, then the peripheral strobes. During HDD DMA that guard is always
off: accelerated, the divider sees `valid=0`; native, it sees
`dma_active=1`. So `ph2_en` equals the divider's registered `ph2_en_r`.

The fix ports `clock_divider.v` with one extra output, `ph2_en_reg`. The
DMA branch of `bus_phi2` uses it. The port is generated by
`scripts/port_apple_iigs_core.py`. Behaviour is unchanged: a monitor in the
production adapter regression compared `ph2_en` and `ph2_en_reg` on 245,737
HDD-DMA CLK14 edges (48,065 PH2 pulses: 7,604 accelerated, 40,461 native) and
found no difference. Machine lint and the port tests pass. The upstream fast-
escape guard still drives `phi2` for the adapter, where it fired 4 times
outside DMA during speed changes.

The first 4D000613 placement removed that path class but lost the machine
clock to placement variation: -1.027 ns, limited by the CPU flag loop and by
CPU-address paths into the Fast floppy WOZ track-RAM address. Three in-place
reroute repairs reached -0.343 ns. An ExtraTimingOpt placement with a
temporary margin reached -0.729 ns. A reroute with a temporary margin reached
-0.059 ns. A second reroute, replicating six nets on the last 15 paths,
closed it. The start checkpoint carried the build flow's 0.200 ns `clk_fpga_0`
implementation margin. The repository clear script removed it without touching
placement or routing. All temporary margins are 0.000 at signoff. Scripts and
results are in `build/gs613r1/apple-iigs/reports/repair/pre-signoff-sweep/`.

At nominal constraints: setup +0.067 ns (video clock), hold +0.047 ns,
machine clock +0.104 ns, machine to CLK14 +0.359 ns, `clk_fpga_0` +0.299 ns.

The SmartPort case in the adapter regression expected `$80` from C800 reads
after CFFF releases ownership. The MMU update returns the floating bus, as the
ROM01 and ROM03 hardware does (`$C8`, the last bus byte; `$00`, the video
bus). After the package was sealed, `tb_apple_iigs_smartport_cases.sv` was
changed to require exactly two unowned C800 reads. Each must equal the
machine's `floating_bus` byte when the read commits. The unmodified
`scripts/test_apple_iigs_adapter.py` passes 19 of 19 on the 4D000613 sources
with this check (`build/gs613-tests/adapter-final/validation.json`).

Open item, unchanged: the Fast floppy engine enable still depends on the
CPU's same-cycle cache stall. It limited this build after the fix.

## FPGA 4D000609 timing closure

The first complete 4D000609 build failed setup by 0.984 ns on 2,314
endpoints. It included four later timing-only RTL changes: grouped L0 tag
equality, a merged WOZ track-RAM address mux, precomputed CPU address
increments and a rewritten `adder4`. Nearly every failing path starts at the
CPU microcode ROM and crosses address generation and MMU/IO decode. About 75%
of each path is routing. In Fast mode the floppy engine enables also depend on
the CPU's same-cycle address (`iwm_native_pending`, `fast_floppy_stall`),
which puts WOZ, IWM and flux logic on the CPU's critical paths. Across today's
builds the routed setup slack ranged from -0.19 to -1.57 ns.

Eight placement variants of that netlist reached -0.56 to -1.29 ns. Repeated
unroute/reroute repair reached -0.23 ns at best. The earlier `gs609-hdl1`
netlist, without the four changes, had -0.186 ns on 60 endpoints. One repair
pass closed it: 0.100 ns temporary machine-clock margin, unroute,
AggressiveExplore physical optimization, Explore routing, then the normal
0.200 ns video-margin AggressiveExplore pass. All temporary margins are
cleared before measurement. No RTL, clock rate or timing exception changed.

The working tree was restored byte-exactly to the `gs609-hdl1` capture. The
four changes are kept in `build/gs609-post-hdl1-tweaks/`. The storage overlap
logic is unchanged. The normal export gates pass in a fresh process: setup
slack `+0.027 ns`, hold slack `+0.053 ns`, pulse-width slack `+1.250 ns`,
complete routing, phase proofs, CDC, bus skew and timing coverage. The Fast
floppy overlap (15 cases, 3 negative controls) and protocol suites were rerun
on these exact sources and pass; all 16 protocol track outputs are
byte-identical to the baseline 609 run. The SD
update is `build/gs609r-delivery/core609-sd.zip`; evidence is in
`core609-evidence.zip` beside it. This image has not been tested on the board.

Open item: the floppy-enable coupling to the CPU address remains. Further
growth in this logic will likely need those enables registered first.

## Fast floppy storage overlap

Independent CPU work can continue during a Fast floppy track load or flush
outside the existing two-millisecond IWM guard, guest-requested native delay
and active write protocol. Its configured CPU pacing continues while the
floppy's virtual timeline waits for storage. Cache, pause, reset and DMA
holds remain effective. Normal mode keeps its existing behavior.

An IWM access waits for storage and completes through the existing captured
request/response path. Protected driver delays stay coupled to the paused
disk; letting those loops run could feed the next serial write byte too early.
The backend and pending final write bits continue to drain. This change adds
no clock, reset or timing exception. Compatibility tests, implementation
timing and physical acceptance are separate qualification steps.

## M0.6.5 optional fast floppy timing

The candidate pairs ARM M0.6.5 (`4D000605`) with IIgs FPGA `4D000607`.
Options > Floppy speed selects Normal or Fast. Normal is the default. Changing
the option flushes mounted media with the old timing, resets the machine,
applies the new configuration and remounts the images. The setting is saved;
older FPGA images mask the unsupported option and show it as unavailable.

Fast advances the floppy controller, serial bit cells, mechanics and the
CPU's associated timing together at up to four times their native rate.
It uses the existing primary clock and clock enables, with one disk engine
and no new clock domain. Video, audio, RTC, paddles and SmartPort retain
their existing timebases. Normal retains the selective slowdown described
for FPGA `4D000606` below.

Fast requires enabled acceleration at a configured speed of at least
14 MHz. Stock and lower speeds retain normal floppy timing. SmartPort,
speaker/paddle/counter holds and IRQ compatibility holds also retain their
normal schedules. The menu's supported accelerated configuration is ZipGS.

Within an eligible floppy timing window, an ordinary CPU cycle takes at
least five virtual ticks; a guest slow-speed request takes fourteen.
IWM register transactions take at least fourteen ticks and commit once.
Their address, direction and write byte are captured, and a response
register separates the controller read from CPU completion. The request,
response and acknowledgment fit within that virtual cycle.
Outside that window the CPU can use its full configured speed. Cache
waits, a stopped guest and track service pause virtual disk time while the
file-service backend continues. An already emitted final write bit drains
before a save or eject can complete. Other native I/O charges its virtual
cycle once and pauses the disk during the remaining physical bridge wait.
These rules bound acceleration; they do not promise a fourfold application
speed increase.

All 38 protocol cases pass across both drive families: full decoded
sector reads/writes, pending-bit pause and resume, eligibility changes,
failed-block retry, durable flush and eject. The Normal results, complete
read/written/saved tracks and 5.25-inch store trace match the frozen606
reference exactly. Two pre-correction controls reproduce lost pending bits
with the final test oracle. ROM1 and ROM3 pass bounded boot in both modes.
Another 113 cases cover captured IWM requests and responses across pause,
cache waits, backend work, DMA, eligibility changes and SmartPort transitions.
Two actual HDD DMA runs cross the IWM address window, preserving all 512
data bytes and the IWM state in Normal and Fast modes. All 157 cases pass
against the current source after the timing cleanup.

The synthetic formatted read/write transfer is 3.922 times faster for the
3.5-inch track and 3.952 times faster for the 5.25-inch track. The selected,
spinning idle CPU kernel differs by at most two dispatches in 100,000 primary
clocks between the modes. Native,
video and audio cadence remain unchanged. These are simulation measurements,
not application or board benchmarks.

FPGA `4D000607` passes the normal timing, coverage, routing, CDC and phase
gates. A fresh process reopens the saved checkpoint without optimization or
constraint replay and independently passes the same gates: setup slack is
`+0.004 ns`, hold slack is `+0.012 ns` and pulse-width slack is `+1.250 ns`.
The audit checks all 222 frozen source inputs, the resolved constraint scopes
and zero added clock uncertainty. These are tool results; physical-board
acceptance remains pending.

## FPGA 4D000606 selective floppy timing

This change replaces the external CPU's whole-motor slowdown with timing
requests from the selected mounted drive and the active write engine. The
CPU can resume its configured accelerated rate while the spindle continues
rotating, including when the drive remains selected.

Native timing remains active in these intervals:

- The guest clears `$C036` bit 7 while selecting a mounted floppy. ROM1 and
  ROM3 use this request for their long Sony spin-up and seek delays.
- A selected, mounted 5.25-inch drive has its IWM motor command on and the
  guest requests motor-based slowdown with `$C036` bit 2. Physical motor
  coast after the off command does not extend this request.
- The IWM has an active disk-write protocol with media in its routed drive.
  This also covers Sony write cleanup after `$C031` deselects the 3.5-inch bus.

The existing retriggerable two-millisecond guard after IWM register accesses
still covers nearby command and byte-transfer work for a selected mounted
drive. Outside these intervals, ordinary computation can accelerate. Other
accelerator gates, the original CPU path, mechanical delays, flux clocks,
track buffers and media flushing retain their existing behavior. No ROM
addresses or program-counter ranges select this policy.

The IWM exports its existing motor command and a write-active observation.
Write-active is registered on the existing 14 MHz clock and cleared by the
existing reset. The access guard covers its one-edge entry latency. This
breaks feedback from immediate IWM bus decode into CPU speed selection. It
adds no clock domain, asynchronous crossing or timing exception. The new
register uses the existing timed relationship between native and primary
clocks. The port script reproduces both HDL changes from the pinned upstream.

The small production-adapter regression passes 16 groups and 2,048
family/drive/media/motor/guest-request/command combinations, plus directed
active-write and reset checks. A real 65816 program
performs the same 26,879 CPU advances with identical register and memory
results. Both deselected idle and selected, spinning, guest-fast operation
take 26,879 primary ticks. A guest-native request remains effective after
the two-millisecond guard expires and takes 1,508,528 ticks for that work.
These warm-loop measurements do not predict application or desktop speed.
Five negative controls fail as intended: restoring the previous motor hold
loses acceleration, and removing each native-request, motor-command,
write-active or routed-write guard breaks its corresponding timing check.

CPU-executed write tests cover Sony asynchronous, Disk II synchronous and
Disk II asynchronous modes. Each executes 1,025 real guest data writes and a
7.2 ms CPU-only gap while write mode remains active. All critical I/O timing,
serial bits, track positions, CPU results and 512 final synthetic track bytes
match the previous policy exactly, including after the access guard expires.
After write mode ends and the guard expires, the drive remains selected and
spinning: 300,000 primary ticks permit 120,000 instruction dispatches versus
5,443 under the previous motor hold. This is a bounded synthetic write and
warm-RAM test with simulated mechanics, not a filesystem or hardware test.

ROM1 and ROM3 boot the supplied read-only Arkanoid 800K image through the
native IWM/WOZ path at speed code 6. ROM3 executes the exact bootblock opcode
at tick 143,151,383 and completes 1,219 reads over 180 million primary ticks.
ROM1 reaches that opcode at 152,164,718 and completes 755 reads in the same
window. Neither enters a repeated BRK loop. Their long native-speed waits
remain intact. This establishes bounded boot progress; it does not establish
full game or copy-protected disk compatibility.

The extended ROM3 run passes 650 million primary ticks, reaches the native
IRQ handler at tick 345,032,636, completes all 4,109 reads and makes 113 track
changes without a repeated BRK loop. The same 153,228 native-delay dispatches
and 28,286,096 native-speed ticks after access-guard expiry remain protected.
The matched ROM1 control changes only the CPU timing policy: both boot,
preserve native-duration waits, and execute the same 20,448 eligible dispatches
take 1,890,568 ticks with the previous policy versus 105,004 with this change.
These are bounded simulation results, not hardware performance measurements.

The new IIgs FPGA identity is `4D000606`, ABI 0.22. ARM M0.6.4 (`4D000604`)
and its media-safety capability are retained. No ARM source or firmware
binary changes are required.

The selected FPGA passes the original strict export gates with nominal setup
slack `+0.002 ns`, hold slack `+0.052 ns` and pulse-width slack `+1.250 ns`.
The primary CPU clock group has `+0.084 ns` setup slack. Clock identity,
native phase, timing coverage, CDC, bus-skew, routing and design-rule gates
pass. The native clock census covers 9,059 pins; native CE setup and hold
slacks are `+13.795 ns` and `+1.218 ns`.

Timing closure uses physical replication of the shared PH2 enable and two
CPU decode branches, rerouting and recorded incremental optimization. The
original failed build and every later attempt remain preserved. One attempted
post-route forced replication was rejected without changing the checkpoint;
the selected result uses the supported unroute/replicate/reroute sequence.
Temporary optimization uncertainty is restored to zero before nominal
measurements and export. No RTL, clock rate, timing exception or constraint
policy changes were made during closure. All 217 captured inputs still match
the freeze.
Evidence is under `build/iigs606-selective/hardware/apple-iigs/` and
`build/iigs-floppy-critical/`. These are offline results; board acceptance of
FPGA `4D000606` remains open.

An independent process directly reopens the selected routed checkpoint and
repeats the original timing, phase, coverage, CDC, skew, routing and DRC gates.
The accepted `fresh-dcp-audit-final-2` passes with the same `+0.002 ns` setup,
`+0.052 ns` hold and `+1.250 ns` pulse-width slack. All 131 serialized clock
and exception directives have equivalent numeric values and object scopes.
The comparison resolves 418 selectors, including 312 scoped selectors and
336 hierarchy commands, with zero empty selectors. All 42 timed clock pairs
have zero user uncertainty. The first supplemental audit is explicitly
rejected because it did not honor hierarchy context; its raw PASS is retained
as historical evidence and is not accepted for delivery. The corrected
comparator passes ten scoped-query and failure controls.

The test delivery is `build/iigs-floppy-critical/core606-update.zip`, with
exact source, physical repair history, build reports and validation tools.
`core606-sd.zip` is the small two-file update for a board already running ARM
M0.6.4. Its IIgs binary and `core.cfg` are byte-identical to the full delivery.
Keep the existing ROMs, media, settings and recovery journals. After copying
the two files, verify FPGA `4D000606` and ARM `4D000604`, then test Thexder
idle responsiveness, eject/reinsert and Restart active core at 57 MHz with
the menu closed. No board installation or physical test of `4D000606` was
performed as part of this offline build.

## Mounted 3.5-inch idle slowdown

The owner reports that inserting a 3.5-inch floppy slows the whole machine
until the image is ejected, including after disk activity finishes. At
diagnosis the board reported IIgs FPGA `4D000603`, ROM3 and speed code 6
(57 MHz).

The Sony drive's physical spindle state intentionally survives deselection
through `$C031` bit 6. The accelerator previously treated that entire spindle
lifetime as a native-speed compatibility hold whenever a 3.5-inch image was
mounted. Ejecting removed the media qualification and released the hold.

The FPGA `4D000604` correction qualified that 3.5-inch motor hold with the active
3.5-inch selection. A selected, spinning drive retains native timing for the
driver's spin-up and seek loops; deselection permits the configured CPU speed
again. Physical rotation, flux timing, track buffers, dirty-track flushing,
the separate IWM access timer and the stock CPU path are unchanged. The port
script reproduces the correction without modifying the pinned upstream.

The production-adapter regression executes the same 26,879 real 65816
advances and checks identical register and DDR results with that disk still
mounted and spinning. Selected activity takes 592,636 primary ticks;
deselected idle takes 26,879, restoring the maximum warm-loop cadence. All
16 acceleration groups and 128 media/motor/selection combinations pass.
IWM byte timing and live speed/card-setting regressions also pass.

The exact supplied Arkanoid 800K image also passes the ROM3 native-floppy boot
gate at maximum speed through 650 million primary ticks. It executes its boot
byte at tick 143,227,031, reaches the native IRQ handler at 353,941,668 and
completes 4,109 WOZ reads without a repeated BRK loop. This is bounded boot
and ongoing media progress, not full game compatibility. Its exact inputs and
results are in `build/iigs-floppy-idle-repro/arkanoid-corrected/validation.json`.

An equal-time HDD-booted insertion comparison uses the same ROM3, System 6.0.1
HDD and Arkanoid floppy. Before insertion its traces match. During the next
150 million ticks, the correction completes 3,299 media requests and
22,921,202 CPU advances, versus 1,667 and 16,513,297 with the old spindle-wide
hold. Both perform active disk work. This is a mixed-workload comparison,
not a settled Finder-idle or hardware benchmark. See
`build/iigs-floppy-idle-repro/comparison-validation.json`.

The selected FPGA `4D000604` passes strict signoff with nominal setup slack
`+0.100 ns`, hold slack `+0.028 ns` and pulse-width slack `+1.250 ns`.
Physical replication of one high-fanout CPU decode net and rerouting closed
setup timing. The temporary optimization uncertainty was restored to zero
before checkpoint and bitstream export. RTL and release timing constraints
were unchanged by that physical repair. All 216 captured inputs and their
source archives match; the PS7 initialization hash matches M0.6.3 exactly.
Evidence is under `build/iigs-floppy-idle/hardware-native/apple-iigs/`.

The standalone package is `build/iigs-floppy-idle/core-update-m064.zip`.
It contains the two SD update files, exact source, repair provenance and
validation evidence; it reuses ARM M0.6.3 without rebuilding it. The previous
SD files were backed up, both replacements passed SHA256 readback, and host
flush, exclusive lock, dismount and eject succeeded. UART then reported
PCAP CRC32 `3451E6DB`, FPGA `4D000604`, ABI 0.22, `ready=1` and `fault=0`,
with the owner's Thexder 2MG still mounted in drive 2. This establishes
delivery and initial live core health. Subsequent eject and restart attempts
failed with "Apple IIgs media did not finish flushing". A media retry restored
one eject, and a warm CPU reset restored one restart, but the failure returned.
The owner powered the system off before the combined correction below was
installed. The idle-performance check on FPGA `4D000604` was not completed.
Receipts are in `build/iigs-floppy-idle/live-board-604.json` and
`build/iigs-floppy-idle/flush-restart-live.json`.

## M0.6.4 floppy flush and restart correction

The firmware previously required every drive to stop requesting data before
sending an eject. A production-service reproduction completes 100,000 healthy
HDD requests while the unrelated floppy never receives its eject command.
The new drain waits for the requested drive and continues serving the others.
The file remains open until that drive's requests, the FPGA eject-pending
state and its recovery journal have all drained.

The shared FPGA media bridge also cleared a retained request snapshot on
mount or eject, even for a different drive. The IIgs adapter still awaited
its completion, so firmware could lose the operation needed to finish a
flush. The IIgs bridge now retains the snapshot until completion. A fresh
request ID or media generation republishes a retained-buffer retry even
when VALID remains high. Other machine cores keep their existing policy.
The change adds no clock or crossing; the identity latches use the existing
core clock and mailbox path.

PRAM saves now require an acknowledged operation for slot 4 with the expected
generation and direction. Firmware fences an earlier save before issuing
another configuration pulse, including when the final payload byte committed
but the transport's end operation failed. An uncertain pulse remains an
error until service initialization; it cannot manufacture a successful flush.
Dirty media and recovery journals remain retained on failure.

The paired identities are ARM firmware M0.6.4 (`4D000604`) and IIgs FPGA
`4D000605`, ABI 0.22. The new firmware checks optional capability bit 8 before
starting IIgs media service. An older IIgs FPGA reports an update error before
media changes. Both files and the matching `core.cfg` must be installed.
The 2MG parser is unchanged; the owner withdrew the earlier size-error report.

The production bridge regression passes five IIgs groups, 36 snapshots and
70 commands, including mount/eject at 12 mailbox phases and retry identity
changes. It also checks all six other machine policies. Five negative
controls restore the old failures. Production firmware tests cover unrelated
HDD traffic, retained dirty data, failed saves, acknowledged PRAM completion,
transport failures and the capability guard; six negative controls fail as
expected. A separate production-adapter test finishes real protected WOZ
track reads with the spindle running and the 3.5-inch bus deselected. The
synthetic CPU program has reached STP; host eject passes with the pause
input off or on. Native eject passes with the pause input on by pulsing the
native core's eject output. This tests output-boundary capture, not guest
IWM command decoding. Deselection is the reset value of `$C031`, not a guest
write. Each case retains its request until completion, drains both
sides without a write or reset during the drain, and clears mounted, busy,
dirty, pending, ACK and disk-ready state. All 87 host checks pass. These
results do not establish physical acceptance of the combined update.

The selected FPGA `4D000605` passes strict nominal signoff with setup slack
`+0.008 ns`, hold slack `+0.046 ns` and pulse-width slack `+1.250 ns`.
All 56,661 nets are routed with zero routing errors. Phase proofs, timing
coverage, bus skew, CDC and design-rule gates pass; critical CDC rows and
waivers are both zero. The normal implementation flow closes timing without
an additional repair pass or constraint replay. All 217 captured inputs match
the current source. The PS7 initialization hash still matches M0.6.3 exactly.
Evidence is in `build/iigs605-isolated/hardware/apple-iigs/`.

The paired package is `build/iigs-media-fix/combined-update-m064.zip`.
Its SD payload contains the new ARM firmware, IIgs native FPGA binary and
matching `core.cfg`. CPU0 and CPU1 are freshly built; the FSBL, supervisor
FPGA and exported platform are explicitly retained from the pinned M0.6.3
package. The source archives include the exact FPGA capture, complete current
ARM and FPGA source, retained boot-partition provenance and local validation
tools. `INSTALL.txt` covers the three-file copy, Golden firmware update,
identity checks and the original Thexder idle/eject/change/restart tests.
On 2026-10-19 the owner confirmed the combined update working on the board.
This records owner-reported acceptance; the installation and live device
identity were not independently reread by the agent after that confirmation.
The package remains the exact sealed build delivered before the board test.

## Earlier acceleration measurements

The owner reported that 57 MHz felt barely twice as fast as stock in real use:
booting, Finder window drawing and applications. This record covers the
measurements that explained it, the changes on branch `iigs-accel-fixes`, and
the simulation evidence. The owner now confirms System 6.0.1 boots on the
M0.5.4 core, with measured boot times of 59 seconds at Stock, 37 seconds at
14 MHz and 35 seconds at 57 MHz. Live ARM measurements now identify about
32 seconds of USB polling inside the HDD transfer path. M0.5.6 removes that
penalty without rebuilding the FPGA. Synthetic CPU throughput still does not
establish boot or UI throughput.

## M0.5.7 shared USB poll timing

M0.5.6's transfer callback kept its own poll timestamp. The normal runtime loop
already serviced USB before each HDD request, but did not update that timestamp.
A callback could therefore repeat a full USB poll immediately after the main
loop had done one.

M0.5.7 records the completion time of every ordinary or deferred full USB poll
inside the USB service. The IIgs callback requests a deferred poll only when
one millisecond has passed since that shared timestamp. The check uses raw
timer ticks, avoiding microsecond conversion for every FIFO pause. Ordinary
runtime polling remains unthrottled; long transfers still collect input, and
the diagnostic baseline continues to poll on every callback. The interval is
measured from poll completion so a long poll does not trigger another poll
immediately when it returns.

All 88 host tests pass, including strict main/USB compilation. The shared-timer
regression runs 20 short requests across five milliseconds without an extra
transfer poll, then permits the fallback at the one-millisecond deadline.
It also covers poll completion timing, timer wrap, host restart and deferred
mouse delivery. The native ARM build passes. Build and test receipts are in
`build/iigs-usb-shared-poll-m057/validation.json` and the packaged evidence.

This is an ARM-only change. The package is
`build/firmware-core-gs-m057-named.zip`, with all eight FPGA images and the
CPU1 video worker retained. It delivers `FIRMWARE-MULTITINI.BIN` at both the
package and SD roots; the existing Golden updater accepts that name.

The first reported M0.5.7 copyright-screen freeze used an older FPGA file on
the actual SD card. UART reported build `4D000400` and PCAP CRC32 `5E618146`;
the card readback had SHA256
`0490cc1ed27d5930e6266c1688554c9dea074c6a000c8f8461a02bc7fc959f62`.
Both paced and original-polling resets made zero HDD requests. Restoring the
exact previously accepted M0.5.6 ARM image also left that old core stuck.

The selected package instead contains build `4D000505`, CRC32 `D3BAF34E`,
SHA256 `96c165622a06415cf945b8bca6dae929f569c4c77bb6bf6247d0290fb44f6736`.
The old card image and configuration were backed up; both were replaced and
read back against the package. M0.5.7 was then installed using the named
update file, and its running firmware banner was observed. The next core
load reported PCAP size `4045568` and CRC32 `D3BAF34E`. The owner confirmed
"Restarted; Finder boots". The redundant-poll removal remains enabled.
No new speed measurement was taken; the M0.5.6 timings below remain
specific to their earlier captures. Compare live PCAP size/CRC and runtime
identity with the delivery; a package hash alone does not identify a running
board image.

## M0.5.6 HDD transfer pacing

The stream FIFO briefly deasserts READY after each four-byte publication.
`mt_core_link_stream` calls its progress callback before retrying. The IIgs
callback previously ran the full USB host poll every time. A real System 6
boot performed 236,422 callbacks: 1,793 reads with 128 burst waits and three
command waits each, plus three writes with 512 byte waits and one completion
wait each. This placed about 32 seconds of ARM work in the disk path regardless
of the selected 65816 speed.

The IIgs callback now services USB at most once per millisecond during a
transfer. The normal runtime loop still polls USB between disk requests.
Command ordering, stream data, timeouts and cancellation are unchanged.
The USB OSAL millisecond clock also now evaluates the BSP frequency macro
before division; its unparenthesized `CPU_FREQ/2` expansion previously made
that clock run at one quarter speed.

The owner-authorized Golden UART update installed M0.5.6 on the board.
Golden verified file and flash CRC32 `F5A33519`; the running ARM banner reports
`M0.5.6 build=4D000506`. The package retains all eight FPGA images and the
CPU1 video worker byte for byte. The hardware captures report IIgs build
`4D000505`; their aggregate's FPGA SHA256 was declared from the package,
not measured by reading back the then-installed SD file.

These live measurements use ROM3, the owner's System 6.0.1 HDD, ZipGS, all four
compatibility delays off, other drives ejected and the menu closed. Time starts
at IIgs reset release. **The endpoint is the final completed HDD request,
not an automated assertion that Finder is usable.** Profiling is enabled.

On 2026-10-16 the owner separately confirmed that M0.5.6 at 57 MHz reaches a
usable Finder desktop in roughly five seconds, with working mouse/keyboard
and normal window drawing: "Yes, fast and working normally". This is physical
board acceptance for that boot and desktop workflow. The approximate visual
timing is separate from the precise disk-completion timestamps below.

| CPU setting | Transfer callback | Final HDD completion | HDD service total | Progress callback total | Reads / writes |
| --- | --- | ---: | ---: | ---: | ---: |
| 57 MHz | Original, same M0.5.6 image | 36.573 s | 33.932 s | 32.102 s | 1,793 / 3 |
| 57 MHz | Paced | 4.735 s | 1.907 s | 0.806 s | 1,793 / 3 |
| 14 MHz | Paced | 5.670 s | 1.725 s | 0.782 s | 1,793 / 0 |
| Stock | Paced | 24.552 s | 1.941 s | 0.845 s | 1,793 / 3 |
| 57 MHz repeat | Paced | 4.717 s | 1.905 s | 0.808 s | 1,793 / 3 |

Every request completed without an error. Every run read 918,016 bytes from
the same image. At 57 MHz the fix saves 31.838 seconds at the measured endpoint,
a 7.72x improvement. SD reads take about 0.64 seconds in the paced runs.
Progress is a subset of HDD service; do not add overlapping stage totals.

After the fix, time outside HDD service is 22.611 seconds at Stock, 3.945 at
14 MHz and 2.828 at 57 MHz. This remainder includes CPU execution, DDR waits,
firmware request discovery and emulated device timing; it is not a CPU-only
counter. The remaining 14-to-57 MHz difference cannot be assigned entirely to
DDR from these ARM measurements. The selected production-model trace also
contains about 0.95 seconds in the SmartPort/IWM ROM wait loop and 147,905
sound-GLU writes; their device cadence does not scale with the CPU selector.
Those are model observations, not measured board stall counters.
The model uses compatibility flags `0x10` versus `0x17` on the board, so its
individual wait times cannot be subtracted from these hardware captures.

In M0.5.6 through M0.5.8, the opt-in UART commands were `:gsprofile boot 0`, `:gsprofile boot 4` and
`:gsprofile boot 6` for Stock, 14 and 57 MHz. They safely reset/remount the
selected IIgs and start timing at reset release. Append ` baseline` to restore
the original progress behavior for that capture. `:gsprofile stop` freezes
and prints the report, then restores paced behavior. Select ZipGS first.
The diagnostic emits no UART output during the measurement interval.

M0.5.9 removes this completed diagnostic: the stage timers, statistics,
per-transfer callback wrapper, main-loop profiling checks and slow-baseline
switch are deleted. The shared USB poll timestamp and one-millisecond
fallback remain functional input-service code. Enabled profiling added timer
reads and statistics updates; disabled profiling still left checks and the
callback wrapper. Their overhead was not measured independently. The timing
table above remains the original instrumented hardware result, not a new
measurement of M0.5.9.

All 88 host tests pass. Permanent production-linked checks cover the BSP clock
macro, rollover, callback pacing and serial routing. The real stream-code
probe checks byte integrity, timeout and cancellation. The earlier v1 capture
had a diagnostic clock conversion error: its absolute durations are rejected
and retained only as raw evidence. All results above use the corrected v2
clock and pass a comparison against the host observation window.

Evidence: `build/iigs-accel-diagnosis/hardware-timing-20261016/m056-hardware-validation.json`,
the five referenced raw captures, `build/iigs-accel-diagnosis/host-final-validation.json`,
and `build/iigs-accel-diagnosis/permanent-serial-clock-progress-validation.json`.
The owner confirmation is recorded in
`build/iigs-accel-diagnosis/hardware-timing-20261016/m056-owner-acceptance.json`.
The residual timing review is
`build/reviews/iigs-m056-residual-acceleration-review.json`. The complete private
delivery is `build/firmware-core-gs-m056-tested.zip`; it includes the tested
firmware, retained cores, private boot ROMs, media loaders, source and evidence.

## M0.5.5 accelerator-card selection

Previously, None hid the ZipGS registers but retained acceleration. A focused
executed-CPU review measured the same 2.86/14.32/57.27 MHz warm-loop rates with
ZipGS and None. It also reproduced guest speed and disable overrides surviving
a card-only change because the unchanged host speed was not reapplied.
The reported 37-second None boot was therefore not a stock-speed baseline.

M0.5.5 makes None force Stock and disables its speed control. Older saved None
configurations with a nonzero speed normalize to Stock. Changing card mode
saves media and uses the existing full IIgs reset/reload/remount path, which
clears guest ZipGS speed, enable, unlock, cache, slot and delay state. Menu
delay choices apply again after reset. Returning to ZipGS starts at Stock;
subsequent speed-only changes remain live. This uses the current FPGA reset
interface and requires only an ARM firmware rebuild. No FPGA build is run.

The package is `build/firmware-core-gs-m055.zip`, with M0.5.5 firmware and all
eight explicitly reused qualified images. The IIgs bitstream is the unchanged
M0.5.4 image identified below. Required private ROMs remain in each core's
`roms` directory; media loaders and empty media directories are included.
The new card-selection behavior still needs a hardware check.

All 87 host checks pass, including mode-change media ordering, legacy saved
settings, rejected changes and rollback failures. The production CPU/adapter
regression retains its ten live-speed/IRQ cases and adds twelve measurements
across three guest overrides and nine machine resets. These use only the
existing core-reset command boundary, with no global FPGA reset. Guest writes
dirty ZipGS speed/disable, unlock, cache, slot and delay state before each
transition. None executes the same writes without enabling acceleration;
returning to ZipGS starts clean, then reaches 14.32 and 57.27 MHz in the warm
loop. Both negative controls fail: omitting the reset leaves stale state, and
omitting None-speed normalization leaves acceleration enabled. Evidence is in
`build/host-gs-m055/ctest.log` and
`build/reviews/iigs-card-mode-reset-production/validation.json`.

Reproduce the ARM-only build and private package with the explicit retained
platform and all eight images:

```powershell
$env:MULTITINI_VITIS_WORKSPACE = "$PWD/build/gs055"
$env:MULTITINI_XSA = "$PWD/build/core-gs/hardware/supervisor/multitini_one.xsa"
$env:MULTITINI_PLATFORM_XPFM = "$PWD/build/core-gs/vitis/multitini_platform/export/multitini_platform/multitini_platform.xpfm"
$env:MULTITINI_CPU1_BASELINE = "$PWD/build/firmware-core-gs-m054b"
$env:MULTITINI_SKIP_GOLDEN = '1'
$env:XILINX_VITIS = 'C:/Xilinx/2025.2/Vitis'
python scripts/run_native_tool.py -- C:/Xilinx/2025.2/Vitis/bin/vitis.bat -s scripts/create_vitis_workspace.py
python scripts/package_core_gs.py --hardware build/core-gs-m054h/hardware --workspace build/gs055 --build-id 4D000505 --abi-minor 22 --include-nes --suffix core-gs-m055 --output build/firmware-core-gs-m055 --reuse-image supervisor=build/core-gs/hardware/supervisor --reuse-image c64-pal=build/core-gs/hardware/c64-pal --reuse-image gbc=build/core-gs/hardware/gbc --reuse-image vectrex=build/core-gs/hardware/vectrex --reuse-image genesis-ntsc=build/core-gs/hardware/genesis-ntsc --reuse-image genesis-pal=build/core-gs/hardware/genesis-pal --reuse-image nes=build/core-nes-m051/hardware/nes --reuse-image apple-iigs=build/core-gs-m054h/hardware/apple-iigs --evidence build/host-gs-m055/ctest.log --evidence build/reviews/iigs-card-mode-reset-production/validation.json
```

## What limited the old design

A per-tick profile of the production adapter, booting the owner's ROM3 and
System 6.0.1 HDD, plus synthetic 65816 loops, found three main limits at the
maximum speed:

1. Every bank E0/E1 access, shadowed write and I/O access waited for the
   emulated 1 MHz Mega II sync, 60–75 primary ticks each. Any loop with one
   screen store ran exactly 2.0x faster than stock. The core has no physical
   bus, so this sync is not needed while accelerated.
2. Every fast-RAM write blocked for a complete DDR round trip. The cache was
   write-through, had one transaction in flight, and crossed two clock-domain
   handshakes each way.
3. A Finder startup wait of about four seconds came from the IWM model, not
   the empty floppy drive. The GS/OS 5.25-inch driver sets IWM mode `$04`
   through `$C0ED` to make motor-off immediate. The model only accepted mode
   writes at `$C0EF`, so the driver waited out the one-second motor timer three
   times.

HDD DMA at native pace, slot ROM at 1 MHz, 8-byte cache lines and the 2 ms IWM
hold without a media check cost smaller amounts.

## Changes

Stock speed keeps its native cadence: with the accelerator off, or while any
compatibility hold forces native timing, the clock divider receives its
original inputs.

- **No 1 MHz sync while accelerated.** `iigs.sv` feeds the upstream
  `clock_divider` gated `valid`, `slot_access`, `cyareg[3:0]` and `dma_active`
  inputs when external and accelerated. I/O stays on the native bridge, one
  native commit per access, so peripheral side effects and holdoff arming are
  unchanged. Slot reads get a second preparation edge for the two-register
  HDD ROM output.
- **Primary-clock Mega II RAM.** Slow-RAM port A runs on the CPU clock. E0/E1
  RAM and shadowed writes complete in the adapter's fast path: reads in three
  primary ticks from registered data, writes staged and applied on the next
  edge that is not the video port's read edge. Native and DMA writes are
  staged the same way.
- **Posted writes and burst lines.** The cache has a four-entry merging write
  buffer behind a one-cycle retire slot. Writes retire on acceptance. Reads
  that miss, bypass reads and loader requests wait for the buffer to drain.
  A read in the cycle that retires a written byte, or a staged HDD DMA byte,
  stalls instead of hitting the old word. Lines are 32 bytes, filled by one
  four-beat burst. Bypass mode keeps one single-beat DDR read per CPU read.
- **Synchronous DDR path.** In the IIgs image only, `S_AXI_HP2_ACLK` comes from
  the machine clock and the DDR path is a single-clock AXI3 master. Genesis
  and NES keep HP2 on FCLK0. Quiescence counts only after the core reset
  request reaches the machine domain. A machine reset no longer abandons an
  AXI handshake. After a sticky fault, posted writes are dropped so the
  pre-reload drain still completes.
- **DMA.** Accelerated HDD DMA runs at three CLK14 ticks per byte, without
  the 1 MHz sync for E0/E1 or shadowed targets.
- **Sound GLU hold.** Without the sync, `$C03C–$C03F` accesses could outrun
  the GLU, which runs one host access per 16 CLK14 ticks. Lost DOC accesses
  made the ROM interrupt handler read stale values and never clear VBL, so
  GS/OS stalled at startup. The native commit for these addresses now waits
  while the GLU is busy.
- **IWM.** A new derived port, `ports/iwm_woz.sv`, latches the mode register
  on any odd address with Q6=Q7=1 while idle, except the `$C0E9` motor-on
  access. The immediate mode view, which the drives and the status register
  see on the write tick, uses the same decode. The 2 ms IWM hold applies only
  when the selected drive has media.
- **Timing structure.** No new logic drives a RAM write pin or a wide
  register enable from the CPU enable in the same cycle. The retire slot
  loads its address and byte every cycle; only its valid bit depends on the
  CPU enable. The phase ticks carry `DIRECT_ENABLE` so control-set reduction
  keeps them on CE pins, as the build's phase proof requires.

## Simulation results

The committed acceleration gates measure real 65816 loops on a synthetic ROM
with a DDR model that answers in a few cycles. They assert these ratios of
stock to maximum speed:

| Gate loop | Stock ticks | Maximum ticks | Ratio | Assertion |
| --- | ---: | ---: | ---: | --- |
| Shadow-RAM read loop | 592,636 | 26,879 | 22.0x | one tick per CPU advance |
| Store to shadowed bank 00 | 167,508 | 6,944 | 24.1x | at least 20x |
| Store to bank E1 | 167,004 | 6,944 | 24.0x | at least 20x |
| Load from bank E1 | 167,004 | 7,439 | 22.4x | three ticks per fast read |
| HDD DMA of 512 bytes into E1 | 28,680 | 6,132 | 4.7x | three CLK14 ticks per byte |

Stock values are pinned exactly. The shadow loops match the published M0.5.3
records. M0.5.3 has no record for the bank-E1 loops, so their stock values
are pinned to the first measurement on the M0.5.4 sources.

The next two tables come from profiling benches kept outside the
repository: a synthetic loop bench on the production adapter, and a boot
profile that needs the owner's private ROM and disk. They are estimates, not
regression gates. "Before" was measured on the M0.5.3 sources.

Synthetic loops, primary ticks per iteration, stock against 57 MHz. The DDR
model answers in about 25 primary cycles, an estimate of the board's HP2 path.

| Loop | Before | Now | Now, DDR latency doubled |
| --- | ---: | ---: | ---: |
| Register-only loop | 20.0x | 20.0x | 20.0x |
| JSR, PHA, PLA, RTS | 3.8x | 15.8x | 15.7x |
| 16-bit store to fast RAM | 4.2x | 17.4x | 17.4x |
| Store to E1 screen | 2.0x | 21.0x | 21.0x |
| Store to shadowed bank 01 | 2.0x | 24.0x | 24.0x |
| Copy E1 to E1 | 2.0x | 22.2x | 22.2x |
| Read-modify-write on E1 | 2.0x | 21.0x | 21.0x |
| MVN of 4 KiB | 4.0x | 12.5x | 11.1x |
| Cache-missing reads | 8.4x | 14.0x | 12.1x |
| JSL to RTL in bank E1 | 2.3x | 17.9x | 17.9x |
| Keyboard register poll | 2.0x | 12.0x | 12.0x |

Boot of the owner's System 6.0.1 HDD with the same DDR model, primary ticks:

| Configuration | 1,700 disk reads | Finder ready |
| --- | ---: | ---: |
| Stock, before | 1,233M | about 1,650M |
| 57 MHz, before | 356M | over 600M |
| Stock, now | 1,090M | about 1,450M |
| 57 MHz, now, default delay flags | 96M | about 180M |
| 57 MHz, now, all delays off | 87M | about 160M |

"Finder ready" is the end of the Finder's startup drive polling, measured the
same way for every row. The desktop is fully drawn slightly earlier.

The repository boot tests pass on the final tree. Stock HDD boot reaches the
boot-block opcode at tick 74,255,773 and the native IRQ handler at 105,391,669,
against 74,262,973 and 105,388,373 before. Stock native cycles and stock DMA
bytes no longer stretch while waiting for a DDR write acknowledgement; the
per-cycle stock cadence of the speed regressions is unchanged. The maximum-speed
HDD boot completes all 1,794 reads within 180M ticks; M0.5.3 completed 324.
The maximum-speed Arkanoid 800K floppy boot passes, reaching its boot block at
tick 241,244,069 and the native IRQ handler at 462,851,725, against
248,755,821 and 470,494,917 for M0.5.3. Floppy loading is paced by the disk
itself: with media mounted, IWM activity correctly holds native timing.

The fast regression set passes, including:

- acceleration gates with ten negative controls: slot preparation edge, IWM
  media gate, IWM mode write, IWM motor-on exclusion in the mode register and
  in the immediate mode view, native slow-RAM edge, paddle alias,
  shadow-write class, sound GLU hold, and that hold for reads;
- a sound GLU program at speeds 3 and 6 that writes DOC registers and wave
  RAM, then reads them back with the GLU read protocol;
- the cache unit test with retire-slot, read-after-write, DMA-commit, fault
  drain and loader read-back cases, including a CPU read in the cycle that
  retires the last DMA byte, with negative controls for both hit blocks;
- 40 memory-phase scenarios in each cache mode. Read pauses stop a target
  read-back during its line fill or single-beat bypass read, and stop a read
  that waits for posted writes to drain. With the cache on, that read is the
  read-back of the word just written. In bypass mode every fetch is a DDR
  read, so it is the fetch after a store;
- the DDR path test with bursts, faults, resets mid-transaction and the
  quiescence window;
- adapter, external CPU, logical cache, CPU peek, IRQ dispatch, paused
  settings, slow RAM, IWM, video, ports, native clock and build-input tests.

## Implementation and package

The first routed build of the merged change failed setup by 1.782 ns. Retired
writes reached cache RAM write pins and the write-buffer enables in the same
cycle as the CPU enable, and the slow-RAM decode reached the CPU data input.
The retire slot, staged slow-RAM writes, registered slow-RAM reads and a
reordered CPU read-data mux remove those paths. Vivado's control-set reduction
also folded the phase-0 publication enables into data logic, which broke the
build's phase proof; `DIRECT_ENABLE` on the phase ticks restores real CE pins.

The final tree builds with Vivado 2025.2 and meets timing at signoff with no
repair pass. Every export gate passes:

| Routed check | Result |
| --- | ---: |
| Worst setup slack | +0.007 ns |
| Worst hold slack | +0.034 ns |
| Worst pulse-width slack | +1.250 ns |
| Failing endpoints | 0 |
| Routed nets, routing errors | 54,203, 0 |
| Critical CDC rows | 0 |
| LUTs / flip-flops | 34,635 / 24,310 |
| RAMB36 / RAMB18 / DSP blocks | 120 / 9 / 24 |

The setup margin is as narrow as M0.5.3's. The worst path runs from the
65816 microcode ROM to a ZipGS register input, within one primary-clock
period. An earlier build of this branch missed setup by 0.079 ns and needed
one `repair_phos1_timing.py --directive AggressiveExplore` pass; use the same
pass if a rebuild misses by a few picoseconds.

The image's build id is `4D000505`. Its `ps7_init.c` hash is unchanged
(`7f046da6…`), so the existing FSBL and platform apply. The bitstream SHA-256
is `169e513532ac727b82b2bf4bee1eaf7351fa231392bebbe930699060108e1746`.

The board-test bundle is `build/firmware-core-gs-m054b.zip`. It contains the
unchanged M0.5.3 firmware, the six retained FPGA images and the new IIgs
image. Its `SHA256SUMS.txt` identifies every installed file. Required private
ROMs are under each core's `roms` directory; no games or OS disks are
included. Reproduce with:

```powershell
python scripts/port_apple_iigs_core.py --check
python scripts/build_core_gs.py --image apple-iigs --build-id 4D000505 --output build/core-gs-m054h/hardware
python scripts/package_core_gs.py --hardware build/core-gs-m054h/hardware --workspace build/core-gs-m053/vitis --build-id 4D000503 --abi-minor 22 --include-nes --suffix core-gs-m054b --output build/firmware-core-gs-m054b --selection-manifest build/core-gs-m054h/hardware/core-selection.json --reuse-image supervisor=build/core-gs/hardware/supervisor --reuse-image c64-pal=build/core-gs/hardware/c64-pal --reuse-image gbc=build/core-gs/hardware/gbc --reuse-image vectrex=build/core-gs/hardware/vectrex --reuse-image genesis-ntsc=build/core-gs/hardware/genesis-ntsc --reuse-image genesis-pal=build/core-gs/hardware/genesis-pal --reuse-image nes=build/core-nes-m051/hardware/nes
```

## Open items

- M0.5.6 HDD boot, usable Finder, mouse/keyboard and window drawing at 57 MHz
  are owner-confirmed on the board. Remaining checks cover sound, floppies,
  ZipGS controls and core switching at stock and maximum speed.
- The DDR latency used in these figures is an estimate. The cache keeps
  hit, miss and wait counters that could be exposed to measure it on the board.
- Accelerated I/O no longer waits for the 1 MHz sync. Software that times
  itself by I/O access spacing may run differently; the speaker, paddle,
  counter, IRQ and IWM holds still restore native timing where they apply.
- The last second of the Finder startup wait is genuine IWM behavior with a
  5.25-inch drive reported as attached.
