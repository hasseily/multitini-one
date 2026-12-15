// SPDX-License-Identifier: GPL-3.0-only
`timescale 1ns/1ps
module tb_apple_iigs_vgc_irq;
    bit clk, reset, io_select, commit, dma, dma_write, cpu_read;
    bit [1:0] irq_events;
    logic [15:0] address;
    logic [7:0] cpu_data, dma_data, read_data, expected = 0;
    integer edges = 0, collisions = 0, dma_reads = 0, irq_edges;

    // Drive the transaction and IRQ sources. Exercise the production VGCINT
    // flop, address decodes, read mux and CPU/HDD write bus for every check.
    iigs #(.EXTERNAL_CPU(1), .SPLIT_READ(1), .MAX_ACCEL_SPEED(7), .SPLIT_TRACK_LENGTH(1)) dut (
        .CLK_14M(clk), .CPU_CLK(clk), .reset(reset), .cold_reset(reset),
        .clk_vid(clk), .ce_pix(1'b1)
    );
    initial begin
        force dut.IO = io_select;
        force dut.bus_phi2 = commit;
        force dut.addr = address;
        force dut.hdd_dma = dma;
        force dut.hdd_dma_we = dma_write;
        force dut.cpu_we_n = cpu_read;
        force dut.HDD_DO = dma_data;
        force dut.cpu_dout = cpu_data;
        force dut.cpu_din = read_data;
        force dut.scanline_irq = irq_events[0];
        force dut.onesecond_irq = irq_events[1];
    end

    task automatic tick(input logic [15:0] next_address, input bit selected, strobed,
                        input bit is_dma, dma_writes, cpu_reads,
                        input logic [7:0] cpu_byte, dma_byte, read_byte,
                        input logic [1:0] events);
        logic [7:0] prior, written, expected_read;
        bit writing;
        address = next_address;
        io_select = selected;
        commit = strobed;
        dma = is_dma;
        dma_write = dma_writes;
        cpu_read = cpu_reads;
        cpu_data = cpu_byte;
        dma_data = dma_byte;
        read_data = read_byte;
        irq_events = events;
        #1;

        prior = expected;
        writing = dma ? dma_write : !cpu_read;
        written = dma ? dma_data : cpu_data;
        if (!reset && address[11:0] inside {12'h023, 12'h032}) begin
            expected_read = expected;
            if (address[11:0] == 12'h023)
                expected_read[7] = (expected[1] && expected[5]) || (expected[2] && expected[6]);
            if (dut.io_dout !== expected_read)
                $fatal(1, "VGC read at %x returned %x; expected %x", address, dut.io_dout, expected_read);
        end
        if (dut.we !== writing || (writing && (dut.io_write_data !== written || dut.dout !== written)))
            $fatal(1, "CPU/DMA write source differs at %x", address);
        if (dma && !dma_write) begin
            if (dut.dout !== read_data) $fatal(1, "DMA read data changed at %x", address);
            dma_reads++;
        end

        if (reset) expected = 0;
        if (io_select && commit) begin
            if (writing && address[11:0] == 12'h023)
                expected[2:1] = written[2:1];
            if (writing && address[11:0] == 12'h032) begin
                expected[6:5] &= written[6:5];
                if (expected[6:5] == 0) expected[7] = 0;
            end
            if (!writing && address[11:0] inside {12'h02e, 12'h02f}) begin
                expected[5] = 0;
                if (!expected[6]) expected[7] = 0;
            end
        end
        // Native IRQ events win a simultaneous acknowledgement and sample
        // the enables that were present at the beginning of this edge.
        if (events[0]) begin
            expected[5] = 1;
            if (prior[1]) expected[7] = 1;
        end
        if (events[1] && prior[2]) expected[7:6] = 2'b11;
        if (io_select && commit && events != 0 && address[11:0] inside {12'h023, 12'h032, 12'h02e, 12'h02f})
            collisions++;
        clk = 1;
        #1;
        clk = 0;
        #1;
        if (dut.VGCINT !== expected)
            $fatal(1, "VGC edge %0d addr=%x old=%x write=%b data=%x events=%b result=%x expected=%x",
                   edges, address, prior, writing, written, events, dut.VGCINT, expected);
        edges++;
    endtask

    initial begin
        reset = 1;
        tick(0, 0, 0, 0, 0, 1, 0, 0, 0, 0);
        reset = 0;
        for (int enables = 0; enables < 4; enables++)
        for (int pending = 0; pending < 4; pending++)
        for (int op = 0; op < 5; op++)
        for (int master = 0; master < 4; master++)
        for (int gating = 0; gating < 4; gating++)
        for (int bits = 0; bits < 16; bits++)
        for (int events = 0; events < 4; events++) begin
            logic [7:0] pattern;
            logic [15:0] target;
            // Establish the initial status using real register writes and IRQs.
            tick(16'hc023, 1, 1, 0, 0, 0, 8'h06, 0, 0, 0);
            tick(16'hc032, 1, 1, 0, 0, 0, 0, 0, 0, 0);
            tick(0, 0, 0, 0, 0, 1, 0, 0, 0, pending[1:0]);
            tick(16'hc023, 1, 1, 0, 0, 0, {5'b0, enables[1:0], 1'b0}, 0, 0, 0);
            case (op)
                0: target = 16'hc023;
                1: target = 16'hc032;
                2: target = 16'hc02e;
                3: target = 16'hc02f;
                default: target = 16'hc020;
            endcase
            pattern = {1'b1, bits[3:2], 2'b10, bits[1:0], 1'b1};
            tick(target, gating[1], gating[0], master[1], master[0], master[0],
                 pattern, ~pattern, pattern ^ 8'h5a, events[1:0]);
        end
        if (edges != 409601 || collisions != 12288 || dma_reads != 20480)
            $fatal(1, "Incomplete VGC coverage %0d edges %0d collisions %0d DMA reads", edges, collisions, dma_reads);
        irq_edges = edges;
        // Reproduce the menu's last legacy rows. Every third slow cycle
        // commits a new color. The edge doing the write shows the old one.
        force dut.V = 9'd450;
        for (int i=0;i<912 && dut.H!=0;i++) tick(0,0,0,0,0,1,0,0,0,0);
        if (dut.H!==0) $fatal(1,"No horizontal wrap before border test");
        tick(16'hc029,1,1,0,0,0,8'h41,0,0,0);
        tick(16'hc034,1,1,0,0,0,8'h02,0,0,0);
        for (int i=0;i<21;i++) begin
            tick(16'hc034,1,1,0,0,0,i[0] ? 8'h02 : 8'h01,0,0,0);
            if ({dut.R,dut.G,dut.B} !== (i[0] ? 24'hdd0033 : 24'h000099))
                $fatal(1,"C034 changed the committing pixel %0d",i);
            for (int h=1;h<42;h++) begin
                tick(16'hc034,1,0,0,0,0,8'h04,0,0,0);
                if ({dut.R,dut.G,dut.B} !== (i[0] ? 24'h000099 : 24'hdd0033))
                    $fatal(1,"C034 pixel mismatch %0d + %0d",i,h);
            end
        end
        if (dut.H!==884) $fatal(1,"Expected 2 setup pixels and 21 three-cycle writes on one row");
        $display("PASS: VGC IRQ %0d native edges, %0d simultaneous events and %0d DMA reads, 21 C034 transitions", irq_edges, collisions, dma_reads);
        $finish;
    end
endmodule
