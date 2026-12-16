#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Reproduce narrow Xilinx/runtime-ROM ports of the pinned MiSTer Apple IIgs."""
from __future__ import annotations
import argparse
import difflib
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
UPSTREAM = ROOT / "third_party/apple-iigs/upstream"
PORTS = ROOT / "hdl/core/apple_iigs/ports"
NOTICE = "// Multitini port, 2026-10-14: reproduced by scripts/port_apple_iigs_core.py.\n"

def upstream(relative: str) -> str:
    return (UPSTREAM / relative).read_text(encoding="utf-8")

def replace(text: str, before: str, after: str, count: int = 1) -> str:
    if text.count(before) != count:
        raise ValueError(f"Pinned Apple IIgs source changed at {before!r}: {text.count(before)} occurrences")
    return text.replace(before, after)

def normalize(text: str) -> str:
    return "\n".join(line.rstrip() for line in text.splitlines()) + "\n"

def rom_inputs(address_width: int = 12) -> str:
    return f"input load_rom_clk,\ninput load_rom_we,\ninput [{address_width-1}:0] load_rom_addr,\ninput [7:0] load_rom_data,\n"

def generate_iigs() -> str:
    text = upstream("rtl/iigs.sv")
    text = replace(text, "module iigs\n", NOTICE + "module iigs\n")
    text = replace(text, "   input              reset,", "   // Runtime auxiliary ROM upload, only while the machine is held in reset.\n" +
                   "   // 0000=CHAR,1000=ADB3,2000=HDD,3000=ADB1; each window is 4KiB.\n" +
                   rom_inputs(16) + "output cpu_valid,\noutput [9:0] video_x,\noutput [8:0] video_y,\noutput video_pal,\noutput [6:0] video_left,\n" +
                   "output [11:0] video_border,\n   input              reset,")
    # Keep the external raw bus cadence visible to the memory adapter. Every
    # internal bus side effect and CPU CE uses the completed cadence instead.
    text = re.sub(r"(?<!\.)\bphi2\b", "bus_phi2", text)
    text = replace(text, "  output bus_phi2,", "  output phi2,")
    text = replace(text, "assign bus_phi2 = ph2_en;", "assign phi2 = ph2_en;\nwire bus_phi2 = ph2_en & (~mem_stall | reset);\n" +
                   "assign cpu_valid = cpu_vpa | cpu_vda | hdd_dma;\nassign video_x = H;\nassign video_y = V;\nassign video_pal = C02BVAL[4];")
    # A C034 commit and the VGC pixel strobe share an edge. The old color
    # belongs to that pixel, the written color to the following pixel.
    text = replace(text, "BORDERCOLOR=dout[3:0];", "BORDERCOLOR <= dout[3:0];")
    text = replace(text, "`ifdef VERILATOR\ndpram #(.widthad_a(17),.prefix(\"slow\"),.p(\" e\")) slowram\n`else\nbram #(.widthad_a(17)) slowram\n`endif", "apple_iigs_slowram slowram")
    text = replace(text, "        .wren_a(slowram_we),", "        .wren_a(slowram_we & bus_phi2),")
    text = replace(text, "  wire adb_strobe_mux = adb_read | adb_strobe;", "  wire adb_strobe_mux = (adb_read | adb_strobe) & ~mem_stall;")
    text = replace(text, "`ifdef VERILATOR\n        .ce_a(slowram_ce),\n`else\n        .enable_a(slowram_ce),\n`endif", "        .enable_a(slowram_ce),")
    text = replace(text, "vgc vgc(\n", "vgc vgc(\n        .video_left(video_left),\n        .video_border(video_border),\n        .load_rom_clk(load_rom_clk),\n        .load_rom_we(load_rom_we & (load_rom_addr[15:12]==4'h0)),\n        .load_rom_addr(load_rom_addr[11:0]),\n        .load_rom_data(load_rom_data),\n")
    text = replace(text, "  adb adb(\n", "  adb adb(\n          .load_rom_clk(load_rom_clk),\n          .load_rom_we(load_rom_we & ((load_rom_addr[15:12]==4'h1) | (load_rom_addr[15:12]==4'h3))),\n          .load_rom_bank(load_rom_addr[13]),\n          .load_rom_addr(load_rom_addr[11:0]),\n          .load_rom_data(load_rom_data),\n")
    text = replace(text, "    hdd hdd(\n", "    hdd hdd(\n        .load_rom_clk(load_rom_clk),\n        .load_rom_we(load_rom_we & (load_rom_addr[15:12]==4'h2)),\n        .load_rom_addr(load_rom_addr[11:0]),\n        .load_rom_data(load_rom_data),\n")
    text = smartport_iigs(text)
    return normalize(mmu_state_iigs(external_cpu_port(text)))


def smartport_iigs(text: str) -> str:
    """Keep native slot timing and DMA, widen only the slot-7 controller bus."""
    text=replace(text,"output [15:0] HDD_SECTOR", "output [31:0] HDD_SECTOR")
    for direction,name in (("output","HDD_READ"),("output","HDD_WRITE"),("input","HDD_MOUNTED"),("input","HDD_ACK")):
        text=re.sub(rf"({direction}\s+)\[1:0\](\s+{name})",r"\g<1>[7:0]\2",text)
    text=replace(text,"input [7:0]   HDD_ACK,", "input [7:0]   HDD_ACK,\n  input [7:0] HDD_ERROR=8'd0,")
    text=replace(text,"logic [15:0]        hdd_dma_addr;", "logic [23:0]        hdd_dma_addr;")
    text=replace(text,"hdd_dma ? {DMAREG, hdd_dma_addr} : cpu_addr", "hdd_dma ? hdd_dma_addr : cpu_addr")
    text=replace(text,".IO_SELECT(io_select[7]),", ".IO_SELECT(io_select[7] | hdd_expansion_select),")
    text=replace(text,".DMA_ADDR(hdd_dma_addr),", ".DMA_ADDR(hdd_dma_addr),\n        .DMA_BANK(DMAREG),")
    text=replace(text,".sd_ack(HDD_ACK)", ".sd_ack(HDD_ACK),\n        .sd_error(HDD_ERROR)")
    text=replace(text,"wire       hdd_dma;", """wire       hdd_dma;
// A Cn access selects that slot's C800 firmware. CFFF releases ownership
// after its data phase. Internal/other slots never inherit slot-7 ownership.
reg hdd_expansion_owner=1'b0;
wire hdd_slot_bank=bank_bef==8'h00 || bank_bef==8'h01 || bank_bef==8'he0 || bank_bef==8'he1 ||
    (CYAREG[4] && bank_bef<RAMSIZE && bank_bef<8'he0);
wire hdd_expansion_select=hdd_expansion_owner && hdd_slot_bank && !inhibit_cxxx &&
    !CXROM && SLTROMSEL[7] && addr_bef>=16'hc800 && addr_bef<=16'hcfff;
always @(posedge CLK_14M) begin
    if(reset)hdd_expansion_owner<=0;
    else if(bus_phi2 && !hdd_dma && hdd_slot_bank && !inhibit_cxxx)begin
        if(addr_bef==16'hcfff)hdd_expansion_owner<=0;
        else if(addr_bef>=16'hc100 && addr_bef<16'hc800)
            hdd_expansion_owner<=io_select[7];
    end
end""")
    text=replace(text,"(io_select[7] == 1'b1 | device_select[7] == 1'b1 | (hdd_dma & hdd_dma_we))", "(io_select[7] | hdd_expansion_select | device_select[7] | (hdd_dma & hdd_dma_we))")
    return text

def external_cpu_port(text: str) -> str:
    text=replace(text,"module iigs\n", "module iigs #(parameter RAMSIZE=128, parameter EXTERNAL_CPU=0, parameter SPLIT_READ=0, parameter integer MAX_ACCEL_SPEED=6)\n")
    text=replace(text,"   parameter RAMSIZE = 128; // 16x64k = 1MB, max = 127x64k = 8MB", "   // RAMSIZE is retained as a configurable module parameter above.")
    text=replace(text,"output cpu_valid,", """// External CPU mode uses the primary clock. The adapter holds the native
// bus stable, commits it once on CLK_14M, then consumes the return toggle.
input CPU_CLK=1'b0,
input CPU_CE=1'b0,
input CPU_PUBLISH=1'b0,
input [7:0] CPU_DIN=8'hFF, CPU_DIN_L0=0, CPU_DIN_OTHER=0,
input CPU_DIN_USE_L0=0,
input NATIVE_COMMIT=1'b0,
output [2:0] cpu_speed,
output cpu_fast_cycle,
// A fast CPU enable that is not a native retirement, and the primary edge
// equivalent to the CLK_14M rise (one edge per native commit or DMA cycle).
input CPU_FAST_CE=1'b0,
input NATIVE_EDGE=1'b0,
// Primary-clock Mega II RAM path: direct E0/E1 RAM reads, and E0/E1 or
// shadowed writes, complete on CPU_CE without the native bridge. A read
// completes from registered port-A data (ready/data are registers). A write
// is staged and written on a later edge; pending is high while it is staged
// and no store may retire while it is pending on NATIVE_EDGE.
output cpu_slowram_read,
output cpu_slowram_write,
output cpu_slowram_ready,
output [7:0] cpu_slowram_data,
output cpu_slowram_pending,
// A native peripheral cannot take another host access yet (sound GLU busy).
output cpu_native_hold,
// Slot reads whose device output is registered twice need two native
// preparation edges before the capture edge.
output cpu_native_two_edge,
output cpu_memory_cycle,
output [23:0] cpu_logical_addr,
output cpu_vector_n,
output cpu_local_read,
output [7:0] cpu_local_data,
output reg [7:0] native_read_data,
output reg native_return_toggle,
output cpu_valid,""")
    text=replace(text,"wire bus_phi2 = ph2_en & (~mem_stall | reset);", """// External-CPU PH2 reaches bus_phi2 only during HDD DMA. DMA holds the
// divider's fast-escape guard off (accelerated: cd_valid=0; native:
// cd_dma_active=1), so ph2_en equals its registered pulse. Using the register
// keeps the CPU address decode out of DMA-time peripheral strobes.
wire bus_phi2 = EXTERNAL_CPU
    ? (hdd_dma ? (ph2_en_reg & ~mem_stall) : (NATIVE_COMMIT & ~reset))
    : (ph2_en & (~mem_stall | reset));
// A DMA transaction never creates a CPU response. CPU CE must also stay low
// until DMA relinquishes the address bus, enforced independently by RDY_IN.
always @(posedge CLK_14M) begin
    if (reset) begin native_read_data<=0; native_return_toggle<=0; end
    else if (EXTERNAL_CPU && NATIVE_COMMIT && !hdd_dma) begin
        native_read_data<=cpu_din;
        native_return_toggle<=~native_return_toggle;
    end
end
assign cpu_speed = accel_active ? eff_speed_code : 3'd0;
assign cpu_logical_addr = cpu_addr;
assign cpu_vector_n = cpu_vpb;
assign cpu_local_read = IO && !we && zip_unlocked && (addr_bef[7:3]==5'b01011);
assign cpu_local_data = zip_rdata;
// CPU retirement depends on the logical bank and window. The physical MMU
// separately chooses aux and LC bank, translates A12 and selects shadow
// copies. None of those choices changes whether an installed RAM access can
// execute at CPU speed. Keep them off the live CPU enable path.
wire cpu_installed_ram = cpu_addr[23:16] < RAMSIZE && cpu_addr[23:16] < 8'he0;
wire cpu_mega2_bank = cpu_addr[23:17] == 7'h70;
wire cpu_ram_bank = cpu_installed_ram || cpu_mega2_bank;
wire cpu_iolc_bank = cpu_mega2_bank || (!shadow[6] &&
    (cpu_addr[23:17] == 0 || (CYAREG[4] && cpu_installed_ram)));
wire cpu_cxxx = cpu_addr[15:12] == 4'hc;
wire cpu_lc_window = cpu_addr[15:14] == 2'b11 && !cpu_cxxx;
wire cpu_lc_rom = RDROM || !cpu_vpb;
// All mapped Cxxx cycles go through the native bridge, including internal
// slot ROM and CFFF. The ZIP register read and fast IWM have their own gates.
wire cpu_direct_ram = cpu_ram_bank && !(cpu_iolc_bank &&
    (cpu_cxxx || (cpu_lc_window && !cpu_we_n && !LC_WE)));
wire cpu_direct_rom = cpu_addr[23:17] == 7'h7f ||
    (!rom_select && cpu_addr[23:17] == 7'h7e) ||
    (cpu_iolc_bank && cpu_lc_window && cpu_lc_rom);
// The read-only CPU decode supplies ROM eligibility even on native cycles
// that fetch DDR data: internal slot ROM, C800 and IRQ dispatch at C071-C07F.
// An external slot response never selects any MMU ROM. Only the DMA master
// uses the physical-bus decode while it owns the bus.
wire cpu_ddr_request = (cpu_direct_ram && !cpu_mega2_bank) || (cpu_we_n && (|cpu_peek_rom));
assign cpu_memory_cycle = cpu_valid && ((EXTERNAL_CPU && !hdd_dma) ?
    cpu_ddr_request : (fastram_ce || (rom_ce && !we)));
assign cpu_slowram_read = EXTERNAL_CPU && !hdd_dma && valid && cpu_we_n && cpu_mega2_bank &&
    !cpu_cxxx && !(cpu_lc_window && cpu_lc_rom) && !twgs_sel;
// Every MMU-selected slow-RAM store is either direct Mega II RAM or an
// actual shadow copy. Only this side-effect strobe needs the physical decode.
assign cpu_slowram_write = EXTERNAL_CPU && !hdd_dma && valid && !cpu_we_n && slowram_ce;
wire cpu_legacy_fast_memory = !mapped_cxxx && (!slowram_ce || (!we && fastram_ce)) &&
    (fastram_ce || rom_ce);
assign cpu_fast_cycle = !hdd_dma && (!valid || cpu_local_read ||
    (EXTERNAL_CPU ? (cpu_direct_ram || cpu_direct_rom) : cpu_legacy_fast_memory));
// hdd.sv registers slot ROM twice (address -> rom_dout -> D_OUT) and its
// register mirror once. Without the 1 MHz sync the native bridge must give
// these reads a second preparation edge before its capture edge.
assign cpu_native_two_edge = !we && ((|io_select) || (|device_select) || hdd_expansion_select);
// The cache and slow-RAM write byte. Unlike dout it never passes through the
// I/O read mux (cpu_din); only write cycles consume it.
wire [7:0] cpu_bus_write_byte = (hdd_dma & hdd_dma_we) ? HDD_DO : cpu_dout;
// The sound GLU runs one host access per DOC oscillator slot (osc_en, every
// 16 CLK_14M). Without the 1 MHz sync an accelerated CPU reaches C03C-C03F
// again before that access ran, so a register/RAM write is lost or lands at
// a moved address and a read returns stale data. Hold the next GLU access
// on the native bridge until the GLU is idle. Stock timing is unchanged.
assign cpu_native_hold = external_accel && native_snd_sel && snd_busy;
""")
    # External CPU mode clocks slow-RAM port A from the primary clock. Every
    # port-A write is staged: a fast store on CPU_FAST_CE, or a native/DMA
    # commit on its CLK_14M edge, captures {address,data} from the held bus on
    # that edge. The write lands on the next primary edge that is not
    # NATIVE_EDGE (the video port's read edge) and exactly once per commit.
    # WEA, ENA and DIA then come from registers, never from CPU/MMU decode or
    # cpu_ce in the same cycle, and no write meets a same-edge video read.
    text=replace(text,"/* verilator lint_off PINMISSING */\napple_iigs_slowram slowram\n", """wire slowram_wr_set;
reg slowram_wr_pending = 1'b0;
reg [16:0] slowram_wr_addr = 17'd0;
reg [7:0] slowram_wr_data = 8'd0;
wire slowram_wren_a = EXTERNAL_CPU ? (slowram_wr_pending & ~NATIVE_EDGE) : (slowram_we & bus_phi2);
/* verilator lint_off PINMISSING */
apple_iigs_slowram slowram
""")
    text=replace(text,"        .clock_a(CLK_14M),", "        .clock_a(EXTERNAL_CPU ? CPU_CLK : CLK_14M),")
    text=replace(text,"        .address_a({bank[0], addr}),", "        .address_a((EXTERNAL_CPU && slowram_wr_pending) ? slowram_wr_addr : {bank[0], addr}),")
    text=replace(text,"        .data_a(dout),", "        .data_a(EXTERNAL_CPU ? slowram_wr_data : dout),")
    text=replace(text,"        .wren_a(slowram_we & bus_phi2),", "        .wren_a(slowram_wren_a),")
    # Port A reads its (live or staged) address on every primary edge, so the
    # MMU decode never reaches the block-RAM enables. Consumers use q_a only
    # while slowram_ce selects it, and each bank still enables by address.
    text=replace(text,"        .enable_a(slowram_ce),", "        .enable_a(EXTERNAL_CPU ? 1'b1 : slowram_ce),")
    text=replace(text,"        .enable_b(ce_pix)\n);\n/* verilator lint_on PINMISSING */\n", """        .enable_b(ce_pix)
);
/* verilator lint_on PINMISSING */
// External mode enables port A on every primary edge: q_a always holds the
// last (live or staged) address, and no MMU decode reaches the enables.
// Fast E0/E1 reads: the first held edge with no staged write (and no CPU_CE)
// reads the live address and arms; the next edge registers port A's output;
// the CPU completes from that register on the third edge. The bus and its
// MMU mapping cannot change while CPU_CE is low: soft switches change only
// on retired native cycles, and DMA clears the flags. The CPU data input and
// its select therefore see only registers on this path.
reg slowram_rd_armed = 1'b0;
reg slowram_rd_ready = 1'b0;
reg [7:0] slowram_rd_data = 8'd0;
generate if (EXTERNAL_CPU) begin : g_slowram_fast
  assign slowram_wr_set = slowram_we & slowram_ce &
      ((bus_phi2 & NATIVE_EDGE) | (CPU_FAST_CE & cpu_slowram_write));
  always @(posedge CPU_CLK) begin
    // A staged tuple is held until it is written. The edge that writes it may
    // stage the next store; on a NATIVE_EDGE that defers it the adapter
    // retires no write, and native/DMA commits are four primary edges apart.
    if (!slowram_wr_pending || !NATIVE_EDGE) begin
      slowram_wr_addr <= {bank[0], addr};
      slowram_wr_data <= cpu_bus_write_byte;
    end
    slowram_wr_pending <= slowram_wr_set | (slowram_wr_pending & NATIVE_EDGE);
    if (reset || CPU_CE || hdd_dma) begin
      slowram_rd_armed <= 1'b0;
      slowram_rd_ready <= 1'b0;
    end else begin
      slowram_rd_armed <= cpu_slowram_read & ~slowram_wr_pending;
      slowram_rd_ready <= slowram_rd_armed;
    end
    if (slowram_rd_armed) slowram_rd_data <= slowram_dout;
  end
end else begin : g_slowram_legacy
  assign slowram_wr_set = 1'b0;
end endgenerate
assign cpu_slowram_ready = EXTERNAL_CPU && slowram_rd_ready;
assign cpu_slowram_data = slowram_rd_data;
assign cpu_slowram_pending = EXTERNAL_CPU && slowram_wr_pending;
""")
    # External CPU acceleration has no physical Mega II bus to synchronize
    # with. While accelerated, the divider sees no slow-class cycle, so IO,
    # E0/E1, shadow writes and slot space never wait for the 1 MHz PH0 sync,
    # and CYAREG motor-detect bits cannot force 1 MHz. Accelerated HDD DMA
    # runs 3-tick cycles, the floor of hdd.sv's two-register sector pipeline.
    # Native timing (fast_thresh==4) feeds the upstream inputs unchanged.
    text=replace(text,"clock_divider clk_div_inst (\n", """wire external_accel = EXTERNAL_CPU && fast_thresh != 4'd4;
wire [7:0] cd_cyareg = external_accel ? {CYAREG[7:4], 4'b0000} : CYAREG;
wire [3:0] cd_fast_thresh = (external_accel && hdd_dma) ? 4'd2 : fast_thresh;
wire cd_dma_active = external_accel ? 1'b0 : hdd_dma;
wire cd_slot_access = external_accel ? 1'b0 : slot_delay_this;
wire cd_valid = external_accel ? 1'b0 : valid;
wire ph2_en_reg;
clock_divider clk_div_inst (
""")
    text=replace(text,"    .ph2_en(ph2_en),\n","    .ph2_en(ph2_en),\n    .ph2_en_reg(ph2_en_reg),\n")
    text=replace(text,"    .cyareg(CYAREG),","    .cyareg(cd_cyareg),")
    text=replace(text,"    .fast_thresh(fast_thresh),","    .fast_thresh(cd_fast_thresh),")
    text=replace(text,"    .dma_active(hdd_dma),","    .dma_active(cd_dma_active),")
    text=replace(text,"    .slot_access(slot_delay_this),","    .slot_access(cd_slot_access),")
    text=replace(text,"    .valid(valid),","    .valid(cd_valid),")
    # The 2 ms IWM access hold applies only while the drive the IWM selects
    # ($C031 bit 6 family, $C0EA/$C0EB drive) holds media. Probes of an empty
    # drive stay accelerated even when the other drive of its family has a disk.
    text=replace(text,"reg [14:0] iwm_holdoff;\n", """reg [14:0] iwm_holdoff;
wire iwm_selected_media = iwm_drive_media;
// Honor the guest's timing requests only for the mounted drive it selects.
// Sony entry code requests fast speed; its long delay helpers clear C036.7.
// Disk II software can instead request motor-based 1 MHz timing via C036.2.
wire floppy_guest_native_request = iwm_selected_media &&
    (!CYAREG[7] || (!DISK35[6] && CYAREG[2] && iwm_motor_command));
// The actual routed write protocol can outlive a Sony C031 deselection.
wire floppy_timing_hold = EXTERNAL_CPU &&
    (floppy_guest_native_request || iwm_write_timing);
""")
    text=replace(text,"  iwm_woz iwmc (\n", "  // Media/command/write state stays in the native IWM clock domain.\n  wire iwm_drive_media, iwm_motor_command, iwm_write_timing;\n  iwm_woz iwmc (\n")
    text=replace(text,"      .DRIVE35_EJECT_REQ(drive35_eject_req)\n  );", "      .DRIVE35_EJECT_REQ(drive35_eject_req),\n      .SELECTED_MEDIA(iwm_drive_media),\n      .MOTOR_COMMAND_ON(iwm_motor_command),\n      .WRITE_TIMING_ACTIVE(iwm_write_timing)\n  );")
    text=replace(text,"                          && iwm_holdoff == 15'd0\n",
                 "                          && (iwm_holdoff == 15'd0 || (EXTERNAL_CPU && !iwm_selected_media))\n")
    # IIgs paddle reset is C070 only; C071-C07F are IRQ dispatch ROM.
    # Match the native read/write decode, including its full 12-bit selector.
    text=replace(text,"wire acc_ptrig = bus_phi2 && IO && (addr_bef[7:4] == 4'h7);    // $C070-$C07F paddle trigger",
                 "wire acc_ptrig = bus_phi2 && IO && (addr_bef[11:0] == 12'h070); // IIgs paddle trigger only")
    # Raw IWM motor state can remain on after probing an empty drive. Keep it
    # intact for status and dirty flushing, but hold the accelerator only when
    # that drive family actually contains media. The Sony spindle can remain
    # on while its bus is deselected; an external CPU must resume acceleration
    # in that idle window. IWM access delay is separate.
    text=replace(text,"                          && !floppy_motor_on && !floppy35_motor_on",
                 "                          && !(floppy_motor_on && (|DISK_READY[1:0]) && !EXTERNAL_CPU)\n"
                 "                          && !(floppy35_motor_on && (|DISK_READY[3:2]) && !EXTERNAL_CPU)\n"
                 "                          && !floppy_timing_hold")
    text=replace(text,"// ZipGS IWM compatibility hold-off: a real accelerator drops to native speed\n"
                 "// around floppy activity -- the IWM and the ROM disk drivers' cycle-counted\n"
                 "// delays (spin-up, head settle) cannot be accelerated. Any CPU access to the\n"
                 "// IWM ($C0E0-$C0EF) arms a ~2 ms native window, refreshed per access, so the\n"
                 "// whole driver runs at the speed it was written for while the disk is being\n"
                 "// worked, and acceleration resumes between disk phases. (Without this the\n"
                 "// ROM3 3.5\" driver mis-times the drive at 7.16 MHz: \"Check startup device\".)",
                 "// IWM CPU timing compatibility: controller and flux clocks stay fixed.\n"
                 "// Cycle-counted software delays and byte/command protocols need native\n"
                 "// CPU pacing. An IWM access ($C0E0-$C0EF) arms a retriggerable two-ms\n"
                 "// guard for nearby protocol work; the external CPU can accelerate other\n"
                 "// computation when the guest and write engine no longer request native\n"
                 "// timing. No driver PC or ROM revision is hardcoded in this policy.")
    text=replace(text,"// (rtl/iwm_woz.v) already track real motor state; gate on those too so\n"
                 "// acceleration stays off for the drive's whole motor-on span, not just the\n"
                 "// last 2 ms of register activity.",
                 "// (rtl/iwm_woz.v) retain that whole-motor policy on the original CPU path.\n"
                 "// The external CPU instead honors the selected mounted drive's C036\n"
                 "// native-speed request and its active write protocol. The two-ms access\n"
                 "// guard still protects nearby IWM traffic. Ordinary computation can run\n"
                 "// fast between those intervals while the spindle continues rotating. Raw\n"
                 "// motor, mechanical/flux clocks and dirty flushing are unchanged.")
    text=replace(text,"              .CLK(CLK_14M),", "              .CLK(EXTERNAL_CPU ? CPU_CLK : CLK_14M),")
    text=replace(text,"              .CE(bus_phi2),", "              .CE(EXTERNAL_CPU ? CPU_CE : bus_phi2),")
    text=replace(text,"              .RDY_IN(~hdd_dma & ~mem_stall),", "              .RDY_IN(~hdd_dma & (EXTERNAL_CPU | ~mem_stall)),")
    text=replace(text,"P65C816 cpu(", """P65C816 #(.SPLIT_READ(SPLIT_READ)) cpu(
              .DIN_L0(CPU_DIN_L0),.DIN_OTHER(CPU_DIN_OTHER),.DIN_USE_L0(CPU_DIN_USE_L0),""")
    text=replace(text,"              .D_IN(cpu_din),", "              .D_IN(EXTERNAL_CPU ? CPU_DIN : cpu_din),")
    text=replace(text,"  always @(posedge CLK_14M) if (bus_phi2) cpu_last_bus <= we ? dout : cpu_din;", """  generate if (EXTERNAL_CPU) begin : external_last_bus
    // The floating CPU bus follows actual completed CPU transfers, including
    // fast cache hits that never consume a native clock edge.
    always @(posedge CPU_CLK) begin
      if (reset) cpu_last_bus<=0;
      else if (CPU_CE && !hdd_dma) cpu_last_bus<=cpu_we_n ? CPU_DIN : cpu_dout;
    end
  end else begin : legacy_last_bus
    always @(posedge CLK_14M) if (bus_phi2) cpu_last_bus<=we ? dout : cpu_din;
  end endgenerate""")
    text=replace(text,"    if (IO) begin\n      // interrupt_clear_pulse", "    if (IO && (!EXTERNAL_CPU || bus_phi2)) begin\n      // interrupt_clear_pulse")
    text=replace(text,"      if (cpu_vpa && cpu_vda && (cpu_addr[23:0] == 24'hFEFC3A)) begin\n        if (INTEN[3] && VBlank && !irq_pending[3]) begin", """      if (EXTERNAL_CPU ? cpu_isr_vbl_published :
          (cpu_vpa && cpu_vda && (cpu_addr[23:0] == 24'hFEFC3A) &&
           INTEN[3] && VBlank && !irq_pending[3])) begin
        begin""")
    text=replace(text,"  // Centralized IRQ management - matches GSplus/Clemens architecture", """  // Accepted fast opcode fetches may last only one primary tick. Capture
  // their complete event-time eligibility, coalesce until phase0, then hold
  // the publication across CLK14. A later beam/enable change cannot erase an
  // accepted request, and an already-pending VBL does not create a new event.
  wire cpu_isr_vbl_event=EXTERNAL_CPU && CPU_CE && cpu_vpa && cpu_vda &&
      cpu_addr==24'hFEFC3A && INTEN[3] && VBlank && !irq_pending[3];
  reg cpu_isr_vbl_accum,cpu_isr_vbl_published;
  generate if(EXTERNAL_CPU) begin : external_isr_event
    always @(posedge CPU_CLK) begin
      if(reset)begin cpu_isr_vbl_accum<=0;cpu_isr_vbl_published<=0;end
      else if(CPU_PUBLISH)begin
        cpu_isr_vbl_published<=cpu_isr_vbl_accum || cpu_isr_vbl_event;
        cpu_isr_vbl_accum<=0;
      end else if(cpu_isr_vbl_event)cpu_isr_vbl_accum<=1;
    end
  end else begin : legacy_isr_event
    assign cpu_isr_vbl_accum=0,cpu_isr_vbl_published=0;
  end endgenerate

  // Centralized IRQ management - matches GSplus/Clemens architecture""")
    for strobe in ("adb_strobe", "prtc_strobe", "iwm_strobe", "snd_strobe"):
        text=re.sub(r"if \("+strobe+r"\)(\s+io_dout)",r"if (!EXTERNAL_CPU && "+strobe+r")\1",text)
    # In external mode registered CPU strobes would miss their own commit.
    # Native ports receive the stable bus directly; every effect is qualified
    # by that one commit. Read values are combinational before the same edge.
    text=replace(text,"  wire adb_strobe_mux = (adb_read | adb_strobe) & ~mem_stall;", """  wire adb_write_now = IO && we && (addr_bef[7:0]==8'h10 ||
      addr_bef[7:0]==8'h26 || addr_bef[7:0]==8'h27 || addr_bef[7:0]==8'h70);
  wire adb_strobe_mux = EXTERNAL_CPU ? ((adb_read || adb_write_now) && bus_phi2)
      : ((adb_read | adb_strobe) & ~mem_stall);
  // The RTC data/control pair crosses a two-byte decode boundary.
  wire native_prtc_sel = IO && (addr_bef[7:0]==8'h33 || addr_bef[7:0]==8'h34);
  wire native_scc_sel = IO && (addr_bef[7:2]==6'h0E);
  wire native_snd_sel = IO && (addr_bef[7:2]==6'h0F);

  // CPU_PUBLISH follows the native edge. A CPU access must survive this
  // preparation edge before it can commit. HDD DMA also drives its address
  // from native registers. Publish both portions of the C03C-C03F decode
  // separately to keep the late CPU address off the DOC oscillator controls.
  reg native_snd_cxxx_q, native_snd_match_q, native_snd_write_q;
  reg native_scc_match_q;
  reg [1:0] native_snd_addr_q;
  reg [7:0] native_snd_data_q;
  always @(posedge CPU_CLK) begin
    if (CPU_PUBLISH) begin
      native_snd_cxxx_q <= mapped_cxxx;
      native_snd_match_q <= addr_bef[11:2] == 10'h00f;
      native_scc_match_q <= addr_bef[11:2] == 10'h00e;
      native_snd_write_q <= we;
      native_snd_addr_q <= addr_bef[1:0];
      native_snd_data_q <= cpu_dout;
    end
  end
  wire published_snd_sel = native_snd_cxxx_q && native_snd_match_q;
  // A native CPU transaction is held from publication through its commit.
  // DMA can change its cursor on a native edge. Keep its live decode
  // independent of the CPU address and use the original bus during DMA.
  wire dma_scc_bank = hdd_dma_addr[23:17]==7'h70 || (!shadow[6] &&
      (hdd_dma_addr[23:17]==0 || (CYAREG[4] && hdd_dma_addr[23:16]<RAMSIZE && hdd_dma_addr[23:16]<8'he0)));
  wire dma_scc_sel = dma_scc_bank && hdd_dma_addr[15:2]==14'h300e;
  wire scc_bus_select = hdd_dma ? dma_scc_sel : (native_snd_cxxx_q && native_scc_match_q);
  wire scc_cpu_commit = !hdd_dma && bus_phi2;
  // Between transactions the SCC exposes a live register/data peek.
  wire [1:0] scc_bus_addr = scc_cpu_commit ? native_snd_addr_q : addr_bef[1:0];
  wire [7:0] snd_read_peek;
  wire snd_busy;""")
    text=replace(text,"          .addr(adb_addr_mux),", "          .addr(EXTERNAL_CPU ? addr_bef[7:0] : adb_addr_mux),")
    text=replace(text,"          .rw(adb_rw_mux),", "          .rw(EXTERNAL_CPU ? ~we : adb_rw_mux),")
    text=replace(text,"          .din(adb_din),", "          .din(EXTERNAL_CPU ? cpu_dout : adb_din),")
    text=replace(text,"            .addr(prtc_addr),", "            .addr(EXTERNAL_CPU ? ~addr_bef[0] : prtc_addr),")
    text=replace(text,"            .din(prtc_din),", "            .din(EXTERNAL_CPU ? cpu_dout : prtc_din),")
    text=replace(text,"            .rw(prtc_rw),", "            .rw(EXTERNAL_CPU ? ~(native_prtc_sel && we && bus_phi2) : prtc_rw),")
    text=replace(text,"            .strobe(prtc_strobe),", "            .strobe(EXTERNAL_CPU ? (native_prtc_sel && bus_phi2) : prtc_strobe),")
    text=replace(text,"            .cs(scc_cs),", "            .cs(EXTERNAL_CPU ? (scc_bus_select && bus_phi2) : scc_cs),")
    text=replace(text,"            .we(scc_we),", "            .we(EXTERNAL_CPU ? (hdd_dma ? we : native_snd_write_q) : scc_we),")
    text=replace(text,"            .rs(scc_rs),", "            .rs(EXTERNAL_CPU ? scc_bus_addr : scc_rs),")
    text=replace(text,"            .wdata(scc_din),", "            .wdata(EXTERNAL_CPU ? (hdd_dma ? cpu_dout : native_snd_data_q) : scc_din),")
    text=replace(text,"            .select(snd_strobe),", "            .select(EXTERNAL_CPU ? (published_snd_sel && bus_phi2) : snd_strobe),")
    text=replace(text,"  sound snd(\n            .ca(),",
                 "  sound snd(\n            .invert_local_7m(!rom_select),\n            .ca(),")
    text=replace(text,"            .wr(snd_rw),", "            .wr(EXTERNAL_CPU ? native_snd_write_q : snd_rw),")
    text=replace(text,"            .host_addr(snd_addr),", "            .host_addr(EXTERNAL_CPU ? native_snd_addr_q : snd_addr),")
    text=replace(text,"            .host_data_in(snd_din),", "            .host_data_in(EXTERNAL_CPU ? native_snd_data_q : snd_din),")
    text=replace(text,"            .host_data_out(snd_dout),", "            .host_data_out(snd_dout),\n            .host_read_peek(snd_read_peek),\n            .host_busy(snd_busy),")
    text=replace(text,"  wire [7:0] cpu_din = IO ? ((adb_read ? adb_dout : (iwm_strobe ? iwm_dout : io_dout)))", """  wire [7:0] external_io_din = adb_read ? adb_dout :
      native_prtc_sel ? prtc_dout : native_scc_sel ? scc_dout :
      native_snd_sel ? snd_read_peek : (addr_bef[7:4]==4'hE) ? iwm_dout : io_dout;
  wire [7:0] cpu_din = IO ? (EXTERNAL_CPU ? external_io_din : (adb_read ? adb_dout : (iwm_strobe ? iwm_dout : io_dout)))""")
    text=replace(text,"   assign top_dout = dout;", "   assign top_dout = EXTERNAL_CPU ? cpu_bus_write_byte : dout;")
    # Only writes clock the ZipGS software port. A DMA read returns memory
    # through dout for the HDD, independently of the ZipGS write data.
    text=replace(text,"    .wr_addr(addr_bef[2:0]),\n    .wr_data(dout),",
                 "    .wr_addr(addr_bef[2:0]),\n    .wr_data(EXTERNAL_CPU ? cpu_bus_write_byte : dout),")
    text=replace(text,"zipgs_regs zipgs (", "zipgs_regs #(.MAX_SPEED_CODE(MAX_ACCEL_SPEED)) zipgs (")
    text=replace(text,"    hdd hdd(", "    hdd #(.EXTERNAL_BUS(EXTERNAL_CPU)) hdd(")
    text=replace(text,"? (4'd4 - {1'b0, eff_speed_code})", "? ((eff_speed_code>=3'd4) ? 4'd0 : (4'd4 - {1'b0, eff_speed_code}))")
    return add_cpu_peek_iigs(text)

