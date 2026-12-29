# Standalone Multitini in an Apple II slot

The supervisor and every SD core configure the entire Zynq PL. V18 and Y20
are dedicated inputs with no internal bias. Neither software nor the running
machine controls them. Both drawings strap PUDC_B high, disabling weak PL
pull-ups during configuration. After configuration, UNUSEDPIN is PULLNONE.

| Pad or signal | ONE A3 | ONE+ B1 |
| --- | --- | --- |
| V18 | R133 pulls OE# high. U133–U533 are disabled. | R1433 pulls OE_EN low. U733 keeps XCVR_OE# high even when BUS_GOOD is high. |
| Y20 | R434 pulls OE_AUX low, disabling the U234 translator. | R2334 pulls DMAO_EN high. U334 releases its open-drain output, R2434 pulls it high on the 5 V side, and U434 passes DMA IN to DMA OUT. |
| U17, V17 | DIR_A and DIR_D low select slot-to-FPGA. | Both directions are low. R233 and R133 also select slot-to-FPGA while unconfigured. |
| Address, data and R/W | High impedance behind disabled translators. | High impedance behind disabled transceivers. |
| U19, T21, U21, T22, W22 | Unconnected on sheet 12. | The configured shell holds the five U334 assertion commands high. External pull-ups release IRQ#, NMI#, RDY#, DMA# and INH# during configuration. |
| U22, V22, W21, U20, V20, V19 | High impedance behind the auxiliary translator. | Sense inputs behind one-way Schmitt buffers. U22 and V19 have exchanged IRQ# and DMA# functions. |
| Clocks and selects | Inputs behind U533. | U533 sends clocks and selects toward the FPGA. V13, W13 and Y13 (IOSTRB#, IOSEL#, DMA IN) are unused PL pins with no pull. |
| W20 | High drives Q234 on and releases host RESET#. R2434 pulls the gate down when the pad is high impedance. | High also releases RESET#. R1634 pulls the gate down during configuration. |

**Host reset during a full core load.** With the Apple powered, both boards'
external Q234/U134 circuits can assert Apple RESET# from power-up until the
PL drives W20 high. The same circuit can assert RESET# again while PCAP
replaces the full design. FPGA logic cannot hold W20 high during global
tristate. The bus buffers stay disabled and the B1 DMA grant path remains
available in those intervals. A hardware measurement is needed to establish
the reset pulse width on a given board. A host reset during a full core load
is acceptable for this standalone deployment.

The electrical references are sheets 12, 13 and 32–34 of the A3 drawing
(fd745e65, SHA-256 `92936572731a7ca88408b2b8fd573cfb6459d3bf83c6e5b0519aadc25f3e7fc9`)
and the B1 drawing (bd19acbc, SHA-256
`20852c6da848060fee22a68a3695cb8d9ba240d7cf4fc54a833c448a1b2fa086`).

## Loader and boot policy

The ARM reads pulled-up MIO16/17 twice. Stable 11 permits existing A3
payloads, and stable 00 requires an AXSS write of 0x41334231 in the PCAP
header. Mixed or unstable straps disable core loading. Manual selection and
autoboot check the candidate before quiescing the current machine. The loader
also checks the exact CRC-verified buffer before any DevCfg operation,
including on rollback.

The firmware retains the v2 Multitini manifest and product identity.
Its loaded ARM executable carries APPLETINI-A3B1-COMPAT-V1. B1 installation
and switching require companion boot software that permits Multitini.
The separate `BOOT.BIN` asset is Golden B2.0.8 from the Appletini
[1.4.0dev21 prerelease](https://github.com/hasseily/appletini-one/releases/tag/1.4.0dev21).
Verify it with `BOOT.BIN.sha256` before an optional Golden update.

The package audit reads both firmware copies from the runtime ZIP and
runs the production `mb_require_b1_capability()` on each. It exercises the
SD loader directly with each archived PCAP file and its own `core.cfg`.
To test the same bytes with the production Bootgen validator, it also
substitutes each complete SD payload into a temporary copy of the
firmware's PL partition and regenerates the manifest CRC.

## Release inputs

The ARM version is `M0.9.2`, build `4D000902`, ABI 0.28.
The FPGA feature IDs and claimed ABIs follow the selected machine sources.

| Image | FPGA ID | ABI |
| --- | --- | --- |
| Supervisor | 4D009947 | 0.28 |
| C64 PAL and NTSC, four-clock CPU | 4D00C906 | 0.28 |
| Game Boy Color, Vectrex, Genesis PAL and NTSC | 4D000300 | 0.21 |
| NES | 4D000501 | 0.22 |
| Apple IIgs | 4D000934 | 0.28 |
| ZX Spectrum | 4D000867 | 0.28 |
| Atari 800XL, 320XE, 320XE VCOUNT compatible | 4D00086A, 4D000869, 4D00086B | 0.28 |
| Amiga ECS and AGA | 4D000871 | 0.28 |
| Amiga AGA with AP68040 | 4D00A947 | 0.28 |

Use Python 3.11 or newer, ACME and AMD Vivado, Vitis and Bootgen 2025.2.
M0.9.2 retains the M0.9.1 supervisor and 14 SD images. The IIgs comes
from GS934. Use the sealed per-image sources for FPGA rebuilds. The
release manifest records SHA-256 hashes for the original input archives.

Build the ARM applications with `scripts/create_vitis_workspace.py` using
the supervisor XSA in `MULTITINI_XSA`, `MULTITINI_VITIS_WORKSPACE` set to
the absolute path of `build/p92v`, `MULTITINI_SD_SYNC_PROFILE=0` and
`MULTITINI_SKIP_GOLDEN=1`. Run `python scripts/test_b1_runtime.py --out build/p92q`
with `--appletini` pointing to Appletini ONE commit
`1667c119ead9dc14dc0fce82b486201cadf6d7d2`. Place the host CTest log in
`build/p92q/host-regressions.log` and the Golden asset in `build/p92q/golden`.
The release uses `build/Multitini-083.zip` for B1 negative controls.

Build the SmartPort ROM with
`python scripts/build_apple_iigs_smartport_rom.py --asset-dir build/p92q/smartport`.
Run `python scripts/package_m092.py` with `firmware`, `finalize` and then
`audit`. The script pins the M0.9.1 evidence ZIP and both GS934 archives
in `build`. Use `--supervisor` to select the extracted supervisor directory
and `--checkpoint build/g934/p/apple-iigs/multitini_one_impl.dcp` to select
the routed IIgs checkpoint.

Each FPGA evidence directory contains the sealed sources, build settings,
logs, routed reports, final checkpoint, bitstream and XSA. To repeat the
physical pin checks, run Vivado in batch mode with
`-source scripts/audit_slot_checkpoint.tcl -tclargs <checkpoint> <report>`.

For images that needed a second timing pass, the `reports/refine-*`
directory records the original build log, checkpoint hash, physical
implementation commands and signoff script. The final timing reports use
the normal clocks and margins for that machine. The package checks the
generated SD payload against the bitstream embedded in its XSA.
