#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Reproduce AP68040's Xilinx RAM templates and Amiga cache policy."""
import argparse
from pathlib import Path
import hashlib
import json
import re

from port_amiga_core import replace_once

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "third_party/amiga/ap68040/rtl"
TARGET = ROOT / "hdl/core/amiga/ap68040"


def ram(text):
    text = text.replace('ramstyle = "M10K, no_rw_check"', 'ram_style = "block"')
    text = text.replace('ramstyle = "MLAB, no_rw_check"', 'ram_style = "distributed"')
    text = replace_once(text, "genvar gs, gb;", "genvar gs;")
    text = replace_once(text, 'logic [SL-1:0][7:0] mem', 'logic [SL*8-1:0] mem')
    text = replace_once(text, """			for (gb = 0; gb < SL; gb++) begin : g_b
				always_ff @(posedge clk)
					if (we && wbe[gs*SL + gb]) mem[waddr][gb] <= wdata[(gs*SL + gb)*8 +: 8];
			end
			always_ff @(posedge clk) qr[gs*SL*8 +: SL*8] <= mem[raddr];""", """			always @(posedge clk) begin
				for (int byte_lane = 0; byte_lane < SL; byte_lane++)
					if (we && wbe[gs*SL + byte_lane])
						mem[waddr][8*byte_lane +: 8] <= wdata[8*(gs*SL + byte_lane) +: 8];
				qr[gs*SL*8 +: SL*8] <= mem[raddr];
			end""")
    text = replace_once(text, """	always_ff @(posedge clk) begin
		if (we_a) mem[addr_a] <= wd_a;
		if (we_b) mem[addr_b] <= wd_b;
		qa_r <= mem[addr_a];
		qb_r <= mem[addr_b];
		ra   <= addr_a;""", """	// Suppress A's physical write on a collision. The registered bypass
	// below still forwards B's value to both ports on that cycle.
	always @(posedge clk) begin
		if (we_a && !(we_b && addr_a == addr_b)) mem[addr_a] <= wd_a;
		qa_r <= mem[addr_a];
	end
	always @(posedge clk) begin
		if (we_b) mem[addr_b] <= wd_b;
		qb_r <= mem[addr_b];
	end
	always_ff @(posedge clk) begin
		ra   <= addr_a;""")
    return text