def generate_sound() -> str:
    text=NOTICE+upstream("rtl/sound.v")
    text=replace(text,"    input             clk_7M_en,\n", "    input             clk_7M_en,\n    input             invert_local_7m,\n")
    text=replace(text,"   assign glu_data_in =",
                 """   // The ROM 03 board uses the opposite local 7M phase. The GLU
   // and DOC share it, so the RAM handoff stays on the same sound slot.
   reg clk_7M_en_d;
   always @(posedge CLK_14M) clk_7M_en_d <= !reset && clk_7M_en;
   wire local_7M_en = invert_local_7m ? clk_7M_en_d : clk_7M_en;

   assign glu_data_in =""")
    text=replace(text,".clk_7M_en(clk_7M_en)",".clk_7M_en(local_7M_en)", count=2)
    text=replace(text,"    output [7:0]      host_data_out,", "    output [7:0]      host_data_out,\n    output [7:0]      host_read_peek,")
    text=replace(text,"    output [7:0]      host_read_peek,", "    output [7:0]      host_read_peek,\n    output            host_busy,")
    text=replace(text,"      .host_data_out(host_data_out),", "      .host_data_out(host_data_out),\n      .host_read_peek(host_read_peek),\n      .host_busy(host_busy),")
    return normalize(text)

def generate_soundglu() -> str:
    text=NOTICE+upstream("rtl/soundglu.v")
    text=replace(text,"   output reg [7:0]  host_data_out,", "   output reg [7:0]  host_data_out,\n   output reg [7:0]  host_read_peek,\n   output wire       host_busy,")
    text=replace(text,"   output reg\t     ram_access,", "   output wire      ram_access,")
    text=replace(text,"   output reg [15:0] sound_addr,", "   output wire [15:0] sound_addr,")
    text=replace(text,"   output reg\t     ram_wr,\n   output reg\t     doc_wr,\n   output reg\t     doc_host_en",
                 "   output wire      ram_wr,\n   output wire      doc_wr,\n   output wire      doc_host_en")
    start=text.index("   localparam")
    return normalize(text[:start]+"""   reg              ram_mode;
   reg              auto_increment;
   reg [15:0]       address_pointer;
   reg [15:0]       active_address;
   reg              pending;
   reg              pending_write;
   reg [7:0]        pending_data;
   reg              finishing;
   reg [1:0]        ram_read_delay;
   reg [7:0]        read_data_reg;
   reg              ram_write_slot;
   reg              doc_write_slot;
   reg              doc_read_slot;

   wire host_commit = select && ph0_en;
   wire host_data_commit = host_commit && host_addr == 1;
   wire control_write = host_commit && wr && host_addr == 0;
   wire mode_change = control_write && host_data_in[6] != ram_mode;
   wire service = pending && osc_en;

   // Advance the CPU pointer at the slot and keep the old address stable
   // until the DOC or synchronous sound RAM finishes the transfer.
   assign sound_addr = finishing || (|ram_read_delay) ? active_address : address_pointer;
   assign host_busy = pending || finishing || (|ram_read_delay);
   // Keep the sound module's read mux on RAM until the issued byte arrives.
   assign ram_access = ram_mode || (|ram_read_delay);
   // The RAM and DOC latch writes on the edge after service. A mode change
   // at that edge suppresses the write while the issued address stays put.
   assign ram_wr = ram_write_slot && !mode_change;
   assign doc_wr = doc_write_slot && !mode_change;
   assign doc_host_en = doc_read_slot || doc_wr;

   // The accelerated CPU samples this mux without committing another access.
   always @* begin
      case (host_addr)
         // The write-only volume DAC reads back as ones.
         0: host_read_peek = {pending, ram_mode, auto_increment, 5'b11111};
         1: host_read_peek = read_data_reg;
         2: host_read_peek = address_pointer[7:0];
         3: host_read_peek = address_pointer[15:8];
      endcase
   end

   always @(posedge CLK_14M) begin
      if (reset) begin
         ram_mode <= 0;
         auto_increment <= 0;
         address_pointer <= 0;
         active_address <= 0;
         pending <= 0;
         pending_write <= 0;
         pending_data <= 0;
         finishing <= 0;
         ram_read_delay <= 0;
         read_data_reg <= 0;
         host_data_out <= 0;
         sound_data_out <= 0;
         ram_write_slot <= 0;
         doc_write_slot <= 0;
         doc_read_slot <= 0;
      end else begin
         finishing <= service;
         ram_read_delay <= {ram_read_delay[0], 1'b0};
         ram_write_slot <= 0;
         doc_write_slot <= 0;
         doc_read_slot <= 0;

         if (ram_read_delay[1])
            read_data_reg <= sound_data_in;

         if (service) begin
            pending <= 0;
            active_address <= address_pointer;
            sound_data_out <= pending_data;
            if (auto_increment)
               address_pointer <= address_pointer + 16'd1;

            // The control latch can switch the target before the next slot.
            // A mode change on the write slot itself suppresses the write.
            if (pending_write) begin
               if (!mode_change) begin
                  ram_write_slot <= ram_mode;
                  doc_write_slot <= !ram_mode;
               end
            end else if (ram_mode) begin
               // The RAM serves the oscillator on osc_en, then reads the
               // active CPU address on the next edge. Capture one edge later.
               ram_read_delay <= 2'b01;
            end else begin
               read_data_reg <= sound_data_in;
               doc_read_slot <= 1;
            end
         end

         if (select && !(wr && ph0_en))
            host_data_out <= host_read_peek;

         if (host_commit && wr) begin
            case (host_addr)
               0: begin
                  ram_mode <= host_data_in[6];
                  auto_increment <= host_data_in[5];
               end
               2: address_pointer[7:0] <= host_data_in;
               3: address_pointer[15:8] <= host_data_in;
               default: ;
            endcase
         end

         // A pending access occupies one slot. A new write may replace it,
         // but a busy read only returns the previous value with no side effect.
         if (host_data_commit && (wr || !pending || service)) begin
            pending <= 1;
            pending_write <= wr;
            if (wr)
               pending_data <= host_data_in;
         end
      end
   end
endmodule // soundglu
""")

def generate_zipgs() -> str:
    text=NOTICE+upstream("rtl/zipgs_regs.sv")
    text=replace(text,"module zipgs_regs (", "module zipgs_regs #(parameter integer MAX_SPEED_CODE=6) (")
    start=text.index("  // Zip speed percentage nibble ->")
    end=text.index("  // Host change detection:",start)
    text=text[:start]+"""  // Quantize down to the fastest supported rate <= the requested fraction
  // of the installed engine's maximum. Rates are in primary-clock units /12:
  // 3.58=.75, 4.77=1, 7.16=1.5, 14.32=3, 28.64=6, 57.27=12.
  // Integer units /60 represent every accelerated step exactly. Native uses
  // the authentic stretched CLK14 divider rather than this approximation.
  function automatic integer rate_units(input integer code);
    case(code)
      0: rate_units=12;
      1: rate_units=15;
      2: rate_units=20;
      3: rate_units=30;
      4: rate_units=60;
      5: rate_units=120;
      6: rate_units=240;
      default: rate_units=420;
    endcase
  endfunction
  function automatic [2:0] sp_to_code(input [3:0] s);
    integer code;
    begin
      sp_to_code=0;
      for(code=1;code<=MAX_SPEED_CODE;code=code+1)
        if(rate_units(code)*16 <= rate_units(MAX_SPEED_CODE)*(16-int'(s)))
          sp_to_code=code[2:0];
    end
  endfunction
  // Pick a software percentage that round-trips exactly whenever the sixteen
  // percentage values can represent that host step. Host retains finer low
  // rates even when a 57MHz installation's minimum percentage exceeds them.
  function automatic [3:0] host_to_sp(input [2:0] h);
    integer percent;
    begin
      host_to_sp=15;
      for(percent=15;percent>=0;percent=percent-1)
        if(sp_to_code(percent[3:0])==h) host_to_sp=percent[3:0];
    end
  endfunction

"""+text[end:]
    # Host out-of-capability values fail down to the installed maximum, while
    # software and host share the same qualified installed-speed definition.
    text=replace(text,"speed_reg <= host_speed;", "speed_reg <= (host_speed>MAX_SPEED_CODE) ? 3'(MAX_SPEED_CODE) : host_speed;")
    text=replace(text,"sp        <= host_to_sp(host_speed);", "sp        <= host_to_sp((host_speed>MAX_SPEED_CODE) ? 3'(MAX_SPEED_CODE) : host_speed);")
    text=replace(text,"      unlock    <= 3'd0;", "      ms_ctr<=0; ms_toggle<=0;\n      unlock    <= 3'd0;")
    text=replace(text,"reg_c059  <= 8'h57;", "reg_c059  <= 8'h77;")
    return normalize(add_cpu_peek_zipgs(text))

def generate_vgc() -> str:
    text = upstream("rtl/vgc.v")
    # Apple IIgs Technical Note 63, Table 1. The separate DHR decoder
    # already uses the same master colors in its own index order.
    text = replace(text, "// Apple IIgs color palette (16 colors) - matches KEGS g_lores_colors",
                   "// Apple IIgs Technical Note 63, Table 1: text, background and border colors.")
    for index, old, new in ((3, "d0d", "d2d"), (4, "070", "072"), (8, "852", "850"),
                            (12, "0d0", "1d0"), (14, "0f9", "4f9")):
        text = replace(text, f"12'h{old}, // {index} ", f"12'h{new}, // {index} ")
    text = replace(text, "module vgc (\n", NOTICE + "module vgc (\n    output [6:0] video_left,\n    output reg [11:0] video_border,\n" + rom_inputs())
    # The GS can draw in the border with multiple C034 writes on one line.
    start = text.index("// Latched border color")
    end = text.index("// one cycle before", start)
    text = text[:start] + text[end:]
    start = text.index("\t// Latch border color")
    end = text.index("\t// Pre-fetch SCB", start)
    text = text[:start] + text[end:]
    text = replace(text, "// Use latched border color for consistent horizontal lines during raster effects\n"
                   "wire [11:0] BORGB = palette_rgb_r[bordercolor_latched];",
                   "// Sample the current C034 register at every border pixel.\n"
                   "wire [11:0] BORGB = palette_rgb_r[BORDERCOLOR];\n"
                   "// Preserve the border stream under active video for the display pipeline.\n"
                   "always @(posedge clk_vid) if (ce_pix) video_border <= BORGB;")
    # Prepare both renderers before their visible windows. Legacy video
    # does not drive the floating bus in the SHR palette fetch interval.
    text = replace(text, "assign video_addr = SHRG ? video_addr_shrg : video_addr_ii;",
                   "// Keep SCB/palette valid even if SHR is enabled after the previous line.\n"
                   "// The first legacy column is addressed at BLE-4, after these reads.\n"
                   "wire shr_prefetch = H >= HTOTAL-3 || H < BLE-4;\n"
                   "assign video_addr = (SHRG || shr_prefetch) ? video_addr_shrg : video_addr_ii;")
    # Vivado 2025.2 loses the drivers of these forward-referenced net
    # declaration assignments, then removes the legacy graphics pipeline.
    # Declare them before any use and retain the original continuous logic.
    text = replace(text, "output [7:0] shr_bus_byte\n);",
                   "output [7:0] shr_bus_byte\n);\n\n"
                   "// Declare mode nets before their first use. Vivado otherwise loses\n"
                   "// these drivers and removes HGR/DHGR logic despite correct RTL simulation.\n"
                   "wire GR;\nwire lores_mode;\nwire lores80_mode;\nwire dhires_mode;")
    for mode in ("GR", "lores_mode", "dhires_mode"):
        text = replace(text, f"wire {mode} =", f"assign {mode} =")
    text = replace(text, 'rom #(.memfile("chr.mem"),.AW(12)) charrom(\n',
                   "apple_iigs_runtime_rom #(.AW(12)) charrom(\n  .load_clk(load_rom_clk),\n  .load_we(load_rom_we),\n  .load_addr(load_rom_addr),\n  .load_data(load_rom_data),\n")
    # The synchronous video RAM needs the first byte two pixel edges before
    # its RGB use. Upstream starts one edge late, exposing one border column
    # at BL and dropping the final image pixel at BR. Keep the 640-wide crop.
    text = replace(text, "H==(BL-1)", "H==(BL-2)")
    text = replace(text, "H < (BL+1)", "H < BL")
    text = replace(text, "H == (BL+1) || (H == (BL+2) && !scb[7])",
                   "H == BL || (H == (BL+1) && !scb[7])")
    text = replace(text, "// SHRG: 33px left border (mem latency), 639px active",
                   "// SHR: all 640 pixels, after the earlier synchronous-RAM prefetch")
    text = replace(text, "\t// Clear SHRG pixel registers during left border to ensure clean start",
                   "\t// Seed fill-mode history with the same first byte used by the RGB bypass.\n"
                   "\t// The prefetch tick still sees the old palette byte; it is not a pixel.\n"
                   "\tif (SHRG && !scb[7] && H == BL) last_pixel <= video_data[7:4];\n\n"
                   "\t// Clear SHRG pixel registers during left border to ensure clean start")
    start = text.index("// Group latch phase:")
    end = text.index("wire [3:0]  dhr_color", start)
    text = text[:start] + """// The registered DHR stream starts at BLE-1. Decode four pixels when
// stream bit 4k+5 arrives, with zero padding at either end of the line.
localparam [1:0] DHR_PHASE = 2'b00;

reg [10:0] dhr_win;
reg [15:0] dhr_hold;
reg [1:0]  dhr_nib;
wire dhr_sample = (H < BRE-10'd1) && graphics_pixel;
always @(posedge clk_vid) if (ce_pix) begin
    if (H < BLE-10'd1 || H >= BRE+10'd5) begin
        dhr_win <= 11'd0;
        dhr_nib <= 2'd0;
    end else begin
        dhr_win <= {dhr_win[9:0], dhr_sample};
        if (H[1:0] == DHR_PHASE && H >= BLE+10'd4 && H <= BRE) begin
            dhr_hold <= dhr_lut[{dhr_win[9:0], dhr_sample}];
            dhr_nib <= 2'd0;
        end else begin
            dhr_nib <= dhr_nib + 2'd1;
        end
    end
end
""" + text[end:]
    text = replace(text, "// Other GFX modes trail by 5px (apple2_shift_reg).\n"
                         "wire [9:0] gfx_lb = dhires_mode ? (DHRG_MONO ? BLE-10'd1 : BLE + 10'd4) : (BLE + 10'd5);\n"
                         "wire [9:0] gfx_rb = dhires_mode ? (DHRG_MONO ? BRE-10'd2 : BRE + 10'd3) : (BRE + 10'd4);",
                   "// Registered color decode and standard hires both start at BLE+5.\n"
                   "// Lores uses a palette index directly and starts at BLE.\n"
                   "wire [9:0] gfx_lb = lores_mode ? BLE : (dhires_mode && DHRG_MONO ? BLE-10'd1 : BLE+10'd5);\n"
                   "wire [9:0] gfx_rb = lores_mode ? BRE-10'd1 : (dhires_mode && DHRG_MONO ? BRE-10'd2 : BRE+10'd4);\n"
                   "assign video_left = SHRG ? BL[6:0] : GR ? gfx_lb[6:0] : BLE[6:0];")
    text = replace(text, "assign lores_mode = (line_type_w == LORES40_LINE) | (line_type_w == LORES80_LINE);",
                   "assign lores80_mode = line_type_w == LORES80_LINE;\n"
                   "assign lores_mode = (line_type_w == LORES40_LINE) | lores80_mode;\n\n"
                   "function automatic [3:0] lores_color(input [7:0] data, input high, input aux_color);\n"
                   "    reg [3:0] color;\n"
                   "    begin\n"
                   "        color = high ? data[7:4] : data[3:0];\n"
                   "        lores_color = aux_color ? {color[2:0], color[3]} : color;\n"
                   "    end\n"
                   "endfunction")
    text = replace(text, "((line_is_80 && (xpos == 3)) || (!line_is_80 && (xpos == 12)))))",
                   "((line_is_80 && (xpos == (lores80_mode ? 4'd5 : 4'd3))) ||\n"
                   "                    (!line_is_80 && (xpos == 12)))))")
    text = replace(text, "// This is the ONLY place where we load during the init block\n",
                   "// A mode change can leave a pending reload from the previous line.\n"
                   "\t\t\t\tbuffer_needs_reload <= 1'b0;\n")
    text = replace(text, "graphics_color <= window_y_w[2] ? video_data[7:4] : video_data[3:0];",
                   "graphics_color <= lores_color(video_data, window_y_w[2], lores80_mode && aux[16]);", 2)
    text = replace(text, "wire use_aux_bank = (text80_mode | dhires_mode)",
                   "wire use_aux_bank = (text80_mode | lores80_mode | dhires_mode)")
    # The legacy character sequencer must keep the Mega II 14/7-dot phase
    # even when SHR owns the video RAM port. On a live switch its next reload
    # then fetches the correct column, not one counted from the SHR origin.
    start = text.index("assign ldps_load = (SHRG)")
    end = text.index("((H >= (BLE-4)", start)
    text = text[:start] + "assign ldps_load = " + text[end:]
    start = text.index("\tif ((SHRG && H<BL)")
    end = text.index("\t\t\tif (H == BLE-4)", start)
    text = text[:start] + ("\t// Maintain legacy column timing even while SHR is displayed.\n"
                           "\tif (H < BLE)\n\tbegin\n\t\tbegin : legacy_preload\n") + text[end:]
    start = text.index("// Mode-dependent border generation")
    end = text.index("if ((!SHRG && GR", start)
    text = text[:start] + ("// NEWVIDEO selects the current pixel. Legacy ends at row 192,\n"
                           "// so disabling SHR exposes the border on rows 192..199 too.\n") + text[end:]
    return normalize(text)

