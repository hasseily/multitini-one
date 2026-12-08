// SPDX-License-Identifier: GPL-3.0-only
`timescale 1ns/1ps
// Run a synthetic guest on the AP68040 and production memory controller.
// The DDR responder has a fixed delay. No chipset DMA or board timing is modeled.
module tb_amiga_ap68040_ram;
    localparam [31:0] PROBE = 32'h00210000;
    localparam [31:0] MOVE16_SOURCE = 32'h00211000;
    localparam [31:0] MOVE16_DESTINATION = 32'h00230000;
    localparam [31:0] SOURCE = 32'h00220000;
    localparam [31:0] DESTINATION = 32'h00240000;
    localparam [31:0] MARKER = 32'h00260000;
    localparam integer STREAM_BYTES = 65536;

    reg clk = 0, clk_fast = 1, clk_triple = 0, aligned = 0;
    reg [1:0] triple_phase = 2;
    always #17.622 clk = !clk;
    always #8.811 clk_fast = !clk_fast;
    always #5.874 clk_triple = !clk_triple;
    always @(negedge clk_triple) triple_phase <= triple_phase == 2 ? 0 : triple_phase + 1'b1;
    always @(negedge clk_fast) aligned <= !clk;
    reg reset = 1;
    wire [31:0] address;
    wire [15:0] wdata, wdata_low, rdata, rdata_low;
    wire [1:0] bus_state;
    wire uds_n, lds_n, wide, ready, busy, fault;
    wire [28:0] memory_addr;
    wire [63:0] memory_wdata;
    wire [7:0] memory_wstrb, monitor;
    wire memory_write, memory_burst, memory_valid;
    wire cpu_line, cpu_line_ready;
    wire [127:0] cpu_line_data;
    reg [63:0] response_data = 0;
    reg response_valid = 0, response_busy = 0;
    integer latency = 8;
    integer expect_burst = 0;
    integer cpu_2x = 0;
    integer cpu_3x = 0;
    integer movem_read = 0;
    integer fast256 = 0;
    integer kick_test = 0;
    logic kick_mapped = 1;
    logic [7:0] rom_version = 1;
    wire kick_address = kick_test && (address[31:19] == 13'h01f || address[31:19] == 13'h01c);
    // Executable ROM fixture, already decoded at the bridge's wide port.
    // MOVEQ #version,D3; DBRA D0,self; JMP (A4).
    wire [31:0] kick_word = address[4:2] == 0 ? {8'h76,rom_version,16'h51c8} :
                            address[4:2] == 1 ? 32'hfffe4ed4 : 32'h4e714e71;
    wire high_ram = fast256 != 0 && address[31:28] == 4'h4;
    wire [29:1] routed_address = high_ram ? {2'b10,address[27:1]} : {1'b0,address[28:1]};
    wire [31:0] guest_base = fast256 != 0 ? 32'h40000000 : 0;
    wire [28:0] physical_base = fast256 != 0 ? 29'h10000000 : 0;

    multitini_amiga_ap68040 dut (
        .clk(clk), .cpu_clk(cpu_3x ? clk_triple : cpu_2x ? clk_fast : clk),
        .cpu_bclk(cpu_3x ? triple_phase==0 : !cpu_2x || aligned), .reset_n(!reset),
        .ipl_n(3'b111), .fast_top(8'ha0), .kick_mapped(kick_mapped), .z3_fast_enabled(fast256 != 0), .z3_fast_base(4'h4),
        .wide_selected(1'b1), .fast_ram_selected(expect_burst != 0 && (high_ram ||
                          (address >= 32'h00200000 && address < 32'h00a00000))), .ready(kick_address || ready),
        .line_request(cpu_line), .line_ready(cpu_line_ready), .line_in(cpu_line_data),
        .data_in(kick_address ? kick_word[31:16] : rdata),
        .data_next(kick_address ? kick_word[15:0] : rdata_low), .address(address),
        .data_out(wdata), .data_low(wdata_low), .bus_state(bus_state),
        .read_cycle(), .uds_n(uds_n), .lds_n(lds_n), .wide_candidate(wide), .reset_out_n()
    );

    multitini_amiga_memory #(.USE_AP68040(1'b1),.AP_REQUEST_GAP(1'b1)) memory_i (
        .clk(clk), .reset(reset), .chip_c1(1'b0), .chip_addr(23'd0),
        .chip_wdata(16'd0), .chip_wdata2(16'd0), .chip_oe_n(1'b1), .chip_we_n(1'b1),
        .chip_ub_n(1'b1), .chip_lb_n(1'b1), .chip_long(1'b0),
        .chip_rdata(), .chip_rdata2(), .chip_rdata48(),
        .cpu_req(bus_state[1] && !kick_address), .cpu_addr(routed_address), .cpu_wdata(wdata),
        .cpu_state(bus_state), .cpu_ub_n(uds_n), .cpu_lb_n(lds_n),
        .cpu_long(wide), .cpu_wdata2(wdata_low), .cpu_rdata(rdata), .cpu_rdata2(rdata_low),
        .cpu_ready(ready), .load_valid(1'b0), .load_addr(24'd0), .load_data(8'd0),
        .cpu_line(cpu_line), .cpu_line_stop(reset), .cpu_line_ready(cpu_line_ready), .cpu_line_data(cpu_line_data),
        .load_ready(), .load_done(), .run_enable(), .busy(busy), .fault(fault), .monitor(monitor),
        .memory_addr(memory_addr), .memory_write(memory_write), .memory_wdata(memory_wdata),
        .memory_wstrb(memory_wstrb), .memory_burst(memory_burst), .memory_valid(memory_valid),
        .memory_ready(!response_busy && !response_valid), .memory_rdata(response_data),
        .memory_rvalid(response_valid), .memory_fault(1'b0)
    );

    reg [7:0] rom [0:1023];
    initial begin
        $readmemh("guest.hex", rom);
        if ($value$plusargs("latency=%d", latency) && latency < 0) $fatal(1, "Negative DDR latency");
        if ($value$plusargs("expect_burst=%d", expect_burst) && expect_burst > 1) $fatal(1, "Invalid burst expectation");
        if ($value$plusargs("cpu_2x=%d", cpu_2x) && cpu_2x > 1) $fatal(1, "Invalid CPU clock ratio");
        if ($value$plusargs("cpu_3x=%d", cpu_3x) && (cpu_3x > 1 || cpu_2x && cpu_3x)) $fatal(1, "Invalid CPU clock ratio");
        if ($value$plusargs("movem_read=%d", movem_read) && movem_read > 1) $fatal(1, "Invalid read mode");
        if ($value$plusargs("fast256=%d", fast256) && fast256 > 1) $fatal(1, "Invalid Fast RAM bank");
        if ($value$plusargs("kick_test=%d", kick_test) && kick_test > 1) $fatal(1, "Invalid ROM test");
        repeat (10) @(negedge clk);
        reset = 0;
    end

    function automatic [31:0] pattern(input [31:0] byte_addr);
        return 32'hb5ca0000 ^ (byte_addr & 32'hfffffffc);
    endfunction

    function automatic [7:0] pattern_byte(input [31:0] byte_addr);
        return 8'(pattern(byte_addr) >> ((3 - int'(byte_addr[1:0])) * 8));
    endfunction

    function automatic [7:0] read_byte(input [28:0] byte_addr);
        // SP=$00200000, PC=$00200000. The first KiB of Fast RAM holds the test.
        case (byte_addr)
            25'h000001, 25'h000005: return 8'h20;
            default: begin
                if (byte_addr < 8) return 0;
                if (byte_addr[28:10] == 19'h800) return rom[byte_addr[9:0]];
                return pattern_byte({3'd0, byte_addr});
            end
        endcase
    endfunction

    integer delay_left = 0, beat = 0, copied_bytes = 0, move16_bytes = 0;
    reg held_write, held_burst;
    reg [28:0] held_addr;
    always @(posedge clk) begin
        response_valid <= 0;
        if (memory_valid && !response_busy && !response_valid) begin
            response_busy <= 1;
            delay_left <= latency;
            held_addr <= memory_addr;
            held_write <= memory_write;
            held_burst <= memory_burst;
            beat <= 0;
            if (memory_write)
                for (int lane = 0; lane < 8; lane++) begin
                    if (memory_wstrb[lane] && memory_addr >= physical_base + MOVE16_DESTINATION &&
                        memory_addr < physical_base + MOVE16_DESTINATION + 16) begin
                        if (memory_addr + lane != physical_base + MOVE16_DESTINATION + move16_bytes ||
                            memory_wdata[lane*8+:8] !== pattern_byte(physical_base + MOVE16_SOURCE + move16_bytes))
                            $fatal(1, "Wrong MOVE16 write byte at %h lane %0d", memory_addr, lane);
                        move16_bytes++;
                    end else if (memory_wstrb[lane] && memory_addr >= physical_base + DESTINATION &&
                                 memory_addr < physical_base + DESTINATION + STREAM_BYTES) begin
                        if (memory_addr + lane != physical_base + DESTINATION + copied_bytes ||
                            memory_wdata[lane*8+:8] !== pattern_byte(physical_base + SOURCE + copied_bytes))
                            $fatal(1, "Wrong streaming copy byte at %h lane %0d", memory_addr, lane);
                        copied_bytes++;
                    end
                end
        end else if (response_busy) begin
            if (delay_left != 0) delay_left <= delay_left - 1;
            else begin
                response_valid <= 1;
                if (!held_write)
                    for (int lane = 0; lane < 8; lane++)
                        response_data[lane*8+:8] <= read_byte(29'(held_addr + beat*8 + lane));
                if (!held_burst || beat == 3) response_busy <= 0;
                else beat <= beat + 1;
            end
        end
    end

    integer cycles = 0, phase_cycle = 0, phase = 0;
    integer read_cycles = 0, copy_cycles = 0, phase_fills = 0, phase_writes = 0;
    integer move16_write_starts = 0;
    integer probe_beats [0:3], probe_starts [0:3], probe_first_cycle [0:3];
    wire [31:0] line_address = {dut.cpu.biu.cur.addr[31:4], 4'b0000};
    wire [31:0] logical_offset = line_address - guest_base;
    initial for (int line = 0; line < 4; line++) begin
        probe_beats[line] = 0;
        probe_starts[line] = 0;
    end

    // Sample each registered BIU result before the next processor edge.
    always @(negedge dut.cpu_clk) if (!reset) begin
        if (dut.cpu.b_rvalid && logical_offset >= SOURCE &&
            logical_offset < SOURCE + (movem_read ? 261120 : STREAM_BYTES) &&
            dut.cpu.b_rdata !== pattern(physical_base + logical_offset + 4*int'(dut.cpu.b_rbeat)))
            $fatal(1,"Wrong stream data for %h",line_address);
        if (dut.cpu.b_rvalid && logical_offset >= PROBE && logical_offset < PROBE + 64) begin
            int line, word_index;
            line = int'(line_address[5:4]);
            word_index = (line + probe_beats[line]) % 4;
            if (fast256 != 0) begin
                if (!dut.cpu.b_whole_line || !dut.cpu.b_done[0] || probe_beats[line] != 0 ||
                    dut.cpu.b_rbeat !== 2'(line))
                    $fatal(1, "Invalid whole-line completion for probe %0d", line);
                for (int w = 0; w < 4; w++)
                    if (dut.held_line[127-32*w -:32] !== pattern(physical_base + logical_offset + 4*w))
                        $fatal(1, "Bad line payload: probe %0d word %0d", line, w);
                probe_beats[line] = 4;
            end else begin
                if (probe_beats[line] >= 4 || dut.cpu.b_rbeat !== 2'(word_index) ||
                    dut.cpu.b_rdata !== pattern(physical_base + logical_offset + word_index*4))
                    $fatal(1, "Wrong wrapped fill for line %0d beat %0d: index %0d data %h",
                           line, probe_beats[line], dut.cpu.b_rbeat, dut.cpu.b_rdata);
                if (probe_beats[line] == 0) probe_first_cycle[line] = cycles;
                if (probe_beats[line] == 3) begin
                    if (expect_burst && cycles - probe_first_cycle[line] >= 15)
                        $fatal(1, "Burst line %0d did not reduce native cycles", line);
                    $display("Probe start=%0d: TS=%0d, first-to-last cycles=%0d",
                             line, probe_starts[line], cycles - probe_first_cycle[line]);
                end
                probe_beats[line]++;
            end
        end
    end

    integer kick_phase = 0, kick_fetches = 0, kick_start_cycle = 0;
    bit reloaded = 0;
    always @(posedge clk) if (!reset && kick_test) begin
        cycles++;
        if (fault || cycles > 50000) $fatal(1, "ROM test timeout in phase %0d", kick_phase);
        if (kick_address && bus_state == 2'b10) kick_fetches++;
        if (bus_state == 2'b11 && ready && address == MARKER) begin
            if ({wdata,wdata_low} !== {24'd0,rom_version})
                $fatal(1,"Stale ROM instruction in phase %0d: got %h expected %h, %0d bus reads",
                       kick_phase,{wdata,wdata_low},rom_version,kick_fetches);
            if ((kick_phase == 1 || kick_phase == 4) != (kick_fetches == 0))
                $fatal(1,"Unexpected external ROM fetch count %0d in phase %0d",kick_fetches,kick_phase);
            $display("ROM phase %0d: %0d native cycles, %0d external ROM reads",
                     kick_phase, cycles-kick_start_cycle, kick_fetches);
            kick_fetches = 0;
            kick_start_cycle = cycles;
            case (kick_phase)
                1: begin kick_mapped <= 0; rom_version <= rom_version + 1'b1; end
                2: begin kick_mapped <= 1; rom_version <= rom_version + 1'b1; end
                5: if (reloaded) begin
                    $display("PASS AP68040 RAM, Kickstart mapping, reload and warm instruction hits");
                    $finish;
                end else begin
                    reloaded = 1;
                    rom_version <= rom_version + 1'b1;
                    reset <= 1;
                    repeat (12) @(negedge clk);
                    reset <= 0;
                    kick_phase = -1;
                end
            endcase
            kick_phase++;
        end
    end
    always @(posedge clk) if (!reset && !kick_test) begin
        cycles++;
        if (fault || cycles > 2000000) $fatal(1, "Memory fault or guest timeout, phase %0d", phase);
        if (!dut.ts_n && dut.a >= guest_base + PROBE && dut.a < guest_base + PROBE + 64)
            probe_starts[int'(dut.a[5:4])]++;
        if (!dut.ts_n && !dut.rw_n && dut.a >= guest_base + MOVE16_DESTINATION &&
            dut.a < guest_base + MOVE16_DESTINATION + 16)
            move16_write_starts++;
        if (monitor[6]) phase_fills++;
        if (monitor[7]) phase_writes++;
        if (bus_state == 2'b11 && ready && address == MARKER) begin
            if ({wdata, wdata_low} !== 32'(phase + 1)) $fatal(1, "Unexpected guest phase marker");
            if (phase == 1) begin
                read_cycles = cycles - phase_cycle;
                $display("Stream read: %0d bytes, %0d cycles, %0d DDR fills",
                         movem_read ? 261120 : STREAM_BYTES, read_cycles, phase_fills);
                if (fast256 != 0 && movem_read != 0 && cpu_2x != 0 && latency == 8 && read_cycles > 296373)
                    $fatal(1,"Modeled Zorro III read is below 25 MB/s");
            end
            if (phase == 2) begin
                copy_cycles = cycles - phase_cycle;
                $display("Stream copy: %0d bytes, %0d cycles, %0d DDR fills, %0d DDR writes",
                         STREAM_BYTES, copy_cycles, phase_fills, phase_writes);
                if (fast256 != 0 && latency == 8 && phase_writes > STREAM_BYTES / 8 + 4)
                    $fatal(1, "Sequential Fast RAM stores did not combine into DDR beats");
            end
            phase++;
            phase_cycle = cycles;
            phase_fills = 0;
            phase_writes = 0;
        end
        if (phase == 3 && !busy && !response_busy) begin
            for (int line = 0; line < 4; line++)
                if (probe_beats[line] != 4 || probe_starts[line] != (expect_burst ? 1 : 4))
                    $fatal(1, "Unexpected transfer count for line %0d: TS=%0d data=%0d",
                           line, probe_starts[line], probe_beats[line]);
            if (copied_bytes != STREAM_BYTES) $fatal(1, "Copied %0d bytes", copied_bytes);
            if (move16_write_starts != (fast256 != 0 ? 1 : 4) || move16_bytes != 16)
                $fatal(1, "Wrong MOVE16 write: TS=%0d bytes=%0d", move16_write_starts, move16_bytes);
            $display("PASS AP68040 RAM, DDR latency=%0d, burst=%0d, PCLK multiplier=%0d, Zorro III 256 MiB=%0d",
                     latency, expect_burst, cpu_3x ? 3 : cpu_2x ? 2 : 1, fast256);
            $finish;
        end
    end
endmodule