def amiga_cache_ports(name, text):
    # Chip RAM is shared with DMA. Cache only configured Fast RAM after
    # address translation and before selecting a bus size.
    text = replace_once(text, "\tinput  logic        clk,",
                        "\tinput  logic [7:0]  amiga_fast_top,\n"
                        "\tinput  logic        amiga_fast16_enabled,\n"
                        "\tinput  logic [7:0]  amiga_fast16_base,\n\tinput  logic        clk,")
    if name != "ap68040_dmu.sv":
        text = replace_once(text, "\tinput  logic [7:0]  amiga_fast_top,",
                            "\tinput  logic        amiga_kick_mapped,\n\tinput  logic [7:0]  amiga_fast_top,")
    if name == "ap68040.sv":
        for instance in ("dmu", "fetch"):
            text = replace_once(text, f" {instance} (",
                                f" {instance} (\n\t.amiga_fast_top(amiga_fast_top),"
                                "\n\t.amiga_fast16_enabled(amiga_fast16_enabled),"
                                "\n\t.amiga_fast16_base(amiga_fast16_base),")
        text = replace_once(text, " fetch (", " fetch (\n\t.amiga_kick_mapped(amiga_kick_mapped),")
    elif name == "ap68040_dmu.sv":
        # A translated, aligned longword store with no resident line has
        # neither a second part nor a cache update. Capture its bus command
        # when the writeback engine grants the store. Completion and faults
        # still go through the ordinary BIU and E_W_DONE.
        text = replace_once(text, "else if (wb_slow)\n\t\t\t\te_st <= E_W_START;", """else if (wb_slow) begin
                if (m4.r.mem == M_ST && m4.r.msz == SZ_L && m4.r.a[1:0] == 0 &&
                    m4.x.ok && !m4.x.flt && !m4.x.hit && !m4.r.lock && !m4.split) begin
                    e_part <= 1'b0;
                    bo_err <= 1'b0;
                    bo.line <= 1'b0; bo.rd <= 1'b0;
                    bo.tt <= fc_tt(m4.r.fc); bo.tm <= fc_tm(m4.r.fc);
                    bo.upa <= m4.x.upa; bo.ci <= m4.x.cm[1];
                    bo.lock <= 1'b0; bo.locke <= m4.r.locke;
                    bo.ack <= m4.r.ack; bo.tln <= 0;
                    bo_pa <= m4.x.pa; bo_left <= 3'd4; bo_wd <= st_data;
                    e_ret <= E_W_DONE; e_st <= E_BUS;
                end else e_st <= E_W_START;
            end""")
        text = replace_once(text, "\ttg = x.pa[31:10];", """	if (!(amiga_fast16_enabled && x.pa[31:24] == amiga_fast16_base) &&
	    (x.pa[31:24] != 0 || x.pa[23:16] < 8'h20 || x.pa[23:16] >= amiga_fast_top))
		x.cm = 2'b11;
	tg = x.pa[31:10];""")
    else:
        text = replace_once(text, "\tx_cach = x_ok && ic_en && !x_cm[1];",
                            """	if (!(kick_cache_ready && amiga_kick_mapped &&
	      (x_pa[31:19] == 13'h01f || x_pa[31:19] == 13'h01c)) &&
	    !(amiga_fast16_enabled && x_pa[31:24] == amiga_fast16_base) &&
	    (x_pa[31:24] != 0 || x_pa[23:16] < 8'h20 || x_pa[23:16] >= amiga_fast_top))
		x_cm = 2'b11;
	x_cach = x_ok && ic_en && !x_cm[1];""")
        # The 040 normally preserves its cache over reset. A board ROM reload
        # can replace bytes at the same physical address. Reuse the existing
        # 64-set sweep before admitting ROM hits or starting a new ROM fill.
        text = replace_once(text, "logic          inv_rst;", """logic          kick_cache_ready;
wire           kick_sweep = amiga_kick_mapped && !kick_cache_ready;
logic          inv_rst;""")
        text = replace_once(text, "!inv_busy && !sn_inv && room",
                            "!inv_busy && !sn_inv && !kick_sweep && room")
        text = replace_once(text, "if (!nreset) begin\n\t\tcnt", "if (!nreset) begin\n\t\tkick_cache_ready <= 1'b0;\n\t\tcnt")
        text = replace_once(text, "if ((ic_inv || sn_inv) &&", """if (!amiga_kick_mapped) kick_cache_ready <= 1'b0;
		if (kick_sweep && !ic_inv && !sn_inv && !inv_busy && !inv_hold && st != S_FILL && !c_we) begin
			inv_scope <= 2'd3;
			inv_rst <= 1'b1;
			inv_sn <= 1'b0;
			inv_busy <= 1'b1;
			inv_ph <= 1'b0;
			inv_i <= '0;
		end
		if ((ic_inv || sn_inv) &&""")
        text = replace_once(text, "ic_inv_done <= !inv_sn && !inv_rst;",
                            "if (inv_rst) kick_cache_ready <= amiga_kick_mapped;\n\t\t\t\t\tic_inv_done <= !inv_sn && !inv_rst;")
    return text