def generate_adb() -> str:
    text = upstream("rtl/adb.v")
    text = replace(text, "module adb(\n", NOTICE + "module adb(\n" + rom_inputs() + "input load_rom_bank,\n")
    for bank, name in ((0, "adb_rom_inst"), (1, "adb_rom1_inst")):
        source_name = "adb_rom3" if bank == 0 else "adb_rom1"
        text = replace(text, f'rom #(12, 8, "rtl/roms/{source_name}.hex") {name} (\n',
                       f"apple_iigs_runtime_rom #(.AW(12)) {name} (\n  .load_clk(load_rom_clk),\n  .load_we(load_rom_we & (load_rom_bank==1'b{bank})),\n  .load_addr(load_rom_addr),\n  .load_data(load_rom_data),\n")
    # KEGS adb_kbd_talk_reg0 always completes, including an empty keyboard.
    # adb_response_packet(0, ...) emits $80; C027 DATA_VALID and data IRQ
    # depend on that header independently of the payload count.
    # https://github.com/a2kegs/kegs/blob/main/src/adb.c
    text = replace(text, "// IRQ generation\nwire data_irq = data_int & (pending_data > 0);",
                   "// A response header is valid data even when it has no payload.\n"
                   "// Both C027 status paths and enabled data IRQ include that header.\n"
                   "wire data_irq = data_int & (cmd_response_ready | (pending_data > 0));")
    text = replace(text, "(kbd_autopoll_off & data_int & (pending_data > 3'd0))",
                   "(kbd_autopoll_off & data_irq)")
    text = replace(text, "(pending_data > 0) | kbd_srq_pending | desk_mgr_pending,",
                   "cmd_response_ready | (pending_data > 0) | kbd_srq_pending | desk_mgr_pending,", 2)
    text = replace(text, "c026_status_read_with_data", "c026_response_read", 9)
    text = replace(text, "reg c026_response_read;  // Track if C026 status was read with pending data (for IDLE->DATA transition)",
                   "reg c026_response_read;  // Acknowledge a C026 response header after its read strobe falls")
    text = replace(text, """                  // Clear on rising edge only
                  if (strobe & ~strobe_prev) begin
                    cmd_response_ready <= 1'b0;  // Clear after returning status
`ifdef DEBUG_ADB
                    $display("ADB C026: returning 0x80, no data");
`endif
                  end""", """                  // Keep the header visible throughout the CPU read, including
                  // late combinational sampling by the external bus bridge.
                  if (strobe & (addr == 8'h26)) c026_response_read <= 1'b1;""")
    text = replace(text, """                  end else begin
                    // No queued data / device not present: send NO response so the
                    // firmware moves on to poll other devices (per gsplus).
                    state <= IDLE;
                  end
                end
                default: begin""", """                  end else if (din[3:0] == 4'd2) begin
                    // An empty keyboard TALK still completes at the IIgs host
                    // interface with header $80 and no payload (KEGS adb.c).
                    // Raw ADB clients use this completion to allow another TALK.
                    pending_data <= 3'd0;
                    cmd_response_ready <= 1'b1;
                    // A simultaneous key arrival must keep its newly set SRQ.
                    state <= IDLE;
                  end else begin
                    // Other empty devices and absent addresses retain their
                    // existing no-response behavior.
                    state <= IDLE;
                  end
                end
                default: begin""")
    text = replace(text, """    if (~strobe & strobe_prev & c026_response_read) begin
      state <= DATA;""", """    if (~strobe & strobe_prev & c026_response_read) begin
      state <= (pending_data > 3'd0) ? DATA : IDLE;""")
    text = replace(text, """    // Clear cmd_response_ready when no pending data (after status byte was read)
    // This handles the case where there's no data to return after the status byte
    if (~strobe & strobe_prev & cmd_response_ready & (pending_data == 3'd0) & (state == IDLE)) begin
      cmd_response_ready <= 1'b0;
    end

""", "")
    text = replace(text, "//   (b) data_int & pending_data>0 — a TALK-R0 RESPONSE is waiting to be read.",
                   "//   (b) data_int & (header or payload) — a TALK-R0 RESPONSE is waiting.")
    text = replace(text, "// reads the response (pending_data -> 0) and is gated on data_int (the firmware's",
                   "// reads the header and payload, and is gated on data_int (the firmware's")
    text = replace(text, "    // IDLE->DATA transition: on the strobe FALLING edge after the response\n"
                        "    // header was read (flag set in the C026 IDLE read block). Doing this on the",
                   "    // Acknowledge the header on its read strobe FALLING edge, entering DATA\n"
                   "    // only when payload bytes remain. Doing this on the")
    # MiSTer Apple IIgs a693ac09a808f6f54d65c29957a258b6f135069a.
    # The CPU samples the combinational C010 value before clearing the C000 strobe.
    text = replace(text, "reg kbd_strobe;                          // Keyboard strobe bit\n", """reg kbd_strobe;                          // Keyboard strobe bit

// Any-key-down ($C010 bit 7) follows the ADB firmware. Once there is no
// queued character waiting, ROM03 clears AKD on release of the newest
// character key and ROM01 clears it once no character key is held.
reg [127:0] akd_held;
reg [6:0] akd_last_key;
reg akd_last_released;
""")
    text = replace(text, """    default: begin
      // Use registered dout for other addresses""", """    8'h10: begin  // $C010 - any-key-down and the last character
      if (rw) dout_comb_reg = {akd, K[6:0]};
    end
    default: begin
      // Use registered dout for other addresses""")
    text = replace(text, "    akd <= 1'b0;\n", """    akd <= 1'b0;
    akd_held <= 128'd0;
    akd_last_key <= 7'd0;
    akd_last_released <= 1'b1;
""")
    text = replace(text, "    // PS/2 keyboard event processing\n", """    // The FIFO counts the current character as well as any waiting behind it.
    // A character press below takes precedence over a pending release.
    if (akd && kbd_fifo_count <= 4'd1 &&
        (rom_select ? (akd_held == 128'd0) : akd_last_released))
      akd <= 1'b0;

    // PS/2 keyboard event processing
""")
    text = replace(text, "            // IIgs Ctrl-OpenApple-Esc -> Desk Manager (Control Panel CDA).\n", """            if (temp_iie_char != 8'hFF) begin
              akd <= 1'b1;
              akd_held[temp_apple_key[6:0]] <= 1'b1;
              akd_last_key <= temp_apple_key[6:0];
              akd_last_released <= 1'b0;
            end

            // IIgs Ctrl-OpenApple-Esc -> Desk Manager (Control Panel CDA).
""")
    text = replace(text, "              akd <= 1'b1;  // Any key down\n", "")
    text = replace(text, "            akd <= 1'b0;  // Clear any key down\n", """            akd_held[temp_apple_key[6:0]] <= 1'b0;
            if (temp_apple_key[6:0] == akd_last_key)
              akd_last_released <= 1'b1;
""")
    text = replace(text, "          dout <= K;  // Return K value on read", "          dout <= {akd, K[6:0]};")
    return normalize(text)

def generate_hdd() -> str:
    # Retain the original controller's license and fast native DMA architecture.
    # Command validation/status replace its optimistic, two-unit-only CPU shim.
    license_text=upstream("rtl/hdd.v").split("// Registers (per AppleWin")[0]
    return normalize(license_text+NOTICE+"""// Slot-7 ProDOS / SmartPort disk engine. C0F0 executes, C0F1 is final
// error (80 busy). F2 command bit7 selects direct SmartPort units1..8;
// bit6 records extended calls. Legacy commands0..2 use unit bit7.
// F4/5/F8=24-bit buffer, F6/7/9/A=32-bit LBA. Legacy DMA uses DMA_BANK.
// FB..FE=selected unit32-bit blockcount, FF=count:0000:protect:mounted.
module hdd #(parameter EXTERNAL_BUS=0)(
    input load_rom_clk,load_rom_we,input [11:0] load_rom_addr,input [7:0] load_rom_data,
    input CLK_14M,phi0,IO_SELECT,DEVICE_SELECT,RESET,
    input [15:0] A,input RD,input [7:0] D_IN,output reg [7:0] D_OUT,
    output reg DMA,output wire [23:0] DMA_ADDR,input [7:0] DMA_BANK=8'd0,
    output reg DMA_WE,output wire [31:0] sector,
    output reg [7:0] sd_rd,sd_wr,input [7:0] img_mounted,
    input img_readonly,input [63:0] img_size,
    input [8:0] hps_ram_addr,input [7:0] ram_di,output reg [7:0] ram_do,
    input ram_we,input [7:0] sd_ack,input [7:0] sd_error=8'd0
);
    reg [7:0] reg_status,reg_command,reg_unit,reg_mem_l,reg_mem_h,reg_mem_bank;
    reg [7:0] reg_block_l,reg_block_h,reg_block_u,reg_block_v;
    reg [7:0] hdd_mounted=0,hdd_protect=0;
    reg [31:0] hdd_size[0:7];
    reg [8:0] a2_ram_addr;
    reg [2:0] active_unit;
    reg [23:0] dma_cursor;
    reg active_smart;
    reg [31:0] active_sector;
    wire [2:0] hdd_unit=reg_command[7] ? reg_unit[2:0]-3'd1 : {2'd0,reg_unit[7]};
    wire unit_valid=!reg_command[7] || (reg_unit>=1 && reg_unit<=8);
    wire current_unit_mounted=unit_valid && hdd_mounted[hdd_unit];
    wire current_unit_protect=hdd_protect[hdd_unit];
    wire [31:0] block_number=reg_command[7] ? {reg_block_v,reg_block_u,reg_block_h,reg_block_l} : {16'd0,reg_block_h,reg_block_l};
    wire [31:0] current_size=current_unit_mounted ? hdd_size[hdd_unit] : 32'd0;
    wire [15:0] legacy_size=|current_size[31:16] ? 16'hffff : current_size[15:0];
    reg [3:0] present_count;
    integer n;
    always @*begin
        present_count=0;
        for(integer unit_index=0;unit_index<8;unit_index=unit_index+1)
            present_count=present_count+{3'd0,hdd_mounted[unit_index]};
    end
    initial for(integer i=0;i<8;i=i+1)hdd_size[i]=0;
    always @(posedge CLK_14M)begin
        for(integer i=0;i<8;i=i+1)if(img_mounted[i])begin
            hdd_mounted[i]<=|img_size;
            hdd_protect[i]<=img_readonly;
            hdd_size[i]<=img_size[40:9];
        end
    end
    localparam ST_IDLE=0,ST_RD_ACK=1,ST_RD_HPS=2,ST_RD_A2=3,
        ST_WR_PRE=4,ST_WR_A2=5,ST_WR_ACK=6,ST_WR_HPS=7;
    reg [2:0] dma_state;
    wire dma_req_rd=DEVICE_SELECT && RD && A[3:0]==0 && phi0 && reg_command[5:0]==1;
    wire [7:0] sector_dout,sector_dma_q,rom_dout;
    wire a2_ram_we=(dma_state==ST_WR_PRE || dma_state==ST_WR_A2);
    wire [23:0] next_cursor=dma_cursor+24'd1;
    assign DMA_ADDR=dma_cursor;
    assign sector=active_sector;
    wire [7:0] completion_error=(sd_error==8'h28 || sd_error==8'h2b || sd_error==8'h2d || sd_error==8'h2f) ? sd_error : sd_error==0 ? 8'd0 : 8'h27;
    // A native bus byte retires only on phi0; read/BRAM pipelines remain
    // live between retirements exactly as in the upstream DMA engine.
    always @(posedge CLK_14M)begin
        if(RESET)begin
            dma_state<=ST_IDLE;DMA<=0;DMA_WE<=0;sd_rd<=0;sd_wr<=0;
            a2_ram_addr<=0;active_unit<=0;dma_cursor<=0;active_sector<=0;active_smart<=0;
            reg_status<=0;reg_command<=0;reg_unit<=0;reg_mem_l<=0;reg_mem_h<=0;reg_mem_bank<=0;
            reg_block_l<=0;reg_block_h<=0;reg_block_u<=0;reg_block_v<=0;
        end else begin
            // Hold the published bus address between native byte retirements.
            // Command registers are stable until IDLE. Restore the base when
            // the sector offset wraps, including the wait for a write ACK.
            if(phi0 && (dma_state==ST_RD_A2 || dma_state==ST_WR_A2))begin
                if(a2_ram_addr==511)begin
                    dma_cursor[15:0]<={reg_mem_h,reg_mem_l};
                    if(active_smart)dma_cursor[23:16]<=reg_mem_bank;
                end else begin
                    dma_cursor[15:0]<=next_cursor[15:0];
                    if(active_smart)dma_cursor[23:16]<=next_cursor[23:16];
                end
            end
            case(dma_state)
                ST_RD_ACK:if(sd_ack[active_unit])begin sd_rd[active_unit]<=0;dma_state<=ST_RD_HPS;end
                ST_RD_HPS:if(!sd_ack[active_unit] && phi0)begin
                    if(completion_error!=0)begin reg_status<=completion_error;DMA<=0;dma_state<=ST_IDLE;end
                    else begin a2_ram_addr<=0;DMA_WE<=1;dma_state<=ST_RD_A2;end
                end
                ST_RD_A2:if(phi0)begin
                    a2_ram_addr<=a2_ram_addr+1'b1;
                    if(a2_ram_addr==511)begin DMA_WE<=0;DMA<=0;reg_status<=0;dma_state<=ST_IDLE;end
                end
                ST_WR_PRE:if(phi0)dma_state<=ST_WR_A2;
                ST_WR_A2:if(phi0)begin
                    a2_ram_addr<=a2_ram_addr+1'b1;
                    if(a2_ram_addr==511)begin sd_wr[active_unit]<=1;dma_state<=ST_WR_ACK;end
                end
                ST_WR_ACK:if(sd_ack[active_unit])begin sd_wr[active_unit]<=0;dma_state<=ST_WR_HPS;end
                ST_WR_HPS:if(!sd_ack[active_unit] && phi0)begin
                    DMA<=0;reg_status<=completion_error;dma_state<=ST_IDLE;
                end
                default:;
            endcase
            if(phi0 && dma_state==ST_IDLE && DEVICE_SELECT)begin
                if(!RD)case(A[3:0])
                    2:begin reg_command<=D_IN;reg_status<=0;end
                    3:reg_unit<=D_IN;
                    4:reg_mem_l<=D_IN;
                    5:reg_mem_h<=D_IN;
                    6:reg_block_l<=D_IN;
                    7:reg_block_h<=D_IN;
                    8:reg_mem_bank<=D_IN;
                    9:reg_block_u<=D_IN;
                    10:reg_block_v<=D_IN;
                    default:;
                endcase
                else if(A[3:0]==0)begin
                    if(!unit_valid)reg_status<=8'h28;
                    else if(!current_unit_mounted)reg_status<=8'h2f;
                    else if(reg_command[5:0]==0)reg_status<=0;
                    else if(reg_command[5:0]!=1 && reg_command[5:0]!=2)reg_status<=8'h21;
                    else if(block_number>=current_size)reg_status<=8'h2d;
                    else if(reg_command[7] && {reg_mem_bank,reg_mem_h,reg_mem_l}>24'hfffe00)reg_status<=8'h22;
                    else if(reg_command[5:0]==2 && current_unit_protect)reg_status<=8'h2b;
                    else begin
                        reg_status<=8'h80;active_unit<=hdd_unit;active_sector<=block_number;active_smart<=reg_command[7];
                        dma_cursor<={reg_command[7] ? reg_mem_bank : DMA_BANK,reg_mem_h,reg_mem_l};
                        a2_ram_addr<=0;DMA<=1;DMA_WE<=0;
                        if(reg_command[5:0]==1)begin sd_rd[hdd_unit]<=1;dma_state<=ST_RD_ACK;end
                        else dma_state<=ST_WR_PRE;
                    end
                end
            end
        end
    end
    // Registered native read mirror. C0F0's final result is sampled only
    // after DMA releases CPU, so errors reach legacy callers as well.
    always @(posedge CLK_14M)begin
        D_OUT<=8'hff;
        if(DMA && DMA_WE)D_OUT<=sector_dout;
        else if(DEVICE_SELECT && RD)case(A[3:0])
            0:begin
                if(DMA)D_OUT<=reg_status;
                else if(!unit_valid)D_OUT<=8'h28;
                else if(!current_unit_mounted)D_OUT<=8'h2f;
                else if(reg_command[5:0]==0)D_OUT<=0;
                else if(reg_command[5:0]!=1 && reg_command[5:0]!=2)D_OUT<=8'h21;
                else if(block_number>=current_size)D_OUT<=8'h2d;
                else if(reg_command[7] && {reg_mem_bank,reg_mem_h,reg_mem_l}>24'hfffe00)D_OUT<=8'h22;
                else if(reg_command[5:0]==2 && current_unit_protect)D_OUT<=8'h2b;
                else D_OUT<=reg_status;
            end
            1:D_OUT<=reg_status;
            2:D_OUT<=reg_command;
            3:D_OUT<=reg_unit;
            4:D_OUT<=reg_mem_l;
            5:D_OUT<=reg_mem_h;
            6:D_OUT<=reg_block_l;
            7:D_OUT<=reg_block_h;
            8:D_OUT<=reg_mem_bank;
            9:D_OUT<=legacy_size[7:0];
            10:D_OUT<=legacy_size[15:8];
            11:D_OUT<=current_size[7:0];
            12:D_OUT<=current_size[15:8];
            13:D_OUT<=current_size[23:16];
            14:D_OUT<=current_size[31:24];
            15:D_OUT<={present_count,2'b00,current_unit_mounted && current_unit_protect,current_unit_mounted};
        endcase
        // The controller remains visible with no media. Its C7 boot entry
        // checks the mounted count and resumes the firmware slot search.
        else if(IO_SELECT && RD)D_OUT<=rom_dout;
    end
    bram #(.widthad_a(9)) sector_ram(
        .clock_a(CLK_14M),.wren_a(ram_we),.address_a(hps_ram_addr),.data_a(ram_di),.q_a(sector_dma_q),
        .clock_b(CLK_14M),.wren_b(a2_ram_we && phi0),.address_b(a2_ram_addr),.data_b(D_IN),.q_b(sector_dout),
        .enable_a(1'b1),.enable_b(1'b1));
    always @(posedge CLK_14M)ram_do<=sector_dma_q;
    wire [11:0] rom_address=A[11:8]==4'h7 ? {4'd0,A[7:0]} : 12'h100+{1'd0,A[10:0]};
    apple_iigs_runtime_rom #(.AW(12)) hddrom(
        .load_clk(load_rom_clk),.load_we(load_rom_we),.load_addr(load_rom_addr),.load_data(load_rom_data),
        .clock(CLK_14M),.ce(1'b1),.address(rom_address),.q(rom_dout));
endmodule
""")

def generate_prtc() -> str:
    text = upstream("rtl/prtc.v")
    text = replace(text, "module prtc(\n", NOTICE + "module prtc(\n")
    text = replace(text, "reg [7:0] pram [255:0];", """// Each port writes one LUTRAM. Their XOR is the logical byte at each address.
// Both addresses can be read asynchronously and written on the same clock.
(* ram_style="distributed" *) reg [7:0] guest_pram [0:255];
(* ram_style="distributed" *) reg [7:0] backup_pram [0:255];""")
    before = text[text.index("  // Initialize PRAM from hex file"):text.index("\n`ifdef DEBUG_PRTC", text.index("initial begin"))]
    text = replace(text, before, """  // A blank PRAM makes the guest ROM install its defaults. Warm reset preserves it.
  for (integer index=0; index<256; index=index+1) begin
    guest_pram[index] = 0;
    backup_pram[index] = 0;
  end
""")
    for address in ("00", "03", "06", "07", "F0", "F7", "FC", "FF"):
        index = f"[8'h{address}]"
        text = replace(text, "pram" + index, f"(guest_pram{index} ^ backup_pram{index})")
    # The upstream checksum machine has no transition from its reset state to
    # state 1. No input or register write can start it.
    before = text[text.index("  case (checksum_state)"):text.index("  // c033 (DATA)")]
    text = replace(text, before, "")
    text = replace(text, "// calculate checksum, not tested!!\n// it will start when checksum_state = 1;\n", "")
    text = replace(text, text[text.index("reg [1:0] checksum_state;"):text.index("reg [7:0] clk_reg1;")], "")
    text = replace(text, text[text.index("    checksum_state <= 2'd0;"):text.index("    clk_reg1 <= 8'd0;")], "")
    text = replace(text, "wire [7:0] pram_read_data = pram[clk_reg1];",
                   "wire [7:0] pram_read_data = guest_pram[clk_reg1] ^ backup_pram[clk_reg1];")
    text = replace(text, "assign bk_q = pram[bk_addr];",
                   "assign bk_q = guest_pram[bk_addr] ^ backup_pram[bk_addr];")
    text = replace(text, "pram[clk_reg1] <= c033;", """if (!bk_wr || bk_addr != clk_reg1)
                guest_pram[clk_reg1] <= c033 ^ backup_pram[clk_reg1];""")
    text = replace(text, "read_result <= pram[clk_reg1];", "read_result <= pram_read_data;")
    text = replace(text, ", pram[clk_reg1]);", ", pram_read_data);", 2)
    before = text[text.index("  // NVRAM backup load"):text.index("\nend\n", text.index("  // NVRAM backup load"))]
    text = replace(text, before, """  // A backup write also works during reset and wins a same-address collision.
  if (bk_wr) backup_pram[bk_addr] <= bk_data ^ guest_pram[bk_addr];
""")
    return normalize(text)

def generate_clock_divider() -> str:
    text = upstream("rtl/clock_divider.v")
    text = replace(text, "module clock_divider (\n", NOTICE + "module clock_divider (\n")
    pin = "    output wire        ph2_en,         // PH2 enable (variable rate for fast/sync cycles) (FAST CLK)\n"
    text = replace(text, pin, pin + "    output wire        ph2_en_reg,     // Registered PH2 pulse, before the fast-escape guard\n")
    text = replace(text, "assign ph2_en = ph2_en_r & ~fast_escape;\n", """assign ph2_en = ph2_en_r & ~fast_escape;
// fast_escape decodes the current bus address. A consumer that uses PH2 only
// while the guard is provably inactive takes the register without that path.
assign ph2_en_reg = ph2_en_r;
""")
    return normalize(text)

def generate_bram() -> str:
    return """// SPDX-License-Identifier: GPL-3.0-only
// Multitini inferred replacement for MiSTer's rtl/dpram_bram.vhd altsyncram.
// Both enabled ports have one edge read latency and same-port write-first
// behavior, matching NEW_DATA_NO_NBE_READ. Different-clock address collisions
// are undefined by the hardware; clients must not concurrently write a byte.
// Zero power-up contents match power_up_uninitialized=FALSE.
module bram #(
    parameter integer width_a=8,
    parameter integer widthad_a=10
) (
    input wire clock_a, input wire enable_a=1'b1, input wire wren_a,
    input wire [widthad_a-1:0] address_a,
    input wire [width_a-1:0] data_a,
    output reg [width_a-1:0] q_a,
    input wire clock_b, input wire enable_b=1'b1, input wire wren_b,
    input wire [widthad_a-1:0] address_b,
    input wire [width_a-1:0] data_b,
    output reg [width_a-1:0] q_b
);
    // The two writers implement a true dual-port BRAM, rather than registers.
    /* verilator lint_off MULTIDRIVEN */
    (* ram_style="block" *) reg [width_a-1:0] mem[0:(1<<widthad_a)-1];
    /* verilator lint_on MULTIDRIVEN */
    initial begin
        for (integer index=0; index<(1<<widthad_a); index=index+1) mem[index]=0;
        q_a=0; q_b=0;
    end
    always @(posedge clock_a) if (enable_a) begin
        if (wren_a) begin mem[address_a]<=data_a; q_a<=data_a; end
        else q_a<=mem[address_a];
    end
    always @(posedge clock_b) if (enable_b) begin
        if (wren_b) begin mem[address_b]<=data_b; q_b<=data_b; end
        else q_b<=mem[address_b];
    end
endmodule

// Only the 128KiB slow/video RAM needs explicit depth banking. An unbanked
// 128Kx8 array can infer 7-series hard cascades whose optimized address nets
// violate REQP-1962. Each 16Kx8 bank instead maps to parallel 16Kx2 RAMB36s,
// without extension cascades. Preserve the bank boundaries during synthesis.
// The selected bank follows each enabled read edge independently on A/B;
// retaining it while disabled also retains the observable output, exactly
// like bram. The bank's registered data and this selector change together,
// so this adds no read cycle. Same-byte cross-clock collisions remain undefined.
module apple_iigs_slowram (
    input wire clock_a, input wire enable_a=1'b1, input wire wren_a,
    input wire [16:0] address_a,
    input wire [7:0] data_a, output wire [7:0] q_a,
    input wire clock_b, input wire enable_b=1'b1, input wire wren_b,
    input wire [16:0] address_b,
    input wire [7:0] data_b, output wire [7:0] q_b
);
    reg [2:0] bank_a=0, bank_b=0;
    wire [7:0] bank_q_a [0:7];
    wire [7:0] bank_q_b [0:7];
    always @(posedge clock_a) if (enable_a) bank_a<=address_a[16:14];
    always @(posedge clock_b) if (enable_b) bank_b<=address_b[16:14];
    assign q_a=bank_q_a[bank_a];
    assign q_b=bank_q_b[bank_b];
    for (genvar index=0; index<8; index=index+1) begin:g_bank
        (* keep_hierarchy="yes" *) bram #(.widthad_a(14)) ram (
            .clock_a(clock_a), .enable_a(enable_a && address_a[16:14]==3'(index)),
            .wren_a(wren_a), .address_a(address_a[13:0]), .data_a(data_a), .q_a(bank_q_a[index]),
            .clock_b(clock_b), .enable_b(enable_b && address_b[16:14]==3'(index)),
            .wren_b(wren_b), .address_b(address_b[13:0]), .data_b(data_b), .q_b(bank_q_b[index])
        );
    end
endmodule
"""

def generate_runtime_rom() -> str:
    return """// SPDX-License-Identifier: GPL-3.0-only
// Load a user ROM while the machine is held in reset; then synchronous reads.
// Runtime uploads retain MiSTer's one-edge, CE-qualified read latency. Never
// write while the CPU/video consumes this ROM. No Apple bytes are initialized.
module apple_iigs_runtime_rom #(parameter integer AW=12)(
    input wire clock, input wire ce,
    input wire [AW-1:0] address, output reg [7:0] q,
    input wire load_clk, input wire load_we,
    input wire [AW-1:0] load_addr, input wire [7:0] load_data
);
    (* ram_style="block" *) reg [7:0] data[0:(1<<AW)-1];
    always @(posedge load_clk) if (load_we) data[load_addr]<=load_data;
    always @(posedge clock) if (ce) q<=data[address];
endmodule
"""

def generate_twgs() -> str:
    text = upstream("rtl/twgs_card.sv")
    interface = text[text.index("module twgs_card ("):text.index("\n  // ---- bank-$BC")]
    return "// SPDX-License-Identifier: GPL-3.0-only\n" + NOTICE + \
        "// Interface retained; initial Multitini accelerator has no TWGS firmware.\n// This absent-card stub consumes no ROM or X2444 state and never overlays RAM.\n" + interface + """
    assign sel=0, dout=8'hFF, accel_en=0, speed_code=0, cfg_speed_code=0;
    assign cache_enable=0, irq_logic_en=0, gfx_en=0, snd_en=0, bk_q=8'hFF;
endmodule
"""

def generate_woz() -> str:
    text = upstream("rtl/woz_floppy_controller.sv")
    text = replace(text, "module woz_floppy_controller #(\n", NOTICE + "module woz_floppy_controller #(\n")
    text = replace(text, "    parameter IS_35_INCH = 0,", "    parameter integer CLOCK_MULTIPLIER = 1, // controller clock / 14.318MHz\n    parameter IS_35_INCH = 0,")
    text = replace(text, "20'd50000", "(20'd50000 * CLOCK_MULTIPLIER)", count=2)
    text = replace(text, "    reg [23:0] dirty_flush_timer;", "    localparam integer FLUSH_BITS=$clog2(7000000*CLOCK_MULTIPLIER+1);\n    reg [FLUSH_BITS-1:0] dirty_flush_timer;")
    text = replace(text, "    localparam [23:0] DIRTY_FLUSH_DELAY = 24'd7000000;", "    localparam [FLUSH_BITS-1:0] DIRTY_FLUSH_DELAY = 7000000*CLOCK_MULTIPLIER;")
    text = replace(text, "    input             active,", "    input             force_flush = 1'b0, // hold until dirty clears before eject\n    output wire       dirty,\n    input             active,")
    text = replace(text, "    reg         dirty_side1;", "    reg         dirty_side1;\n    assign dirty = dirty_side0 | dirty_side1;")
    text = replace(text, "if (prev_active && !active && (dirty_side0 || dirty_side1) && woz_valid)",
                   "if ((force_flush || (prev_active && !active)) && (dirty_side0 || dirty_side1) && woz_valid)")
    # Explicitly enable unconditionally-read buffers; the shared inferred
    # replacement honors CE rather than ignoring the Quartus BRAM enables.
    text = replace(text, "        .clock_a(clk),", "        .clock_a(clk),\n        .enable_a(1'b1),", count=text.count("        .clock_a(clk),"))
    text = replace(text, "        .clock_b(clk),", "        .clock_b(clk),\n        .enable_b(1'b1),", count=text.count("        .clock_b(clk),"))
    text = replace(text, "    wire [15:0] bram_addr_b = bit_we ? bit_wr_addr : bit_addr;",
                   "    // TMAP and FLUX each have 160 entries. Leave cached tracks and any\n"
                   "    // pending save intact if the mechanism reports an out-of-range index.\n"
                   "    wire track_id_in_map = track_id < 8'd160;\n"
                   "    // MiSTer #10: a TMAP=$FF entry has no backing blocks. Accept writes\n"
                   "    // only for the requested, cached side with a valid backing track.\n"
                   "    wire [15:0] write_block_count = (IS_35_INCH && track_id[0]) ?\n"
                   "        trk_block_count_side1 : trk_block_count_side0;\n"
                   "    wire mapped_bit_we = bit_we && track_data_valid && (write_block_count != 16'd0);\n"
                   "    wire [15:0] bram_addr_b = mapped_bit_we ? bit_wr_addr : bit_addr;")
    text = replace(text, ".wren_b(bit_we &&", ".wren_b(mapped_bit_we &&", count=2)
    text = replace(text, "assign track_data_valid = woz_valid && track_data_valid_match;",
                   "assign track_data_valid = woz_valid && track_id_in_map && track_data_valid_match;")
    text = replace(text, "ready <= woz_valid && (state == S_IDLE)",
                   "ready <= woz_valid && track_id_in_map && (state == S_IDLE)", count=2)
    text = replace(text, "if (bit_we)", "if (mapped_bit_we)", count=2)
    text = replace(text, "if (!both_sides_cached && (settle_counter >= SETTLE_THRESHOLD))",
                   "if (track_id_in_map && !both_sides_cached && (settle_counter >= SETTLE_THRESHOLD))")
    text = replace(text, "if ((track_id != current_track_id_side0) && (settle_counter >= settle_lim))",
                   "if (track_id_in_map && (track_id != current_track_id_side0) && (settle_counter >= settle_lim))")
    for side in (0, 1):
        empty_track = (f"                                     current_track_id_side{side} <= pending_track_id;\n"
                       f"                                     bit_count_side{side} <= 32'd0;")
        text = replace(text, empty_track, empty_track +
                       f"\n                                     trk_start_block_side{side} <= 16'd0;"
                       f"\n                                     trk_block_count_side{side} <= 16'd0;")
    return normalize(text)

def generate_iir() -> str:
    text = upstream("sys/iir_filter.v")
    declarations = ("wire [39:0] tap0;", "wire [39:0] tap1;", "wire [39:0] tap2;", "reg        ch = 0;", "reg [15:0] inp, inp_m;")
    for declaration in declarations:
        text = replace(text, declaration, "")
    text = replace(text, "wire [59:0] inp_mul", NOTICE + "\n".join(declarations) + "\nwire [59:0] inp_mul")
    text = replace(text, "reg  [39:0] x1, y;", "")
    text = replace(text, "wire [39:0] x  =", "reg [39:0] x1, y;\nwire [39:0] x  =")
    return normalize(text)

