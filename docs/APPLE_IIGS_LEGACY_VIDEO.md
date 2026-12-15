# IIgs legacy graphics

The IIgs VGC renders text, lores, HGR and DHGR alongside SHR. All modes use
the same native raster and the 724x496 frame transport. CPU acceleration does
not select a different renderer.

## Border and mode changes

The VGC uses the current low nibble of `$C034` at every border pixel.
Clearing `$C029` bit 7 on lines 192 through 199 exposes the legacy bottom
border. The legacy column counter continues during SHR. The VGC fetches
the upcoming SHR control byte and palette during blanking even in legacy
mode. The IRQ gate still depends on the live SHR enable.

Pure legacy frames retain the original 560 dots. Pure SHR retains 640
dots. A frame using both modes in the 640×200 raster uses the mixed
rendering for all rows, including rows above the first switch.
In mixed frames each 14-dot legacy cell spans 16 output dots. Each dot
averages the source colors in proportion to the area it covers, with
weights rounded to sixteenths. This softens fine legacy detail.

The display stage samples mode at H=0. Entry to SHR shifts the image
left and return to legacy shifts it right. The initial offset is estimated
at nine 320-mode dots, or 18 on the 640-dot grid. Each native line retains
53/64 of the remaining displacement, including through blanking. Early
reversals retain the current position. These values are estimates from
CRT photos. The stage delays coordinates and sync with the pixels on the
existing core clock. It does not feed back into guest timing.

HP3 stores a native row at each even index and a mixed candidate at each
odd index. The completed-frame mailbox carries the selection bit into
the control domain. The four-slot ring saves it with that frame. The
reader latches it with the published slot. Both display rows read the
chosen row. The 724×496 allocation, 768-pixel stride and clock domains
stay the same. Other cores leave `ROW_VARIANTS` disabled.

* `scripts/test_apple_iigs_video.py` checks both pixel paths, line timing,
  both directions of motion, early reversals and standard changes.
* `scripts/test_apple_iigs_video_bridge.py` checks pure and late-switch
  frames through the DDR ring, including stalls and interrupted captures.
* `scripts/test_apple_iigs_shr_edges.py` changes the border every 42 raw
  dots through the VGC, display stage and normalizer in NTSC and PAL.
* `scripts/test_apple_iigs_ports.py --test vgc-irq` checks 21 committed
  border changes and uncommitted bus cycles on the native register path.

Board checks still needed include TEXT80 and HGR fine patterns, both
settled edges on a CRT and the animated lower border of Xmas Demo 1990.

## Missing graphics diagnosis

The owner reported a blank picture while Choplifter continued running from
`8-bit Games.hdv`, both at Stock without ZipGS and with acceleration. A
read-only UART capture identified IIgs FPGA `4D000600`, ABI 0.22, complete
724x496 frames and no video drops, underruns, AXI or frame-engine errors.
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
