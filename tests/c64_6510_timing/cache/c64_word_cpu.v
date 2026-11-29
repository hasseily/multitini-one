// SPDX-License-Identifier: GPL-3.0-only
// Isolated RAM-only accelerator. All retired reads use the same
// asynchronous cache output. A miss holds the CPU until the refill commits.
module c64_word_cpu (
    input wire clk, reset, run, irq_n, nmi_n,
    input wire [7:0] port_in,
    input wire load_we,
    input wire [15:0] load_addr,
    input wire [7:0] load_data,
    output wire [15:0] addr,
    output wire [7:0] wdata,
    output wire we, step
);
    wire [5:0] index = addr[7:2];
    reg [63:0] valid = 0;
    (* ram_style="distributed" *) reg [7:0] tag[0:63];
    reg fill = 0;
    reg [13:0] fill_word;
    wire hit = valid[index] && tag[index] == addr[15:8];
    assign step = run && !load_we && !reset && !fill && (we || hit);
    wire store = step && we;
    wire miss = run && !reset && !load_we && !fill && !we && !hit;
    wire [15:0] backing_addr = load_we ? load_addr : addr;
    wire [7:0] backing_data = load_we ? load_data : wdata;
    wire [31:0] lookup;
    wire [5:0] write_index = fill ? fill_word[5:0] : index;
    genvar lane;
    generate for (lane=0; lane<4; lane=lane+1) begin : lanes
        (* ram_style="block" *) reg [7:0] main[0:16383];
        (* ram_style="distributed" *) reg [7:0] cached[0:63];
        reg [7:0] q;
        always @(posedge clk) begin
            if ((load_we || store) && backing_addr[1:0] == lane)
                main[backing_addr[15:2]] <= backing_data;
            // The tag comparison need not drive the BRAM clock enable.
            // Only an accepted miss consumes this registered read on fill.
            else
                q <= main[backing_addr[15:2]];
            if (!load_we && !reset &&
                    (fill || (store && hit && addr[1:0] == lane)))
                cached[write_index] <= fill ? q : wdata;
        end
        assign lookup[lane*8+:8] = cached[index];
    end endgenerate
    always @(posedge clk) begin
        fill <= miss;
        if (miss)
            fill_word <= addr[15:2];
        if (reset)
            valid <= 0;
        else if (load_we)
            valid[load_addr[7:2]] <= 0;
        else if (fill) begin
            tag[fill_word[5:0]] <= fill_word[13:6];
            valid[fill_word[5:0]] <= 1;
        end
    end
    wire [7:0] data_in = lookup[addr[1:0]*8+:8];
    cpu_6510 cpu (.clk(clk), .reset(reset), .enable(step || reset),
        .bus_start(1'b0), .rdy(1'b1), .port_tick(1'b0), .diIO(port_in),
        .irq_n(irq_n), .nmi_n(nmi_n), .di(data_in), .do(wdata), .addr(addr),
        .we(we), .store_port(), .nmi_ack(), .doIO());
endmodule