def generate_es5503() -> str:
    text = upstream("rtl/es5503.v")
    text = replace(text, "module es5503\n", NOTICE +
                   "// DOC interrupt FIFO from MiSTer IIgs aa2cc3e (slaapliedje).\n"
                   "module es5503\n")
    text = replace(text, "\tclk_phase <= reset ? 3'b000 : clk_phase + 3'b001;",
                   "\tclk_phase <= clk_phase + 3'b001;")
    text = replace(text, "      if (clk_7M_en)\n\tclk_phase",
                   "      if (reset)\n\tclk_phase <= 3'b000;\n      else if (clk_7M_en)\n\tclk_phase")
    text = replace(text, "    output [3:0]      ca,", "    output reg [3:0]  ca,")
    text = replace(text, "   reg [4:0]\t     irq_stack [31:0];\n   reg [4:0]\t     irq_sp;",
                   """   reg [4:0]          irq_fifo [31:0];
   reg [4:0]          irq_head;
   reg [4:0]          irq_tail;
   reg [4:0]          irq_last;""")
    text = replace(text, """\t\t   if (irq && host_en) begin
\t\t      data_out <= {~irq, 1'b1, irq_stack[irq_sp - 1], 1'b1};
\t\t      irq_pending[irq_stack[irq_sp - 1]] <= 1'b0;
\t\t      irq_sp <= irq_sp - 1'd1;
\t\t   end else begin
\t\t      data_out <= {~irq, 1'b1, irq_stack[0], 1'b1};
\t\t   end""", """\t\t   data_out <= {~irq, 1'b1, irq ? irq_fifo[irq_head] : irq_last, 1'b1};
\t\t   // The GLU captures data_out one clock before host_en. If a
\t\t   // new IRQ arrived on that edge while the FIFO was empty,
\t\t   // the captured byte showed empty and must not dequeue it.
\t\t   if (irq && host_en && !data_out[7]) begin
\t\t      irq_pending[irq_fifo[irq_head]] <= 1'b0;
\t\t      irq_last <= irq_fifo[irq_head];
\t\t      irq_head <= irq_head + 1'd1;
\t\t   end""")
    text = replace(text, "irq_stack[irq_sp] <= current_osc;\n\t\t  irq_sp <= irq_sp + 1'd1;",
                   "irq_fifo[irq_tail] <= current_osc;\n\t\t  irq_tail <= irq_tail + 1'd1;")
    text = replace(text, "irq_sp <= 0;\n\t irq_stack[0] <= 5'h1f;",
                   "irq_head <= 0;\n\t irq_tail <= 0;\n\t irq_last <= 5'h1f;")
    # The unused E1 and wavetable size bits read as one (DOC ERS, register summary).
    text = replace(text, "6: data_out <= r_table_size[reg_addr[4:0]];",
                   "6: data_out <= {1'b1, r_table_size[reg_addr[4:0]][6:0]};")
    text = replace(text, "data_out <= {2'b0, oscs_enabled, 1'b0};",
                   "data_out <= {2'b11, oscs_enabled, 1'b1};")

    # A swap end starts a halted partner and preserves the phase of a running one.
    text = replace(text, "if (r_control[current_osc][2:1] == 2'd3) begin",
                   "if (r_control[current_osc][2:1] == 2'd3 &&\n"
                   "\t\t      r_control[current_osc ^ 5'h01][0]) begin")
    text = replace(text, " <= 1'b0;   // Swap occurs even if partner is halted",
                   " <= 1'b0;")
    text = replace(text, """\t\t  // Sync occurs when the current oscillator is even and not 0,
\t\t  // the mode is 2, and the previous oscillator is not halted.
\t\t  // Halting the current oscillator was already handled above
\t\t  if ((current_osc != 5'd0) && (current_osc[0] == 1'd0) && (r_control[current_osc - 1][1] == 1'b0))
\t\t    accumulator[current_osc - 1] <= 24'h0;""", """\t\t  // A wrapping even sync oscillator resets its higher odd mate.
\t\t  if (accumulator_wrapped && !current_osc[0] &&
\t\t      r_control[current_osc][2:1] == 2'd2 &&
\t\t      !r_control[current_osc ^ 5'h01][1])
\t\t    accumulator[current_osc ^ 5'h01] <= 24'h0;""")

    # A halted oscillator samples the table base. A zero there leaves DATA
    # unchanged, and a simultaneous host key-on keeps its startup sample.
    text = replace(text, "input [2:0]  res_index);",
                   "input [2:0]  res_index,\n\t\t\t     input\t       halted);")
    text = replace(text, "acc_bits = acc_shifted[15:0] & acc_mask;",
                   "acc_bits = halted ? 16'd0 : acc_shifted[15:0] & acc_mask;")
    text = replace(text, "r_table_size[current_osc][2:0])};",
                   "r_table_size[current_osc][2:0],\n"
                   "\t\t\t    r_control[current_osc][0])};")
    text = replace(text, """\t if (!r_control[current_osc][0])
\t   r_sample_data[current_osc] <= sample_data_in;""",
                   """\t if (!refreshing &&
\t     (!r_control[current_osc][0] ||
\t      (sample_data_in != 0 &&
\t       !(wr && host_en && reg_addr == {3'b101, current_osc} && !reg_data_in[0]))))
\t   r_sample_data[current_osc] <= sample_data_in;""")
    # A zero terminates playback without replacing the last nonzero DATA byte.
    # A CPU halt of an out-of-scan free-run oscillator keeps the pending
    # phase fetch. One-shot control instead restores the table-base fetch.
    text = replace(text, "reg [23:0]\t     accumulator [31:0];",
                   """reg [23:0]\t     accumulator [31:0];
   reg [31:0]        sample_zero;
   reg [31:0]        hold_data;
   reg [31:0]        final_fetch;""")
    text = replace(text, "r_control[current_osc][0])};",
                   "r_control[current_osc][0] && !final_fetch[current_osc])};")
    text = replace(text, "4: r_table_ptr[reg_addr[4:0]] <= reg_data_in;",
                   """4: begin
\t      r_table_ptr[reg_addr[4:0]] <= reg_data_in;
\t      hold_data[reg_addr[4:0]] <= 1'b0;
\t      final_fetch[reg_addr[4:0]] <= 1'b0;
\t   end""")
    text = replace(text, "r_control[reg_addr[4:0]] <= reg_data_in;",
                   """r_control[reg_addr[4:0]] <= reg_data_in;
\t      if (reg_data_in[2:1] == 2'd1) begin
\t\t hold_data[reg_addr[4:0]] <= 1'b0;
\t\t final_fetch[reg_addr[4:0]] <= 1'b0;
\t      end
\t      else if (!r_control[reg_addr[4:0]][0] && reg_data_in[2:0] == 3'b001 &&
\t               reg_addr[4:0] > oscs_enabled) begin
\t\t hold_data[reg_addr[4:0]] <= 1'b1;
\t\t final_fetch[reg_addr[4:0]] <= 1'b1;
\t      end""")
    text = replace(text, """\t\t accumulator[reg_addr[4:0]] <= 0;
\t\t // Don't halt on the next scan in case this was 8'h00
\t\t r_sample_data[reg_addr[4:0]] <= 'h80;""",
                   """\t\t // Outside the scan, a control write leaves phase and DATA intact.
\t\t if (reg_addr[4:0] <= oscs_enabled) begin
\t\t    accumulator[reg_addr[4:0]] <= 0;
\t\t    r_sample_data[reg_addr[4:0]] <= 'h80;
\t\t end
\t\t sample_zero[reg_addr[4:0]] <= 1'b0;
\t\t hold_data[reg_addr[4:0]] <= 1'b0;
\t\t final_fetch[reg_addr[4:0]] <= 1'b0;""")
    text = replace(text, "r_sample_data[current_osc] == 8'h00", "sample_zero[current_osc]", count=3)
    text = replace(text, "r_control[current_osc][1] ||\n\t\t\t\t\t     sample_zero[current_osc]);",
                   """r_control[current_osc][1] ||
\t\t\t\t\t     sample_zero[current_osc]);
\t       if (sample_zero[current_osc] &&
\t\t   (r_control[current_osc][2:1] == 2'd0 || r_control[current_osc][2:1] == 2'd3))
\t\t  hold_data[current_osc] <= 1'b1;""")
    text = replace(text, "r_sample_data[current_osc ^ 5'h01] <= 8'h80; // Prevent halt on the first scan",
                   """r_sample_data[current_osc ^ 5'h01] <= 8'h80; // Prevent halt on the first scan
\t\t     sample_zero[current_osc ^ 5'h01] <= 1'b0;
\t\t     hold_data[current_osc ^ 5'h01] <= 1'b0;
\t\t     final_fetch[current_osc ^ 5'h01] <= 1'b0;""")
    text = replace(text, "else // All other modes\n\t      sound_out",
                   "else if (sample_zero[current_osc])\n\t      sound_out <= 16'h0000;\n\t    else // All other modes\n\t      sound_out")
    text = replace(text, """\t if (!refreshing &&
\t     (!r_control[current_osc][0] ||
\t      (sample_data_in != 0 &&
\t       !(wr && host_en && reg_addr == {3'b101, current_osc} && !reg_data_in[0]))))
\t   r_sample_data[current_osc] <= sample_data_in;""",
                   """\t if (!refreshing) begin
\t    if (!r_control[current_osc][0])
\t       sample_zero[current_osc] <= sample_data_in == 8'h00;
\t    if (final_fetch[current_osc])
\t       final_fetch[current_osc] <= 1'b0;
\t    if (sample_data_in != 8'h00 &&
\t        (!hold_data[current_osc] || final_fetch[current_osc]) &&
\t        !(wr && host_en && reg_addr == {3'b101, current_osc} &&
\t          r_control[current_osc][0] && !reg_data_in[0]))
\t       r_sample_data[current_osc] <= sample_data_in;
\t end""")
    text = replace(text, "for (i=0; i < 32; i=i+1) accumulator[i] <= 0;",
                   """for (i=0; i < 32; i=i+1) accumulator[i] <= 0;
\t sample_zero <= 0;
\t hold_data <= 0;
\t final_fetch <= 0;""")
    text = replace(text, """   reg [31:0]\t     irq_pending;
   reg [4:0]          irq_fifo [31:0];
   reg [4:0]          irq_head;
   reg [4:0]          irq_tail;
   reg [4:0]          irq_last;""", "")
    text = replace(text, "   assign irq = |irq_pending;", """   wire [7:0] oir;
   wire host_control_write = wr && host_en && reg_addr[7:5] == 3'b101;
   reg cancel_pending;
   reg [4:0] cancel_oscillator;
   // Register the control write before the IRQ queue's indexed updates.
   // The GLU commits after the current slot, so the next slot sees the cancel.
   always @(posedge CLK_14M) begin
      cancel_pending <= !reset && host_control_write;
      if (host_control_write)
         cancel_oscillator <= reg_addr[4:0];
   end
   wire wave_end = osc_en && !refreshing && !r_control[current_osc][0] &&
                   (accumulator_wrapped || sample_zero[current_osc]);
   wire halted_zero = osc_en_d && !refreshing && r_control[current_osc][0] &&
                      sample_zero[current_osc] && sample_data_in == 8'h00;

   multitini_apple_iigs_doc_irq irq_controller(
       .clk(CLK_14M),
       .reset(reset),
       .slot(osc_en),
       .request(r_control[current_osc][3] && (wave_end || halted_zero)),
       .request_osc(current_osc),
       .cancel(cancel_pending),
       .cancel_osc(cancel_oscillator),
       .ack(host_en && !wr && reg_addr == 8'he0),
       .ack_value(data_out),
       .oir(oir),
       .irq(irq)
   );""")
    text = replace(text, """\t\t0: begin // OIR
\t\t   data_out <= {~irq, 1'b1, irq ? irq_fifo[irq_head] : irq_last, 1'b1};
\t\t   // The GLU captures data_out one clock before host_en. If a
\t\t   // new IRQ arrived on that edge while the FIFO was empty,
\t\t   // the captured byte showed empty and must not dequeue it.
\t\t   if (irq && host_en && !data_out[7]) begin
\t\t      irq_pending[irq_fifo[irq_head]] <= 1'b0;
\t\t      irq_last <= irq_fifo[irq_head];
\t\t      irq_head <= irq_head + 1'd1;
\t\t   end
\t\tend""", "\t\t0: data_out <= oir;")
    text = replace(text, """
\t       // IRQ handling
\t       if (r_control[current_osc][3] && !irq_pending[current_osc]) begin
\t\t  irq_pending[current_osc] <= 1;
\t\t  irq_fifo[irq_tail] <= current_osc;
\t\t  irq_tail <= irq_tail + 1'd1;
\t       end""", "")
    text = replace(text, """
\t irq_pending <= 0;
\t irq_head <= 0;
\t irq_tail <= 0;
\t irq_last <= 5'h1f;""", "")
    # A halted odd swap oscillator reinforces the even oscillator's run.
    # The even oscillator can do so only after fetching a zero on a prior run.
    text = replace(text, """   wire [7:0] oir;
   wire host_control_write""",
                   """   wire [4:0] partner = current_osc ^ 5'd1;
   wire odd_swap_halted = !current_osc[0] && r_control[partner][2:0] == 3'b111;
   wire swap_can_start_partner = r_control[partner][0] &&
                                r_control[current_osc][2:1] == 2'd3;
   wire partner_zero_halted_free_run = r_control[partner][2:0] == 3'b001 &&
                                      sample_zero[partner];
   wire [7:0] oir;
   wire host_control_write""")
    text = replace(text, """\t       r_control[current_osc][0] <= (r_control[current_osc][1] ||
\t\t\t\t\t     sample_zero[current_osc]);""",
                   """\t       r_control[current_osc][0] <= sample_zero[current_osc] ||
\t\t  (r_control[current_osc][1] &&
\t\t   !(odd_swap_halted && r_control[current_osc][2:1] == 2'd1));""")
    text = replace(text, """\t\t  // Swap occurs when the mode is 3 for both even and odd
\t\t  if (r_control[current_osc][2:1] == 2'd3 &&
\t\t      r_control[current_osc ^ 5'h01][0]) begin
\t\t     r_control[current_osc ^ 5'h01][0] <= 1'b0;
\t\t     r_sample_data[current_osc ^ 5'h01] <= 8'h80; // Prevent halt on the first scan
\t\t     sample_zero[current_osc ^ 5'h01] <= 1'b0;
\t\t     hold_data[current_osc ^ 5'h01] <= 1'b0;
\t\t     final_fetch[current_osc ^ 5'h01] <= 1'b0;
\t\t     accumulator[current_osc ^ 5'h01] <= 24'h0;
\t\t  end
""", "")
    text = replace(text, """      if (osc_en) begin
\t if (!r_control[current_osc][0] && !refreshing) begin""",
                   """      if (osc_en) begin
\t if (!refreshing && swap_can_start_partner &&
\t     (wave_end || (r_control[current_osc][0] &&
\t                   ((current_osc[0] && !partner_zero_halted_free_run) ||
\t                    (!current_osc[0] && sample_zero[current_osc]))))) begin
\t    r_control[partner][0] <= 1'b0;
\t    r_sample_data[partner] <= 8'h80;
\t    sample_zero[partner] <= 1'b0;
\t    hold_data[partner] <= 1'b0;
\t    final_fetch[partner] <= 1'b0;
\t    accumulator[partner] <= 24'h0;
\t end
\t if (!r_control[current_osc][0] && !refreshing) begin""")
    # The DOC's oscillator words are dynamic. A scan visit refreshes the
    # word; host reads leave it alone. Fit coarse retention bands to the
    # physical DOCTRACE measurements, which vary with chip and oscillator.
    text = replace(text, "module es5503\n",
                   "module es5503 #(parameter RETENTION_DIV_BITS = 10)\n")
    text = replace(text, "   // Accumulator adder / wrap detection",
                   """   // Check one word every 1024 DOC slots (~36 ms per full sweep).
   reg [RETENTION_DIV_BITS-1:0] retention_div;
   reg retention_tick;
   reg [4:0] retention_osc;
   reg [6:0] retention_age [31:0];
   reg [31:0] retention_seen;
   reg [31:0] retention_irq;
   wire refresh_word = osc_en_d && !refreshing;
   wire write_word = wr && host_en && reg_addr[7:5] != 3'b011 &&
                     reg_addr[7:5] != 3'b111;
   wire [6:0] age = retention_age[retention_osc];
   wire [6:0] irq_age = retention_osc == 5'd31 ? 7'd2 :
                        retention_osc >= 5'd29 ? 7'd4 :
                        retention_osc >= 5'd24 ? 7'd8 :
                        retention_osc >= 5'd16 ? 7'd20 : 7'd27;
   wire [6:0] full_age = retention_osc == 5'd31 ? 7'd5 :
                         retention_osc >= 5'd24 ? 7'd25 : 7'd100;

   // Accumulator adder / wrap detection""")
    text = replace(text, "       .request(r_control[current_osc][3] && (wave_end || halted_zero)),",
                   """       .request((r_control[current_osc][3] && (wave_end || halted_zero)) ||
                (osc_en && !refreshing && retention_irq[current_osc])),""")
    text = replace(text, """      if (wr && host_en) begin
\x60ifdef DEBUG_SOUND""",
                   """      retention_tick <= osc_en && (&retention_div);
      if (osc_en)
         retention_div <= retention_div + 1'b1;
      if (retention_tick) begin
         retention_osc <= retention_osc + 1'b1;
         retention_seen[retention_osc] <= 1'b0;
         if (retention_seen[retention_osc] ||
             (refresh_word && current_osc == retention_osc) ||
             (write_word && reg_addr[4:0] == retention_osc)) begin
            retention_age[retention_osc] <= 0;
         end else if (!(&age)) begin
            retention_age[retention_osc] <= age + 1'b1;
            if (age == 0) begin
               r_freq_high[retention_osc] <= r_freq_high[retention_osc] | 8'h01;
               r_sample_data[retention_osc] <= r_sample_data[retention_osc] | 8'h02;
            end
            if (age == irq_age) begin
               // The unrefreshed oscillator word can acquire a pending IRQ.
               // It can present it when the scan reaches this word again.
               retention_irq[retention_osc] <= 1'b1;
               r_control[retention_osc][3] <= 1'b1;
               accumulator[retention_osc][15] <= 1'b1;
            end
            if (age == full_age) begin
               r_freq_low[retention_osc] <= 8'hff;
               r_freq_high[retention_osc] <= 8'hff;
               r_volume[retention_osc] <= 8'hff;
               r_sample_data[retention_osc] <= 8'hff;
               r_table_ptr[retention_osc] <= 8'hff;
               r_control[retention_osc] <= 8'hff;
               r_table_size[retention_osc] <= 8'hff;
               accumulator[retention_osc] <= 24'hffffff;
            end
         end
      end
      if (refresh_word) begin
         retention_seen[current_osc] <= 1'b1;
         retention_irq[current_osc] <= 1'b0;
      end
      if (write_word)
         retention_seen[reg_addr[4:0]] <= 1'b1;
      if (host_control_write)
         retention_irq[reg_addr[4:0]] <= 1'b0;

      if (wr && host_en) begin
\x60ifdef DEBUG_SOUND""")
    text = replace(text, """\t current_refresh <= 0;
\t for (i=0; i < 32; i=i+1) accumulator[i] <= 0;""",
                   """\t current_refresh <= 0;
\t retention_div <= 0;
\t retention_tick <= 0;
\t retention_osc <= 0;
\t retention_seen <= '1;
\t retention_irq <= 0;
\t for (i=0; i < 32; i=i+1) begin
\t    retention_age[i] <= 0;
\t    accumulator[i] <= 0;
\t end""")
    return normalize(text)

