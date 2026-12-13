// SPDX-License-Identifier: GPL-3.0-only
`timescale 1ns/1ps
// Native slot transactions cross once, after PH2. The guest owns W5100S
// exclusively. The control port is a printer FIFO and two enable switches.
module multitini_iigs_slot1(
    input wire clk, resetn, run, host_valid,
    input wire [31:0] host_word,
    output wire [31:0] host_status,
    output reg bridge_valid,
    output reg [31:0] bridge_word,
    input wire [31:0] bridge_status,
    input wire native_clk, guest_reset, valid,
    input wire [21:0] request,
    output wire ready, reply_valid,
    output wire [7:0] reply,
    input wire printer_valid,
    input wire [7:0] printer_byte
);
    wire [21:0] payload;
    wire pending, response_ready;
    wire [7:0] serial_data;
    wire serial_valid, serial_ready;
    wire warm;
    cdc_bit_sync warm_sync(.clk(clk),.resetn(resetn),.din(guest_reset),.dout(warm));
    // Keep the round trip alive through guest reset. The native side drops
    // an orphaned response. Both XPM endpoints restart together at PL load.
    localparam [2:0] IDLE=0, DECODE=1, ISSUE=2, WAIT_BUS=3, RESPOND=4;
    reg [2:0] state;
    reg [7:0] result;
    multitini_async_mailbox #(.WIDTH(22),.DRAIN_ON_RESET(1)) commands(
        .src_clk(native_clk),.src_resetn(1'b1),.src_valid(valid),.src_ready(ready),.src_data(request),
        .dst_clk(clk),.dst_resetn(resetn),.dst_data(payload),.dst_valid(pending),.dst_ready(state==IDLE));
    multitini_async_mailbox #(.WIDTH(8),.DRAIN_ON_RESET(1)) responses(
        .src_clk(clk),.src_resetn(resetn),.src_valid(state==RESPOND),.src_ready(response_ready),.src_data(result),
        .dst_clk(native_clk),.dst_resetn(1'b1),.dst_data(reply),.dst_valid(reply_valid),.dst_ready(1'b1));
    multitini_async_mailbox #(.WIDTH(8),.DRAIN_ON_RESET(1)) serial(
        .src_clk(native_clk),.src_resetn(1'b1),.src_valid(printer_valid),.src_ready(serial_ready),.src_data(printer_byte),
        .dst_clk(clk),.dst_resetn(resetn),.dst_data(serial_data),.dst_valid(serial_valid),.dst_ready(1'b1));

    reg [21:0] op;
    wire wr=op[20];
    wire [3:0] port_index=op[11:8];
    wire [7:0] data=op[7:0];
    reg [7:0] page[0:255];
    reg [7:0] expansion[0:2047];
    initial begin
        $readmemh("ssc_slot1_c100.mem",page);
        $readmemh("ssc_c800.mem",expansion);
    end
    reg [7:0] page_q, expansion_q;
    always @(posedge clk) begin
        page_q<=page[payload[15:8]];
        expansion_q<=expansion[payload[18:8]];
    end

    reg printing, overflow;
    reg [7:0] command, control;
    reg [7:0] fifo[0:4095];
    reg [12:0] head,tail;
    reg [7:0] front;
    wire [12:0] used=tail-head;
    wire full=used[12];
    reg readable;
    wire pop=readable && host_valid && host_word[31:28]==2 && head!=tail;
    wire ssc_tx=state==DECODE && !op[21] && wr && port_index[3] && port_index[1:0]==0 && !warm;
    wire accept_ssc=ssc_tx && (!serial_valid && !full);
    wire push=printing && (serial_valid || accept_ssc);
    // A register read never consumes a byte. PORT_POP advances the head.
    // Synchronous read settles before the next AXI status transaction.
    assign host_status={6'd0,bridge_status[4],run,printing,overflow,readable,used,front};
    always @(posedge clk) begin
        front<=fifo[head[11:0]];
        readable<=resetn && head!=tail && !pop;
        if(!resetn) begin
            head<=0;tail<=0;printing<=0;overflow<=0;
        end else begin
            if(host_valid && host_word[31:28]==1) printing<=host_word[0];
            if(host_valid && host_word[31:28]==3) overflow<=0;
            if(pop) head<=head+1'b1;
            if(push && !full) begin
                fifo[tail[11:0]]<=serial_valid ? serial_data : data;
                tail<=tail+1'b1;
            end
            if(push && full) overflow<=1;
        end
    end

    reg [7:0] mode, sequence_q;
    reg [15:0] pointer;
    wire [14:0] physical=pointer[14:0];
    wire hidden=physical>15'h002f && physical<15'h0400 &&
        physical!=15'h003c && physical!=15'h0046 && physical!=15'h0047 &&
        physical!=15'h0072 && physical!=15'h0080;
    wire [15:0] incremented=pointer==16'h5fff ? 16'h4000 :
        pointer==16'h7fff ? 16'h6000 : pointer==16'hffff ? 16'he000 : pointer+1'b1;
    wire [7:0] new_mode=data[7] ? 8'h00 : data;
    wire mode_port=port_index==4 || physical==0;
    always @(posedge clk) begin
        bridge_valid<=0;
        if(!resetn) begin
            state<=IDLE; op<=0; result<=0; sequence_q<=0; bridge_word<=0;
            mode<=0;pointer<=0;command<=0;control<=0;
        end else begin
            case(state)
            IDLE: if(pending) begin op<=payload;state<=DECODE;end
            DECODE: begin
                result<=8'hff;
                state<=RESPOND;
                if(!warm) begin
                    if(op[21]) begin
                        if(printing) result<=op[19] ? expansion_q : page_q;
                    end else if(port_index[3:2]==2'b01) begin
                        if(run) case(port_index)
                        5: begin result<=pointer[15:8];if(wr)pointer[15:8]<=data;end
                        6: begin result<=pointer[7:0];if(wr)pointer[7:0]<=data;end
                        default: begin
                            if(port_index==7 && (mode_port && wr ? new_mode[1] : mode[1]))
                                pointer<=incremented;
                            if(mode_port && !wr) result<=mode;
                            else if(!mode_port && hidden) result<=0;
                            else begin
                                if(mode_port) mode<=new_mode;
                                bridge_word<={7'd0,wr,mode_port ? (data & 8'h98) : data,
                                              1'b0,mode_port ? 15'd0 : physical};
                                state<=ISSUE;
                            end
                        end
                        endcase
                    end else if(printing) begin
                        case(port_index)
                        1: result<=8'he2;
                        2: result<=8'h20;
                        8,12: result<=0;
                        9,13: begin result<=full ? 0 : 8'h10; if(wr) command<=0;end
                        10,14: begin result<=command;if(wr)command<=data;end
                        11,15: begin result<=control;if(wr)control<=data;end
                        default: result<=8'hff;
                        endcase
                    end
                end
            end
            ISSUE: if(!run || warm) state<=RESPOND;
                   else if(bridge_status[0]) begin
                       bridge_valid<=1;sequence_q<=bridge_status[23:16];state<=WAIT_BUS;
                   end
            WAIT_BUS: if(!run || warm) state<=RESPOND;
                      else if(bridge_status[2] && sequence_q!=bridge_status[23:16]) begin
                          result<=bridge_status[15:8];state<=RESPOND;
                      end
            RESPOND: if(response_ready) state<=IDLE;
            default: state<=IDLE;
            endcase
            // Defer an SSC write during a simultaneous native byte. A full
            // FIFO also holds SSC writes until the host makes space.
            if(printing && ssc_tx && !accept_ssc) state<=DECODE;
            if(warm || !run) begin mode<=0;pointer<=0;end
            if(warm || !printing) begin command<=0;control<=0;end
        end
    end
endmodule
