// SPDX-License-Identifier: GPL-3.0-only
// M0 draft. Related-clock crossings are timed, not asynchronous CDC paths.
// The unchanged production cpu_6510/T65 remains the only instruction engine.
`timescale 1ns/1ps
module multitini_c64_cpu_island #(
    parameter integer FIO_DEPTH=4, VIC_READ_GAP=2,
    parameter FAST_VIC_IO=1, FAST_SID_IO=1, FAST_COLOUR_RAM=1,
    parameter FORWARD_PORT_WRITES=0, FF00_SNOOP=1,
    parameter integer PTR_W=$clog2(FIO_DEPTH)+1
) (
    input wire clk_cpu, c64_aresetn, ext_reset,
    input wire [4:0] ext_phase,
    input wire ext_frame_run, ext_irq_n, ext_nmi_n, ext_rdy, ext_dma_hold,
    input wire pause_request,diag_armed,
    input wire [7:0] ext_last_vic_di, external_port_input,
    input wire [7:0] b0_data,
    input wire b0_irq_n,b0_nmi_n,b0_rdy,b0_toggle,b0_exact,b0_seq,
    input wire b1_toggle,b1_dma_hold,b1_turbo,b1_badline,b1_pause,b1_c64u_top,
    input wire [3:0] b1_index,
    input wire port_tick_toggle,irq_safe_toggle,
    output reg [15:0] isl_x_req_addr=0,
    output reg [7:0] isl_x_req_wdata=0,isl_x_req_port=0,
    output reg isl_x_req_we=0,isl_x_req_exact=1,isl_x_req_ioonly=0,
    output reg isl_x_req_seq=0,isl_x_req_valid=0,
    output wire cpu_mem_ce,cpu_mem_ram_we,cpu_mem_colour_we,
    output wire [15:0] cpu_mem_addr,
    output wire [7:0] cpu_mem_wdata,
    input wire [7:0] ram_low_q,ram_high_q,rom_q,char_q,
    input wire [3:0] colour_q,
    input wire mem_hit, mem_available,
    output wire mem_opportunity, output wire high_mode, input wire allow_high,
    output wire raw_cpu_write, main_read_accepted,
    output wire [9:0] fio_rd_addr,
    output wire fio_rd_sid,
    input wire [7:0] fio_rd_data,
    input wire fio_vic_busy,
    input wire [PTR_W-1:0] fio_done,
    output wire [FIO_DEPTH*22-1:0] fio_entries,
    output reg [PTR_W-1:0] fio_wp=0,
    output wire nmi_ack,
    output reg diag_nmi_used=0,
    output wire [15:0] cpu_address,
    output wire [7:0] cpu_wdata,cpu_port,
    output wire cpu_write,cpu_enable,
    output reg turbo_active=0,
    output reg [3:0] active_index=0,
    output reg active_badline=1,active_c64u_top=0,
    output wire [5:0] fast_slot
);
    localparam EXACT=0,RUN=1,FWD=2,COMPLETE=3,ACKWAIT=4,DMAWAIT=5;
    localparam WR=0,CLR_M2M=1,CLR_M2D=2,LATCH=3;
    localparam SLOT_W=(FIO_DEPTH<=1)?1:$clog2(FIO_DEPTH);
    reg [2:0] state=EXACT;
    reg reset_q=1;
    reg [4:0] phase_q=0;
    reg frame_run_q=0,run_q=0,ba_q=1,irq_q=1,nmi_q=1,dma_q=0,busy_q=0;
    reg [7:0] last_vic_q=0,port_input_q=8'h17;
    reg tick_seen=0,irq_marker_q=0,irq_marker_seen=0;
    reg b0_seen=0,b1_seen=0,en_q=0,en_qq=0;
    reg forward_is_ack=0,local_store_done=0;
    reg [7:0] io2_q=0;
    reg [5:0] di_select=6'b100000;
    wire [7:0] original_di=({8{di_select[0]}}&ram_low_q) |
                     ({8{di_select[1]}}&ram_high_q) |
                     ({8{di_select[2]}}&rom_q) |
                     ({8{di_select[3]}}&char_q) |
                     ({8{di_select[4]}}&io2_q) |
                     ({8{di_select[5]}}&b0_data);
    wire map_ok,local_cycle,local_write,port_write,colour_cycle;
    wire fio_cycle,forward_cycle,forward_ioonly,ff00_local,forward_ack,ram_store,colour_store;
    wire [5:0] read_select;
    wire [2:0] read_source;
    // RAM vs any overlay depends only on the top address nibble and the
    // sampled LORAM/HIRAM pins. CHAREN selects the kind of D-page overlay.
    reg [1:0] ram_bank;
    (* KEEP = "TRUE" *) reg ram_page;
    always @* case (cpu_address[15:12])
        4'ha,4'hb: ram_page = !(&ram_bank);
        4'hd:      ram_page = !(|ram_bank);
        4'he,4'hf: ram_page = !ram_bank[1];
        default:   ram_page = 1'b1;
    endcase
    wire main_read = ram_page && !cpu_write;
    wire [7:0] cpu_di = turbo_active && state==RUN && main_read ? ram_low_q : original_di;
    reg [1:0] sub_q=0;
    wire [1:0] subphase=phase_q[0]==ext_phase[0] ? sub_q+2'd1 : 2'b0;
    always @(posedge clk_cpu) sub_q <= subphase;
    // Subphases 0 and 2 are 1/4 and 3/4 of a native period past its rising edge.
    assign mem_opportunity = !subphase[0];
    wire legacy_edge = subphase[0];
    assign high_mode=allow_high && turbo_active && active_index==15 && !active_c64u_top;
    wire advance=high_mode || legacy_edge;
    // Update on the exact same edges as the canonical page map.
    always @(posedge clk_cpu) if(advance && !reset_q) ram_bank<=cpu_port[1:0];
    // synthesis translate_off
    always @(posedge clk_cpu) if(map_ok && !reset_q && !cpu_write) begin
        assert (ram_page == (|read_select[1:0])) else $fatal(1,"RAM page decode disagrees with map");
        assert (!ram_page || (local_cycle && !colour_cycle)) else $fatal(1,"RAM read must be local");
    end
    // synthesis translate_on
    reg legacy_en=0;
    always @(posedge clk_cpu) if(advance) legacy_en<=cpu_enable;
    reg en_qqq=0,en_qqqq=0; always @(posedge clk_cpu) en_qqqq<=en_qqq;
    always @(posedge clk_cpu) en_qqq <= en_qq;
    wire halt_q=active_badline && !ba_q;
    wire grant_q,credit_q;
    wire all_done_q,fetch_done_q;
    reg wr_pend_q=0,clr_m2m_pend_q=0,clr_m2d_pend_q=0,latch_pend_q=0;
    reg full_q=0,ack_wait_q=0;
    reg all_done_reg=1,fetch_done_reg=1;
    reg [PTR_W-1:0] ack_end=0;
    assign all_done_q=all_done_reg;
    assign fetch_done_q=fetch_done_reg;
    reg [21:0] entries[0:FIO_DEPTH-1];
    genvar g;
    generate for(g=0;g<FIO_DEPTH;g=g+1) begin: fio_flat
        assign fio_entries[g*22+:22]=entries[g];
    end endgenerate
    wire vic_collision=!cpu_address[10] &&
        (cpu_address[5:0]==6'h1e || cpu_address[5:0]==6'h1f);
    wire sid_live=cpu_address[10] && cpu_address[4:0]>=5'h19 && cpu_address[4:0]<=5'h1c;
    wire may_push=vic_collision || sid_live;
    wire dependency_ok=(!cpu_address[10] && cpu_address[5:0]==6'h1e) ? !clr_m2m_pend_q :
                       (!cpu_address[10] && cpu_address[5:0]==6'h1f) ? !clr_m2d_pend_q :
                       (cpu_address[10] && !sid_live) ? !latch_pend_q : 1'b1;
    wire read_gap_ok=!en_q && !en_qq && !en_qqq && (VIC_READ_GAP==2 || !en_qqqq);
    wire base=turbo_active && state==RUN && grant_q && run_q &&
              !halt_q && map_ok && !ack_wait_q && !reset_q;
    wire compat_local_ok=legacy_edge && (cpu_write ? (fetch_done_q && local_store_done) : !colour_cycle || read_gap_ok);
    // A RAM read is local under every fast-I/O/forwarding configuration.
    // Qualify that transaction in parallel with the late cache tag result.
    (* KEEP = "TRUE" *) wire ram_eligible = base && high_mode && main_read && mem_available;
    wire high_other_local=cpu_write ? (fetch_done_q && mem_available && mem_opportunity) :
                                      (!ram_page && legacy_edge && read_gap_ok);
    wire other_local=base && local_cycle && (high_mode ? high_other_local : compat_local_ok);
    assign raw_cpu_write=cpu_write;
    assign main_read_accepted=base && main_read && (high_mode ? (mem_hit && mem_available) : legacy_edge);
    wire fio_ok=base && fio_cycle && legacy_edge && !busy_q &&
        (cpu_write ? !full_q : (read_gap_ok && !wr_pend_q && dependency_ok && (!may_push||!full_q)));
    wire fresh_forward_reply=state==FWD && b1_toggle!=b1_seen &&
        b0_seq==isl_x_req_seq && !b0_exact;
    wire completion_ready=((fresh_forward_reply && !b1_dma_hold && !forward_is_ack) || state==COMPLETE ||
        (state==ACKWAIT && irq_marker_q!=irq_marker_seen) ||
        (state==DMAWAIT && !dma_q && (!forward_is_ack || irq_marker_q!=irq_marker_seen)));
    wire completion_enable=(high_mode || legacy_edge) && turbo_active && completion_ready &&
        (credit_q||grant_q) && !halt_q && !ack_wait_q && run_q && !reset_q;
    wire exact_enable=legacy_edge && !turbo_active && state==EXACT && b0_toggle!=b0_seen && !reset_q;
    (* KEEP = "TRUE" *) wire other_enable=exact_enable || other_local || fio_ok || completion_enable;
    assign cpu_enable=other_enable || (mem_hit && ram_eligible);
    wire nmi_safe,unused_rearm,t65_nmi_n,nmi_used;
    // Forced exact takes its normal boundary. The NMI helper carries any
    // unfinished delivery across the first exact enables without extra turbo.
    wire adopt=cpu_enable && all_done_q;
    wire policy_changed=adopt && (turbo_active!=b1_turbo || active_index!=b1_index ||
        active_badline!=b1_badline || active_c64u_top!=b1_c64u_top);
    wire forward_wait=turbo_active && ((state==RUN && forward_cycle) ||
                                      state==FWD || state==COMPLETE || state==ACKWAIT || state==DMAWAIT);
    wire issue_forward=(high_mode || legacy_edge) && turbo_active && state==RUN && forward_cycle && map_ok &&
        all_done_q && !ack_wait_q && run_q && !halt_q && (!ff00_local || local_store_done || cpu_mem_ram_we);

    // At a CPU edge, native phase equal to its prior sampled value means
    // the second fast edge of that native phase. A changed phase means first.
    // Register the NEXT retiring slot's grant before its BRAM falling edge.
    assign fast_slot={ext_phase,subphase[1]};
    // Stock rates consume grants on subphases 1 and 3, after the native
    // phase has been sampled. Their next slots are the second half of this
    // phase and the first half of the next phase. The 4x rate grants every
    // slot. Move the phase increment ahead of the governor table lookup.
    reg [4:0] following_phase_q = 1;
    always @(posedge clk_cpu) following_phase_q <= ext_phase + 5'd1;
    wire [5:0] governor_slot = sub_q[1] ? {following_phase_q, 1'b0} : {phase_q, 1'b1};
    // synthesis translate_off
    always @(posedge clk_cpu) if (!reset_q && advance && !high_mode)
        assert (governor_slot == fast_slot + 6'd1)
            else $fatal(1,"governor grant uses the wrong native phase");
    // synthesis translate_on
    multitini_c64_island_governor governor_i (
        .clk(clk_cpu),.advance(advance),.reset(reset_q),.turbo(turbo_active),.policy_changed(policy_changed),
        .rate_index(active_index),.c64u_top(active_c64u_top),
        .slot_next(governor_slot),.frame_run_next(ext_frame_run),
        .forward_wait(forward_wait),.completion_enable(completion_enable),
        .grant_q(grant_q),.credit_q(credit_q)
    );
    multitini_c64_island_map #(
        .FAST_VIC_IO(FAST_VIC_IO),.FAST_SID_IO(FAST_SID_IO),.FAST_COLOUR_RAM(FAST_COLOUR_RAM),
        .FORWARD_PORT_WRITES(FORWARD_PORT_WRITES),.FF00_SNOOP(FF00_SNOOP)
    ) map_i (
        .clk(clk_cpu),.advance(advance),.reset(reset_q),.port_write_retired(cpu_enable && cpu_write && cpu_address[15:1]==0),
        .port_pins(cpu_port),.addr(cpu_address),.write(cpu_write),.map_ok(map_ok),.read_source(read_source),.read_select(read_select),
        .local_cycle(local_cycle),.local_write(local_write),.port_write(port_write),.colour_cycle(colour_cycle),
        .fio_cycle(fio_cycle),.forward_cycle(forward_cycle),.forward_ioonly(forward_ioonly),
        .ff00_local(ff00_local),.forward_ack(forward_ack),
        .ram_store(ram_store),.colour_store(colour_store)
    );
    multitini_c64_nmi_delivery nmi_i (
        .clk(clk_cpu),.reset(reset_q),.turbo(turbo_active),.t65_enable(cpu_enable),
        .live_nmi_n(nmi_q),.exact_nmi_n(b0_nmi_n),.t65_nmi_n(t65_nmi_n),
        .exact_switch_safe(nmi_safe),.pending_rearm(unused_rearm),.carry_active(),.used_hold(nmi_used)
    );
    always @(posedge clk_cpu) begin
        if(reset_q || !diag_armed) diag_nmi_used<=0;
        else if(nmi_used) diag_nmi_used<=1;
    end
    wire cpu_store_port;
    wire port_enable=exact_enable || completion_enable ||
        (base && fetch_done_q && !FORWARD_PORT_WRITES &&
         (high_mode ? (mem_opportunity && mem_available) : (legacy_edge && local_store_done)));
    // synthesis translate_off
    always @(posedge clk_cpu) if(!reset_q && cpu_write && cpu_address[15:1]==0)
        assert (port_enable==cpu_enable) else $fatal(1,"6510 port write eligibility mismatch");
    // synthesis translate_on
    cpu_6510 #(.SEPARATE_PORT_ENABLE(1)) cpu_i (.port_enable(port_enable),
        .store_port(cpu_store_port),
        .clk(clk_cpu),.enable(cpu_enable),.bus_start(1'b0),.reset(reset_q),
        .nmi_n(t65_nmi_n),.nmi_ack(nmi_ack),.irq_n(turbo_active?irq_q:b0_irq_n),
        .rdy(turbo_active?1'b1:b0_rdy),.port_tick(advance && port_tick_toggle!=tick_seen && !reset_q),
        .di(cpu_di),.\do (cpu_wdata),.addr(cpu_address),.we(cpu_write),
        .diIO(port_input_q),.doIO(cpu_port)
    );
    assign cpu_mem_ce=turbo_active && state==RUN && grant_q && run_q && !halt_q && !ack_wait_q && !reset_q;
    // In legacy modes a memory edge precedes retirement. Remember the actual
    // write even when the native port delays it, including a held FF00 snoop.
    wire write_window=cpu_mem_ce && map_ok && fetch_done_q && !local_store_done && mem_opportunity && mem_available;
    assign cpu_mem_ram_we=write_window && ram_store;
    assign cpu_mem_colour_we=write_window && colour_store;
    always @(posedge clk_cpu) begin
        if(reset_q || cpu_enable) local_store_done<=0;
        else if(cpu_mem_ram_we || cpu_mem_colour_we) local_store_done<=1;
    end
    assign cpu_mem_addr=cpu_address;
    // Both memory store enables imply a CPU write. The helper is valid for
    // NMOS stores and avoids the unused PC read-address cone in this mux.
    // Writes to $0000/$0001 still place the last VIC byte in underlying RAM.
    assign cpu_mem_wdata=cpu_store_port?last_vic_q:cpu_wdata;
    // The read gap holds the CPU address while the native register value is
    // sampled. Register only the address so raster, SID and collision data
    // are still sampled on the original edge.
    reg [10:0] fio_address_q = 0;
    always @(posedge clk_cpu) fio_address_q <= cpu_address[10:0];
    assign fio_rd_addr = fio_address_q[9:0];
    assign fio_rd_sid = fio_address_q[10];
    // synthesis translate_off
    reg [10:0] sampled_fio_address;
    always @(posedge clk_cpu) begin
        if (advance) sampled_fio_address <= fio_address_q;
        if (!reset_q && fio_ok && !cpu_write)
            assert (sampled_fio_address === cpu_address[10:0])
                else $fatal(1,"retired FIO read used a different register address");
    end
    // synthesis translate_on
    always @(posedge clk_cpu) if(mem_opportunity) begin
        if(!turbo_active || state!=RUN) di_select<=6'b100000;
        else di_select<=read_select;
    end

    wire push=fio_ok && (cpu_write || sid_live || (vic_collision && io2_q!=0));
    wire [1:0] push_kind=cpu_write?WR:sid_live?LATCH:cpu_address[0]?CLR_M2D:CLR_M2M;
    wire fetch_affecting=!cpu_address[10] && cpu_write &&
        (cpu_address[5:0]==6'h11 || cpu_address[5:0]==6'h15 || cpu_address[5:0]==6'h17 ||
         cpu_address[5:0]==6'h18 || (cpu_address[5:4]==0 && cpu_address[0]));
    wire ack_push=push && !cpu_address[10] && cpu_write &&
        (cpu_address[5:0]==6'h19 || cpu_address[5:0]==6'h1a);
    wire [21:0] push_entry={cpu_address[10],push_kind,fetch_affecting,cpu_address[9:0],cpu_write?cpu_wdata:io2_q};
    wire [PTR_W-1:0] wp_next=fio_wp+push;
    // Existing entries and a new push are independent contributors. Only
    // resident physical slots participate in the pending dependency masks.
    wire [PTR_W-1:0] old_count=fio_wp-fio_done;
    wire [FIO_DEPTH-1:0] has_wr,has_m2m,has_m2d,has_latch,has_fetch;
    generate for(g=0;g<FIO_DEPTH;g=g+1) begin : pending_slot
        wire occupied;
        if(FIO_DEPTH==1) assign occupied=fio_wp!=fio_done;
        else begin
            wire after_read=fio_done[SLOT_W-1:0]<=g;
            wire before_write=fio_wp[SLOT_W-1:0]>g;
            wire wraps=fio_done[PTR_W-1]!=fio_wp[PTR_W-1];
            assign occupied=wraps ? (after_read || before_write) : (after_read && before_write);
        end
        assign has_wr[g]=occupied && entries[g][20:19]==WR;
        assign has_m2m[g]=occupied && entries[g][20:19]==CLR_M2M;
        assign has_m2d[g]=occupied && entries[g][20:19]==CLR_M2D;
        assign has_latch[g]=occupied && entries[g][20:19]==LATCH;
        assign has_fetch[g]=occupied && entries[g][18];
    end endgenerate
    integer q;
    always @(posedge clk_cpu) begin
        phase_q<=ext_phase; en_q<=cpu_enable; en_qq<=en_q;
    end
    always @(posedge clk_cpu) if (advance) begin
        reset_q<=ext_reset || !c64_aresetn;
        frame_run_q<=ext_frame_run;
        run_q<=!(pause_request||b1_pause);
        ba_q<=ext_rdy;irq_q<=ext_irq_n;nmi_q<=ext_nmi_n;dma_q<=ext_dma_hold;
        last_vic_q<=ext_last_vic_di;port_input_q<=external_port_input;busy_q<=fio_vic_busy;
        tick_seen<=port_tick_toggle;irq_marker_q<=irq_safe_toggle;
        io2_q<=colour_cycle?{last_vic_q[7:4],colour_q}:fio_rd_data;
        
        if(reset_q) begin
            turbo_active<=0;state<=EXACT;active_index<=0;active_badline<=1;active_c64u_top<=0;
            b0_seen<=b0_toggle;b1_seen<=b1_toggle;irq_marker_seen<=irq_marker_q;
            forward_is_ack<=0;
            isl_x_req_addr<=cpu_address;isl_x_req_wdata<=cpu_wdata;isl_x_req_we<=cpu_write;
            isl_x_req_port<=cpu_port;isl_x_req_exact<=1;isl_x_req_ioonly<=0;
            isl_x_req_seq<=0;isl_x_req_valid<=1;
            fio_wp<=0;ack_end<=0;ack_wait_q<=0;all_done_reg<=1;fetch_done_reg<=1;
            wr_pend_q<=0;clr_m2m_pend_q<=0;clr_m2d_pend_q<=0;latch_pend_q<=0;full_q<=0;
            for(q=0;q<FIO_DEPTH;q=q+1) entries[q]<=0;
        end else begin
            fio_wp<=wp_next;
            if(push) entries[(FIO_DEPTH==1)?0:fio_wp[SLOT_W-1:0]]<=push_entry;
            all_done_reg<=fio_done==fio_wp && !push;
            fetch_done_reg<=!(|has_fetch) && !(push && fetch_affecting);
            wr_pend_q<=(|has_wr) || (push && push_kind==WR);
            clr_m2m_pend_q<=(|has_m2m) || (push && push_kind==CLR_M2M);
            clr_m2d_pend_q<=(|has_m2d) || (push && push_kind==CLR_M2D);
            latch_pend_q<=(|has_latch) || (push && push_kind==LATCH);
            full_q<=old_count>=FIO_DEPTH || (push && old_count==FIO_DEPTH-1);
            ack_wait_q<=ack_push || (ack_wait_q && fio_done!=ack_end);
            if(ack_push) ack_end<=wp_next;
            if(exact_enable) b0_seen<=b0_toggle;
            if(issue_forward) begin
                isl_x_req_addr<=cpu_address;isl_x_req_wdata<=cpu_wdata;isl_x_req_we<=cpu_write;
                isl_x_req_port<=cpu_port;isl_x_req_exact<=0;
                isl_x_req_ioonly<=forward_ioonly && !active_badline;
                isl_x_req_seq<=~isl_x_req_seq;isl_x_req_valid<=1;
                forward_is_ack<=forward_ack;state<=FWD;
                b1_seen<=b1_toggle;irq_marker_seen<=irq_marker_q;
            end
            if(fresh_forward_reply) begin
                b1_seen<=b1_toggle;b0_seen<=b0_toggle;
                state<=b1_dma_hold?DMAWAIT:forward_is_ack?ACKWAIT:COMPLETE;
            end
            if(completion_enable) begin
                state<=RUN;isl_x_req_valid<=0;
            end
            // Capture the next exact request one fast edge after Enable.
            if(!turbo_active && legacy_en) begin
                isl_x_req_addr<=cpu_address;isl_x_req_wdata<=cpu_wdata;isl_x_req_we<=cpu_write;
                isl_x_req_port<=cpu_port;isl_x_req_exact<=1;isl_x_req_ioonly<=0;
                isl_x_req_seq<=~isl_x_req_seq;isl_x_req_valid<=1;
            end
            if(adopt) begin
                turbo_active<=b1_turbo;active_index<=b1_index;
                active_badline<=b1_badline;active_c64u_top<=b1_c64u_top;
                if(turbo_active!=b1_turbo) begin
                    state<=b1_turbo?RUN:EXACT;
                    isl_x_req_valid<=0;
                end
            end
        end
    end
    initial begin
        if(FIO_DEPTH<1 || FIO_DEPTH>8 || (FIO_DEPTH&(FIO_DEPTH-1))!=0)
            $fatal(1,"FIO_DEPTH must be 1, 2, 4 or 8");
        if(VIC_READ_GAP!=2 && VIC_READ_GAP!=3) $fatal(1,"VIC_READ_GAP must be 2 or 3");
    end
endmodule