def generate_cpu() -> str:
    text=upstream("rtl/65C816/P65C816.sv")
    text=replace(text, "module P65C816\n", NOTICE+"// Independent SingleStep and directed tests qualify WAI IRQ polarity,\n// instruction-final emulation stack page and same-cycle index-width changes.\nmodule P65C816\n")
    text=replace(text, "NMI_SYNC == 1'b1 | IRQ_N == 1'b1 | ABORT_N == 1'b0", "NMI_SYNC == 1'b1 | IRQ_N == 1'b0 | ABORT_N == 1'b0")
    text=replace(text, "if (XF == 1'b1 & oldXF == 1'b0 & EF == 1'b0)",
                 "if (EF == 1'b0 && ((XF && !oldXF) ||\n                (MC.LOAD_P == 3'b011 && D_IN[4]) ||\n                (MC.LOAD_P == 3'b110 && IR[5] && DR[4])))")
    start=text.index("            case (MC.LOAD_SP)")
    end=text.index("            endcase",start)+len("            endcase")
    before=text[start:end]
    text=replace(text,before,before+"\n            // Preserve full intermediate stack arithmetic for long pushes/pulls,\n            // but architectural S is always page $01 when E=1.\n            if (EF && LAST_CYCLE) SP[15:8] <= 8'h01;")
    text=replace(text, "logic  [7:0]   RTL_SPW0;", "logic  [3:0]   RTL_PageCarry;")
    text=replace(text, "RTL_SPW0 <= 8'h00;", "RTL_PageCarry <= 4'b0000;")
    snapshot = """RTL_PageCarry <= {SPW[7:0] == 8'hff, SPW[7:0] >= 8'hfc,
                                SPW[7:0] >= 8'hfd, SPW[7:0] >= 8'hfe};"""
    text=replace(text, "RTL_SPW0 <= SPW[7:0];", snapshot, 2)
    start=text.index("                     // RTL reads: low byte")
    end=text.index("                  end else if",start)
    text=text[:start]+"""                     // Precompute the page carries when the pull sequence starts.
                     // Offsets 0,1,2,3 add 2,3,4,1 to the saved stack low byte.
                     logic carry_page;
                     carry_page = RTL_SeqActive ? RTL_PageCarry[RTL_Offset] : SPW[7:0] == 8'hff;
                     ADDR_BUS = {8'h00, (carry_page ? 8'h02 : 8'h01), SP[7:0]};
"""+text[end:]
    text=replace(text,"module P65C816\n","module P65C816 #(parameter SPLIT_READ=0)\n")
    text=replace(text,"   output logic  I_FLAG","   input [7:0] DIN_L0=0, DIN_OTHER=0,\n   input DIN_USE_L0=0,\n   output logic  I_FLAG")
    start=text.index("   assign DB =")
    end=text.index("   assign MF =",start)
    text=text[:start]+"""   assign DB = (MC.BUS_CTRL[2:0] == 3'b000) ? {8'h00, D_IN} :
               (MC.BUS_CTRL[2:0] == 3'b001) ? {D_IN, DR} :
               (MC.BUS_CTRL[2:0] == 3'b010) ? SB :
               (MC.BUS_CTRL[2:0] == 3'b011) ? D :
               (MC.BUS_CTRL[2:0] == 3'b100) ? T :
               (MC.BUS_CTRL[2:0] == 3'b101) ? 16'h0001 :
               16'h0000;


   logic [15:0] db_l0, db_other;
   assign db_l0 = (MC.BUS_CTRL[2:0] == 3'b000) ? {8'h00, DIN_L0} :
               (MC.BUS_CTRL[2:0] == 3'b001) ? {DIN_L0, DR} :
               (MC.BUS_CTRL[2:0] == 3'b010) ? SB :
               (MC.BUS_CTRL[2:0] == 3'b011) ? D :
               (MC.BUS_CTRL[2:0] == 3'b100) ? T :
               (MC.BUS_CTRL[2:0] == 3'b101) ? 16'h0001 :
               16'h0000;


   assign db_other = (MC.BUS_CTRL[2:0] == 3'b000) ? {8'h00, DIN_OTHER} :
               (MC.BUS_CTRL[2:0] == 3'b001) ? {DIN_OTHER, DR} :
               (MC.BUS_CTRL[2:0] == 3'b010) ? SB :
               (MC.BUS_CTRL[2:0] == 3'b011) ? D :
               (MC.BUS_CTRL[2:0] == 3'b100) ? T :
               (MC.BUS_CTRL[2:0] == 3'b101) ? 16'h0001 :
               16'h0000;



   if (SPLIT_READ) begin : split_exec
      logic [35:0] l0_result, other_result;
   ALU #(.CPU_CONTROL_TABLE(1)) l0_alu(.CTRL(MC.ALU_CTRL), .L(SB), .R(db_l0), .w16(w16), .BCD(P[3]), .CI(P[0]), .VI(P[6]), .SI(P[7]), .CO(l0_result[35]), .VO(l0_result[34]), .SO(l0_result[33]), .ZO(l0_result[32]), .RES(l0_result[31:16]), .IntR(l0_result[15:0]));
   ALU #(.CPU_CONTROL_TABLE(1)) other_alu(.CTRL(MC.ALU_CTRL), .L(SB), .R(db_other), .w16(w16), .BCD(P[3]), .CI(P[0]), .VI(P[6]), .SI(P[7]), .CO(other_result[35]), .VO(other_result[34]), .SO(other_result[33]), .ZO(other_result[32]), .RES(other_result[31:16]), .IntR(other_result[15:0]));
      assign {CO,VO,SO,ZO,AluR,AluIntR} = DIN_USE_L0 ? l0_result : other_result;
   end else begin : single_exec
   ALU #(.CPU_CONTROL_TABLE(1)) ALU(.CTRL(MC.ALU_CTRL), .L(SB), .R(DB), .w16(w16), .BCD(P[3]), .CI(P[0]), .VI(P[6]), .SI(P[7]), .CO(CO), .VO(VO), .SO(SO), .ZO(ZO), .RES(AluR), .IntR(AluIntR));
   end

"""+text[end:]
    text=replace(text,'   mcode MCode(.CLK(CLK), .RST_N(RST_N), .EN(EN), .IR(NextIR), .STATE(NextState), .M(MC));',"""   wire [9:0] low_mode;
   mcode MCode(.LOW_MODE(low_mode),.CLK(CLK), .RST_N(RST_N), .EN(EN), .IR(NextIR), .STATE(NextState), .M(MC));""")
    text=replace(text,"   assign A_OUT = ADDR_BUS;","""   wire [5:0] pld_low = !EF ? SP[5:0] :
       (PLD_Addr0_Valid ? PLD_Low0[5:0]+6'd1 : SPW[5:0]+6'd1);
   wire [2:0] vector_select = IsResetInterrupt ? 3'b110 :
       IsABORTInterrupt ? 3'b100 : IsNMIInterrupt ? 3'b101 :
       IsIRQInterrupt ? 3'b111 : IsCOPInterrupt ? 3'b010 : {EF,2'b11};
   wire [5:0] quick_low =
       ({6{low_mode[0]}} & PC[5:0]) |
       ({6{low_mode[1]}} & AA[5:0]) | ({6{low_mode[2]}} & (AA[5:0]+6'd1)) |
       ({6{low_mode[3]}} & (AA[5:0]+6'd2)) | ({6{low_mode[4]}} & DX[5:0]) |
       ({6{low_mode[5]}} & (DX[5:0]+6'd1)) | ({6{low_mode[6]}} & (DX[5:0]+6'd2)) |
       ({6{low_mode[7]}} & SP[5:0]) | ({6{low_mode[8]}} & pld_low) |
       ({6{low_mode[9]}} & {1'b1,EF,vector_select,MC.ADDR_INC[0]});
   assign A_OUT = {ADDR_BUS[23:6],quick_low};
`ifdef VERILATOR
   always @(negedge CLK)
      if (RST_N && quick_low != ADDR_BUS[5:0])
         $fatal(1,"low address differs: IR=%h state=%d, %h vs %h",IR,STATE,quick_low,ADDR_BUS[5:0]);
`endif""")
    text=replace(text,'   mcode MCode(.LOW_MODE(low_mode),.CLK(CLK), .RST_N(RST_N), .EN(EN), .IR(NextIR), .STATE(NextState), .M(MC));',
                 '   mcode #(.FETCH_LANES(SPLIT_READ)) MCode(.FETCH(STATE==0),.FORCE_BRK(GotInterrupt),.USE_L0(DIN_USE_L0),.OP_L0(DIN_L0),.OP_OTHER(DIN_OTHER),.LOW_MODE(low_mode),.CLK(CLK), .RST_N(RST_N), .EN(EN), .IR(SPLIT_READ ? IR : NextIR), .STATE(NextState), .M(MC));')
    # PLD's two pull addresses follow the same full-width SP which LOAD_SP
    # increments on the preceding accepted cycles. At the end of the opcode
    # the core already restores the emulation stack page.
    start=text.index("         // Latch SP low at first PLD")
    end=text.index("         // Track PER/PEI",start)
    text=text[:start]+text[end:]
    start=text.index("                      // PLD reads:")
    end=text.index("                  end else if (IR == 8'h6B)",start)
    text=text[:start]+"                     ADDR_BUS = {8'h00, SP};\n"+text[end:]
    start=text.index("   wire [5:0] pld_low =")
    end=text.index("   wire [2:0] vector_select",start)
    text=text[:start]+text[end:]
    text=text.replace(" | ({6{low_mode[8]}} & pld_low)","")
    text="\n".join(line for line in text.split("\n") if "PLD_" not in line)
    # During opcode fetch, the public register view forwards the completed
    # result. Other microcycles consume values committed at the fetch edge.
    def stored_registers(line):
        code,sep,comment=line.partition("//")
        return re.sub(r"(?<!\.)\b(A|P|X|Y)\b",
                      lambda m:m[0].lower()+"_store",code)+sep+comment
    text="\n".join(stored_registers(line) for line in text.split("\n"))
    start=text.index("   logic [15:0] db_l0, db_other;")
    end=text.index("   assign MF =",start)
    text=text[:start]+"""   // Immediate ALU destinations use only internal registers or constant one.
   wire [15:0] internal_r = MC.BUS_CTRL[2:0]==2 ? SB :
       MC.BUS_CTRL[2:0]==3 ? D : MC.BUS_CTRL[2:0]==4 ? T :
       MC.BUS_CTRL[2:0]==5 ? 16'd1 : 16'd0;
   ALU #(.CPU_CONTROL_TABLE(1), .FETCH_WRITEBACK(SPLIT_READ)) ALU(.CTRL(MC.ALU_CTRL),.L(SB),
       .R(SPLIT_READ ? internal_r : DB),.w16(w16),.BCD(p_store[3]),.CI(p_store[0]),
       .VI(p_store[6]),.SI(p_store[7]),.CO(CO),.VO(VO),.SO(SO),.ZO(ZO),.RES(AluR),.IntR(AluIntR));
   wire memory_arith = SPLIT_READ && MC.LOAD_P==1 &&
       (MC.BUS_CTRL[2:1]==0) && MC.LOAD_AXY!=0;
   logic writeback;
   logic [2:0] wb_dest, wb_op;
   logic wb_bit;
   logic wb_wide, wb_add, wb_decimal, wb_carry, wb_hi, wb_hit;
   logic [15:0] wb_l;
   logic [7:0] wb_dr, wb_l0, wb_other;
   always @(posedge CLK or negedge RST_N)
      if (!RST_N) writeback<=0;
      else if (EN) writeback<=memory_arith && LAST_CYCLE;
   // Every arithmetic memory instruction that updates A/P retires directly
   // into the opcode-fetch microinstruction. Capture operands on that edge.
   always @(posedge CLK)
      if (EN && memory_arith && LAST_CYCLE) begin
         wb_dest<=MC.LOAD_AXY;
         wb_op<=MC.ALU_CTRL.secOp;
         wb_bit<=MC.ALU_CTRL.secOp==1 && MC.ALU_CTRL.fc;
         wb_wide<=w16;
         wb_add<=!MC.ALU_CTRL.secOp[2];
         wb_decimal<=p_store[3] && MC.ALU_CTRL.secOp[0];
         wb_carry<=p_store[0] || !MC.ALU_CTRL.secOp[0];
         wb_hi<=MC.BUS_CTRL[0];
         wb_l<=SB;
         wb_dr<=DR;
         wb_l0<=DIN_L0;
         wb_other<=DIN_OTHER;
         wb_hit<=DIN_USE_L0;
      end
   wire [7:0] wb_byte=wb_hit ? wb_l0 : wb_other;
   wire [15:0] wb_r=wb_hi ? {wb_byte,wb_dr} : {8'd0,wb_byte};
   logic [15:0] wb_sum;
   wire [15:0] wb_arith;
   wire wb_c,wb_v,wb_z;
   AddSubBCD writeback_alu(.A(wb_l),.B(wb_r),.CI(wb_carry),.ADD(wb_add),
       .BCD(wb_decimal),.w16(wb_wide),.S(wb_arith),.CO(wb_c),.VO(wb_v),.ZO(wb_z));
   always_comb case(wb_op)
      3'b000: wb_sum=wb_l | wb_r;
      3'b001: wb_sum=wb_l & wb_r;
      3'b010: wb_sum=wb_l ^ wb_r;
      3'b100: wb_sum=wb_r;
      default: wb_sum=wb_arith;
   endcase
   wire wb_arithmetic=wb_op==3 || wb_op==6 || wb_op==7;
   wire wb_negative=wb_bit ? (wb_wide ? wb_r[15] : wb_r[7]) : (wb_wide ? wb_sum[15] : wb_sum[7]);
   wire wb_overflow=wb_bit ? (wb_wide ? wb_r[14] : wb_r[6]) :
       ((wb_op==3 || wb_op==7) ? wb_v : p_store[6]);
   wire wb_zero=wb_arithmetic ? wb_z : ((wb_sum[7:0]==0) && (!wb_wide || wb_sum[15:8]==0));
   wire [15:0] A /*verilator public_flat*/ = writeback && wb_dest==5 ?
       (wb_wide ? wb_sum : {a_store[15:8],wb_sum[7:0]}) : a_store;
   wire [15:0] X /*verilator public_flat*/ = writeback && wb_dest==6 ?
       (wb_wide ? wb_sum : {8'd0,wb_sum[7:0]}) : x_store;
   wire [15:0] Y /*verilator public_flat*/ = writeback && wb_dest==7 ?
       (wb_wide ? wb_sum : {8'd0,wb_sum[7:0]}) : y_store;
   wire [8:0] P /*verilator public_flat*/ = writeback ?
       {p_store[8],wb_negative,wb_overflow,p_store[5:2],wb_zero,
       wb_arithmetic ? wb_c : p_store[0]} : p_store;
`ifdef VERILATOR
   always @(negedge CLK)
       if (RST_N && writeback && STATE!=0) $fatal(1,"arithmetic writeback outside opcode fetch");
`endif
"""+text[end:]
    text=replace(text,"            if (MC.LOAD_AXY == 3'b110)", "            if (writeback && wb_dest==5) a_store <= A;\n            if (writeback && wb_dest==6) x_store <= X;\n            if (writeback && wb_dest==7) y_store <= Y;\n            if (MC.LOAD_AXY == 3'b110 && !memory_arith)")
    text=replace(text,"if (MC.LOAD_AXY == 3'b101)", "if (MC.LOAD_AXY == 3'b101 && !memory_arith)")
    text=replace(text,"if (MC.LOAD_AXY == 3'b111)", "if (MC.LOAD_AXY == 3'b111 && !memory_arith)")
    text=replace(text,'                  p_store <= p_store;', '                  p_store <= P;')
    text=replace(text,'                        p_store[1:0] <= {ZO, CO};\n                        p_store[7:6] <= {SO, VO};', '                        if (!memory_arith) begin\n                           p_store[1:0] <= {ZO, CO};\n                           p_store[7:6] <= {SO, VO};\n                        end')
    text=replace(text,'p_store[1] <= ZO;', 'p_store[1] <= SPLIT_READ ? ((DB[7:0] & a_store[7:0])==0 && (!w16 || (DB[15:8] & a_store[15:8])==0)) : ZO;')
    text=replace(text,"wire [9:0] low_mode;", "wire [9:0] low_mode;\n   wire [3:0] bank_mode;")
    text=replace(text,".LOW_MODE(low_mode)",".BANK_MODE(bank_mode),.LOW_MODE(low_mode)")
    text=replace(text,"   assign A_OUT = {ADDR_BUS[23:6],quick_low};", """   // The microstore selects +0/+1/+2 only. Compute the addends beside
   // its decoded selects; direct-page emulation can wrap the low byte.
   wire [15:0] aa1=AA[15:0]+16'd1, aa2=AA[15:0]+16'd2;
   wire [15:0] dx1=DX+16'd1, dx2=DX+16'd2;
   wire dp_wrap=EF && bank_mode[3] && D[7:0]==0;
   wire [9:0] dx1_upper={dp_wrap ? DX[15:8] : dx1[15:8],dx1[7:6]};
   wire [9:0] dx2_upper={dp_wrap ? DX[15:8] : dx2[15:8],dx2[7:6]};
   wire aa_carry=(( &AA[15:0]) && low_mode[2]) || (( &AA[15:1]) && low_mode[3]);
   wire [7:0] cur_dbr=aa_carry ? DBR+8'd1 : DBR;
   wire [7:0] cur_ab=AA[16] ? (aa_carry ? AB+8'd2 : AB+8'd1) : (aa_carry ? AB+8'd1 : AB);
   wire [7:0] bank = ({8{bank_mode[0]}} & PBR) |
      ({8{bank_mode[1]}} & cur_dbr) | ({8{bank_mode[2]}} & cur_ab);
   logic [7:0] stack_page;
   always_comb begin
      if (!EF) stack_page=SP[15:8];
      else if (MC.ADDR_BUS[2] || IR==0 || IR==2) stack_page=1;
      else if (MC.OUT_BUS==0) begin
         case (IR)
            8'h2b: stack_page=SP[15:8];
            8'h6b: stack_page=(RTL_SeqActive ? RTL_PageCarry[RTL_Offset] : SPW[7:0]==8'hff) ? 2 : 1;
            8'hab: stack_page=SP[7:0]==0 ? 2 : 1;
            default: stack_page=SP[8] ? 2 : 1;
         endcase
      end else if (IR==8'h22 && MC.OUT_BUS==2) stack_page=(JSRL_WrapFF || SP[7:0]==8'hff) ? 0 : 1;
      else if (MC.OUT_BUS==4 || MC.BYTE_SEL[1]) stack_page=1;
      else stack_page=SP[7:0]==8'hff ? 0 : 1;
   end
   wire [9:0] word_addr=({10{low_mode[0]}} & PC[15:6]) |
       ({10{low_mode[1]}} & AA[15:6]) | ({10{low_mode[2]}} & aa1[15:6]) |
       ({10{low_mode[3]}} & aa2[15:6]) | ({10{low_mode[4]}} & DX[15:6]) |
       ({10{low_mode[5]}} & dx1_upper) | ({10{low_mode[6]}} & dx2_upper) |
       ({10{low_mode[7]}} & {stack_page,SP[7:6]}) | {10{low_mode[9]}};
   assign A_OUT={bank,word_addr,quick_low};""")
    text=replace(text,"quick_low != ADDR_BUS[5:0]", "A_OUT != ADDR_BUS")
    text=replace(text,"IR,STATE,quick_low,ADDR_BUS[5:0]","IR,STATE,A_OUT,ADDR_BUS")
    # In state one, the only VA=00 rows that finish the instruction have
    # state control 010. All 31 are implied instructions. Branch operand
    # fetches already assert VPA through VA, independent of page carry.
    text=replace(text,"if (LAST_CYCLE == 1'b1 & STATE == 1 & MC.VA == 2'b00)",
        "if (MC.STATE_CTRL == 3'b010 && STATE == 1 && MC.VA == 2'b00)")
    text=replace(text,"   assign RDY_OUT = EN;", """`ifdef VERILATOR
   always @(negedge CLK)
      if (RST_N && STATE == 1 && MC.VA == 0 &&
          LAST_CYCLE != (MC.STATE_CTRL == 3'b010))
         $fatal(1,"interrupt bus classification differs at opcode %h",IR);
`endif
   assign RDY_OUT = EN;""")
    return normalize(text)

def generate_addsub_bcd() -> str:
    text = upstream("rtl/65C816/AddSubBCD.sv")
    text = replace(text, "module AddSubBCD", NOTICE + "module AddSubBCD")
    text=replace(text,"   output        VO","   output        ZO,\n   output        VO")
    start = text.index("   wire          VO0;")
    return normalize(text[:start] + """   wire [15:0] operand = B ^ {16{~ADD}};
   wire [3:0] generate_carry, propagate_carry, decimal_carry, decimal_equal;
   wire [4:0] carry;
   wire [3:0] overflow, digit_zero;
   assign carry[0] = CI;
   genvar digit;
   for (digit=0; digit<4; digit=digit+1) begin : digits
      wire [3:0] a = A[digit*4+:4];
      wire [3:0] b = B[digit*4+:4];
      wire [3:0] z = operand[digit*4+:4];
      // Four-input pair comparisons generate the decimal carry in parallel
      // for each digit, including invalid packed BCD inputs.
      wire [2:0] high_pair = {1'b0,a[3:2]} + {1'b0,b[3:2]};
      wire [2:0] low_pair  = {1'b0,a[1:0]} + {1'b0,b[1:0]};
      assign decimal_carry[digit] = (high_pair >= 3) ||
          (high_pair == 2 && low_pair >= 2) || (high_pair == 1 && low_pair >= 6);
      assign decimal_equal[digit] = (high_pair == 2 && low_pair == 1) ||
          (high_pair == 1 && low_pair == 5);
      assign generate_carry[digit] = (BCD && ADD) ? decimal_carry[digit] : (a > ~z);
      assign propagate_carry[digit] = (BCD && ADD) ? decimal_equal[digit] : (&(a ^ z));
      // Correct both local sums while the preceding digits resolve carry.
      wire [3:0] sum0 = a + z;
      wire [3:0] sum1 = a + z + 4'd1;
      wire correction0 = BCD && (generate_carry[digit] == ADD);
      wire correction1 = BCD && ((generate_carry[digit] || propagate_carry[digit]) == ADD);
      wire [3:0] bias = ADD ? 4'd6 : 4'd10;
      (* keep="true" *) wire [3:0] result0 = correction0 ? sum0 + bias : sum0;
      (* keep="true" *) wire [3:0] result1 = correction1 ? sum1 + bias : sum1;
      assign S[digit*4+:4] = carry[digit] ? result1 : result0;
      wire [3:0] sum = carry[digit] ? sum1 : sum0;
      // With the incoming carry fixed, a binary zero digit has one
      // matching B. A decimal addition is zero at sums 0, 10 or 26.
      // Decimal subtraction is zero at raw sums 6 or 16 (A+~B+C).
      wire zero_c0_add = BCD ? ((a==0 && b==0) || b==(4'd10-a)) : (b==(4'd0-a));
      wire zero_c1_add = BCD ? (b==(4'd9-a)) : (b==~a);
      wire zero_c0_sub = BCD ? ((a!=0 && b==(a-4'd1)) || (a<=6 && b==(a+4'd9)))
                             : (b==(a-4'd1));
      wire zero_c1_sub = (b==a) || (BCD && a<=5 && b==(a+4'd10));
      wire zero_c0 = ADD ? zero_c0_add : zero_c0_sub;
      wire zero_c1 = ADD ? zero_c1_add : zero_c1_sub;
      assign digit_zero[digit] = carry[digit] ? zero_c1 : zero_c0;
      assign overflow[digit] = ~(a[3] ^ z[3]) & (a[3] ^ sum[3]);
   end
   // Group and digit carries do not depend on any digit's corrected sum.
   assign carry[1] = generate_carry[0] | (propagate_carry[0] & CI);
   assign carry[2] = generate_carry[1] | (propagate_carry[1] & generate_carry[0]) |
                     ((&propagate_carry[1:0]) & CI);
   assign carry[3] = generate_carry[2] | (propagate_carry[2] & carry[2]);
   assign carry[4] = generate_carry[3] | (propagate_carry[3] & generate_carry[2]) |
                     ((&propagate_carry[3:2]) & carry[2]);
   assign CO = w16 ? carry[4] : carry[2];
   assign ZO = (&digit_zero[1:0]) && (!w16 || (&digit_zero[3:2]));
   assign VO = w16 ? overflow[3] : overflow[1];
endmodule
""")


def generate_alu() -> str:
    text = upstream("rtl/65C816/ALU.sv")
    text = replace(text, "module ALU", NOTICE + "module ALU #(parameter CPU_CONTROL_TABLE=0, FETCH_WRITEBACK=0)")
    text = replace(text, "  logic                AddVO;", "  logic                AddVO, AddZO;")
    text = replace(text, "     .VO   (AddVO)", "     .ZO   (AddZO),\n     .VO   (AddVO)")
    text=replace(text,"     .B    (R),","     .B    (FETCH_WRITEBACK ? 16'd1 : R),")
    start = text.index("  assign ZO =")
    end = text.index("  assign RES =", start)
    return normalize(text[:start] + """  // Generate flags beside the result mux. The fixed ALU control table uses
  // an unmodified R for all arithmetic and logic instructions. Only the
  // pass-through operation selects the shifter or incrementer.
  wire zero8 = (R[7:0] == 8'h00);
  wire upper_zero = (R[15:8] == 8'h00);
  logic unary_zero;
  always_comb begin
    case (CTRL.fstOp)
      3'b000, 3'b001: unary_zero =
          ((w16 ? R[14:0] : {8'h00,R[6:0]}) == 15'b0) && (!CTRL.fstOp[0] || !CI);
      3'b010, 3'b011: unary_zero =
          ((w16 ? R[15:1] : {8'h00,R[7:1]}) == 15'b0) && (!CTRL.fstOp[0] || !CI);
      3'b100: unary_zero = zero8 && (!w16 || upper_zero);
      3'b101: unary_zero = upper_zero && (!w16 || zero8);
      3'b110: unary_zero = R[7:0] == 8'h01 && (!w16 || upper_zero);
      3'b111: unary_zero = (&R[7:0]) && (!w16 || (&R[15:8]));
    endcase
    case (CTRL.secOp)
      3'b000: ZO = ((L[7:0] | R[7:0]) == 0) && (!w16 || ((L[15:8] | R[15:8]) == 0));
      3'b001, 3'b101: ZO = ((L[7:0] & R[7:0]) == 0) && (!w16 || ((L[15:8] & R[15:8]) == 0));
      3'b010: ZO = (L[7:0] == R[7:0]) && (!w16 || (L[15:8] == R[15:8]));
      3'b100: ZO = unary_zero;
      default: ZO = AddZO;
    endcase
    // Standalone ALU callers can combine an arbitrary first and second
    // operation. CPU microcode only transforms R for the pass operation.
    if (!CPU_CONTROL_TABLE && CTRL.fstOp!=3'b100 && CTRL.secOp!=3'b100)
      ZO = CTRL.secOp==3'b101 ? ZR : (w16 ? Result16==0 : Result8==0);
  end

""" + text[end:])


def generate_mcode() -> str:
    text=upstream("rtl/65C816/mcode.sv")
    text=replace(text,"module mcode\n",NOTICE+"// Registered LUT decode retains the original one-edge microcode\n// timing; only its small default-word selector has asynchronous reset.\nmodule mcode\n")
    text=replace(text,"localparam logic [52:0] M_TAB[0:2047]",'(* rom_style="distributed" *) logic [52:0] M_TAB[0:2047]')
    start=text.index("   always @(posedge CLK or negedge RST_N)")
    end=text.index("\n   assign M =",start)
    original=text[start:end]
    default=re.search(r"MI <= (\{[^;]+\});",original).group(1)
    port=f"""   localparam logic [52:0] DEFAULT_WORD={default};
   logic [52:0] rom_word;
   logic use_default;
   wire [3:0] state_minus_one=STATE-4'd1;
   always @(posedge CLK) if (EN)
      rom_word <= M_TAB[{{IR,state_minus_one[2:0]}}];
   always @(posedge CLK or negedge RST_N) begin
      if (!RST_N) use_default <= 1'b1;
      else if (EN) use_default <= (STATE==4'b0000);
   end
   assign MI=use_default ? DEFAULT_WORD : rom_word;
"""
    text=replace(text,original,port)
    text=replace(text,"   output MCode_r   M","   output logic [9:0] LOW_MODE,\n   output MCode_r   M")
    start=text.index("   always @(posedge CLK) if (EN)")
    text=text[:start]+"""   // Address sources for A[5:0], predecoded at the same clock edge as M.
   // The two stack modes always use zero increment in the pinned ROM. The
   // only emulation stack operation with a different low byte is PLD.
   function automatic logic [9:0] low_mode(input MicroInst_r op, input [7:0] opcode);
      case (op.addrBus)
         4'h0: low_mode=10'b1;
         4'h1,4'h2,4'h5,4'h6: low_mode=10'd2 << op.addrInc;
         4'h3,4'h7: low_mode=10'd16 << op.addrInc;
         4'h8: low_mode=10'd128;
         4'hc: low_mode=10'd128;
         4'hf: low_mode=10'd512;
         default: low_mode=0;
      endcase
   endfunction
   always @(posedge CLK or negedge RST_N) begin
      if (!RST_N) LOW_MODE <= 10'd1;
      else if (EN) LOW_MODE <= STATE==0 ? 10'd1 : low_mode(M_TAB[{IR,state_minus_one[2:0]}],IR);
   end
"""+text[start:]
    text=replace(text,"module mcode\n","module mcode #(parameter FETCH_LANES=0)\n")
    text=replace(text,"   input [7:0] IR,", """   input FETCH=0, FORCE_BRK=0, USE_L0=0,
   input [7:0] OP_L0=0, OP_OTHER=0,
   input [7:0] IR,""")
    text=replace(text,"LOW_MODE <= STATE==0 ?", "LOW_MODE <= STATE==0 || (FETCH_LANES && FETCH) ?")
    start=text.index("   always @(posedge CLK) if (EN)")
    end=text.index("   always @(posedge CLK or negedge RST_N)",start)
    text=text[:start]+"""   if (FETCH_LANES) begin
      always @(posedge CLK) if (EN) begin
         if (FETCH)
            rom_word <= FORCE_BRK ? M_TAB[0] :
                        USE_L0 ? M_TAB[{OP_L0,3'b000}] : M_TAB[{OP_OTHER,3'b000}];
         else
            rom_word <= M_TAB[{IR,state_minus_one[2:0]}];
      end
   end else begin
      always @(posedge CLK) if (EN) rom_word <= M_TAB[{IR,state_minus_one[2:0]}];
   end
"""+text[end:]
    text=replace(text,"output logic [9:0] LOW_MODE,", "output logic [3:0] BANK_MODE, STAGED_BANK,\n   output logic [9:0] LOW_MODE,")
    start=text.index("   always @(posedge CLK or negedge RST_N) begin\n      if (!RST_N) LOW_MODE")
    text=text[:start]+"""   function automatic logic [3:0] bank_mode(input MicroInst_r op);
      return {op.addrBus==7,op.addrBus==5,op.addrBus==1,op.addrBus==0 || op.addrBus==2};
   endfunction
   // Combine the bank and offset selects in the microstore. The live
   // address mux needs only PBR, DBR, AB or the staged result. Direct
   // page and bank-zero addresses have no bank source asserted.
   function automatic logic [3:0] staged_bank(input MicroInst_r op);
      logic [9:0] mode;
      logic [3:0] banks;
      mode=low_mode(op,0);
      banks=bank_mode(op);
      return mode[0] || mode[1] || mode[4] ? {1'b0,banks[2:0]} : 4'b1000;
   endfunction
   always @(posedge CLK or negedge RST_N) begin
      if (!RST_N) STAGED_BANK<=1;
      else if(EN) STAGED_BANK <= STATE==0 || (FETCH_LANES && FETCH) ? 4'd1 : staged_bank(M_TAB[{IR,state_minus_one[2:0]}]);
   end
   always @(posedge CLK or negedge RST_N) begin
      if (!RST_N) BANK_MODE<=1;
      else if(EN) BANK_MODE <= STATE==0 || (FETCH_LANES && FETCH) ? 4'd1 : bank_mode(M_TAB[{IR,state_minus_one[2:0]}]);
   end
"""+text[start:]
    return normalize(text)

def generate_scc() -> str:
    text = upstream("rtl/scc8530.v")
    text = replace(text, "module scc\n", NOTICE +
                   "// From MiSTer IIgs: WR0 pointer zero (6f745a8) and synchronous WR9 decodes (538ce67).\n"
                   "module scc\n")
    # A WR0 command with pointer zero leaves the next access at WR0/RR0.
    for channel in ("a", "b"):
        text = replace(text, f"scc_state_{channel} <= 1;  // Transition to REGISTER state",
                       f"scc_state_{channel} <= (wdata[2:0] != 3'd0) || (wdata[5:3] == 3'b001);")
        text = replace(text, f"always@(posedge clk or posedge reset or posedge reset_{channel}) begin",
                       "always@(posedge clk) begin")
    text = replace(text, " state=READY->REGISTER", " state=READY", count=2)
    # WR9 bus decodes can pulse as the pointer and chip select change.
    text = replace(text, "always@(posedge clk or posedge reset) begin",
                   "always@(posedge clk) begin", count=11)
    return normalize(text)


def generate_uart(name: str) -> str:
    # The upstream file deliberately declares `default_nettype none but
    # leaves it enabled into subsequent translation units in Vivado. Restore
    # the default at this module boundary, without relaxing the UART itself.
    text=upstream("rtl/uart/"+name+".v")
    return normalize(NOTICE+text+"\n`default_nettype wire\n")

def add_cpu_peek_iigs(text: str) -> str:
    block=re.search(r'  mmu #\(\.RAMSIZE\(RAMSIZE\)\) mmu_inst \(.*?\n  \);',text,re.S).group()
    peek=block.replace('mmu_inst','cpu_peek_mmu').replace('.bank_log(bank_bef)','.bank_log(cpu_addr[23:16])').replace('.addr_log(addr_bef)','.addr_log(cpu_addr[15:0])').replace('.we(we)','.we(~cpu_we_n)')
    peek_outputs = {"IO": "cpu_peek_io", "rom1_ce": "cpu_peek_rom[0]",
                    "rom2_ce": "cpu_peek_rom[1]", "romc_ce": "cpu_peek_rom[2]",
                    "romd_ce": "cpu_peek_rom[3]", "slot_internalrom_ce": "cpu_peek_rom[4]"}
    output=False
    lines=[]
    for line in peek.splitlines():
        if '.addr_bus(' in line:output=True
        if output:line=re.sub(r'\.(\w+)\([^)]*\)',lambda m:'.'+m[1]+'('+peek_outputs.get(m[1], '')+')',line)
        lines.append(line)
    peek='\n'.join(lines)
    text=replace(text,block,block+'\n\n  // The primary CPU read overlay never decodes the HDD DMA bus.\n  wire cpu_peek_io;\n  wire [4:0] cpu_peek_rom;\n  generate if (EXTERNAL_CPU) begin : g_cpu_peek\n'+peek+'\n  end else begin : g_cpu_peek_legacy\n    assign cpu_peek_io=IO;\n    assign cpu_peek_rom=0;\n  end endgenerate')
    text=replace(text,'wire [7:0] zip_rdata;','wire [7:0] zip_rdata;\nwire [7:0] zip_peek_data;')
    text=replace(text,'    .rd_data(zip_rdata),','    .rd_data(zip_rdata),\n    .peek_addr(cpu_addr[2:0]),\n    .peek_data(zip_peek_data),')
    text=replace(text,"assign cpu_local_read = IO && !we && zip_unlocked && (addr_bef[7:3]==5'b01011);", """// C058-C05F never goes through the external slot I/O selector.
assign cpu_local_read = EXTERNAL_CPU ? (cpu_iolc_bank && cpu_we_n && zip_unlocked && cpu_addr[15:3]==13'h180b) :
    (IO && !we && zip_unlocked && (addr_bef[7:3]==5'b01011));""")
    return replace(text,'assign cpu_local_data = zip_rdata;','assign cpu_local_data = EXTERNAL_CPU ? zip_peek_data : zip_rdata;')

def add_cpu_peek_zipgs(text: str) -> str:
    text=replace(text,'    output reg  [7:0] rd_data,','    output reg  [7:0] rd_data,\n    input  wire [2:0] peek_addr,\n    output wire [7:0] peek_data,')
    a=text.index('  always_comb begin\n    case (rd_addr)');b=text.index('\n  end',a)+len('\n  end')
    old=text[a:b]
    new=old.replace('  always_comb begin\n    case (rd_addr)','  function automatic [7:0] read_register(input [2:0] selector);\n    case (selector)').replace('rd_data =','read_register =').replace('\n  end','\n  endfunction')
    new+='\n  always_comb rd_data = read_register(rd_addr);\n  assign peek_data = read_register(peek_addr);'
    return text[:a]+new+text[b:]


