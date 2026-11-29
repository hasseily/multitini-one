// SPDX-License-Identifier: GPL-3.0-only
`timescale 1ns/1ps

// Reuse the production reader test's AXI source, publication, reset,
// failure, blanking and independently calculated pixel/neighbor checks.
module tb_c64_scanout_cache #(
    parameter integer WIDTH=382, SCALE=1,
    parameter integer VIEW_X=9, VIEW_Y=2, H_ACTIVE=WIDTH+10, V_ACTIVE=12
);
    tb_video_frame_reader #(.WIDTH(WIDTH), .DYNAMIC_DISPLAY(1),
        .SHARED_PIXEL_RESET(1), .SCALE_NUM(SCALE), .SCALE_DEN(1),
        .VIEW_X(VIEW_X), .VIEW_Y(VIEW_Y), .H_ACTIVE(H_ACTIVE), .V_ACTIVE(V_ACTIVE),
        .WATCHDOG_NS(30000000)) frame();
    reg [2:0] read_banks=0, write_banks=0;
    reg [3:0] pixel_lanes=0;
    integer first_pixels=0, last_pixels=0;

    always @(posedge frame.clk) begin
        if (frame.dut.take_read && frame.dut.beat_index < frame.dut.burst_words &&
                frame.dut.fill_word + frame.dut.beat_index < frame.dut.control_words) begin
            if (frame.dut.fill_cache_address !==
                    frame.dut.fill_bank*128 + frame.dut.fill_word + frame.dut.beat_index)
                $fatal(1, "Unexpected write address");
            write_banks[frame.dut.fill_bank]=1;
        end
    end

    always @(posedge frame.pixel_clk) begin
        if (frame.dut.pixel_run && (frame.dut.preload_left || frame.dut.preload ||
                frame.dut.start_line || (frame.dut.prefetch && frame.dut.source_x < frame.dut.pixel_width))) begin
            if (frame.dut.read_cache_word >= frame.dut.pixel_words ||
                    frame.dut.read_cache_address !== frame.dut.read_bank*128 + frame.dut.read_cache_word)
                $fatal(1, "Unexpected read address");
            read_banks[frame.dut.read_bank]=1;
        end
    end

    always @(negedge frame.pixel_clk) begin
        #1;
        if (frame.pixel_use) begin
            if (frame.scan_x == frame.VISIBLE_X0) first_pixels=first_pixels+1;
            if (frame.scan_x == frame.VISIBLE_X1-1) last_pixels=last_pixels+1;
            pixel_lanes[((int'(frame.scan_x)-VIEW_X)/SCALE)%4]=1;
        end
    end

    final begin
        if (read_banks==7 && write_banks==7 && pixel_lanes==15 &&
                first_pixels!=0 && first_pixels==last_pixels)
            $display("PASS scanout coverage banks_read=%b banks_written=%b lanes=%b first=%0d last=%0d",
                read_banks,write_banks,pixel_lanes,first_pixels,last_pixels);
        else
            $display("FAIL scanout coverage banks_read=%b banks_written=%b lanes=%b first=%0d last=%0d",
                read_banks,write_banks,pixel_lanes,first_pixels,last_pixels);
    end
endmodule

module tb_c64_scanout_addresses #(parameter integer WIDTH=382, HEIGHT=270);
    localparam integer WORDS=(WIDTH+3)/4;
    reg [3:0] mode;
    reg [2:0] multiplier;
    wire [9:0] geometry_seed;
    multitini_display_geometry #(.ENABLE_MULTIPLIER(1), .MACHINE(0), .WIDTH(WIDTH),
        .HEIGHT(HEIGHT)) geometry(.mode(mode), .multiplier(multiplier), .source_x0(geometry_seed));
    multitini_video_frame_reader #(.WIDTH(WIDTH), .HEIGHT(HEIGHT), .DYNAMIC_DISPLAY(1)) dut();
    reg [1:0] operation=0, bank=0;
    wire left=operation==0, preload=operation==1, start=operation==2;
    reg [9:0] initial_x=0;
    reg [10:0] source_x=0;
    reg [8:0] first_word=0;
    reg [4:0] beat=0;
    integer index, bank_index, selection, word_index, expected;
    integer reads=0, writes=0, max_seed=0;

    initial begin
        #1;
        for (index=0; index<128; index=index+1) begin
            {multiplier,mode}=index;
            #1;
            if ((^geometry_seed)===1'bx || geometry_seed>=WIDTH)
                $fatal(1, "Geometry seed outside native width for mode=%0d multiplier=%0d",mode,multiplier);
            if (geometry_seed>max_seed) max_seed=geometry_seed;
        end

        // Drive each valid bank and word in the actual address mux.
        force dut.source_x0=initial_x;
        force dut.source_x=source_x;
        force dut.preload_left=left;
        force dut.preload=preload;
        force dut.start_line=start;
        force dut.read_bank=bank;
        force dut.fill_bank=bank;
        force dut.fill_word=first_word;
        force dut.beat_index=beat;
        for (bank_index=0; bank_index<3; bank_index=bank_index+1) begin
            bank=bank_index;
            for (index=0; index<WIDTH; index=index+1) begin
                initial_x=index;
                source_x=WIDTH-1-index;
                for (selection=0; selection<4; selection=selection+1) begin
                    operation=selection;
                    #1;
                    // Preload uses the crop seed, while a running read uses
                    // the live coordinate. Sweep them in opposite directions.
                    word_index=selection==3 ? source_x/4 : index/4;
                    case (selection)
                        0: expected=word_index==0 ? 0 : word_index-1;
                        1: expected=word_index;
                        default: expected=word_index+1<WORDS ? word_index+1 : word_index;
                    endcase
                    if (dut.read_cache_word!==expected ||
                            dut.read_cache_address!==bank_index*128+expected || expected>=WORDS)
                        $fatal(1, "Read bank=%0d x=%0d select=%0d word=%0d",bank_index,index,selection,expected);
                    reads=reads+1;
                end
            end
            for (index=0; index<WORDS; index=index+1) begin
                for (selection=0; selection<32 && index+selection<WORDS; selection=selection+1) begin
                    first_word=index;
                    beat=selection;
                    #1;
                    if (dut.fill_cache_word!==index+selection ||
                            dut.fill_cache_address!==bank_index*128+index+selection)
                        $fatal(1, "Write bank=%0d base=%0d beat=%0d",bank_index,index,selection);
                    writes=writes+1;
                end
            end
        end
        $display("PASS address range width=%0d modes=128 max_board_seed=%0d last_word=%0d reads=%0d writes=%0d",
            WIDTH,max_seed,WORDS-1,reads,writes);
        $finish;
    end
endmodule
