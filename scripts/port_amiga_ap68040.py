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
                        "\tinput  logic        amiga_z3_fast_enabled,\n"
                        "\tinput  logic [3:0]  amiga_z3_fast_base,\n\tinput  logic        clk,")
    if name != "ap68040_dmu.sv":
        text = replace_once(text, "\tinput  logic [7:0]  amiga_fast_top,",
                            "\tinput  logic        amiga_kick_mapped,\n\tinput  logic [7:0]  amiga_fast_top,")
    if name == "ap68040.sv":
        for instance in ("dmu", "fetch"):
            text = replace_once(text, f" {instance} (",
                                f" {instance} (\n\t.amiga_fast_top(amiga_fast_top),"
                                "\n\t.amiga_z3_fast_enabled(amiga_z3_fast_enabled),"
                                "\n\t.amiga_z3_fast_base(amiga_z3_fast_base),")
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
        text = replace_once(text, "\ttg = x.pa[31:10];", """	if (!(amiga_z3_fast_enabled && x.pa[31:28] == amiga_z3_fast_base) &&
	    (x.pa[31:24] != 0 || x.pa[23:16] < 8'h20 || x.pa[23:16] >= amiga_fast_top))
		x.cm = 2'b11;
	tg = x.pa[31:10];""")
    else:
        text = replace_once(text, "\tx_cach = x_ok && ic_en && !x_cm[1];",
                            """	if (!(kick_cache_ready && amiga_kick_mapped &&
	      (x_pa[31:19] == 13'h01f || x_pa[31:19] == 13'h01c)) &&
	    !(amiga_z3_fast_enabled && x_pa[31:28] == amiga_z3_fast_base) &&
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
    # a translated Zorro III miss with no pending older store to that line.
    text = replace_once(text, "wire [31:0] fast_data =", """wire aligned_load = m2.r.mem == M_LD &&
    (m2.r.msz == SZ_B || (m2.r.msz == SZ_W && !m2.r.a[0]) ||
     (m2.r.msz == SZ_L && m2.r.a[1:0] == 0));
wire [31:0] fast_data =""")
    text = replace_once(text, "if (m2.sfast) begin", """if (amiga_z3_fast_enabled && m2.x.pa[31:28] == amiga_z3_fast_base &&
                aligned_load &&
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
            else if (amiga_z3_fast_enabled && e_x.pa[31:28] == amiga_z3_fast_base &&
                     aligned_load &&
                     !m2.split && e_sret == E_S_XL && !e_kill && !pbe_r) begin
                // The critical word is already registered. Install the line
                // and publish the load together; younger accesses still see
                // the normal write-port and stale-lookup interlocks.
                m2.x.hit <= 1'b1;
                m2.x.way <= f_way;
                e_ldata <= grab(bo_rd, nbytes(m2.r.msz), e_va[1:0]);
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
    # The predecode ring has two physical eight-entry banks. Let its pointers
    # wrap at sixteen even though the instruction window holds twelve words.
    # Write addresses depend on the old tail, never on this cycle's consume.
    text = replace_once(text, "qwrap(5'(qh) + {2'b00, consume})", "qh + {1'b0, consume}")
    text = replace_once(text, "logic  [3:0]   qh;", "logic [3:0] qt;                // registered append address\nlogic  [3:0]   qh;")
    text = replace_once(text, "qh  <= '0;", "qh  <= '0;\n\t\tqt  <= '0;")
    text = replace_once(text, "qh  <= qh_n;", "qh  <= qh_n;\n\t\t\tqt <= qt + {2'b0, f3_n};")
    text = replace_once(text, "if (redir_any) begin\n\t\t\tcnt", "if (redir_any) begin\n\t\t\tqt <= qh_n;\n\t\t\tcnt")
    text = replace_once(text, "qwrap(5'(qh) + cnt)", "qt")
    text = replace_once(text, "always_ff @(posedge clk)\n\tif (nreset && cnt != 5'd0 && qp0", """always_ff @(posedge clk)
    if (nreset && qt !== (qh + cnt[3:0]))
        $fatal(1, "AP68040 predecode tail mismatch");
always_ff @(posedge clk)
\tif (nreset && cnt != 5'd0 && qp0""")
    text = replace_once(text, "qwrap(5'(qh) + cnt + 5'd1)", "w0 + 4'd1")
    start = text.index("function automatic logic [3:0] qwrap")
    text = text[:start] + text[text.index("endfunction", start) + len("endfunction"):]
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


def sequencer_control(text):
    # Read a few steering bits alongside the wide ROM. The two effective
    # addresses and the MOVEM mask can be examined before operand expansion.
    text = replace_once(text, "logic        dbg_dm;", """typedef struct packed {
    logic plain_last, last_word, jump_word;
    logic ea0, ea1, first1, force1;
    logic loop_load, loop_store;
    logic operand0, operand1, generate0, generate1, defer_update;
} steer_t;

function automatic steer_t steering(input uword_t w);
    steer_t s;
    s = '0;
    s.plain_last = w.last && !w.loop && w.jc == JC_NEVER;
    s.last_word = w.last;
    s.jump_word = w.jc != JC_NEVER;
    s.loop_load = w.loop && w.d == S_MVR;
    s.loop_store = w.loop && w.d != S_MVR;
    s.operand0 = w.a == S_EA0 || w.b == S_EA0 || w.d == S_EA0;
    s.operand1 = w.a == S_EA1 || w.b == S_EA1 || w.d == S_EA1;
    s.generate0 = w.ag == AGM_EA0 || w.ag == AGM_LEA0 || w.ag == AGM_FEA;
    s.generate1 = w.ag == AGM_EA1;
    s.defer_update = w.noupd;
    case (w.ag)
        AGM_EA0, AGM_LEA0, AGM_FEA: s.ea0 = 1'b1;
        AGM_EA1: begin s.ea1 = 1'b1; s.force1 = 1'b1; end
        default: begin
            s.ea0 = w.a == S_EA0 || w.b == S_EA0 || w.d == S_EA0;
            s.ea1 = w.a == S_EA1 || w.b == S_EA1 || w.d == S_EA1;
            s.first1 = w.a == S_EA1 || (w.a != S_EA0 && w.b == S_EA1);
        end
    endcase
    return s;
endfunction

steer_t steer;
wire can_mem0 = !is_reg(src.ea0.m) && src.ea0.m != EM_IMM;
wire can_mem1 = !is_reg(src.ea1.m) && src.ea1.m != EM_IMM;
wire select_ea1 = steer.force1 ||
                  (steer.ea1 && can_mem1 && (steer.first1 || !steer.ea0 || !can_mem0));
wire pending0 = (src.ea0.m == EM_AX || src.ea0.m == EM_PCX) && src.ea0.mi != 0 && !ind0;
wire pending1 = (src.ea1.m == EM_AX || src.ea1.m == EM_PCX) && src.ea1.mi != 0 && !ind1;
wire pointer0 = steer.ea0 && pending0 && !(steer.first1 && steer.ea1 && can_mem1);
wire pointer1 = steer.ea1 && pending1 && (steer.first1 || !steer.ea0 || !can_mem0);

function automatic logic multiple4(input logic [3:0] bits);
    return (&bits[3:2]) || (&bits[1:0]) || ((|bits[3:2]) && (|bits[1:0]));
endfunction

wire [15:0] list = mv_act ? mv_mask : src.ext1;
wire [3:0] groups = {|list[15:12], |list[11:8], |list[7:4], |list[3:0]};
wire more_registers = multiple4(groups) || multiple4(list[15:12]) || multiple4(list[11:8]) ||
                      multiple4(list[7:4]) || multiple4(list[3:0]);
wire base_listed = src.ext1[{1'b1, src.ea0.r}];
wire fix_base = base_listed && (src.ea0.m == EM_AI || src.ea0.m == EM_AD16 ||
                                (src.ea0.m == EM_AX && !src.ea0.bs));
wire fix_index = (src.ea0.m == EM_AX || src.ea0.m == EM_PCX) && !src.ea0.is &&
                 src.ext1[{src.ea0.xa, src.ea0.xr}] &&
                 !(fix_base && src.ea0.xa && src.ea0.xr == src.ea0.r);
wire save_address = fix_base || fix_index || (src.ea0.m == EM_AIP && base_listed);
wire fixing = mv_act && mv_mask == 0;
wire auto0 = (src.ea0.m == EM_AIP || src.ea0.m == EM_APD) &&
             (steer.operand0 || steer.generate0);
wire auto1 = (src.ea1.m == EM_AIP || src.ea1.m == EM_APD) &&
             (steer.operand1 || steer.generate1);
wire shares_index = (src.ea1.m == EM_AX || src.ea1.m == EM_PCX) &&
                    !src.ea1.is && src.ea1.xa && src.ea1.xr == src.ea0.r;
wire auto_update = select_ea1 ? auto1 : (auto0 && (!steer.defer_update || shares_index));
wire repeat_load = fixing ? (fix_base && mv_fix == 0 && fix_index) :
                   (more_registers || fix_base || fix_index || (save_address && !mv_t11));
wire repeat_word = pointer0 || pointer1 || (steer.loop_load && repeat_load) ||
                   (steer.loop_store && more_registers);

logic        dbg_dm;""")
    text = replace_once(text, "logic [$bits(uword_t)-1:0] uw_raw;", """// The LUT ROM's output registers present EA selection and loop class at
// the start of the cycle, in parallel with the block RAM data.
(* rom_style = "distributed" *) logic [$bits(steer_t)-1:0] steer_rom [0:1023];
logic [$bits(steer_t)-1:0] steer_raw;
logic [$bits(uword_t)-1:0] uw_raw;""")
    # Both initializations share a block so simulation has a defined order.
    initial = '`include "gen/ap68040_ucode_init.svh"\nend\n'
    start = text.index("initial begin\n" + initial)
    end = text.index("always_ff @(posedge clk) uw_raw", start)
    declarations = text[start:end].split(initial, 1)[1]
    text = text[:start] + declarations + """initial begin
`include "gen/ap68040_ucode_init.svh"
    for (int i = 0; i < 1024; i++) steer_rom[i] = steering(uword_t'(urom[i]));
end
always_ff @(posedge clk) steer_raw <= steer_rom[na];
assign steer = steer_t'(steer_raw);
""" + text[end:]
    first = text.index("\tme_ea1 = oa.mem")
    last = text.index("\tme_sp ", first)
    text = text[:first] + """\tme_ea1 = select_ea1;
\tme     = me_ea1 ? src.ea1 : src.ea0;
""" + text[last:]
    text = replace_once(text, "if (n_ptr) begin\n\t\tuop_t p;", "if (pointer0 || pointer1) begin\n\t\tuop_t p;")
    text = replace_once(text, "nu.a_upd = nu.upd_v && (me.m == EM_AIP || me.m == EM_APD) &&",
                        "nu.a_upd = auto_update &&")
    text = replace_once(text, "nu.b_upd = nu.upd_v && !me_ea1 && (me.m == EM_AIP || me.m == EM_APD) &&",
                        "nu.b_upd = auto_update && !me_ea1 &&")
    text = replace_once(text, "n_jump = (uw.jc != JC_NEVER);", "n_jump = steer.jump_word;")
    text = replace_once(text, "step && !exc_mode && uw.last && (uw.jc == JC_NEVER) && !uw.loop &&",
                        "step && !exc_mode && steer.plain_last &&")
    text = replace_once(text, "emit && !stay && uw.last", "emit && !stay && steer.last_word")
    text = replace_once(text, "else if (!uw.last) na", "else if (!steer.last_word) na")
    text = replace_once(text, "wire stay = n_ptr || n_mv_pre || (uw.loop && !nu.last);", """// synthesis translate_off
always_ff @(posedge clk) if (nreset && uw_v) begin
    if ({pointer1, pointer0 || pointer1} !== {n_ptr_ea1 && n_ptr, n_ptr} ||
        repeat_word !== (n_ptr || n_mv_pre || (uw.loop && !nu.last)))
        $fatal(1, "AP68040 microcode steering mismatch at %h", upc);
end
// synthesis translate_on
wire stay = repeat_word;""")
    return text


def fpu_datapath(text):
    first = text.index("wire [64:0] rd_mi   =")
    last = text.index("\n\n", first)
    text = text[:first] + """// A precision boundary can discard 11 or 40 low bits. Increment the
// three retained slices independently and select each result by its carry.
wire [10:0] round_lo  = a_m[10:0] + 11'd1;
wire [28:0] round_mid = a_m[39:11] + 29'd1;
wire [23:0] round_hi  = a_m[63:40] + 24'd1;
wire ext_precision = rd_pr != 2'd1 && rd_pr != 2'd2;
wire carry_mid = rd_pr == 2'd2 || (ext_precision && (&a_m[10:0]));
wire carry_hi = rd_pr == 2'd1 || (carry_mid && (&a_m[39:11]));
wire [64:0] rd_mi = {carry_hi && (&a_m[63:40]),
                     carry_hi ? round_hi : a_m[63:40],
                     rd_pr == 2'd1 ? 29'd0 : carry_mid ? round_mid : a_m[39:11],
                     ext_precision ? round_lo : 11'd0};""" + text[last:]
    first = text.index("\tsd_eun = ")
    last = text.index("\tsd_tomax", first)
    text = text[:first] + """\t// Both biased exponent encodings are ready when significand carry arrives.
\tsd_carry = sd_up && (sd_isS ? (&a_m[63:40]) : (&a_m[63:11]));
\tsd_ov = ($unsigned(a_e) > (sd_isS ? 17'd16510 : 17'd17406)) ||
\t        (sd_carry && (a_e == (sd_isS ? 17'd16510 : 17'd17406)));
\tsd_enc = sd_carry ? (a_e[10:0] - (sd_isS ? 11'd1919 : 11'd1023)) :
\t                    (a_e[10:0] - (sd_isS ? 11'd1920 : 11'd1024));
""" + text[last:]
    text = replace_once(text, "reg [17:0] sd_eun;\nreg [16:0] sd_enc;",
                        "reg sd_carry;\nreg [10:0] sd_enc;")
    text = replace_once(text, """wire        ds_sq = (fst == F_SQRTL);
wire        ds_d0 = !ds_sq && (loop_n == 7'd0);""", """// Seed both restoring-loop controls at dispatch, alongside the operands.
reg ds_sq, ds_d0;
// synthesis translate_off
always @(posedge clk) if (nreset && (fst == F_DIVL || fst == F_SQRTL))
    if (ds_sq !== (fst == F_SQRTL) || ds_d0 !== (fst == F_DIVL && loop_n == 0))
        $fatal(1, "AP68040 FPU restoring-loop phase mismatch");
// synthesis translate_on""")
    text = replace_once(text, "qv <= 0; srem <= 0; srad <= 0; loop_n <= 0;",
                        "ds_sq <= 0; ds_d0 <= 0;\n\t\tqv <= 0; srem <= 0; srad <= 0; loop_n <= 0;")
    for state, flags in (("F_DIVL", "2'b01"), ("F_SQRTL", "2'b10")):
        text = replace_once(text, f"begin fst <= {state};", f"begin {{ds_sq, ds_d0}} <= {flags}; fst <= {state};")
    return replace_once(text, "else if (loop_n == 7'd0) begin\n\t\t\t\t\t// the integer",
                        "else if (ds_d0) begin\n\t\t\t\t\tds_d0 <= 1'b0;\n\t\t\t\t\t// the integer")


def branch_payloads(text):
    # Fetch consumes these registered payloads only with the corresponding
    # valid strobe. Do the address arithmetic before deciding whether D1 fires.
    first = text.index("\t\tif (bt_restart && fire) begin")
    last = text.index("\n\t\t// the flag", first)
    text = text[:first] + """\t\t// The lowest flagged word is inside the consumed instruction whenever
\t\t// an entry needs dropping. Its address can be computed without use_n.
\t\tdrop_payload <= bt_restart;
\t\tbtb_wkind <= btb_kind;
\t\tbtb_wtgt <= ntarget[31:1];
\t\td_redir_pc <= nrec.pred ? ntarget : nrec_npc;
\t\tif (bt_restart && fire) begin
\t\t\tbtb_we <= 1'b1;
\t\t\tbtb_wv <= 1'b0;
\t\tend""" + text[last:]
    text = replace_once(text, "wire [31:0] lastpc =", """logic drop_payload;
logic [31:1] drop_word_q, end_word_q;
logic [2:0] first_flag;
always_comb begin
    first_flag = 0;
    for (int i = 7; i >= 0; i--) if (win_bt[i]) first_flag = 3'(i);
end
wire [31:0] drop_pc = qpc + {28'd0, first_flag, 1'b0};
wire [31:0] lastpc =""")
    text = replace_once(text, "wire        btb_ok =", """always_ff @(posedge clk) begin
    drop_word_q <= drop_pc[31:1];
    end_word_q <= lastpc[31:1];
end
assign {btb_wtag, btb_wi, btb_wslot} = drop_payload ? drop_word_q : end_word_q;
wire        btb_ok =""")
    text = replace_once(text, "\t\tbtb_wi     <= '0;", "\t\tdrop_payload <= 1'b0;")
    for old in ("\t\tbtb_wtag   <= '0;\n", "\t\tbtb_wslot  <= 1'b0;\n"):
        text = replace_once(text, old, "")
    first = text.index("\t\t\tif (push && ph == PH_IDLE && bt_end)")
    for field in ("d_redir_pc", "btb_wi", "btb_wtag", "btb_wslot", "btb_wkind", "btb_wtgt"):
        block, count = re.subn(r"^\t+" + field + r"\s*<=.*;\n", "", text[first:], flags=re.M)
        if count != 2:
            raise ValueError(f"Unexpected D1 updates for {field}")
        text = text[:first] + block
    text = replace_once(text, "wire [31:0] lastpc =", """logic redirect_taken;
logic [31:0] redirect_target, redirect_sequential;
wire [4:0] sequential_low = {1'b0,qpc[4:1]} + {1'b0,use_n};
wire [26:0] sequential_upper = qpc[31:5] + 27'd1;
assign d_redir_pc = redirect_taken ? redirect_target : redirect_sequential;
wire [31:0] lastpc =""")
    text = replace_once(text, "d_redir_pc <= '0;", "redirect_taken <= 1'b0; redirect_target <= '0; redirect_sequential <= '0;")
    text = replace_once(text, "d_redir_pc <= nrec.pred ? ntarget : nrec_npc;", """redirect_taken <= nrec.pred;
        redirect_target <= ntarget;
        redirect_sequential <= {sequential_low[4] ? sequential_upper : qpc[31:5], sequential_low[3:0], qpc[0]};""")
    text = replace_once(text, "if (fpg && nrec.exc == 8'd0) nrec_q.rt = fpu_k(nrec.ext1, nrec.ea0.m, nrec.rt);",
                        "// FPU microcode specialization uses the registered FIFO payload.")
    text = replace_once(text, "logic drop_payload;", """dinst_t fifo0, fifo1;
logic fifo0_fpu, fifo1_fpu;
wire fp_record = fpg && nrec_q.exc == 8'd0;
always_comb begin
    rq0 = fifo0;
    rq1 = fifo1;
    if (fifo0_fpu) rq0.rt = fpu_k(fifo0.ext1, fifo0.ea0.m, fifo0.rt);
    if (fifo1_fpu) rq1.rt = fpu_k(fifo1.ext1, fifo1.ea0.m, fifo1.rt);
end
logic drop_payload;""")
    text = replace_once(text, "rq0        <= '0;", "fifo0 <= '0; fifo0_fpu <= 0;")
    text = replace_once(text, "rq1        <= '0;", "fifo1 <= '0; fifo1_fpu <= 0;")
    text = text.replace("rq0 <= rq1;", "begin fifo0 <= fifo1; fifo0_fpu <= fifo1_fpu; end")
    text = text.replace("rq0 <= nrec_q;", "begin fifo0 <= nrec_q; fifo0_fpu <= fp_record; end")
    text = text.replace("rq1 <= nrec_q;", "begin fifo1 <= nrec_q; fifo1_fpu <= fp_record; end")
    return text


def execute_operands(text):
    first = text.index("wire [31:0] ex_av0 =")
    last = text.index("\n", text.index("wire [31:0] ex_bv ", first))
    original = text[first:last]
    text = text[:first] + """// Select the load/register value on the way into EX. The ALU and
// all of its forwarding destinations see stable operands from this edge.
logic [31:0] ex_av, ex_bv;
wire forward_a = exw_v && dc2_u.a_src == OS_REG && dc2_u.a_reg == exw_reg;
wire forward_b = exw_v && dc2_u.b_src == OS_REG && dc2_u.b_reg == exw_reg;
wire [31:0] input_a = dc2_u.a_src == OS_MEM ? dm_ldata : dc2_a;
wire [31:0] input_b = dc2_u.b_src == OS_MEM ? dm_ldata : dc2_b;
// synthesis translate_off
""" + original.replace(" ex_av ", " ref_av ").replace(" ex_bv ", " ref_bv ") + """
always_ff @(posedge clk) if (nreset && ex_v && {ex_av, ex_bv} !== {ref_av, ref_bv})
    $fatal(1, "AP68040 execute operand mismatch");
// synthesis translate_on""" + text[last:]
    return replace_once(text, "\t\t\tex_u     <= dc2_u;", """\t\t\tex_u     <= dc2_u;
\t\t\tex_av[15:0] <= forward_a ? exw_val[15:0] : input_a[15:0];
\t\t\tex_av[31:16] <= forward_a ?
\t\t\t    (dc2_u.a_sxw ? {16{exw_val[15]}} : exw_val[31:16]) :
\t\t\t    (dc2_u.a_sxw ? {16{input_a[15]}} : input_a[31:16]);
\t\t\tex_bv <= forward_b ? exw_val : input_b;""")


def memory_arbitration(text):
    # The cache-maintenance scan owns tag port B. Compare all four ways
    # once after its synchronous read. Live valid and dirty bits still see
    # snoop invalidations and writebacks during the four-way scan.
    text = replace_once(text, "E_M_SCANW, E_M_SCAN2,", "E_M_SCANW, E_M_MATCH, E_M_SCAN2,")
    text = replace_once(text, "est_t        e_st,", "logic [3:0] scan_tag_match;\nest_t        e_st,")
    text = replace_once(text, "e_st <= E_M_SCAN2;\n\t\tend\n\t\tE_M_SCAN2:", """e_st <= E_M_MATCH;
        end
        E_M_MATCH: begin
            for (int way = 0; way < 4; way++) begin
                scan_tag_match[way] <= (mt_scope == 2'd3) ||
                    (mt_scope == 2'd1 && tq_b[way] == mt_addr[31:10]) ||
                    (mt_scope == 2'd2 && tq_b[way][21:3] == mt_addr[31:13] &&
                     (tc_p || tq_b[way][2] == mt_addr[12]));
            end
            e_st <= E_M_SCAN2;
        end
        E_M_SCAN2:""")
    start = text.index("m = sc_lv[w] &&")
    end = text.index(";", start) + 1
    original = text[start:end]
    text = text[:start] + """m = sc_lv[w] && scan_tag_match[w];
            // synthesis translate_off
            begin
                logic reference_match;
                """ + original.replace("m =", "reference_match =") + """
                if (m !== reference_match) $fatal(1, "Cache scan tag mismatch");
            end
            // synthesis translate_on""" + text[end:]
    # A cached load either runs now or waits for the matching older store.
    # The slow engine never needs the address comparators to choose a job.
    text = replace_once(text, "m2.r.v && !fast_now && !fast_wait && !(st_simple && !e_job)",
                        "m2.r.v && !m2.fast && !st_simple")
    first = text.index("// a fast load behind an older store")
    last = text.index("// (not while an older store", first)
    text = text[:first] + text[last:]
    # WB slow is used only inside E_IDLE. Qualify fast store readiness for
    # the backend separately so engine state does not feed its own arbiter.
    for store in ("wb_fast", "wb_fs"):
        start = text.index("wire " + store + " =")
        end = text.index(";", start)
        expr = text[start:end]
        expr = replace_once(expr, "wire " + store + " =", "wire " + store + "_idle =")
        expr = replace_once(expr, "(e_st == E_IDLE) && ", "")
        text = text[:start] + expr + f";\nwire {store} = {store}_idle && e_st == E_IDLE" + text[end:]
    return replace_once(text, "wb_st && !wb_fast && !wb_fs && !wfs_p1",
                        "wb_st && !wb_fast_idle && !wb_fs_idle && !wfs_p1")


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
    if name == "ap68040_useq.sv":
        return sequencer_control(text)
    if name == "ap68040_fetch.sv":
        text = fetch_window(text)
        return declare_before(text, ("logic [31:0] m_pa;\n", "logic  [1:0] m_way;\n"), "genvar gw;")
    if name == "ap68040_decode.sv":
        text = branch_payloads(text)
        # FPP is the only FPU_GEN entry. Its operation word and legality are
        # already registered at the queue head. Avoid a wide ROM and routine
        # comparison in the feedback path that advances that very same ROM.
        text = replace_once(text, "wire  fp_rr = (a0.rt == UA_FPU_GEN)", """wire fpu_general = pd0.legal && opw[15:6] == 10'b1111_0010_00;
// synthesis translate_off
always_ff @(posedge clk)
    if (nreset && qcnt != 0 && fpu_general !== (a0.rt == UA_FPU_GEN))
        $fatal(1, "AP68040 FPU predecode mismatch");
// synthesis translate_on
wire  fp_rr = fpu_general""")
        # go_part can turn into go on an exception. Both consume exactly the
        # same words. Derive acceptance alongside record assembly, independent
        # of exceptions, privilege, prediction, and effective address data.
        text = replace_once(text, "wire fire  = (go || go_part) && !stall;", """wire [2:0] ea_words = ea_len(ph == PH_EA0 ? part_pd.i0 : part_pd.i1,
                             win[0], ph == PH_EA0 ? part_imml : 3'd0);
wire [3:0] need_words = ph != PH_IDLE ? {1'b0, ea_words} :
                        !pd0.legal ? 4'd1 : fast ? pdx.tot : {1'b0, pdx.b};
wire head_ready = ph != PH_IDLE || qcnt != 0;
wire can_consume = head_ready && (need_words <= qcnt || q_flt);
wire odd_fault = ph == PH_IDLE && q_odd && qcnt == 0;
wire fire = (can_consume || odd_fault) && !stall;
wire [3:0] consume_words = need_words <= qcnt ? need_words : qcnt;
// synthesis translate_off
always_ff @(posedge clk) if (nreset && !stall) begin
    if (fire !== (go || go_part) || (fire && !odd_fault && consume_words !== use_n))
        $fatal(1, "AP68040 decode consumption mismatch");
end
// synthesis translate_on""")
        text = replace_once(text, "assign consume = fire ? use_n[2:0] : 3'd0;",
                            "assign consume = can_consume && !stall ? consume_words[2:0] : 3'd0;")
        return declare_before(text, ("logic        bw_we;\n", "logic  [7:0] bw_wa;\n",
                                     "logic  [1:0] bw_wd;\n"), "logic  [1:0] bht_q;")
    if name == "ap68040_fpif.sv":
        # A waiting FP instruction can consume the registered completion a
        # clock later. Keep the FPSR / FPCR priority logic out of EX stall.
        text = replace_once(text, "(f_done || f_wbok) && !f_excreq", "f_done && !f_excreq")
        return declare_before(text, ("logic [2:0] n_srcr, n_dstr, n_class, n_fmt;\n",
                                     "logic [6:0] n_opm;\n"), "ap040_fpu #")
    if name == "ap68040_backend.sv":
        text = execute_operands(text)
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
                 "ap68040_biu.sv", "ap68040_ram.sv", "ap68040_decode.sv", "ap68040_useq.sv",
                 "ap040_fpu.v"):
        upstream = SOURCE / "fpu" / name if name == "ap040_fpu.v" else SOURCE / name
        text = upstream.read_text(encoding="utf-8")
        if name == "ap040_fpu.v":
            text = fpu_datapath(text)
        if name in ("ap68040.sv", "ap68040_dmu.sv", "ap68040_fetch.sv"):
            text = amiga_cache_ports(name, text)
        if name == "ap68040_ram.sv":
            text = ram(text)
        text = fast_ram_fill(name, text)
        if name == "ap68040_dmu.sv":
            text = memory_arbitration(text)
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
