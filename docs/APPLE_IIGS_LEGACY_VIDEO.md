# IIgs legacy graphics

The IIgs VGC renders text, lores, HGR and DHGR alongside SHR. All modes use
the same native raster and the 832x496 frame transport. CPU acceleration does
not select a different renderer.

The fixed text, background, border and lores colors follow
[Apple IIgs Technical Note 63, Table 1](https://apple2.gs/technotes/tn-iigs-063/).
The DHGR decoder uses the same 16 colors in its own index order.
SHR keeps the palettes that software writes to video RAM.

## Border and mode changes

The VGC samples the current low nibble of `$C034` on every pixel clock,
including during active video. The display stage keeps this color stream
separate so a border write near either edge cannot pull in picture data.
Clearing `$C029` bit 7 on lines 192 through 199 exposes the legacy bottom
border. The legacy column counter continues during SHR. The VGC fetches
the upcoming SHR control byte and palette during blanking even in legacy
mode. The IRQ gate still depends on the live SHR enable.

Legacy and SHR share a 640-dot display width on the IIgs. The VGC still
generates 560 legacy dots. The display stage expands every 14-dot legacy
cell to 16 dots, even on a screen that stays in TEXT or HGR. Each output
dot averages the source colors in proportion to the area it covers, with
weights rounded to sixteenths. This softens fine legacy detail. Settled
SHR pixels pass through unchanged.

The border uses the same 16 display dots per slow cycle in both modes.
The horizontal phase estimate comes from the Split segment of Xmas Demo
1990. After matching the stationary logo to a recording of a IIgs, the
two settled color joins were about 33 display dots late. The display stage
reads the border two slow cycles (28 raw ticks) ahead of the legacy
picture, plus one tick for the registered color to reflect the write.
It accounts for the two extra ticks at the end of the last slow cycle.
This keeps the counter reads, CPU writes and image positions unchanged.
The reference shows the legacy bottom border. The same phase on the
other borders and in SHR still needs a hardware comparison.

To check the phase, run the second entry on the Xmas disk at stock speed.
On settled flag rows the 832-dot frame should have blue at x=32..287,
white at 288..543 and red at 544..799. All three stripes are 256 dots wide
with 32 dots left over at each end. In a 1664-pixel capture the joins should
be near x=576 and x=1088. The first rows move as the CRT settles.

The display stage samples mode at H=0. Entry to SHR shifts the image
left and return to legacy shifts it right. The initial offset is estimated
at nine 320-mode dots, or 18 on the 640-dot grid. Each native line retains
53/64 of the remaining displacement. Blanking and the frame boundary
do not reset the position. A switch two lines before the picture leaves
198/16 dots of shift on the first active line when starting from rest.
Early reversals retain the current position. These values are estimates
from CRT photos. The stage delays coordinates and sync with the pixels on
the existing core clock. It does not feed back into guest timing.

The normalizer duplicates each corrected line before HP3 capture. Both
copies include the same shift. Each 832x496 frame uses a stride of 832 pixels
and fits in the same four-slot ring. The picture occupies x=96..735.

With Fill screen enabled, the frame engine saves the last processed border
pixel of each output slot. The reader switches this RGB565 sample with the
slot at vertical blank. The outer area repeats that sample, including any
persistence, blur and glow. Scanlines and the mask continue across the edge
with viewport-relative phase. The UI and decorative border keep priority.
The fill is a single color per frame. Raster writes remain visible inside
the captured border.

* `scripts/test_apple_iigs_video.py` checks 560-to-640 filtering, line timing,
  both directions of motion, early reversals, standard changes and the
  Split write positions on synthetic border rows.
* `scripts/test_apple_iigs_video_bridge.py` checks switches in blanking
  ahead of single-mode pictures through the DDR ring, including stalls
  and interrupted captures.
* `scripts/test_apple_iigs_shr_edges.py` changes the border every three slow
  cycles and checks 48-dot spans through the VGC, display stage and
  normalizer in NTSC and PAL.
* `scripts/test_apple_iigs_ports.py --test vgc-irq` checks 21 committed
  border changes and uncommitted bus cycles on the native register path.

Board checks still needed include TEXT80 and HGR fine patterns, both
settled edges on a CRT and the animated lower border of Xmas Demo 1990.

## Missing graphics diagnosis

The owner reported a blank picture while Choplifter continued running from
`8-bit Games.hdv`, both at Stock without ZipGS and with acceleration. A
read-only UART capture identified IIgs FPGA `4D000600`, ABI 0.22, complete
832x496 frames and no video drops, underruns, AXI or frame-engine errors.
The live capture used accelerated ZipGS; the Stock result is the owner's
separate observation.

Vivado 2025.2 reported undriven `GR`, `lores_mode` and `dhires_mode` nets in
the VGC. These signals were referenced before their net declaration
assignments. RTL simulation rendered HGR correctly, but synthesis removed
the graphics shift registers and the DHGR color lookup. The same warnings
appear in the original IIgs build, before the SHR border changes.

The reproducible port now declares those three nets before their first use
and retains their original expressions as continuous assignments. This
changes no clock, reset, enable, memory interface or pixel/address formula.
The pinned upstream source stays unchanged.

## Evidence and limits

An isolated Vivado functional netlist of the original VGC produces black
for an all-white HGR test. The corrected netlist produces all 531 checked
white pixels on the same scanline using AMD's functional simulation library.
The `scripts/test_apple_iigs_legacy_video.py` regression checks 25 cases
and 12,775 interior pixels from the synthesized VGC. It covers HGR, lores,
double-lores, DHGR monochrome/color, 40/80-column text, mixed graphics/text,
SHR 320/640 and successive mode changes. It also checks 2,282 edge pixels
and 478 pixels around two switches in a single scanline. The first cell
after each intra-line switch is excluded from the color check. The test
uses synthetic ROM and memory. The runner checks assertions even when Xsim exits zero.
RTL tests separately cover native video timing, synchronous slow RAM, HGR
page selection, PAL/NTSC and the source normalizer. SHR 320/640/fill tests
retain all image pixels and border bands in both standards.

The isolated correction restores 163 LUTs, 38 flip-flops and one RAMB36
that had been optimized away. These are isolated synthesis differences,
not whole-image utilization or timing results.

Functional netlist tests catch this failure where RTL-only tests do not.
They do not establish routed timing or confirm Choplifter on the board.
Hardware acceptance must use the newly built IIgs image and its matching
`core.cfg`, then check text, lores, HGR, DHGR and return to the SHR desktop.
The ARM firmware, SmartPort ROM and other machine images need no logic
changes for this correction.