def fast_ram_fill(name, text):
    # The bridge holds its full line stable from TA until the next transfer.
    # BIU still arbitrates the transaction and qualifies the client's reply.
    if name == "ap68040.sv":
        text = replace_once(text, "input  logic        bclk_en,", """input  logic        bclk_en,
    input  logic        amiga_line_ack,
    input  logic [127:0] amiga_line_data,
    output logic        amiga_data_owner,""")
        text = replace_once(text, "logic [31:0]   b_rdata;", """logic [31:0]   b_rdata;
logic          b_whole_line;""")
        text = replace_once(text, " biu (", """ biu (
    .amiga_line_ack(amiga_line_ack), .amiga_data_owner(amiga_data_owner),
    .amiga_line_valid(b_whole_line),""")
        return replace_once(text, " dmu (", """ dmu (
    .amiga_line_valid(b_whole_line), .amiga_line_data(amiga_line_data),""")
    if name == "ap68040_biu.sv":
        text = replace_once(text, "input  logic              bclk_en,", """input  logic              bclk_en,
    input  logic              amiga_line_ack,
    output logic              amiga_line_valid, amiga_data_owner,""")
        text = replace_once(text, "wire  [127:0] cur_wd", """assign amiga_data_owner = (cur_c == 0);
wire  [127:0] cur_wd""")
        text = replace_once(text, "rvalid <= 1'b0;", """rvalid <= 1'b0;
    amiga_line_valid <= 1'b0;""")
        return replace_once(text, "if (!is_line || beat == 2'd3) begin", """// The Amiga bridge can acknowledge an entire Fast RAM data
                    // line on its first TA. The ordinary beat stream is unchanged.
                    if (amiga_line_ack) amiga_line_valid <= 1'b1;
                    if (amiga_line_ack || !is_line || beat == 2'd3) begin""")
    if name != "ap68040_dmu.sv":
        return text
    text = replace_once(text, "input  logic [7:0]  amiga_fast_top,", """input  logic        amiga_line_valid,
    input  logic [127:0] amiga_line_data,
    input  logic [7:0]  amiga_fast_top,""")
    # Leave all the existing eligibility checks for cacheable, non-split,
    # non-locked data reads intact. Start replacement one state earlier for
    # a translated Fast16 miss with no pending older store to that line.
    text = replace_once(text, "if (m2.sfast) begin", """if (amiga_fast16_enabled && m2.x.pa[31:24] == amiga_fast16_base &&
                m2.r.mem == M_LD && m2.r.msz == SZ_L && m2.r.a[1:0] == 0 &&
                m2.x.ok && !m2.x.flt && !m2.x.hit && !m2.x.cm[1] &&
                dc_look && dc_en && !m2.r.noalloc && !m2.r.lock && !m2.r.ack &&
                !hz && !e_kill && !kill_now) begin
                f_set <= m2.r.a[9:4];
                f_tag <= m2.x.pa[31:10];
                f_way <= victim(lve_q, rrc);
                e_sret <= E_S_XL;
                e_st <= E_FILL;
            end
            else if (m2.sfast) begin""")
    text = replace_once(text, "bo_line[127 - 32*b_rbeat -: 32] <= b_rdata;\n\t\t\t\t\tbo_got[b_rbeat] <= 1'b1;", """if (amiga_line_valid) begin
                        bo_line <= amiga_line_data;
                        bo_got <= 4'b1111;
                    end else begin
                        bo_line[127 - 32*b_rbeat -: 32] <= b_rdata;
                        bo_got[b_rbeat] <= 1'b1;
                    end
                    if (b_rbeat == bo_pa[3:2]) bo_rd <= b_rdata;""")
    return replace_once(text, "else if (pv_v) e_st <= E_PUSHV_B;", """else if (pv_v) e_st <= E_PUSHV_B;
            else if (amiga_fast16_enabled && e_x.pa[31:24] == amiga_fast16_base &&
                     m2.r.mem == M_LD && m2.r.msz == SZ_L && !e_va[1:0] &&
                     !m2.split && e_sret == E_S_XL && !e_kill && !pbe_r) begin
                // The critical word is already registered. Install the line
                // and publish the load together; younger accesses still see
                // the normal write-port and stale-lookup interlocks.
                m2.x.hit <= 1'b1;
                m2.x.way <= f_way;
                e_ldata <= bo_rd;
                e_dc2_done <= 1'b1;
                e_job <= 1'b0;
                steal <= 1'b0;
                e_st <= E_IDLE;
            end""")


def declare_before(text, declarations, anchor):
    for declaration in declarations:
        text = replace_once(text, declaration, "")
    return replace_once(text, anchor, "".join(declarations) + anchor)


def fetch_window(text):
    # Append at the old tail independently of the late decoder consume count.
    # The only operation left after decode is selection among eight offsets.
    # Extra slots absorb refills while D1 is stalled or consumes extensions.
    text = replace_once(text, "localparam int QN = 8;", "localparam int QN = 12;")
    text = replace_once(text, "ap68040_pdrom pdrom (", """logic [19:0] appended [QN+7];
always_comb begin
    for (int i = 0; i < QN+7; i++) begin
        appended[i] = '0;
        if (i < QN) appended[i] = {qw[i], qf[i], qd[i], qa[i], qb[i]};
        if (5'(i) == cnt && f3_n != 0)
            appended[i] = {f3_w[0], f3_f, f3_d, f3_a, f3_b[0]};
        if (5'(i) == cnt + 5'd1 && f3_n == 2)
            appended[i] = {f3_w[1], f3_f, f3_d, f3_a, f3_b[1]};
    end
end
ap68040_pdrom pdrom (""")
    start = text.index("\t\tfor (int i = 0; i < QN; i++) begin\n\t\t\tlogic [5:0] src;")
    end = text.index("\t\tcnt   <= keep", start)
    original = text[start:end]
    return replace_once(text, original, """\t\tfor (int i = 0; i < QN; i++)
\t\t\t{qw[i], qf[i], qd[i], qa[i], qb[i]} <= appended[5'(i) + {2'b0,consume}];
\t\t// synthesis translate_off
\t\tfor (int i = 0; i < QN; i++) begin
\t\t\tif (5'(i) < keep) qps[i] <= qps[i + int'(consume)];
\t\t\telse if (5'(i) - keep < {3'b0,f3_n}) qps[i] <= f3_p[(i - int'(keep)) & 1];
\t\tend
\t\t// synthesis translate_on
""")