def generate_flux_drive() -> str:
    text = upstream("rtl/flux_drive.v")
    text = replace(text, "module flux_drive (\n", NOTICE + "module flux_drive (\n")
    # Fractions remain below 1000; their sum with a step needs eleven bits.
    text = replace(text, "task automatic load_bit_timers;\n        reg [9:0] tmp;",
                   "task automatic load_bit_timers;\n        reg [10:0] tmp;")
    text = replace(text, "if ({1'b0, head_phase} < max_phase)",
                   "if ({1'b0, head_phase} + 10'd4 <= max_phase)")
    text = replace(text, "// 1=stepping in progress", "// 1=step command acknowledgement active")
    text = replace(text, """    // Disk stepping status used by STAT35 ($04).
    // Apple docs: step one track takes ~12ms; bit is 0 while stepping, 1 when idle.
    localparam [17:0] STEP_BUSY_CYCLES = 18'd168000; // ~12ms at 14MHz
    reg [17:0] step_busy_cnt;
    wire      step_busy = (step_busy_cnt != 18'd0);""",
                   """    // STAT35 ($04) acknowledges a step with a short active-low pulse.
    // Model about 28 us for the IWMTest polling window, independently of
    // the mechanical track-zero sensor settling time.
    localparam [8:0] STEP_BUSY_CYCLES = 9'd400;
    reg [8:0] step_busy_cnt;
    wire      step_busy = (step_busy_cnt != 9'd0);""")
    text = replace(text, "            // Apple docs: \"bit is 0 while stepping, 1 when idle.\"\n", "")
    text = replace(text, "// /STEP: 0=stepping, 1=idle", "// /STEP: 0=acknowledging, 1=idle")
    text = replace(text, "// Indicate head is stepping; ROM polls STAT35 $04 until it returns high.",
                   "// Acknowledge the step command, including at an end stop.")
    text = replace(text, "    output wire        AT_TRACK0_OUT,        // head at track 0\n",
                   "    output wire        AT_TRACK0_OUT,        // head at track 0\n"
                   "    output wire        TACH_N_OUT,           // Sony /TACH, high when stopped\n")
    text = replace(text, "    wire       at_track0 = (head_phase[8:2] == 7'd0);", """    // Apple 669-0452-A: 60 pulses per revolution at 394, 429, 472,
    // 525, and 590 RPM in the five 16-cylinder zones. Each half period
    // is 14,318,180 / (2 * RPM) virtual native ticks, rounded to nearest.
    // Keep spindle sense independent of head selection and track-buffer data.
    reg [14:0] tach_half_period;
    always @(*) begin
        case (head_phase[8:6])
            3'd0: tach_half_period = 15'd18170;
            3'd1: tach_half_period = 15'd16688;
            3'd2: tach_half_period = 15'd15168;
            3'd3: tach_half_period = 15'd13636;
            default: tach_half_period = 15'd12134;
        endcase
    end
    reg [14:0] tach_ticks;
    reg tach_n;
    wire tach_running = IS_35_INCH && DISK_MOUNTED && motor_spinning;
    always @(posedge CLK_14M or posedge RESET) begin
        if (RESET) begin
            tach_ticks <= 15'd0;
            tach_n <= 1'b1;
        end else begin
            if (!tach_running) begin
                tach_ticks <= 15'd0;
                tach_n <= 1'b1;
            end else if (tach_ticks == 15'd0) begin
                tach_ticks <= tach_half_period - 15'd1;
                tach_n <= ~tach_n;
            end else begin
                tach_ticks <= tach_ticks - 15'd1;
            end
        end
    end
    assign TACH_N_OUT = tach_running ? tach_n : 1'b1;

    wire       at_track0 = (head_phase[8:2] == 7'd0);""")
    text = replace(text, "    wire       at_track0 = (head_phase[8:2] == 7'd0);",
                   """    // Apple 3.5 Drive Service Source gives a 6 ms maximum track-to-track
    // seek. Delay the home sensor on arrival without delaying track loading.
    localparam [16:0] TRACK0_SETTLE_CYCLES = 17'd85909;
    reg [16:0] track0_settle_cnt;
    wire       at_track0 = (head_phase[8:2] == 7'd0) && (track0_settle_cnt == 17'd0);""")
    start = text.index('    // Motor state\n')
    end = text.index('    // Head position', start)
    text = text[:start] + """    // Motor state
    reg         motor_spinning;         // Physical motor rotation state
    reg [18:0]  sony_spindown_counter;  // 3.5" spindle coast-down timer

    // Model the Sony speed-lock delays expected by IWMTest on a stock IIgs.
    // A stopped spindle takes about 196 ms to lock. Restarting during the
    // short coast takes about 84 ms. Use fixed 28-tick units so neither delay
    // depends on the track encoding, side, or whether track data is loaded.
    parameter [17:0] SPINUP_BIT_COUNT = 18'd100000;
    localparam [17:0] SONY_WARM_SPINUP_BITS = 18'd43000;
    reg         prev_sony_motor_on;
    reg [17:0]  spinup_bits_left;
    reg         drive_ready;
    reg [5:0]   spinup_timer;
    reg         sony_warm_relock;
    wire        sony_restart_warm = (sony_spindown_counter != 19'd0) && (drive_ready || sony_warm_relock);

""" + text[end:]
    start = text.index('    reg         sony_motor_on;\n')
    end = text.index('\n    // Disk change latch', start)
    text = text[:start] + """    reg         sony_motor_on;
    wire        sony_selected = IS_35_INCH && SEL35 && (DRIVE_SELECT == DRIVE_SLOT);
    reg         prev_sony_selected;
""" + text[end:]
    start = text.index("            sony_motor_on <= 1'b0;")
    end = text.index('            // Track disk removal/insertion', start)
    text = text[:start] + """            sony_motor_on <= 1'b0;         // Default: motor off
            prev_sony_selected <= 1'b0;
            EJECT_REQ <= 1'b0;
            disk_switched <= 1'b1;  // Normal at reset; mount/unmount edge detection (below) handles real changes
            prev_disk_mounted <= 1'b0;
            first_mount_done <= 1'b0;
            step_busy_cnt <= 9'd0;
            track0_settle_cnt <= 17'd0;
        end else begin
            EJECT_REQ <= 1'b0;

            if (step_busy_cnt != 9'd0)
                step_busy_cnt <= step_busy_cnt - 9'd1;
            if (track0_settle_cnt != 17'd0)
                track0_settle_cnt <= track0_settle_cnt - 17'd1;

            prev_sony_selected <= sony_selected;

""" + text[end:]
    start = text.index('            prev_lstrb <= lstrb;\n')
    end = text.index('            if (motor_spinning) begin  // Only step', start)
    text = text[:start] + """            prev_lstrb <= lstrb;

            // Redirecting an enabled drive clears the previous Sony motor command.
            // A plain IWM disable preserves it across ROM command boundaries.
            if (SW_MOTOR_ON && prev_sony_selected && !sony_selected)
                sony_motor_on <= 1'b0;

""" + text[end:]
    start = text.index('    // Motor State Machine\n')
    end = text.index('    // Disk Rotation and Flux Generation\n', start)
    text = text[:start] + """    // Motor State Machine
    //=========================================================================
    // iwm_woz handles Disk II inertia. Sony spindle coast and ready timing
    // follow the Sony motor command, independently of IWM enable and SEL35.

    always @(posedge CLK_14M or posedge RESET) begin
        if (RESET) begin
            motor_spinning <= 1'b0;
            sony_spindown_counter <= 19'd0;
            prev_sony_motor_on <= 1'b0;
            spinup_bits_left <= 18'd0;
            drive_ready <= 1'b0;
            spinup_timer <= BIT_CELL_35;
            sony_warm_relock <= 1'b0;
        end else begin
            prev_sony_motor_on <= sony_motor_on;

            if (IS_35_INCH) begin
                // 3.5" Sony drives: motor_spinning controls flux generation
                // IIgs ROM controls motor via the 0x8/0x9 LSTRB command.
                // Note: SEL35 (DISK35[6]) is a selection/control line used by the ROM at
                // command boundaries. The physical spindle keeps rotating based on the
                // Sony motor command; do not gate rotation on SEL35 or we will "freeze"
                // angular position during deselect windows and break subsequent prologue scans.
                if (!DISK_MOUNTED) begin
                    motor_spinning <= 1'b0;
                    sony_spindown_counter <= 19'd0;
                end else if (sony_motor_on) begin
                    motor_spinning <= 1'b1;
                    sony_spindown_counter <= SONY_SPINDOWN_CYCLES;
                end else if (sony_spindown_counter != 19'd0) begin
                    motor_spinning <= 1'b1;
                    sony_spindown_counter <= sony_spindown_counter - 19'd1;
                end else begin
                    motor_spinning <= 1'b0;
                end
`ifdef DEBUG_VERBOSE
                if (((DISK_MOUNTED && (sony_motor_on || (sony_spindown_counter != 19'd0))) ? 1'b1 : 1'b0) != motor_spinning) begin
                    $display("FLUX_DRIVE[%0d]: motor_spinning %0d -> %0d (sony_motor_on=%0d DISK_MOUNTED=%0d spindown=%0d)",
                             DRIVE_ID, motor_spinning,
                             ((DISK_MOUNTED && (sony_motor_on || (sony_spindown_counter != 19'd0))) ? 1'b1 : 1'b0),
                             sony_motor_on, DISK_MOUNTED, sony_spindown_counter);
                end
`endif
            end else begin
                // 5.25" drives: controlled by IWM enable line + inertia (handled in iwm_woz)
                motor_spinning <= MOTOR_ON;
            end

            if (!IS_35_INCH) begin
                // Disk II has no /READY line. MOTOR_ON already includes inertia.
                drive_ready <= motor_spinning && DISK_MOUNTED;
            end else if (!DISK_MOUNTED || (!sony_motor_on && !motor_spinning)) begin
                drive_ready <= 1'b0;
                spinup_bits_left <= 18'd0;
                sony_warm_relock <= 1'b0;
            end else if (sony_motor_on) begin
                if (!prev_sony_motor_on || !motor_spinning) begin
                    // Reacquire speed lock on a new command, even if the
                    // spindle is still rotating at speed during coast.
                    sony_warm_relock <= sony_restart_warm;
                    spinup_bits_left <= sony_restart_warm ? SONY_WARM_SPINUP_BITS : SPINUP_BIT_COUNT;
                    spinup_timer <= BIT_CELL_35;
                    drive_ready <= 1'b0;
                end else if (!drive_ready) begin
                    if (spinup_timer == 6'd1) begin
                        spinup_timer <= BIT_CELL_35;
                        if (spinup_bits_left <= 18'd1) begin
                            drive_ready <= 1'b1;
                        end else begin
                            spinup_bits_left <= spinup_bits_left - 18'd1;
                        end
                    end else begin
                        spinup_timer <= spinup_timer - 6'd1;
                    end
                end
            end
            // If already locked, keep data available during spindle coast.
        end
    end

    //=========================================================================
""" + text[end:]
    text = replace(text, '    assign DRIVE_READY = drive_ready;           // Ready after 2 rotation spinup',
                   '    assign DRIVE_READY = drive_ready;')
    text = replace(text, '    wire        drive_ready_rising = drive_ready && !prev_drive_ready && (TRACK_BIT_COUNT > 0);',
                   '    wire        drive_ready_rising = drive_ready && !prev_drive_ready && !sony_warm_relock && (TRACK_BIT_COUNT > 0);')
    text = replace(text, """                                if (head_phase >= 9'd4)
                                    head_phase <= head_phase - 9'd4;
                                else
                                    head_phase <= 9'd0;""",
                   """                                if (head_phase >= 9'd4) begin
                                    head_phase <= head_phase - 9'd4;
                                    if (head_phase == 9'd4)
                                        track0_settle_cnt <= TRACK0_SETTLE_CYCLES;
                                end else begin
                                    head_phase <= 9'd0;
                                end""")
    start = text.index('            // Reset bit_position when drive becomes ready')
    end = text.index("                bit_position <= 17'd0;", start)
    text = text[:start] + """            // Reset bit_position after cold spinup. Warm speed relock keeps
            // the angular position of the spindle that continued rotating.
            // This ensures the decoder starts at a known position when the state machine activates.
            // Without this reset, bit_position accumulates during spinup (~170000 bits) and the
            // decoder starts mid-track, never seeing the D5 AA prologue markers at the track start.
            //
            // NOTE: For FPGA BRAM with 1-cycle read latency, we start bit_timer at bit_cell_cycles-1
            // instead of bit_cell_cycles. This gives BRAM one cycle to load the initial byte before
            // the first flux check (which happens when bit_timer == bit_cell_cycles).
            //
            // MOTOR RESTART HANDLING:
            // When motor_spinning restarts (0→1) while drive_ready is ALREADY true (common with
            // 3.5" drives during GS/OS loading due to SEL35 toggling), we need to wait for
            // fresh BRAM data. The first flux check after restart would otherwise use stale data.
            if (drive_ready_rising) begin
""" + text[end:]
    text = replace(text, "4'hE: sense_35 = ~drive_ready;              // Treat as /READY as well (safe)",
                   "4'hE: sense_35 = TACH_N_OUT;                // /TACH: spindle-speed pulses")
    return normalize(text)


def generate_iwm_flux() -> str:
    text = upstream("rtl/iwm_flux.v")
    text = replace(text, "module iwm_flux (\n", NOTICE + "module iwm_flux (\n")
    for task in ("load_full_window", "load_half_window"):
        text = replace(text, "task automatic " + task + ";\n        reg [9:0] tmp;",
                       "task automatic " + task + ";\n        reg [10:0] tmp;")
    # Debug logging must not enable the functional unread-byte countdown.
    text = replace(text, "flux_edge_log_count <= flux_edge_log_count + 1'd1;\n            end\n\n            // Latch mode hold counter",
                   "flux_edge_log_count <= flux_edge_log_count + 1'd1;\n            end\n`endif\n\n            // Latch mode hold counter")
    text = replace(text, "\n            end\n`endif\n\n            // Latch flux edges that arrive in EDGE_1",
                   "\n            end\n\n            // Latch flux edges that arrive in EDGE_1")
    text = replace(text, "    wire       write_accepts_immediately =",
                   "    wire       restart_after_underrun = !IS_35_INCH || !is_async;\n"
                   "    wire       write_accepts_immediately =")
    text = replace(text, "(rw_state == SW_UNDERRUN));",
                   "((rw_state == SW_UNDERRUN) && restart_after_underrun));")
    text = replace(text, "end else if (write_byte_available) begin\n"
                   "                            // CPU wrote new data while in underrun",
                   "end else if (write_byte_available && restart_after_underrun) begin\n"
                   "                            // CPU wrote new data while in underrun")
    text = replace(text, "                                         debug_cycle, current_write_data, current_write_gen);\n"
                   "                            end\n`endif\n                        end else begin\n",
                   "                                         debug_cycle, current_write_data, current_write_gen);\n"
                   "                            end\n`endif\n                        end else begin\n"
                   "                            // In Sony async mode underrun stops the shifter until Q7 is\n"
                   "                            // cleared. A data write can fill the latch but cannot restart it.\n")
    return normalize(text)


def generate_iwm_woz() -> str:
    text = upstream("rtl/iwm_woz.v")
    text = replace(text, "module iwm_woz (\n", NOTICE + "module iwm_woz (\n")
    # A real IWM latches the mode register on a write to any odd address
    # while Q6=Q7=1 and the chip is idle, not only at $C0EF. The GS/OS 5.25"
    # driver stores mode $04 through $C0ED to make motor-off immediate; the
    # dropped write left the one-second motor-off timer running three times.
    # The motor-on access ($C0E9) is excluded: MAME turns the motor on first,
    # so that write is a data/motor access and leaves the mode unchanged.
    text = replace(text, "    wire is_mode_write_access = cpu_access_edge && cpu_wr && !iwm_active &&\n"
                   "                                (A[3:0] == 4'hF) && write_mode_q6 && write_mode_q7;",
                   "    wire is_mode_write_access = cpu_access_edge && cpu_wr && !iwm_active &&\n"
                   "                                A[0] && write_mode_q6 && write_mode_q7 &&\n"
                   "                                !(A[3:1] == 3'b100 && A[0]);")
    text = replace(text, "            if (cpu_access_edge && bus_wr && !iwm_active && (bus_addr == 4'hF)) begin",
                   "            if (cpu_access_edge && bus_wr && !iwm_active && bus_addr[0] && immediate_q6 && immediate_q7 &&\n"
                   "                !(bus_addr[3:1] == 3'b100 && bus_addr[0])) begin")
    # The immediate mode view feeds the drives and the status register on
    # the write tick itself; it must agree with the mode-register decode.
    text = replace(text, "    wire mode_write_active = bus_wr && !iwm_active && immediate_q7 && immediate_q6 && bus_addr[0];",
                   "    wire mode_write_active = bus_wr && !iwm_active && immediate_q7 && immediate_q6 && bus_addr[0] &&\n"
                   "                             !(bus_addr[3:1] == 3'b100);")
    text = replace(text, "            4'h8: drive35_computed_sense",
                   "            4'h5, 4'h7, 4'hD, 4'hF:\n"
                   "                  drive35_computed_sense = smartport_mode_sense;  // DD GCR drive present\n"
                   "            4'h6: drive35_computed_sense = smartport_mode_sense || (DISK_READY[2] && !WOZ_TRACK3_WP);\n"
                   "            4'h8: drive35_computed_sense")
    text = replace(text, "            4'h8: drive35_2_computed_sense",
                   "            4'h5, 4'h6, 4'h7, 4'hD, 4'hF:\n"
                   "                  drive35_2_computed_sense = smartport_mode_sense; // DD GCR drive with no writable media\n"
                   "            4'h8: drive35_2_computed_sense")
    for drive in ("drive35", "drive35_2"):
        text = replace(text, f"    wire        {drive}_at_track0;\n",
                       f"    wire        {drive}_at_track0;\n    wire        {drive}_tach_n;\n")
        text = replace(text, f"        .AT_TRACK0_OUT({drive}_at_track0),\n",
                       f"        .AT_TRACK0_OUT({drive}_at_track0),\n        .TACH_N_OUT({drive}_tach_n),\n")
        text = replace(text, f"4'hE: {drive}_computed_sense = smartport_mode_sense ? 1'b1 : ~{drive}_ready;",
                       f"4'hE: {drive}_computed_sense = smartport_mode_sense || {drive}_tach_n;")
    text = replace(text, "        .AT_TRACK0_OUT(),\n",
                   "        .AT_TRACK0_OUT(),\n        .TACH_N_OUT(),\n")
    start = text.index('    // MAME delays motor-off')
    end = text.index('    reg        iwm_active;', start)
    text = text[:start] + """    // The IWM motor-off timer uses FCLK (half the controller clock).
    // LATCH mode selects the short interval measured on the Rev B IWM.
    localparam [23:0] IWM_DELAY_CYCLES = 24'd16645630;       // 8,322,815 FCLK
    localparam [23:0] IWM_LATCH_DELAY_CYCLES = 24'd8126;     //     4,063 FCLK
""" + text[end:]
    start = text.index('            // IWM "active" timing')
    end = text.index('        end  // end of else (not reset)', start)
    text = text[:start] + """            // Only a motor command transition arms or cancels the delayed off.
            if (cpu_access_edge && access_motor && (bus_addr[0] != drive_on)) begin
                if (bus_addr[0]) begin
                    iwm_active <= 1'b1;
                    iwm_delay_cnt <= 24'd0;
                end else if (mode_reg[2]) begin
                    iwm_active <= 1'b0;
                    iwm_delay_cnt <= 24'd0;
                end else begin
                    iwm_delay_cnt <= mode_reg[0] ? IWM_LATCH_DELAY_CYCLES : IWM_DELAY_CYCLES;
                end
            end else if (!drive_on && iwm_active) begin
                iwm_delay_cnt <= iwm_delay_cnt - 1'd1;
                if (iwm_delay_cnt == 24'd1)
                    iwm_active <= 1'b0;
            end
""" + text[end:]
    start = text.index("            4'h8: drive35_computed_sense")
    end = text.index("            4'hA: drive35_computed_sense", start)
    text = text[:start] + """            4'h8: drive35_computed_sense = smartport_mode_sense || !is_35_inch || !iwm_active ||
                                          !drive35_motor_on_sense;
""" + text[end:]
    start = text.index("            4'h8: drive35_2_computed_sense")
    end = text.index("            4'hA: drive35_2_computed_sense", start)
    text = text[:start] + """            4'h8: drive35_2_computed_sense = smartport_mode_sense || !is_35_inch || !iwm_active ||
                                            !drive35_2_motor_on_sense;
""" + text[end:]
    # Export media presence of the drive software has selected: $C031 bit 6
    # picks the family and $C0EA/$C0EB the drive. The machine gates its 2 ms
    # IWM access hold on it, so polls of an empty drive stay accelerated.
    text = replace(text, "    output          DRIVE35_EJECT_REQ\n);",
                   "    output          DRIVE35_EJECT_REQ,\n\n"
                   "    // Media present in the selected drive ($C031 bit 6 family, drive select)\n"
                   "    output          SELECTED_MEDIA,\n"
                   "    // Timing policy observes command state, never alters drive behavior.\n"
                   "    output          MOTOR_COMMAND_ON,\n"
                   "    output reg      WRITE_TIMING_ACTIVE\n);")
    text = replace(text, "    // Disk mounted status\n",
                   "    // Disk mounted status\n"
                   "    assign SELECTED_MEDIA = is_35_inch ? (drive_sel ? DISK_READY[3] : DISK_READY[2])\n"
                   "                                       : (drive_sel ? DISK_READY[1] : DISK_READY[0]);\n"
                   "    assign MOTOR_COMMAND_ON = drive_on;\n"
                   "    // Use actual routed media: Sony cleanup may clear DISK35 before\n"
                   "    // the write protocol ends. SmartPort packet writes are excluded\n"
                   "    // by disk_write_mode itself.\n"
                   "    // Publish a registered guard: immediate mode decode consumes the\n"
                   "    // current bus cycle and must not feed the divider combinationally.\n"
                   "    // The access lease covers this one-native-edge entry latency.\n"
                   "    always @(posedge CLK_14M) begin\n"
                   "        if (RESET) WRITE_TIMING_ACTIVE <= 1'b0;\n"
                   "        else WRITE_TIMING_ACTIVE <= disk_write_mode && disk_mounted;\n"
                   "    end\n")
    return normalize(text)


def enable_clocked_blocks(text: str, clock: str, enable: str) -> str:
    """Retain pinned sequential logic, adding a primary-clock CE around it.

    Token positions are kept while stripping comments/strings for matching.
    Async reset remains live without CE; synchronous reset keeps its old edge.
    """
    masked = re.sub(r'//[^\n]*|/\*[\s\S]*?\*/|"(?:\\.|[^"\\])*"',
                    lambda m: ' ' * len(m[0]), text)
    edits = []
    pattern = re.compile(r'always\s*@\s*\(\s*posedge\s+' + re.escape(clock) +
                         r'(?P<async>\s+or\s+posedge\s+(?P<reset>\w+))?\s*\)\s*begin\b')
    for match in pattern.finditer(masked):
        depth = 1
        for token in re.finditer(r'\bbegin\b|\bend\b', masked[match.end():]):
            depth += 1 if token[0] == 'begin' else -1
            if depth == 0:
                finish = match.end() + token.start()
                break
        else:
            raise ValueError(f'unclosed sequential block on {clock}')
        if match['async']:
            # Keep the asynchronous reset as the first hardware condition.
            # Wrapping it in (CE || RESET) gives Vivado a different async
            # set/reset structure and can infer extra latches/FDPEs.
            reset_match = re.search(r'\bif\s*\(\s*' + re.escape(match['reset']) +
                                    r'\s*\)\s*begin\b', masked[match.end():finish])
            if reset_match is None:
                raise ValueError(f'no explicit async reset branch on {clock}')
            reset_start = match.end() + reset_match.end()
            reset_depth = 1
            for token in re.finditer(r'\bbegin\b|\bend\b', masked[reset_start:finish]):
                reset_depth += 1 if token[0] == 'begin' else -1
                if reset_depth == 0:
                    reset_end = reset_start + token.end()
                    break
            else:
                raise ValueError(f'unclosed reset branch on {clock}')
            following = re.match(r'\s*else\s+(begin\b|if\b)', masked[reset_end:finish])
            if following is None:
                raise ValueError(f'no nonreset branch on {clock}')
            else_start = reset_end + following[0].index('else')
            if following[1]=='begin':
                edits.append((else_start + len('else'), f' if ({enable})'))
            else:
                edits.extend([(else_start + len('else'), f' if ({enable}) begin\n        '),
                              (finish, 'end\n    ')])
        else:
            edits.extend([(match.end(), f'\n        if ({enable}) begin'),
                          (finish, 'end\n    ')])
    if not edits:
        raise ValueError(f'no sequential blocks on {clock}')
    for position, addition in sorted(edits, reverse=True):
        text = text[:position] + addition + text[position:]
    return text


