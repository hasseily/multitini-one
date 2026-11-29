// SPDX-License-Identifier: GPL-3.0-only
// Experiment: one rising-edge, byte-writable 64 KiB RAM. Test only ordinary
// RAM and the 6510 port here. A full machine must arbitrate and classify I/O.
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
    reg valid = 0;
    reg [13:0] fetched_word = 0;
    wire hit = valid && addr[15:2] == fetched_word;
    assign step = run && !reset && !load_we && (we || hit);
    wire store = step && we;
    // A held read first fetches its own word. On the last byte of a hit
    // the next aligned word is the useful prediction for sequential code.
    wire sequential = hit && &addr[1:0] && !we;
    wire [13:0] read_word = sequential ? fetched_word + 1'b1 : addr[15:2];
    wire [13:0] word_addr = load_we ? load_addr[15:2] : read_word;
    wire [1:0] write_lane = load_we ? load_addr[1:0] : addr[1:0];
    wire [7:0] write_byte = load_we ? load_data : wdata;
    wire [31:0] fetched_bytes;
    genvar lane;
    generate for (lane=0; lane<4; lane=lane+1) begin : lanes
        (* ram_style="block" *) reg [7:0] memory [0:16383];
        reg [7:0] q;
        always @(posedge clk) begin
            if ((load_we || store) && write_lane == lane)
                memory[word_addr] <= write_byte;
            else
                q <= memory[word_addr];
        end
        assign fetched_bytes[lane*8+:8] = q;
    end endgenerate
    always @(posedge clk) begin
        fetched_word <= word_addr;
        valid <= !reset && !store && !load_we;
    end
    wire [7:0] data_in = fetched_bytes[addr[1:0]*8+:8];
    cpu_6510 cpu (.clk(clk), .reset(reset), .enable(step || reset),
        .bus_start(1'b0), .rdy(1'b1), .port_tick(1'b0), .diIO(port_in),
        .irq_n(irq_n), .nmi_n(nmi_n), .di(data_in), .do(wdata), .addr(addr),
        .we(we), .store_port(), .nmi_ack(), .doIO());
endmodule
