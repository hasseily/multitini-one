// SPDX-License-Identifier: GPL-3.0-only
`timescale 1ns / 1ps
module tb_c64_word;
    logic clk = 0, reset = 1, run = 0, load_we = 0;
    logic irq_n = 1, nmi_n = 1;
    logic [15:0] load_addr = 0;
    logic [7:0] load_data = 0;
    wire [15:0] addr, ref_addr;
    wire [7:0] wdata, ref_write_data;
    wire we, step, ref_we, ref_sync;
    wire [7:0] port_in = 8'ha7;
    logic [7:0] ram [0:65535];
    logic [7:0] before_load [0:65535];

    always #4 clk = !clk;
    c64_word_cpu candidate (.*);
    // The reference CPU reads its own asynchronous byte RAM. Each candidate
    // retirement advances its bus by exactly one classic CPU cycle.
    cpu_6510_reference reference_cpu
        (.clk(clk), .reset(reset), .enable(reset || step), .bus_start(1'b0),
         .port_tick(1'b0), .diIO(port_in), .irq_n(irq_n), .nmi_n(nmi_n),
         .rdy(1'b1), .di(ram[ref_addr]), .\do (ref_write_data),
         .addr(ref_addr), .we(ref_we), .test_sync(ref_sync));

    integer clocks = 0, retired = 0, reads = 0, writes = 0;
    integer groups, next_group = 0, base_clocks, base_retired;
    logic [7:0] expected_crc;
    logic [127:0] names [0:15];
    logic [15:0] starts [0:15];
    logic in_trace = 0, done = 0;
    bit patch_cached = 0, patch_miss = 0;

    always @(posedge clk) begin
        if (!reset && run && !done) begin
            clocks++;
            if (!step && !we && addr == 16'h56c1) patch_miss <= 1;
            if (step) begin
                if (!we && addr == 16'hfffc) in_trace = 1;
                if (in_trace) begin
                    if ({addr, we} !== {ref_addr, ref_we})
                        $fatal(1, "bus # %0d clk %0d DUT %h/%b ref %h/%b",
                               retired, clocks, addr, we, ref_addr, ref_we);
                    if (we && wdata !== ref_write_data)
                        $fatal(1, "write # %0d addr %h got %h expected %h",
                               retired, addr, wdata, ref_write_data);
                    if (!we && addr > 1 && candidate.data_in !== ram[ref_addr])
                        $fatal(1, "read # %0d addr %h got %h expected %h",
                               retired, addr, candidate.data_in, ram[ref_addr]);
                    if (!we && addr == 16'h5182) patch_cached <= 1;
                    if (ref_sync && next_group < groups && addr == starts[next_group]) begin
                        if (next_group > 0) begin
                            $display("WORD_GROUP %0s cycles=%0d clocks=%0d fraction=%0.6f",
                                     names[next_group-1], retired-base_retired, clocks-base_clocks,
                                     (retired-base_retired)*1.0/(clocks-base_clocks));
                        end
                        base_clocks = clocks;
                        base_retired = retired;
                        next_group++;
                    end
                    retired++;
                    if (we) writes++; else reads++;
                end
                if (ref_we) begin
                    ram[ref_addr] <= ref_write_data;
                    case (ref_addr)
                        16'hf100: irq_n <= 0;
                        16'hf101: irq_n <= 1;
                        16'hf102: nmi_n <= 0;
                        16'hf103: nmi_n <= 1;
                        16'h60ff: done <= 1;
                        default: ;
                    endcase
                end
            end
            if (clocks == 500000)
                $fatal(1, "timeout, bus #%0d DUT %h ref %h phase %0d", retired, addr, ref_addr, next_group);
        end
    end

    task automatic external_write(input logic [15:0] target, input logic [7:0] value);
        @(negedge clk);
        run = 0;
        load_addr = target;
        load_data = value;
        load_we = 1;
        @(posedge clk);
        if (step) $fatal(1, "CPU retired during an external load");
        ram[target] <= value;
        @(negedge clk);
        load_we = 0;
        run = 1;
    endtask
    task automatic wait_probe_access(input logic [15:0] target, input bit write_access);
        repeat (128) begin
            @(negedge clk);
            if (step && addr == target && we == write_access) return;
        end
        $fatal(1, "reset probe timed out at %h write=%b", target, write_access);
    endtask

    task automatic reset_pending_access;
        reset = 1;
        repeat (4) begin
            @(posedge clk);
            if (step !== 1'b0) $fatal(1, "CPU retired with reset asserted");
        end
        @(negedge clk);
        reset = 0;
    endtask

    task automatic check_reset;
        reset = 1;
        external_write(16'hfffd, 8'h70);
        // The reset vector now points to a probe at $7000. Keep run high.
        reset = 0;
        wait_probe_access(16'h6100, 1);
        if (wdata !== 8'h3c) $fatal(1, "unexpected reset probe store byte %h", wdata);
        reset_pending_access();
        wait_probe_access(16'h6100, 0);
        if (candidate.data_in !== before_load[16'h6100])
            $fatal(1, "reset store changed RAM at $6100 to %h", candidate.data_in);
        // Reset switches the T65 address to $0000. A hit on $0002 leaves
        // this same four-byte word resident until the next rising edge.
        wait_probe_access(16'h0002, 0);
        reset_pending_access();
    endtask

    initial begin
        wait (patch_cached);
        external_write(16'h5182, 8'h36);
        wait (patch_miss);
        external_write(16'h56c1, 8'h91);
    end

    initial begin
        integer fp, fields;
        $readmemh("memory.hex", before_load);
        $readmemh("memory.hex", ram);
        fp = $fopen("groups.txt", "r");
        fields = $fscanf(fp, "%d %h", groups, expected_crc);
        if (!fp || fields != 2 || groups != 8) $fatal(1, "missing workload fixture");
        for (integer i = 0; i < groups; i++) begin
            fields = $fscanf(fp, "%s %h", names[i], starts[i]);
            if (fields != 2) $fatal(1, "bad workload boundary");
        end
        $fclose(fp);
        @(negedge clk);
        load_we = 1;
        for (integer i = 0; i < 65536; i++) begin
            load_addr = i; load_data = before_load[i];
            @(negedge clk);
        end
        load_we = 0;
        reset = 0;
        repeat (4) @(negedge clk);
        run = 1;
        wait (done);
        @(negedge clk);
        run = 0;
        if (!in_trace || !patch_cached || !patch_miss || next_group != groups || reads < 10000 || writes < 100 ||
            ram[16'h6000] !== 8'h5a || ram[16'h6001] !== 8'h2a ||
            ram[16'h6002] !== 8'h2a || ram[16'h6003] !== 8'h17 ||
            ram[16'h6004] !== expected_crc || ram[16'h6005] !== 8'd31 ||
            ram[16'h6006] !== 8'hea || ram[16'h6007] !== 8'h36 || ram[16'h6008] !== 8'h91 ||
            ram[16'h6010] !== 1 || ram[16'h6011] !== 1 || ram[16'h60ff] !== 8'ha5)
            $fatal(1, "signature/coverage failure crc %h prime count %d IRQ %h NMI %h",
                   ram[16'h6004], ram[16'h6005], ram[16'h6010], ram[16'h6011]);
        for (integer i = 0; i < 256; i++)
            if (ram[16'h4200+i] !== before_load[16'h32f1+i]) $fatal(1, "copy mismatch %0d", i);
        check_reset();
        $display("PASS word CPU retired=%0d clocks=%0d reads=%0d writes=%0d crc=%h primes=%0d",
                 retired, clocks, reads, writes, ram[16'h6004], ram[16'h6005]);
        $finish;
    end
endmodule