def generate_fast_floppy_iigs(text: str) -> str:
    text = replace(text, "input CPU_PUBLISH=1'b0,", """input CPU_PUBLISH=1'b0,
// Optional four-times-native floppy virtual time. Other peripherals retain CLK14.
input fast_floppy_request=1'b0,
input fast_floppy_stall=1'b0,
output fast_floppy_active,
output floppy_engine_ce,
output floppy_backend_ce,
output cpu_floppy_access,
output floppy_iwm_native_pending,
output cpu_floppy_guard,
output cpu_floppy_slow,
// Captured Fast IWM bus and its separate registered-response path.
input CPU_FLOPPY_PENDING=1'b0,
input CPU_FLOPPY_REQUEST=1'b0,
input [7:0] CPU_FLOPPY_ADDR=8'd0,
input [7:0] CPU_FLOPPY_DATA=8'd0,
input CPU_FLOPPY_READ=1'b1,
output [7:0] cpu_floppy_data,
output [1:0] floppy_write_pending,
output floppy_write_drain,""")
    text = replace(text, "  // Media/command/write state stays in the native IWM clock domain.\n  wire iwm_drive_media, iwm_motor_command, iwm_write_timing;\n  iwm_woz iwmc (",
                   """  // The optional floppy island uses the primary clock and explicit enables.
  // The native enable preserves the original edge/BRAM sequence when disabled.
  wire iwm_drive_media, iwm_motor_command, iwm_write_timing, iwm_smartport_mode;
  // A native access already published before eligibility rises must still
  // commit once on its native edge, before any captured Fast bus can own it.
  // Native IWM transactions are held across CPU_PUBLISH before NATIVE_COMMIT.
  // The Fast path already has its own request registers. Present a registered
  // bus to the disk in both cases, including its same-cycle mode-write decode.
  reg native_iwm_select_q, native_iwm_read_q;
  reg [7:0] native_iwm_addr_q, native_iwm_data_q;
  always @(posedge CPU_CLK) if (CPU_PUBLISH) begin
      native_iwm_select_q <= IO && addr_bef[7:4]==4'hE;
      native_iwm_read_q <= cpu_we_n;
      native_iwm_addr_q <= cpu_addr[7:0];
      native_iwm_data_q <= cpu_dout;
  end
  wire iwm_native_pending = EXTERNAL_CPU && NATIVE_COMMIT && native_iwm_select_q;
  assign floppy_iwm_native_pending = iwm_native_pending;
  wire iwm_bus_commit = CPU_FLOPPY_PENDING ? CPU_FLOPPY_REQUEST :
      (EXTERNAL_CPU ? (NATIVE_COMMIT && !hdd_dma && NATIVE_EDGE) : bus_phi2);
  wire iwm_bus_select = CPU_FLOPPY_PENDING ? 1'b1 :
      (EXTERNAL_CPU ? native_iwm_select_q : iwm_device_select);
  assign cpu_floppy_data = iwm_dout;
  // Finish a captured bus at its original rate before changing eligibility.
  // The CPU cannot start a SmartPort packet until this bounded access retires.
  wire fast_floppy_clock_active = (fast_floppy_active || CPU_FLOPPY_PENDING) && !iwm_native_pending;
  reg floppy_7m_phase;
  always @(posedge CPU_CLK) begin
    if (reset) floppy_7m_phase<=0;
    else if (!fast_floppy_clock_active) begin
      if (NATIVE_EDGE) floppy_7m_phase<=~clk_7M_en;
    end
    else if (floppy_engine_ce) floppy_7m_phase<=~floppy_7m_phase;
  end
  iwm_woz iwmc (""")
    # Only this instance is moved; every unrelated CLK14 consumer is retained.
    start = text.index('  iwm_woz iwmc (')
    end = text.index('\n  );', start) + len('\n  );')
    instance = text[start:end]
    instance = replace(instance, '.CLK_14M(CLK_14M),', '.CLK_14M(EXTERNAL_CPU ? CPU_CLK : CLK_14M),\n      .CLOCK_ENABLE(EXTERNAL_CPU ? floppy_engine_ce : 1\'b1),\n      .WRITE_DRAIN_ENABLE(floppy_write_drain),\n      .NATIVE_ENABLE(EXTERNAL_CPU ? NATIVE_EDGE : 1\'b1),')
    instance = replace(instance, '.CLK_7M_EN(clk_7M_en),', '.CLK_7M_EN(fast_floppy_clock_active ? floppy_7m_phase : clk_7M_en),')
    instance = replace(instance, '.PH2(bus_phi2),', '.PH2(iwm_bus_commit),')
    instance = replace(instance, '.DEVICE_SELECT(iwm_device_select),', '.DEVICE_SELECT(iwm_bus_select),')
    instance = replace(instance, '.WR_CYCLE(cpu_we_n),', '.WR_CYCLE(CPU_FLOPPY_PENDING ? CPU_FLOPPY_READ : (EXTERNAL_CPU ? native_iwm_read_q : cpu_we_n)),')
    instance = replace(instance, '.A({8\'b0, cpu_addr[7:0]}),', '.A({8\'b0, CPU_FLOPPY_PENDING ? CPU_FLOPPY_ADDR : (EXTERNAL_CPU ? native_iwm_addr_q : cpu_addr[7:0])}),')
    instance = replace(instance, '.D_IN(cpu_dout),', '.D_IN(CPU_FLOPPY_PENDING ? CPU_FLOPPY_DATA : (EXTERNAL_CPU ? native_iwm_data_q : cpu_dout)),')
    instance = replace(instance, '.WRITE_TIMING_ACTIVE(iwm_write_timing)', '.WRITE_TIMING_ACTIVE(iwm_write_timing),\n      .SMARTPORT_MODE(iwm_smartport_mode),\n      .WRITE_PIPELINE_PENDING(floppy_write_pending)')
    text = text[:start] + instance + text[end:]
    text = replace(text, 'always @(posedge CLK_14M) begin\n  if (reset)\n    iwm_holdoff <= 15\'d0;',
                   "always @(posedge (EXTERNAL_CPU ? CPU_CLK : CLK_14M)) begin\n  if (reset)\n    iwm_holdoff <= 15'd0;")
    text = replace(text, "  else if (bus_phi2 && IO && addr_bef[7:4] == 4'hE)\n    iwm_holdoff <= 15'd28636;               // 2 ms at 14.318 MHz\n  else if (iwm_holdoff != 15'd0)\n    iwm_holdoff <= iwm_holdoff - 15'd1;",
                   """  else if (!EXTERNAL_CPU || floppy_engine_ce) begin
    if (iwm_bus_commit && IO && addr_bef[7:4] == 4'hE)
      iwm_holdoff <= 15'd28636; // Two milliseconds of floppy virtual time.
    else if (iwm_holdoff != 15'd0)
      iwm_holdoff <= iwm_holdoff - 15'd1;
  end""")
    text = replace(text, 'wire [3:0] fast_thresh =', """// SmartPort packets keep their native schedule and original bus bridge.
// Eligibility follows configured acceleration, independently of C036 requests.
assign fast_floppy_active = EXTERNAL_CPU && fast_floppy_request && accel_capable &&
    eff_accel_en && eff_speed_code>=3'd4 && !iwm_smartport_mode &&
    !io_slow_holdoff && !irq_slowdown && !twgs_boot_armed;
// A rate change cannot abandon an already accepted Fast write. Retain the
// primary-clock drain/fence only until its pending bit reaches track RAM.
reg floppy_fast_history;
always @(posedge CPU_CLK) begin
    if(reset)floppy_fast_history<=0;
    else if(fast_floppy_clock_active)floppy_fast_history<=1;
    else if(!(|floppy_write_pending))floppy_fast_history<=0;
end
assign floppy_write_drain=fast_floppy_clock_active || (floppy_fast_history && (|floppy_write_pending));
assign floppy_engine_ce = EXTERNAL_CPU && (fast_floppy_clock_active ? !fast_floppy_stall : NATIVE_EDGE);
assign floppy_backend_ce = EXTERNAL_CPU && (floppy_write_drain || NATIVE_EDGE);
// C0Ex is always slot 6. Resolve the constant slot and the C0Ex window
// in parallel with the logical bank, bypassing the variable slot mux.
assign cpu_floppy_access = fast_floppy_active && !hdd_dma && valid &&
    (EXTERNAL_CPU ? (cpu_iolc_bank && !SLTROMSEL[6] && cpu_addr[15:4]==12'hc0e) :
                    (cpu_peek_io && cpu_addr[7:4]==4'hE));
assign cpu_floppy_guard = fast_floppy_active &&
    ((iwm_holdoff!=0 && iwm_selected_media) || floppy_timing_hold);
assign cpu_floppy_slow = !CYAREG[7] ||
    (iwm_selected_media && !DISK35[6] && CYAREG[2] && iwm_motor_command);
wire [3:0] fast_thresh =""")
    text = replace(text, "assign cpu_speed = accel_active ? eff_speed_code : 3'd0;",
                   "assign cpu_speed = (accel_active || cpu_floppy_guard || cpu_floppy_access) ? eff_speed_code : 3'd0;")
    # IWM responses use the adapter's captured reply; no live IWM data may
    # rejoin CPU_DIN after the combinational CPU-enable/cache decision.
    text = replace(text, "assign cpu_fast_cycle = !hdd_dma && (!valid || cpu_local_read ||",
                   "assign cpu_fast_cycle = !hdd_dma && (!valid || cpu_local_read || cpu_floppy_access ||")
    text = replace(text, '// IWM CPU timing compatibility: controller and flux clocks stay fixed.',
                   '// Normal floppy mode keeps the original fixed controller/flux timebase.')
    text = replace(text, '// motor, mechanical/flux clocks and dirty flushing are unchanged.',
                   '// motor, mechanical/flux clocks and dirty flushing are unchanged in Normal mode.\n'
                   '// Fast mode advances only the floppy island at four times native time,\n'
                   '// pacing driver CPU work with it and pausing virtual time on real stalls.')
    return normalize(text)


def generate_enabled_floppy(text: str, name: str) -> str:
    clock = 'clk' if name in ('woz_floppy_controller', 'smartport_dev') else 'CLK_14M'
    declaration = f"    input             {clock}," if name=='woz_floppy_controller' else (
        '    input  wire        clk,' if name=='smartport_dev' else (
        '    input           CLK_14M,' if name=='iwm_woz' else
        '    input  wire        CLK_14M,'))
    # Preserve each pinned source's spacing/comment after the clock token.
    if declaration not in text:
        raise ValueError(f'{name}: clock declaration not found')
    text = replace(text, declaration, declaration + "\n    input wire CLOCK_ENABLE=1'b1,")
    if name=='iwm_woz':
        text = replace(text, "    input wire CLOCK_ENABLE=1'b1,", "    input wire CLOCK_ENABLE=1'b1,\n    input wire WRITE_DRAIN_ENABLE=1'b0,\n    input wire NATIVE_ENABLE=1'b1,")
        text = replace(text, '    output reg      WRITE_TIMING_ACTIVE\n);', '    output reg      WRITE_TIMING_ACTIVE,\n    output SMARTPORT_MODE,\n    output [1:0] WRITE_PIPELINE_PENDING\n);')
        text = replace(text, '    assign MOTOR_COMMAND_ON = drive_on;', "    assign MOTOR_COMMAND_ON = drive_on;\n    // Registered mode only: current CPU strobe must not feed its own enable.\n    assign SMARTPORT_MODE = !mode_reg[3] && mode_reg[1];")
        text = replace(text, '    smartport_dev sp_dev (\n        .clk(CLK_14M),', '    smartport_dev sp_dev (\n        .clk(CLK_14M),\n        .CLOCK_ENABLE(NATIVE_ENABLE),')
        text = replace(text, '        .CLK_14M(CLK_14M),', '        .CLK_14M(CLK_14M),\n        .CLOCK_ENABLE(CLOCK_ENABLE),', 4)
        text = replace(text, '        .WRITE_BYTE_OUT(drive35_write_byte),', '        .WRITE_DRAIN_ENABLE(WRITE_DRAIN_ENABLE),\n        .WRITE_PIPELINE_PENDING(WRITE_PIPELINE_PENDING[0]),\n        .WRITE_BYTE_OUT(drive35_write_byte),')
        text = replace(text, '        .WRITE_BYTE_OUT(drive525_write_byte),', '        .WRITE_DRAIN_ENABLE(WRITE_DRAIN_ENABLE),\n        .WRITE_PIPELINE_PENDING(WRITE_PIPELINE_PENDING[1]),\n        .WRITE_BYTE_OUT(drive525_write_byte),')
    if name=='flux_drive':
        text = replace(text, "    input wire CLOCK_ENABLE=1'b1,", "    input wire CLOCK_ENABLE=1'b1,\n    input wire WRITE_DRAIN_ENABLE=1'b0,\n    output wire WRITE_PIPELINE_PENDING,")
        # An IWM strobe already emitted before a pause is a queued bit, not
        # a new time event. Admit it once while draining; mask it on resume
        # until the paused IWM itself has cleared its held output pulse.
        text = re.sub(r'\bWRITE_STROBE\b', 'accepted_write_strobe', text)
        text = replace(text, 'input  wire        accepted_write_strobe,', 'input  wire        WRITE_STROBE,')
    if name=='woz_floppy_controller':
        text = replace(text, "    input wire CLOCK_ENABLE=1'b1,", "    input wire CLOCK_ENABLE=1'b1,\n    input wire BIT_CLOCK_ENABLE=1'b1,\n    input wire WRITE_PENDING=1'b0,")
        text = text.replace(".enable_a(1'b1)", '.enable_a(CLOCK_ENABLE)').replace(".enable_b(1'b1)", '.enable_b(CLOCK_ENABLE)')
        # The track port runs on the backend clock. The mechanics see the
        # last enabled byte on each side, including when SEL changes in a stall.
        text = replace(text, '    wire [7:0]  bit_data1;', """    wire [7:0]  bit_data1;
    wire [7:0]  bit_raw0, bit_raw1;
    reg [7:0]   bit_saved0 = 0, bit_saved1 = 0;
    reg         bit_read_q = 1'b1;
    // Port B may read ahead when only the backend advances. On the first
    // such edge capture the last visible raw byte on each side. The side
    // selector remains live even while the bit clock is held.
    always @(posedge clk) if (CLOCK_ENABLE) begin
        bit_read_q <= BIT_CLOCK_ENABLE;
        if (bit_read_q) begin
            bit_saved0 <= bit_raw0;
            bit_saved1 <= bit_raw1;
        end
    end
    assign bit_data0 = bit_read_q ? bit_raw0 : bit_saved0;
    assign bit_data1 = bit_read_q ? bit_raw1 : bit_saved1;""")
        text = replace(text, '.wren_b(mapped_bit_we &&', '.wren_b(BIT_CLOCK_ENABLE && mapped_bit_we &&', count=2)
        text = replace(text, '.q_b(bit_data0)', '.q_b(bit_raw0)')
        text = replace(text, '.q_b(bit_data1)', '.q_b(bit_raw1)')
        text = replace(text, "assign bit_data1 = 8'd0;", "assign bit_raw1 = 8'd0;")
        # Save/load admission is fenced until every already-emitted bit has
        # reached track RAM. In-flight SD service remains fully enabled.
        # Every IDLE exit that consumes blocks_processed starts from zero.
        # Its RAM address is selected only in SAVE_TRACK. Clear it in idle
        # so a new IWM write strobe does not feed this wide synchronous reset.
        first=text.index('                S_IDLE: begin')
        last=text.index('                // Lookup FLUX',first)
        idle,removed=re.subn(r'^[ \t]*blocks_processed <= 0;\n','',text[first:last],flags=re.MULTILINE)
        if removed!=6:
            raise ValueError("WOZ idle block counter initialization changed")
        text=text[:first]+idle+text[last:]
        text = replace(text, '                S_IDLE: begin', '                S_IDLE: begin\n                    if (!WRITE_PENDING) begin')
        text = replace(text, '                // Lookup FLUX (if available) then TMAP, then TRKS',
                       '                    end // pending serial/RMW writes have drained\n\n                // Lookup FLUX (if available) then TMAP, then TRKS')
    if name=='smartport_dev':
        # The SD-facing block RAM has a separate write always block too.
        text = NOTICE + text
    text = enable_clocked_blocks(text, clock, 'CLOCK_ENABLE')
    if name=='woz_floppy_controller':
        text=replace(text,'        if (CLOCK_ENABLE) begin\n        old_ack <= sd_ack;',"""        if (state == S_IDLE)
            blocks_processed <= 0;
        if (CLOCK_ENABLE) begin
        old_ack <= sd_ack;""")
    if name=='flux_drive':
        text = replace(text, '    reg [31:0] write_count;  // Debug counter for writes\n', """    reg drain_strobe_seen,drain_phase_pending;
    wire accepted_write_strobe=WRITE_STROBE && !drain_strobe_seen;
    wire pending_strobe=accepted_write_strobe && WRITE_MODE && !WRITE_PROTECT && TRACK_LOADED;
    assign WRITE_PIPELINE_PENDING=pending_strobe || write_strobe_d1 || WRITE_WE_OUT;
    always @(posedge CLK_14M or posedge RESET) begin
        if(RESET)drain_strobe_seen<=0;
        else if(!WRITE_STROBE)drain_strobe_seen<=0;
        else if(WRITE_DRAIN_ENABLE && pending_strobe)drain_strobe_seen<=1;
    end
    reg [31:0] write_count;  // Debug counter for writes
""")
        a=text.index('    reg [31:0] write_count;  // Debug counter for writes')
        b=text.index('    // Head Stepper Motor Logic',a)
        rmw=replace(text[a:b],'end else if (CLOCK_ENABLE) begin',
                    'end else if (CLOCK_ENABLE || (WRITE_DRAIN_ENABLE && WRITE_PIPELINE_PENDING)) begin')
        text=text[:a]+rmw+text[b:]
        # Drain the already emitted serial bit's position/phase-lock event.
        # The rotation timers, flux playback, mechanics and IWM remain frozen.
        tail='''    end
    end

    reg [4:0] debug_read_count;  // Counter for track dump logging'''
        replacement='''    end else if (WRITE_DRAIN_ENABLE && pending_strobe && motor_spinning &&
                 !IS_FLUX_TRACK && !skip_position_advance) begin
        if (TRACK_BIT_COUNT>0 && effective_bit_position+1>=track_bit_count_17)
            bit_position<=0;
        else bit_position<=bit_position+1'b1;
        write_strobe_steal<=1;
        drain_phase_pending<=1;
    end
    end

    reg [4:0] debug_read_count;  // Counter for track dump logging'''
        text = replace(text, tail, replacement)
        text = replace(text, "            bit_position <= 17'd0;\n            bit_timer <= bit_cell_base;",
                       "            bit_position <= 17'd0;\n            drain_phase_pending<=0;\n            bit_timer <= bit_cell_base;")
        text = replace(text, '                        if (WRITE_MODE && accepted_write_strobe && !skip_position_advance) begin\n                        // Keep the physical bit-cell timer phase locked to the IWM\'s write',
                       '                        if (WRITE_MODE && (accepted_write_strobe || drain_phase_pending) && !skip_position_advance) begin\n                        drain_phase_pending<=0;\n                        // Keep the physical bit-cell timer phase locked to the IWM\'s write')
    return normalize(text)


def mmu_state_iigs(text: str) -> str:
    """Apply hardware-measured MMU state to the machine and its CPU peek."""
    text = replace(text, "    .SLTROMSEL(SLTROMSEL),",
                   "    .SLTROMSEL(SLTROMSEL),\n    .INTCXROM(INTCXROM),\n"
                   "    .SLOTC3ROM(SLOTC3ROM),\n    .INTC8ROM(INTC8ROM),", count=2)
    # C00A/B owns SLOTC3ROM independently; C02D bits 0/3 are not stored.
    text = replace(text, "SLTROMSEL <= dout;", "SLTROMSEL <= dout & 8'hf6;", count=2)
    start = text.index("      // C036 Speed Register initialization")
    end = text.index("      NEWVIDEO <=", start)
    text = text[:start] + """      // KEGS cold start: fast mode and ROM03 power-on status. A warm
      // reset preserves the complete speed register, including shadow-all.
      if (cold_reset) CYAREG <= rom_select ? 8'h80 : 8'hc0;
      shadow <= 8'h00;
      DMAREG <= 8'h00;
""" + text[end:]
    text = replace(text, "      INTCXROM<=0;", "      INTCXROM<=1;")
    text = replace(text, "      NEWVIDEO <= 8'h41;",
                   "      NEWVIDEO <= cold_reset ? 8'h41 : (NEWVIDEO & 8'h41);")
    text = replace(text, "NEWVIDEO <= dout;", "NEWVIDEO <= dout & 8'he1;", count=2)
    text = replace(text, "      TEXTCOLOR<='hf2;", "      TEXTCOLOR<=8'hf0;")
    text = replace(text, "      AN3<=0;",
                   "      AN3<=1;\n      TEXTG<=1;\n      MIXG<=0;\n      HIRES_MODE<=0;")
    text = replace(text,
        "            // These should ONLY respond to bank $00 and $E0 accesses, NOT bank $01/$E1\n"
        "            // This prevents MVN/MVP block moves through bank $01 I/O space from corrupting state",
        "            // All mapped I/O aliases have identical side effects.")
    text, count = re.subn(r"(12'h00[0-9A-F]: begin )if \(bank_bef == 8'h00 \|\| bank_bef == 8'he0\) begin (.*?) end end",
                          r"\1\2 end", text)
    if count != 32:
        raise ValueError(f"Expected 32 guarded MMU soft switches, found {count}")
    text = replace(text,
        "if ((bank == 8'h0 || bank == 8'h1 || bank == 8'he0 || bank == 8'he1) && addr >= 'hc090 && addr < 'hc100 && ~is_internal_io && ~inhibit_cxxx)",
        "if (EXTERNAL_IO)")
    text = replace(text,
        "if ((bank == 8'h0 || bank == 8'h1 || bank == 8'he0 || bank == 8'he1) && addr >= 'hc100 && addr < 'hc800 && ~is_internal && ~CXROM && ~inhibit_cxxx)",
        "if (slot_ce)")
    text = replace(text, "logic inhibit_cxxx;", "logic mapped_cxxx;")
    text = replace(text, ".inhibit_cxxx(inhibit_cxxx),", ".mapped_cxxx(mapped_cxxx),")
    text = replace(text, ".inhibit_cxxx(),", ".mapped_cxxx(),")
    start = text.index("// A Cn access selects that slot's C800 firmware.")
    end = text.index("assign dbg_hdd_dma", start)
    text = text[:start] + """// C3 accesses latch internal C800 when slot 3 is internal. Other slots do
// not clear that latch. CFFF releases it on reads and writes.
// Slot 7's expansion firmware is a board extension, below internal priority.
reg INTC8ROM=1'b0;
reg hdd_expansion_owner=1'b0;
wire hdd_expansion_select=hdd_expansion_owner && mapped_cxxx &&
    !CXROM && !INTC8ROM && SLTROMSEL[7] && addr_bef>=16'hc800 && addr_bef<=16'hcfff;
always @(posedge CLK_14M) begin
    if(reset)begin
        INTC8ROM<=0;
        hdd_expansion_owner<=0;
    end else if(bus_phi2 && valid && !hdd_dma && mapped_cxxx)begin
        if(addr_bef==16'hcfff)begin
            INTC8ROM<=0;
            hdd_expansion_owner<=0;
        end else begin
            if(addr_bef[15:8]==8'hc3 && !SLOTC3ROM)INTC8ROM<=1;
            if(addr_bef>=16'hc100 && addr_bef<16'hc800)
                hdd_expansion_owner<=io_select[7];
        end
    end
end
""" + text[end:]
    text = replace(text,
                   "// Floating bus: reads from non-existent RAM banks return the bank number\n"
                   "wire [7:0] floating_bus = (bank_bef >= RAMSIZE && bank_bef < 8'hE0) ? bank_bef : 8'h80;",
                   "// Absent memory reads retain the bank byte. Unowned mapped C800\n"
                   "// uses the same video/CPU floating bus as the I/O read mux.\n"
                   "wire unmapped_bank = bank_bef >= RAMSIZE && bank_bef != 8'he0 &&\n"
                   "    bank_bef != 8'he1 && (bank_bef < 8'hfc || rom_select && bank_bef < 8'hfe);\n"
                   "wire [7:0] floating_bus = unmapped_bank ? bank_bef :\n"
                   "    !m2_bus_driven ? cpu_last_bus :\n"
                   "    (NEWVIDEO[7] && shr_pix_win) ? shr_bus_byte : video_data;")
    return text


def generate_mmu() -> str:
    text = upstream("rtl/mmu.sv")
    text = replace(text, "module mmu", NOTICE + "module mmu")
    # Keep the imported license/interface; implement the audited mapping as one
    # decoder. Physical ROM03 observations are the compatibility authority.
    start = text.index("// ============================================================================")
    end = text.index(NOTICE, start)
    text = text[:start] + """// Apple IIgs memory decode. Pure combinational translation of a logical bus
// access and the current soft switches. Reference: physical ROM03 MMU1 capture.
// See docs/APPLE_IIGS_MMU_AUDIT.md for the reference policy and regressions.

""" + text[end:]
    text = replace(text, "    input  wire [7:0]  SLTROMSEL,     // $C02D slot ROM select",
                   "    input  wire [7:0]  SLTROMSEL,     // $C02D slot ROM select\n"
                   "    input  wire        INTCXROM,\n"
                   "    input  wire        SLOTC3ROM,\n"
                   "    input  wire        INTC8ROM,")
    text = replace(text, "    output wire        lcram2_sel,    // LC RAM window active (feeds inhibit_cxxx)\n"
                         "    output wire        inhibit_cxxx,  // suppress $Cxxx slot/ROM decode",
                   "    output wire        lcram2_sel,    // LC RAM window active\n"
                   "    output wire        mapped_cxxx,   // Cxxx selects I/O or slot space")
    text = text[:text.index("  // --------------------------------------------------------------------------")]
    return normalize(text + """  wire low_bank = bank_log == 8'h00 || bank_log == 8'h01;
  wire slow_bank = bank_log == 8'he0 || bank_log == 8'he1;
  wire fast_mapped_bank = low_bank || (shadow_all && bank_log < RAMSIZE && bank_log < 8'he0);
  wire iolc_bank = (fast_mapped_bank && !shadow[6]) || slow_bank;
  assign mapped_cxxx = iolc_bank && addr_log[15:12] == 4'hc;
  wire flat_low = low_bank && shadow[6];

  // SPEED.4 extends aux switches and video shadowing to installed fast banks.
  // Address switches and bank eligibility settle independently.
  wire main_aux_page = addr_log < 16'h0200 || addr_log >= 16'hc000;
  wire display_aux_page = STORE80 && (addr_log >= 16'h0400 && addr_log < 16'h0800 ||
                           HIRES_MODE && addr_log >= 16'h2000 && addr_log < 16'h4000);
  wire page_aux = main_aux_page ? ALTZP : display_aux_page ? PAGE2 : (we ? RAMWRT : RAMRD);
  wire selectable_aux = (fast_mapped_bank || slow_bank) && page_aux &&
                        !(flat_low && addr_log[15:12] == 4'hc);
  wire original_odd = bank_log[0] && (!slow_bank || bank_latch);
  assign aux = (!original_odd && selectable_aux) || (original_odd && (low_bank || slow_bank));
  wire [7:0] bank_phys = {bank_log[7:1], original_odd || selectable_aux};

  // LC bank 1 is backed at Cxxx, bank 2 at Dxxx.
  // IOLC inhibit swaps C/D, exposing bank 2 at Cxxx and bank 1 at Dxxx.
  // Slow-bank LC windows also overlay ROM and obey the shared write latch.
  wire lc_dxxx_fold = addr_log[15:12] == 4'hd &&
      (flat_low || (iolc_bank && !LCRAM2 &&
       (!RDROM || (we && LC_WE))));
  wire flat_cxxx_swap = flat_low && addr_log[15:12] == 4'hc;
  assign addr_bus = {bank_phys, addr_log[15:13],
                    addr_log[12] ^ (lc_dxxx_fold || flat_cxxx_swap), addr_log[11:0]};
  assign lcram2_sel = iolc_bank && addr_log >= 16'hd000 &&
                     (lc_dxxx_fold || !RDROM);
  assign slowram_we = we;
  assign is_internal_io = !SLTROMSEL[addr_log[6:4]];
  assign EXTERNAL_IO = iolc_bank && addr_log >= 16'hc090 && addr_log < 16'hc100 && !is_internal_io;
  assign IO = iolc_bank && addr_log[15:8] == 8'hc0 && !EXTERNAL_IO;
  assign is_internal = INTCXROM ||
      ((addr_log[10:8] == 3'd3) ? !SLOTC3ROM : !SLTROMSEL[addr_log[10:8]]);
  wire slot_window = mapped_cxxx && addr_log >= 16'hc100 && addr_log < 16'hc800;
  assign slot_ce = slot_window && !is_internal;
  assign slot_internalrom_ce = slot_window && is_internal;

  // ROM01 has no FC/FD payload; these banks use the absent-memory bus value.
  assign romc_ce = bank_log == 8'hfc && !rom_select;
  assign romd_ce = bank_log == 8'hfd && !rom_select;
  assign rom1_ce = bank_log == 8'hfe;
  assign rom2_ce = bank_log == 8'hff ||
      (iolc_bank && addr_log >= 16'hd000 && (RDROM || !vpb_n)) ||
      (mapped_cxxx && addr_log >= 16'hc800 &&
       (INTCXROM || (INTC8ROM && addr_log != 16'hcfff))) ||
      (iolc_bank && addr_log >= 16'hc071 && addr_log <= 16'hc07f);
  assign rom_writethrough = iolc_bank && addr_log >= 16'hd000 && LC_WE && we;

  wire txt1_shadow = !shadow[0] && addr_log >= 16'h0400 && addr_log < 16'h0800;
  wire txt2_shadow = !rom_select && !shadow[5] && addr_log >= 16'h0800 && addr_log < 16'h0c00;
  wire hgr1_shadow = !shadow[1] && addr_log >= 16'h2000 && addr_log < 16'h4000;
  wire hgr2_shadow = !shadow[2] && addr_log >= 16'h4000 && addr_log < 16'h6000;
  wire shr_shadow = !shadow[3] && addr_log >= 16'h2000 && addr_log < 16'ha000;
  // Aux HGR requires both its page enable and AUXHGR, unless SHR overrides.
  // Test the resolved bank, including bank-00 RAMWRT/80STORE redirection.
  wire low_shadow = txt1_shadow || txt2_shadow ||
      (bank_phys[0] ? (shr_shadow || (!shadow[4] && (hgr1_shadow || hgr2_shadow))) :
                     (hgr1_shadow || hgr2_shadow));

  always_comb begin
    fastram_ce = 1'b0;
    slowram_ce = 1'b0;
    // Slot/ROM writes must not corrupt LC bank 1 behind the Cxxx window.
    // Test the logical address so a legitimate Dxxx->Cxxx LC write survives.
    if (!mapped_cxxx) begin
      if (!(iolc_bank && addr_log >= 16'hd000 &&
            (we ? !LC_WE : (RDROM || !vpb_n)))) begin
        if (slow_bank)
          slowram_ce = 1'b1;
        else if (bank_log < RAMSIZE && bank_log < 8'he0) begin
          fastram_ce = 1'b1;
          slowram_ce = we && fast_mapped_bank && low_shadow;
        end
      end
    end
  end

`ifdef VERILATOR
  always @(*) begin
    if (addr_bus[11:0] != addr_log[11:0])
      $fatal(1, "mmu: translation changed A[11:0]");
    if (addr_bus[15:13] != addr_log[15:13])
      $fatal(1, "mmu: translation changed A[15:13]");
    if (bank_phys[7:1] != bank_log[7:1])
      $fatal(1, "mmu: unexpected bank translation");
    if (fastram_ce && slow_bank)
      $fatal(1, "mmu: fast RAM enabled for Mega II bank");
    if (mapped_cxxx && (fastram_ce || slowram_ce))
      $fatal(1, "mmu: mapped Cxxx enabled RAM");
  end
`endif
endmodule
""")


