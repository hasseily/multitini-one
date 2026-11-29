// SPDX-License-Identifier: GPL-3.0-only
// Draft for M0. Port edges are related; never reset guest memory contents.
`timescale 1ns/1ps
module multitini_c64_island_memory #(parameter bit USE_NATIVE_WRITE_RESERVATION=1'b0) (
    input wire clk_cpu, clk_native,
    input wire native_write_reservation,
    input wire cpu_ce, cpu_ram_we, cpu_colour_we,
    input wire mem_opportunity, input wire high_mode,
    input wire raw_cpu_write, main_read_accepted,
    output wire mem_hit, mem_available,
    input wire cache_reset,
    input wire [15:0] cpu_addr,
    input wire [7:0] cpu_wdata,
    output wire [7:0] ram_low_q, ram_high_q,
    output reg [7:0] rom_q = 0, char_q = 0,
    output reg [3:0] colour_q = 0,
    input wire loader_we,
    input wire [15:0] loader_addr,
    input wire [7:0] loader_data,
    input wire machine_ce, machine_we, machine_store,
    input wire [15:0] machine_addr,
    input wire [7:0] machine_data,
    output wire [7:0] machine_q,
    input wire peek_request, machine_paused,
    input wire [15:0] peek_addr,
    output reg peek_valid = 0,
    output wire [7:0] peek_data,
    input wire [9:0] native_colour_addr,
    input wire native_colour_we,
    input wire [3:0] native_colour_data,
    output reg [3:0] native_colour_q = 0,
    input wire [13:0] rom_load_addr,
    input wire [7:0] rom_load_data,
    input wire rom_load_basic_kernal, rom_load_char
);
    (* ram_style="block" *) reg [7:0] basic_kernal [0:16383];
    (* ram_style="block" *) reg [7:0] character [0:4095];
    (* ram_style="block" *) reg [3:0] colour [0:1023];
    reg write_response = 0;
    reg [7:0] write_q = 0;
    reg held_response = 0;
    reg [7:0] held_q = 0;
    wire do_peek = peek_request && machine_paused && !loader_we;
    wire native_ce = loader_we || do_peek || machine_ce;
    wire native_we = loader_we ||
        (!do_peek && machine_ce && machine_we && machine_store);
    wire [15:0] native_addr = loader_we ? loader_addr :
                                    do_peek ? peek_addr : machine_addr;
    wire [7:0] native_data = loader_we ? loader_data : machine_data;
    wire [31:0] native_words, cached_words;
    reg [1:0] native_lane=0;
    wire [7:0] native_q = native_words[native_lane*8+:8];
    assign machine_q = held_response ? held_q : write_response ? write_q : native_q;
    assign peek_data = native_q;

    reg [63:0] valid=0;
    (* ram_style="distributed" *) reg [7:0] tags[0:63];
    reg fill=0;
    reg [13:0] fill_word;
    wire [5:0] idx=cpu_addr[7:2];
    // Standalone memory users supply the decoded transaction directly. The
    // board adapter can reserve a conservative superset from registered
    // native write sources before the cartridge and colour address decode.
    wire native_busy = USE_NATIVE_WRITE_RESERVATION ? native_write_reservation :
                                                     (native_we || native_colour_we);
    assign mem_available = !native_busy && !cache_reset;
    wire cache_hit = valid[idx] && tags[idx] == cpu_addr[15:8];
    wire [31:0] backing_q;
    assign mem_hit = cache_hit;
    assign ram_low_q = high_mode ? cached_words[cpu_addr[1:0]*8+:8] : backing_q[cpu_addr[1:0]*8+:8];
    assign ram_high_q=ram_low_q;
    // Speculative backing reads here only ever touch RAM. The island qualifies
    // CPU retirement independently by its live memory and I/O mapping.
    wire [5:0] write_index=fill?fill_word[5:0]:idx;
    wire [13:0] following={cpu_addr[15:8],cpu_addr[7:2]+6'd1};
    reg pf_req=0, pf_recent=0;
    reg [13:0] pf_addr;
    wire launch=high_mode && pf_req && mem_opportunity && !raw_cpu_write && mem_available;
    wire request_fill=high_mode && cpu_ce && mem_opportunity && !launch && !mem_hit && !cpu_ram_we && mem_available && !fill;
    wire [13:0] backing_addr=launch ? pf_addr : cpu_addr[15:2];
    always @(posedge clk_cpu) begin
        if(!high_mode || !mem_available) begin
            pf_req<=0;
            pf_recent<=0;
        end else if(main_read_accepted && cpu_addr[1] && !(&cpu_addr[7:2]) &&
                !(pf_recent && pf_addr==following)) begin
            pf_req<=1;
            pf_recent<=1;
            pf_addr<=following;
        end else if(launch) pf_req<=0;
    end
    always @(posedge clk_cpu) begin
        fill <= request_fill || launch;
        if(request_fill || launch) fill_word<=backing_addr;
        if(!mem_available) valid<=0;
        else if(fill) begin
            tags[fill_word[5:0]]<=fill_word[13:6];
            valid[fill_word[5:0]]<=1;
        end
    end
    genvar lane;
    generate for(lane=0;lane<4;lane=lane+1) begin: ram_lanes
        (* ram_style="block" *) reg [7:0] bytes[0:16383];
        (* ram_style="distributed" *) reg [7:0] cached[0:63];
        reg [7:0] cpu_q, byte_q;
        always @(posedge clk_cpu) begin
            if(mem_opportunity) begin
                if(cpu_ram_we && cpu_addr[1:0]==lane) bytes[backing_addr]<=cpu_wdata;
                else cpu_q<=bytes[backing_addr];
            end
            if(mem_available && (fill || (cpu_ram_we && cache_hit && cpu_addr[1:0]==lane)))
                cached[write_index]<=fill?cpu_q:cpu_wdata;
        end
        always @(posedge clk_native) if(native_ce && native_addr[1:0]==lane) begin
            if(native_we) bytes[native_addr[15:2]]<=native_data;
            else byte_q<=bytes[native_addr[15:2]];
        end
        assign native_words[lane*8+:8]=byte_q;
        assign cached_words[lane*8+:8]=cached[idx];
        assign backing_q[lane*8+:8]=cpu_q;
    end endgenerate
    always @(posedge clk_native) if(native_ce) native_lane<=native_addr[1:0];
    always @(posedge clk_cpu) begin
        if (mem_opportunity) begin
            rom_q <= basic_kernal[{cpu_addr[14],cpu_addr[12:0]}];
            char_q <= character[cpu_addr[11:0]];
        end
    end
    // Colour goes through the island's additional IO2 input register. Read
    // ahead even between grants so its two-slot read gap works at sparse
    // governor rates too. Only an accepted, qualified store changes memory.
    always @(posedge clk_cpu) if (mem_opportunity) begin
        if (cpu_ce && cpu_colour_we) colour[cpu_addr[9:0]] <= cpu_wdata[3:0];
        else colour_q <= colour[cpu_addr[9:0]];
    end
    // Both primitive ports are NO_CHANGE. The registered write echo provides
    // native WRITE_FIRST semantics (also for mapper-blocked stores), without
    // the READ_FIRST timing mode or an unsupported deep-TDP inference form.
    // Loader priority preserves the old machine response, including echo.
    always @(posedge clk_native) begin
        if (loader_we || do_peek) begin
            if (!held_response) held_q <= machine_q;
            held_response <= 1;
        end else if (machine_ce) held_response <= 0;
        if (!loader_we && !do_peek && machine_ce) begin
            write_response <= machine_we;
            if (machine_we) write_q <= machine_data;
        end
        peek_valid <= do_peek;
        if (native_colour_we) begin
            colour[native_colour_addr] <= native_colour_data;
            native_colour_q <= native_colour_data;
        end else native_colour_q <= colour[native_colour_addr];
        if (rom_load_basic_kernal) basic_kernal[rom_load_addr] <= rom_load_data;
        if (rom_load_char) character[rom_load_addr[11:0]] <= rom_load_data;
    end
endmodule