def vivado_net_binding(name, text):
    # A reference from an instance can create an implicit wire instead of
    # finding the later variable. In a generate scope Vivado then drops the
    # affected cache/ATC ways. Declare the connections before their instances.
    if name in ("ap68040.sv", "ap68040_backend.sv"):
        text = replace_once(text, "\tinput  logic        clk,",
                            "\toutput logic [5:0]  amiga_pipeline_events,\n\tinput  logic        clk,")
    if name == "ap68040.sv":
        text = replace_once(text, " be (", " be (\n\t.amiga_pipeline_events(amiga_pipeline_events),")
        instances = re.findall(r"^ap68040_\w+.*?\n\);", text, re.M | re.S)
        if len(instances) != 7:
            raise ValueError("Unexpected AP68040 top-level instance list")
        for instance in instances:
            text = replace_once(text, instance, "")
        return replace_once(text, "\nendmodule", "\n" + "\n".join(instances) + "\nendmodule")
    if name == "ap68040_atc.sv":
        return declare_before(text, ("logic [1:0] wway;\n",), "genvar w;")
    if name == "ap68040_fetch.sv":
        text = fetch_window(text)
        return declare_before(text, ("logic [31:0] m_pa;\n", "logic  [1:0] m_way;\n"), "genvar gw;")
    if name == "ap68040_decode.sv":
        return declare_before(text, ("logic        bw_we;\n", "logic  [7:0] bw_wa;\n",
                                     "logic  [1:0] bw_wd;\n"), "logic  [1:0] bht_q;")
    if name == "ap68040_fpif.sv":
        return declare_before(text, ("logic [2:0] n_srcr, n_dstr, n_class, n_fmt;\n",
                                     "logic [6:0] n_opm;\n"), "ap040_fpu #")
    if name == "ap68040_backend.sv":
        text = replace_once(text, "\nendmodule", """
// Passive PCLK taps. Local stall causes can overlap across pipeline stages.
assign amiga_pipeline_events = {in_rdy && !in_v, ag_v && ag_hold,
                                dc1_v && dm_hold1, dc2_hold,
                                wb_v && !wb_is_exc && wb_st && !dm_st_rdy, adv_wb};
endmodule""")
        return declare_before(text, ("logic [31:0] ex_latch;\n",),
                              "logic [31:0] ex_a,  ex_b,  ex_ea,  ex_ld;")
    return text


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    manifest = json.loads((ROOT / "provenance/ap68040.import.json").read_text(encoding="utf-8"))
    for name, digest in manifest["files"].items():
        if hashlib.sha256((SOURCE.parent / name).read_bytes()).hexdigest() != digest:
            raise SystemExit(f"Pinned AP68040 source changed: {name}")
    if not args.check:
        TARGET.mkdir(parents=True, exist_ok=True)
    for name in ("ap68040.sv", "ap68040_atc.sv", "ap68040_backend.sv",
                 "ap68040_dmu.sv", "ap68040_fetch.sv", "ap68040_fpif.sv",
                 "ap68040_biu.sv", "ap68040_ram.sv", "ap68040_decode.sv", "ap68040_useq.sv"):
        text = (SOURCE / name).read_text(encoding="utf-8")
        if name in ("ap68040.sv", "ap68040_dmu.sv", "ap68040_fetch.sv"):
            text = amiga_cache_ports(name, text)
        if name == "ap68040_ram.sv":
            text = ram(text)
        text = fast_ram_fill(name, text)
        text = vivado_net_binding(name, text)
        text = text.replace('romstyle = "M10K"', 'rom_style = "block"')
        text = "// Reproduced by scripts/port_amiga_ap68040.py.\n" + text
        output = TARGET / name
        if args.check:
            if output.read_text(encoding="utf-8") != text:
                raise SystemExit(f"AP68040 port differs from its pinned source: {name}")
        else:
            output.write_text(text, encoding="utf-8", newline="\n")


if __name__ == "__main__":
    main()