def parallel_flux_position(text: str) -> str:
    start=text.index('    wire        pos_exceeds_1x =')
    end=text.index('    task automatic load_bit_timers',start)
    text=text[:start]+"""    // Test the three possible rotational ranges in parallel. The previous
    // implementation subtracted the track length twice in series and then
    // checked the result again for BRAM clamping and read-ahead wrap.
    wire [17:0] twice_track = {track_bit_count_17,1'b0};
    wire [18:0] three_tracks = {1'b0,twice_track} + {2'b0,track_bit_count_17};
    wire [17:0] position_plus_one = {1'b0,bit_position} + 18'd1;
    wire [17:0] minus_one_track = {1'b0,bit_position} - {1'b0,track_bit_count_17};
    wire [16:0] minus_two_tracks = bit_position - twice_track[16:0];
    wire past_one = !minus_one_track[17];
    wire past_two = {1'b0,bit_position} >= twice_track;
    wire [16:0] effective_bit_position =
        past_two ? minus_two_tracks : past_one ? minus_one_track[16:0] : bit_position;

    // Calculate the lookahead byte in each candidate range before the range
    // select; no increment of a late selected position remains.
    wire [15:0] prebyte0={2'b00,bit_position[16:3]}+16'd1;
    wire [15:0] prebyte1={2'b00,minus_one_track[16:3]}+16'd1;
    wire [15:0] prebyte2={2'b00,minus_two_tracks[16:3]}+16'd1;
    wire [15:0] prebyte=past_two ? prebyte2 : past_one ? prebyte1 : prebyte0;
"""+text[end:]
    start=text.index('    wire [15:0] byte_index =')
    end=text.index('    wire [2:0]  bit_shift',start)
    text=text[:start]+"""    // The 16-bit max byte address uses count[18:0]. If either upper
    // bit [18:17] is set, the limit always covers a 17-bit position.
    // Otherwise the effective address only reaches its bound past 3 lengths.
    wire clamp_byte = TRACK_BIT_COUNT[18:17]==0 && track_bit_count_17!=0 &&
                      {2'b0,bit_position} >= three_tracks;
    wire [15:0] byte_index = TRACK_BIT_COUNT==0 ? 0 : clamp_byte ? max_byte_index : raw_byte_index;
"""+text[end:]
    start=text.index('    wire        wrap_next_bit =')
    end=text.index('    // Skip position advance',start)
    text=text[:start]+"""    wire wrap_next_bit = TRACK_BIT_COUNT!=0 &&
        (position_plus_one=={1'b0,track_bit_count_17} || position_plus_one==twice_track ||
         {1'b0,position_plus_one}>=three_tracks);
    wire need_prefetch = about_to_advance && motor_spinning && TRACK_LOADED && (at_byte_end || wrap_next_bit);
    // A prefetch without wrap is strictly within this track's last byte.
    wire [15:0] prefetch_byte_index = (wrap_next_bit || TRACK_BIT_COUNT==0) ? 0 : prebyte;

"""+text[end:]
    text=text.replace("effective_bit_position + 1 >= track_bit_count_17","wrap_next_bit")
    return text.replace("effective_bit_position+1>=track_bit_count_17","wrap_next_bit")

def bounded_floppy_step(flux: str) -> str:
    """Fold the 5.25-inch release detent into the normal saturating step."""
    flux=replace(flux, """        integer phase_change;
        integer new_phase;
        integer snap_diff;""", """        reg signed [2:0] phase_change;
        reg signed [9:0] new_phase;""")
    flux=replace(flux,"                new_phase = {23'd0, head_phase};\n","")
    start=flux.index("                    new_phase = {23'd0, head_phase} + phase_change;")
    flux=flux[:start]+flux[flux.index("                    // Remember the last VALIDLY-HELD",start):]
    start=flux.index("                    if (snap_pole != 4'd15) begin")
    end=flux.index("            end  // motor_spinning",start)
    return flux[:start]+"""                    // A signed 3-bit difference wraps to [-4,3], including
                    // the negative tie at the pole opposite the head.
                    if (snap_pole != 4'd15)
                        phase_change = $signed(snap_pole[2:0] - head_phase[2:0]);
                end
                if (step_hold_cnt >= PHASE_DEBOUNCE) begin
                    new_phase = $signed({1'b0,head_phase}) + {{7{phase_change[2]}},phase_change};
                    if (new_phase[9])
                        head_phase <= 9'd0;
                    else if (new_phase[8:0] > MAX_PHASE_525[8:0])
                        head_phase <= MAX_PHASE_525[8:0];
                    else
                        head_phase <= new_phase[8:0];
                end
            end
"""+flux[end:]

def generate_track_length_geometry(ports: dict[str, str]) -> None:
    # Introduce the optional double-sided track geometry path at the adapter interface.
    flux=bounded_floppy_step(ports["flux_drive.sv"])
    flux=replace(flux,"module flux_drive (","module flux_drive #(parameter SPLIT_TRACK_LENGTH=0) (\n    input wire [65:0] TRACK_LENGTH_SOURCES=66'd0,")
    angular_start=flux.index("    wire [17:0] twice_track")
    angular_end=flux.index("    task automatic load_bit_timers;",angular_start)
    byte_start=flux.index("    wire [15:0] raw_byte_index",angular_end)
    byte_end=flux.index("    wire [2:0]  bit_shift",byte_start)
    wrap_start=flux.index("    wire wrap_next_bit =",byte_end)
    wrap_end=flux.index("    wire need_prefetch =",wrap_start)
    lookahead_start=flux.index("    wire [15:0] prefetch_byte_index =",wrap_end)
    lookahead_end=flux.index(";",lookahead_start)+1
    geometry="""    function automatic [49:0] angular_geometry(input logic [16:0] position, input logic [31:0] length);
        logic [17:0] twice_track;
        logic [18:0] three_tracks;
        logic [17:0] position_plus_one;
        logic [17:0] minus_one_track;
        logic [16:0] minus_two_tracks;
        logic past_one;
        logic past_two;
        logic [16:0] effective_position;
        logic [15:0] prebyte0;
        logic [15:0] prebyte1;
        logic [15:0] prebyte2;
        logic [15:0] prebyte;
        logic [15:0] raw_byte_index;
        logic [15:0] max_byte_index;
        logic clamp_byte;
        logic [15:0] byte_index;
        logic wrap_next_bit;
        logic [15:0] prefetch_byte_index;
        begin
            twice_track = {length[16:0],1'b0};
            three_tracks = {1'b0,twice_track} + {2'b0,length[16:0]};
            position_plus_one = {1'b0,position} + 18'd1;
            minus_one_track = {1'b0,position} - {1'b0,length[16:0]};
            minus_two_tracks = position - twice_track[16:0];
            past_one = !minus_one_track[17];
            past_two = {1'b0,position} >= twice_track;
            effective_position = past_two ? minus_two_tracks : past_one ? minus_one_track[16:0] : position;
            prebyte0 = {2'b00,position[16:3]}+16'd1;
            prebyte1 = {2'b00,minus_one_track[16:3]}+16'd1;
            prebyte2 = {2'b00,minus_two_tracks[16:3]}+16'd1;
            prebyte = past_two ? prebyte2 : past_one ? prebyte1 : prebyte0;
            raw_byte_index = {2'b00, effective_position[16:3]};
            max_byte_index = (length > 0) ? 16'((length - 32'd1) >> 3) : 16'd0;
            clamp_byte = length[18:17]==0 && length[16:0]!=0 &&
                      {2'b0,position} >= three_tracks;
            byte_index = length==0 ? 0 : clamp_byte ? max_byte_index : raw_byte_index;
            wrap_next_bit = length!=0 &&
        (position_plus_one=={1'b0,length[16:0]} || position_plus_one==twice_track ||
         {1'b0,position_plus_one}>=three_tracks);
            prefetch_byte_index = (wrap_next_bit || length==0) ? 0 : prebyte;
            angular_geometry = {effective_position,byte_index,prefetch_byte_index,wrap_next_bit};
        end
    endfunction
    wire [49:0] geometry;
    wire track_has_bits;
    generate if (SPLIT_TRACK_LENGTH) begin: g_selected_track_geometry
        wire [49:0] cached_geometry=angular_geometry(bit_position,TRACK_LENGTH_SOURCES[31:0]);
        wire [49:0] pending_geometry=angular_geometry(bit_position,TRACK_LENGTH_SOURCES[63:32]);
        wire cached=TRACK_LENGTH_SOURCES[65],pending=TRACK_LENGTH_SOURCES[64];
        // A pending length is selected only when nonzero. Reduce the
        // cached candidate in parallel with the track ID comparison.
        assign track_has_bits=pending || (cached && |TRACK_LENGTH_SOURCES[31:0]);
        assign geometry=(cached_geometry & {50{cached}}) | (pending_geometry & {50{pending}}) |
                        ({bit_position,33'b0} & {50{!cached && !pending}});
    end else begin: g_track_geometry
        assign track_has_bits=|TRACK_BIT_COUNT;
        assign geometry=angular_geometry(bit_position,TRACK_BIT_COUNT);
    end endgenerate
    wire [16:0] effective_bit_position=geometry[49:33];
    wire [15:0] byte_index=geometry[32:17],prefetch_byte_index=geometry[16:1];
    wire wrap_next_bit=geometry[0];
"""
    flux=flux[:angular_start]+geometry+flux[angular_end:byte_start]+flux[byte_end:wrap_start]+flux[wrap_end:lookahead_start]+flux[lookahead_end:]
    flux=re.sub(r"\bTRACK_BIT_COUNT\s*>\s*0\b","track_has_bits",flux)
    ports["flux_drive.sv"]=flux.replace("TRACK_BIT_COUNT == 0 &&","!track_has_bits &&")
    woz=ports["woz_floppy_controller.sv"]
    woz=replace(woz,"    output wire [31:0] bit_count,","    output wire [65:0] track_length_sources,\n    output wire [31:0] bit_count,")
    woz=replace(woz,"    assign bit_count =", """    // Both candidate lengths feed the double-sided rotational arithmetic.
    // The late ID comparison selects its result after the address calculation.
    wire use_pending_length=!selected_track_match && is_loading && loading_matches_stable && (|trk_bit_count);
    assign track_length_sources={woz_valid && !use_pending_length,woz_valid && use_pending_length,
                                 trk_bit_count,selected_bit_count};
    assign bit_count =""")
    ports["woz_floppy_controller.sv"]=woz
    iwm=replace(ports["iwm_woz.sv"],"module iwm_woz (","module iwm_woz #(parameter SPLIT_TRACK_LENGTH=0) (")
    iwm=replace(iwm,"    input  [31:0]   WOZ_TRACK3_BIT_COUNT,","    input wire [65:0] WOZ_TRACK3_LENGTH_SOURCES=66'd0,\n    input  [31:0]   WOZ_TRACK3_BIT_COUNT,")
    iwm=replace(iwm,"    input  [31:0]   WOZ_TRACK1_BIT_COUNT,","    input wire [65:0] WOZ_TRACK1_LENGTH_SOURCES=66'd0,\n    input  [31:0]   WOZ_TRACK1_BIT_COUNT,")
    iwm=replace(iwm,"    flux_drive drive525 (","    flux_drive #(.SPLIT_TRACK_LENGTH(SPLIT_TRACK_LENGTH)) drive525 (\n        .TRACK_LENGTH_SOURCES(WOZ_TRACK1_LENGTH_SOURCES),")
    ports["iwm_woz.sv"]=replace(iwm,"    flux_drive drive35 (","    flux_drive #(.SPLIT_TRACK_LENGTH(SPLIT_TRACK_LENGTH)) drive35 (\n        .TRACK_LENGTH_SOURCES(WOZ_TRACK3_LENGTH_SOURCES),")
    iigs=ports["iigs.sv"]
    iigs=replace(iigs,"parameter integer MAX_ACCEL_SPEED=6)","parameter integer MAX_ACCEL_SPEED=6, parameter SPLIT_TRACK_LENGTH=0)")
    iigs=replace(iigs,"   input  [31:0]      WOZ_TRACK3_BIT_COUNT,","   input wire [65:0] WOZ_TRACK3_LENGTH_SOURCES=66'd0,\n   input  [31:0]      WOZ_TRACK3_BIT_COUNT,")
    iigs=replace(iigs,"   input  [31:0]      WOZ_TRACK1_BIT_COUNT,","   input wire [65:0] WOZ_TRACK1_LENGTH_SOURCES=66'd0,\n   input  [31:0]      WOZ_TRACK1_BIT_COUNT,")
    iigs=replace(iigs,"      .WOZ_TRACK1_BIT_COUNT(WOZ_TRACK1_BIT_COUNT),","      .WOZ_TRACK1_LENGTH_SOURCES(WOZ_TRACK1_LENGTH_SOURCES),\n      .WOZ_TRACK1_BIT_COUNT(WOZ_TRACK1_BIT_COUNT),")
    ports["iigs.sv"]=replace(iigs,"  iwm_woz iwmc (","  iwm_woz #(.SPLIT_TRACK_LENGTH(SPLIT_TRACK_LENGTH)) iwmc (\n      .WOZ_TRACK3_LENGTH_SOURCES(WOZ_TRACK3_LENGTH_SOURCES),")


def add_slot1(result: dict[str, str]) -> None:
    # Emit the accepted UART byte, including deferred writes. Diagnostic
    # loopback traffic must never reach the printer.
    scc = replace(result["scc8530.sv"], "input clk,", """input clk,
    output wire printer_valid,
    output wire [7:0] printer_byte,""")
    result["scc8530.sv"] = replace(scc, "txuart txuart_a", """assign printer_valid = auto_echo_tx_wr_a && !tx_busy_a && !txuart_reset_a && !local_loopback_a;
assign printer_byte = auto_echo_tx_data_a;
txuart txuart_a""")
    wrapper = replace(upstream("rtl/scc_iigs_wrapper.v"), "module scc_iigs_wrapper\n(",
                      NOTICE + """module scc_iigs_wrapper
(
    output wire printer_valid,
    output wire [7:0] printer_byte,""")
    result["scc_iigs_wrapper.sv"] = normalize(replace(wrapper, "scc scc_inst (", """scc scc_inst (
    .printer_valid(printer_valid), .printer_byte(printer_byte),"""))
    t = replace(result["iigs.sv"], "parameter EXCLUSIVE_IWM_BUS=0",
                "parameter SLOT1=0, parameter EXCLUSIVE_IWM_BUS=0")
    t = replace(t, "output reg native_return_toggle,", """output reg native_return_toggle,
output reg [21:0] slot1_request=0,
output reg slot1_valid=0,
input slot1_ready, slot1_reply_valid,
input [7:0] slot1_reply,
output printer_valid,
output [7:0] printer_byte,""")
    t = replace(t, "Modem port (Port 1, Slot 1)", "Modem port (Port 2, Slot 2)")
    t = replace(t, "Printer port (Port 2, Slot 2)", "Printer port (Port 1, Slot 1)")
    t = replace(t, "scc_iigs_wrapper scc_inst(", """wire scc_print;
  assign printer_valid = SLOT1 && scc_print && !serial_loopback && !reset;
  scc_iigs_wrapper scc_inst(
            .printer_valid(scc_print), .printer_byte(printer_byte),""")
    t = replace(t, "reg hdd_expansion_owner=1'b0;", """reg hdd_expansion_owner=1'b0;
reg ssc_expansion_owner=1'b0;
wire ssc_expansion_select=ssc_expansion_owner && mapped_cxxx &&
    !CXROM && !INTC8ROM && SLTROMSEL[1] && addr_bef[15:11]==5'b11001;
// /DEVSEL for the four ROMless Ethernet registers is independent of
// slot ROM selection. Nothing else steals internal printer firmware.
wire slot1_io = mapped_cxxx && addr_bef[15:4]==12'hc09 &&
    (addr_bef[3:2]==2'b01 || (device_select[1] &&
      (addr_bef[3] || addr_bef[3:0]==1 || addr_bef[3:0]==2)));
wire slot1_rom = io_select[1] || ssc_expansion_select;
wire slot1_cycle = SLOT1 && valid && (slot1_io || (slot1_rom && !we));
always @(posedge CLK_14M) begin
    if (reset) ssc_expansion_owner<=0;
    else if (bus_phi2 && valid && !hdd_dma && mapped_cxxx) begin
        if (addr_bef==16'hcfff) ssc_expansion_owner<=0;
        else if (addr_bef>=16'hc100 && addr_bef<16'hc800)
            ssc_expansion_owner<=io_select[1];
    end
end""")
    t = replace(t, """always @(posedge CLK_14M) begin
    if (reset) begin native_read_data<=0; native_return_toggle<=0; end
    else if (EXTERNAL_CPU && NATIVE_COMMIT && !hdd_dma) begin
        native_read_data<=cpu_din;
        native_return_toggle<=~native_return_toggle;
    end
end""", """// Only one native commit per CPU access. Keep the mailbox alive across
// warm reset and consume an abandoned response before accepting new work.
reg slot1_busy=0, slot1_discard=0;
always @(posedge CLK_14M) begin
    if (slot1_valid && slot1_ready) slot1_valid<=0;
    if (SLOT1 && slot1_reply_valid) begin
        slot1_busy<=0;
        slot1_discard<=0;
    end
    if (reset) begin
        native_read_data<=0;
        native_return_toggle<=0;
        slot1_discard<=slot1_busy && !slot1_reply_valid;
    end else if (SLOT1 && slot1_busy && slot1_reply_valid && !slot1_discard) begin
        native_read_data<=slot1_reply;
        native_return_toggle<=~native_return_toggle;
    end else if (EXTERNAL_CPU && NATIVE_COMMIT && !hdd_dma) begin
        if (slot1_cycle) begin
            slot1_request<={slot1_rom,we,addr_bef[11:0],cpu_bus_write_byte};
            slot1_valid<=1;
            slot1_busy<=1;
        end else begin
            native_read_data<=cpu_din;
            native_return_toggle<=~native_return_toggle;
        end
    end
end""")
    result["iigs.sv"] = replace(t, "assign cpu_native_hold = external_accel && native_snd_sel && snd_busy;",
        "assign cpu_native_hold = (SLOT1 && slot1_busy) || (external_accel && native_snd_sel && snd_busy);")


def outputs() -> dict[str, str]:
    result = {"iigs.sv": generate_fast_floppy_iigs(generate_iigs()), "vgc.sv": generate_vgc(), "adb.sv": generate_adb(),
            "hdd.sv": generate_hdd(), "prtc.sv": generate_prtc(), "bram.sv": generate_bram(),
            "clock_divider.sv": generate_clock_divider(),
            "runtime_rom.sv": generate_runtime_rom(), "twgs_card.sv": normalize(generate_twgs()),
            "woz_floppy_controller.sv": generate_woz(), "iir_filter.sv": generate_iir(),
            "es5503.sv": generate_es5503(), "scc8530.sv": generate_scc(),
            "rxuart.sv": generate_uart("rxuart"), "txuart.sv": generate_uart("txuart"),
            "P65C816.sv": generate_cpu(), "mcode.sv": generate_mcode(),
            "AddSubBCD.sv": generate_addsub_bcd(), "ALU.sv": generate_alu(),
            "zipgs_regs.sv": generate_zipgs(), "sound.sv": generate_sound(), "soundglu.sv": generate_soundglu(),
            "flux_drive.sv": generate_flux_drive(), "iwm_flux.sv": generate_iwm_flux(),
            "iwm_woz.sv": generate_iwm_woz(), "mmu.sv": generate_mmu(),
            "smartport_dev.sv": upstream('rtl/smartport_dev.v')}
    for name in ('iwm_woz','iwm_flux','flux_drive','woz_floppy_controller','smartport_dev'):
        result[name+'.sv']=generate_enabled_floppy(result[name+'.sv'],name)
    result["flux_drive.sv"]=parallel_flux_position(result["flux_drive.sv"])
    generate_track_length_geometry(result)

    # Publish each memory-to-sector DMA byte before the gated native RAM edge.
    # The controller still writes the sector RAM at its original phi0 strobe.
    hdd=replace(result["hdd.sv"], "parameter EXTERNAL_BUS=0", "parameter EXTERNAL_BUS=0, parameter STAGE_DMA_DATA=0")
    hdd=replace(hdd, "input CLK_14M,phi0,", "input [7:0] dma_read_data=8'd0, input CLK_14M,phi0,")
    result["hdd.sv"]=replace(hdd, ".data_b(D_IN)", ".data_b(STAGE_DMA_DATA ? dma_read_data : D_IN)")
    iigs=replace(result["iigs.sv"], "    hdd #(.EXTERNAL_BUS(EXTERNAL_CPU)) hdd(", """    reg [7:0] hdd_dma_read_q;
    always @(posedge CPU_CLK)
        if (EXTERNAL_CPU && hdd_dma && !NATIVE_EDGE) hdd_dma_read_q<=cpu_din;
    hdd #(.EXTERNAL_BUS(EXTERNAL_CPU),.STAGE_DMA_DATA(EXTERNAL_CPU)) hdd(
        .dma_read_data(hdd_dma_read_q),""")
    # Peripheral writes need only the CPU or HDD write driver. The original
    # bidirectional bus also carries memory and SCC data during DMA reads.
    # Keep those read drivers connected to HDD and all other read consumers.
    iigs=replace(iigs,"  // IO side effects (reset, write, address-sensitive)", """  wire [7:0] io_write_data = EXTERNAL_CPU ? cpu_bus_write_byte : dout;

  // IO side effects (reset, write, address-sensitive)""")
    start=iigs.index("      if (we)\n        // write")
    end=iigs.index("      else\n        begin\n          // read",start)
    writes=iigs[start:end]
    writes=re.sub(r'("[^"\n]*"|//[^\n]*$)|\bdout\b',
                  lambda m:m[1] if m[1] is not None else "io_write_data",writes,flags=re.MULTILINE)
    result["iigs.sv"]=iigs[:start]+writes+iigs[end:]

    cpu=result["P65C816.sv"]
    cpu=replace(cpu,'parameter SPLIT_READ=0','parameter SPLIT_READ=0, STAGE_ADDRESS=0')
    cpu=replace(cpu,'wire [3:0] bank_mode;', 'wire [3:0] bank_mode,staged_bank;')
    cpu=replace(cpu,'.BANK_MODE(bank_mode)', '.BANK_MODE(bank_mode),.STAGED_BANK(staged_bank)')
    cpu=replace(cpu,'   input DIN_USE_L0=0,','   input DIN_USE_L0=0,\n   output ADDRESS_READY,')
    cpu=replace(cpu,'   assign A_OUT={bank,word_addr,quick_low};', """   wire [23:0] full_addr={bank,word_addr,quick_low};
   if (STAGE_ADDRESS) begin : g_staged_address
      // Program fetches and unadjusted data addresses feed the bus directly.
      // For an increment, stack or vector cycle, the memory system waits for
      // the complete address register before it begins a transaction.
      // A carried AB:AA already waits one edge for the full address.
      // Reuse that bank instead of selecting a second, separately held
      // AB through the previous cycle's clock-enable feedback.
      reg captured;
      reg [23:0] computed_addr;
      wire use_computed_bank=staged_bank[3] || (staged_bank[2] && AA[16]);
      wire [7:0] selected_bank=({8{staged_bank[0]}} & PBR) |
          ({8{staged_bank[1]}} & DBR) | ({8{staged_bank[2] && !AA[16]}} & AB) |
          ({8{use_computed_bank}} & computed_addr[23:16]);
      wire [15:0] direct_offset=({16{low_mode[0]}} & PC) |
          ({16{low_mode[1]}} & AA[15:0]) | ({16{low_mode[4]}} & DX);
      // A raw AB:AA access with idle address-generator controls leaves AA,
      // its bank carry and AB intact. While that byte is on the direct bus,
      // its registered neighbor can serve the following AB:AA+1 cycle.
      wire first_long_byte = low_mode[1] && bank_mode[2] && !AA[16] &&
          MC.ADDR_CTRL==0 && !MC.IND_CTRL[1];
      reg previous_long_byte;
      always @(posedge CLK or negedge RST_N)
         if (!RST_N) previous_long_byte<=0;
         else previous_long_byte<=first_long_byte;
      wire next_long_byte=previous_long_byte && low_mode[2] && bank_mode[2];
      wire [7:0] neighbor_bank=(&AA[15:0]) ? AB+8'd1 : AB;
      always @(posedge CLK)
         computed_addr<=first_long_byte ? {neighbor_bank,aa1} : full_addr;
      always @(posedge CLK or negedge RST_N)
         if (!RST_N) captured<=0;
         else captured<=!CE;
      assign ADDRESS_READY=!use_computed_bank || captured || next_long_byte;
      assign A_OUT={selected_bank,staged_bank[3] ? computed_addr[15:0] : direct_offset};
   end else begin
      assign ADDRESS_READY=1;
      assign A_OUT=full_addr;
   end""")
    cpu=replace(cpu,'if (RST_N && A_OUT != ADDR_BUS)','if (RST_N && ADDRESS_READY && A_OUT != ADDR_BUS)')
    result["P65C816.sv"]=cpu
    iigs=result["iigs.sv"]
    iigs=replace(iigs,'parameter SPLIT_READ=0','parameter STAGE_CPU_ADDRESS=0, parameter SPLIT_READ=0')
    iigs=replace(iigs,'output cpu_fast_cycle,','output cpu_fast_cycle,\noutput cpu_address_ready,')
    iigs=replace(iigs,'logic               cpu_we_n;','wire cpu_we_raw_n;\n  wire cpu_we_n=cpu_we_raw_n || !cpu_address_ready;')
    iigs=replace(iigs,'assign valid = cpu_vpa | cpu_vda;','assign valid = cpu_address_ready && (cpu_vpa || cpu_vda);')
    iigs=replace(iigs,'assign cpu_valid = cpu_vpa | cpu_vda | hdd_dma;','assign cpu_valid = valid || hdd_dma;')
    iigs=replace(iigs,'P65C816 #(.SPLIT_READ(SPLIT_READ)) cpu(','P65C816 #(.SPLIT_READ(SPLIT_READ),.STAGE_ADDRESS(STAGE_CPU_ADDRESS)) cpu(\n              .ADDRESS_READY(cpu_address_ready),')
    iigs=replace(iigs,'.WE(cpu_we_n),','.WE(cpu_we_raw_n),')
    iigs=replace(iigs,"output cpu_address_ready,","output cpu_address_ready,\noutput cpu_program_read,")
    iigs=replace(iigs,"assign cpu_valid = valid || hdd_dma;",
                 "assign cpu_program_read = cpu_address_ready && cpu_vpa && cpu_we_n && !hdd_dma;\nassign cpu_valid = valid || hdd_dma;")
    result["iigs.sv"]=iigs
    woz=result["woz_floppy_controller.sv"]
    woz=replace(woz,"    parameter BRAM_ADDR_WIDTH =", """    // The IIgs adapter drains each asserted drive write on a backend edge.
    // Other users may pause a write by withholding the bit-clock enable.
    parameter DRAINED_BIT_WRITES=0,
    parameter BRAM_ADDR_WIDTH =""")
    woz=woz.replace(".wren_b(BIT_CLOCK_ENABLE && mapped_bit_we",
                    ".wren_b((DRAINED_BIT_WRITES || BIT_CLOCK_ENABLE) && mapped_bit_we")
    result["woz_floppy_controller.sv"]=woz
    iigs=result["iigs.sv"]
    # External HDD sector RAM takes its DMA read data from the staged byte.
    # Only host register writes consume the regular input in that mode.
    result["iigs.sv"]=replace(iigs,".D_IN(dout),\n        .D_OUT(HDD_DO)",
        ".D_IN(EXTERNAL_CPU ? cpu_bus_write_byte : dout),\n        .D_OUT(HDD_DO)")
    iigs=result["iigs.sv"]
    iigs=replace(iigs,"output cpu_fast_cycle,", """output cpu_fast_cycle,
output cpu_read_cycle, cpu_ddr_read, cpu_ddr_write,""")
    iigs=replace(iigs,"assign cpu_memory_cycle = cpu_valid", """// These grants apply only to the CPU. DMA retains its physical MMU
// request and can never advance the CPU or the virtual disk timeline.
assign cpu_read_cycle = valid && cpu_we_n;
assign cpu_ddr_read = cpu_read_cycle && cpu_ddr_request;
assign cpu_ddr_write = valid && !cpu_we_n && cpu_direct_ram && !cpu_mega2_bank;
assign cpu_memory_cycle = cpu_valid""")
    result["iigs.sv"]=iigs
    iigs=replace(result["iigs.sv"],"parameter STAGE_CPU_ADDRESS=0",
                 "parameter EXCLUSIVE_IWM_BUS=0, parameter STAGE_CPU_ADDRESS=0")
    result["iigs.sv"]=replace(iigs,"(NATIVE_COMMIT && !hdd_dma && NATIVE_EDGE)",
        "(NATIVE_COMMIT && (EXCLUSIVE_IWM_BUS || !hdd_dma) && NATIVE_EDGE)")
    add_slot1(result)
    return result

def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="verify committed ports reproduce exactly")
    parser.add_argument("--build-hdd-rom", action="store_true", help="assemble source-built SmartPort controller firmware with ACME")
    parser.add_argument("--acme", default="C:/Users/hasse/tools/acme/acme.exe" if sys.platform=="win32" else "acme")
    parser.add_argument("--asset-dir", type=Path, default=ROOT / "build/apple-iigs-assets")
    args = parser.parse_args()
    generated = outputs()
    PORTS.mkdir(parents=True, exist_ok=True)
    for name, text in generated.items():
        target = PORTS / name
        if args.check:
            existing = target.read_text(encoding="utf-8") if target.exists() else ""
            if existing != text:
                sys.stderr.writelines(difflib.unified_diff(existing.splitlines(True), text.splitlines(True), fromfile=str(target), tofile="reproduced"))
                raise ValueError(f"IIgs port is not reproducible: {name}")
        else:
            target.write_text(text, encoding="utf-8", newline="\n")
    if args.build_hdd_rom:
        from build_apple_iigs_smartport_rom import build
        print(f"SmartPort controller ROM assembled: {build(args.asset_dir, args.acme)}")
    print(f"Apple IIgs ports: {len(generated)} files {'verified' if args.check else 'reproduced'}")
    return 0

if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f"ERROR: {error}", file=sys.stderr)
        raise SystemExit(1)
