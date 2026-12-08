// SPDX-License-Identifier: GPL-3.0-only
`timescale 1ns/1ps
module slot_model #(parameter B1=0) (output reg passed);
    tri v18, y20, pad_v18, pad_y20;
    reg configured;
    assign v18 = configured ? pad_v18 : 1'bz;
    assign y20 = configured ? pad_y20 : 1'bz;
    if (B1) begin
        pulldown(v18);
        pullup(y20);
    end else begin
        pullup(v18);
        pulldown(y20);
    end
    wire [5:0] control, sense;
    wire [24:0] bus;
    wire [1:0] dir;
    slot dut(.a2fpga_oe_n(pad_v18), .a2fpga_oe_n_aux(pad_y20),
        .a2ctrl_irq_n(control[0]), .a2ctrl_nmi_n(control[1]),
        .a2ctrl_rdy_n(control[2]), .a2ctrl_dma_n(control[3]),
        .a2ctrl_inh_n(control[4]), .a2ctrl_reset_n(control[5]),
        .a2fpga_irq_n(sense[0]), .a2fpga_nmi_n(sense[1]),
        .a2fpga_rdy_n(sense[2]), .a2fpga_dma_n(sense[3]),
        .a2fpga_inh_n(sense[4]), .a2fpga_reset_n(sense[5]),
        .a2fpga_a(bus[15:0]), .a2fpga_d(bus[23:16]), .a2fpga_rdwr_n(bus[24]),
        .a2fpga_dir_a(dir[0]), .a2fpga_dir_d(dir[1]));
    reg grant, power_good;
    wire buffers_on = B1 ? v18 && power_good : !v18;
    wire a3_aux_enabled = !B1 && y20;
    wire outgoing = B1 ? y20 && grant : grant;
    tri [4:0] assertion_commands;
    for (genvar n = 0; n < 5; n++) begin
        bufif1(assertion_commands[n], control[n], configured);
        if (B1) pullup(assertion_commands[n]);
    end
    // Both boards pull Q234's reset gate down when global tristate is active.
    tri reset_gate;
    pulldown(reset_gate);
    bufif1(reset_gate, control[5], configured);
    initial begin
        passed = 0;
        for (int phase=0; phase<4; phase++) begin
            configured=phase[0]; // power up, supervisor, PCAP reload, machine
            for (int i=0; i<4; i++) begin
                {grant,power_good}=i;
                #1;
                if ({v18,y20} !== (B1 ? 2'b01 : 2'b10) || buffers_on !== 0 ||
                    a3_aux_enabled !== 0 || outgoing !== grant ||
                    (B1 && assertion_commands !== 5'h1f) ||
                    control !== 6'h3f || dir !== 0 ||
                    sense !== 6'bz || bus !== 25'bz || reset_gate !== configured)
                    $fatal(1,"slot drive during phase %0d",phase);
            end
        end
        passed=1;
    end
endmodule

module tb_standalone_slot;
    wire a3,b1;
    slot_model a(a3);
    slot_model #(1) b(b1);
    initial begin
        #20;
        if ({a3,b1} !== 2'b11) $fatal(1);
        $display("PASS standalone slot A3 and B1");
        $finish;
    end
endmodule
