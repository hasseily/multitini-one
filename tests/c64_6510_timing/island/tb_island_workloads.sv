// SPDX-License-Identifier: GPL-3.0-only
`timescale 1ns/1ps
module tb_island_workloads;
    reg native_clk = 0, fast_clk = 0, ntsc = 0;
    reg reset_n = 0, pause = 1, video = 0, boost = 0;
    reg loader_we = 0, rom_we = 0;
    reg [15:0] loader_addr = 0;
    reg [13:0] rom_addr = 0;
    reg [7:0] loader_data = 0, rom_data = 0;
    reg [1:0] bios = 0;
    reg [7:0] image [0:65535];
    reg [15:0] boundary [6];

    initial forever begin
        for (integer phase = 0; phase < 4; phase++) begin
            #(ntsc ? 3.8195 : 3.965);
            fast_clk = 1;
            native_clk = phase < 2;
            #(ntsc ? 3.8195 : 3.965);
            fast_clk = 0;
        end
    end

    c64_turbo_exact_lane #(.EXTERNAL(1)) machine (
        .test_config(32'h41f | (video ? 32'h40 : 0)), .allow_high(boost),
        .clk(native_clk), .fastclk(fast_clk), .reset_n(reset_n), .pause(pause),
        .memory_wait(1'b0), .ntsc(ntsc), .irq_n(1'b1), .nmi_n(1'b1),
        .bios(bios), .rom_we(rom_we), .rom_addr(rom_addr), .rom_data(rom_data),
        .loader_we(loader_we), .loader_addr(loader_addr), .loader_data(loader_data),
        .dma_req(1'b0), .dma_we(1'b0), .dma_addr(16'd0), .dma_data(8'd0)
    );

    task automatic load_machine;
        @(negedge native_clk);
        loader_we = 1;
        for (integer addr = 0; addr < 65536; addr++) begin
            loader_addr = addr;
            loader_data = image[addr];
            @(negedge native_clk);
        end
        loader_we = 0;
        rom_we = 1;
        bios = 0;
        for (integer addr = 0; addr < 16384; addr++) begin
            rom_addr = addr;
            case (addr)
                14'h3ffc: rom_data = 8'h00;
                14'h3ffd: rom_data = 8'h07;
                default: rom_data = 8'hea;
            endcase
            @(negedge native_clk);
        end
        bios = 1;
        for (integer addr = 0; addr < 4096; addr++) begin
            rom_addr = addr;
            rom_data = 8'hc7;
            @(negedge native_clk);
        end
        rom_we = 0;
        bios = 0;
    endtask

    wire retired = machine.accelerated.cpu_island_i.cpu_enable;
    wire opcode_fetch = machine.accelerated.cpu_island_i.test_sync;
    wire write_cycle = machine.accelerated.cpu_island_i.cpu_write;
    wire [15:0] addr = machine.accelerated.cpu_island_i.cpu_address;
    reg measuring = 0, finished = 0;
    integer next_boundary, fast_ticks, cpu_cycles, ba_low;
    integer last_tick, last_cycle, last_ba;
    integer ticks [5], cycles [5], ba_ticks [5];

    always @(posedge fast_clk) if (measuring) begin
        fast_ticks++;
        if (!machine.accelerated.cpu_island_i.ba_q) ba_low++;
        if (retired) begin
            if (opcode_fetch && next_boundary < 6 && addr == boundary[next_boundary]) begin
                if (next_boundary > 0) begin
                    ticks[next_boundary - 1] = fast_ticks - last_tick;
                    cycles[next_boundary - 1] = cpu_cycles - last_cycle;
                    ba_ticks[next_boundary - 1] = ba_low - last_ba;
                end
                last_tick = fast_ticks;
                last_cycle = cpu_cycles;
                last_ba = ba_low;
                next_boundary++;
            end
            cpu_cycles++;
            if (write_cycle && addr == 16'h2105) finished = 1;
        end
    end

    initial begin
        integer timeout_ticks, total_ba;
        $readmemh("work.hex", image);
        $readmemh("boundaries.hex", boundary);
        for (integer standard = 0; standard < 2; standard++) begin
            for (integer display = 0; display < 2; display++) begin
                ntsc = standard;
                video = display;
                reset_n = 0;
                pause = 1;
                image[16'h0713] = video ? 8'hff : 0; // VIC sprite-enable operand
                image[16'h0718] = video ? 8'h1b : 0; // display enable and y-scroll
                load_machine();
                for (integer high = 0; high < 2; high++) begin
                    boost = high;
                    reset_n = 0;
                    pause = 1;
                    repeat (160) @(negedge native_clk);
                    // Clear both signatures so each guest run must produce its own.
                    loader_we = 1;
                    loader_data = 0;
                    loader_addr = 16'h6004;
                    @(negedge native_clk);
                    loader_addr = 16'h6005;
                    @(negedge native_clk);
                    loader_we = 0;
                    next_boundary = 0;
                    fast_ticks = 0;
                    cpu_cycles = 0;
                    ba_low = 0;
                    finished = 0;
                    measuring = 1;
                    reset_n = 1;
                    pause = 0;
                    timeout_ticks = 0;
                    while (!finished && timeout_ticks < 1100000) begin
                        @(negedge native_clk);
                        timeout_ticks++;
                    end
                    measuring = 0;
                    if (!finished || next_boundary != 6) $fatal(1, "guest workload timeout %h", addr);
                    if (machine.accelerated.main_ram_i.ram_lanes[0].bytes['h1801] !== 8'h94 ||
                        machine.accelerated.main_ram_i.ram_lanes[1].bytes['h1801] !== 8'd31)
                        $fatal(1, "incorrect guest CRC or prime count");
                    total_ba = 0;
                    for (integer g = 0; g < 5; g++) begin
                        total_ba += ba_ticks[g];
                        $display("WORK standard=%0d video=%0d boost=%0d group=%0d cycles=%0d clocks=%0d ba=%0d",
                            standard, display, high, g, cycles[g], ticks[g], ba_ticks[g]);
                    end
                    if (video && total_ba == 0) $fatal(1, "missing active display bus steals");
                end
            end
        end
        $display("WORK_PASS");
        $finish;
    end
endmodule
