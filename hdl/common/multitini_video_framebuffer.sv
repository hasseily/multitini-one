// SPDX-License-Identifier: GPL-3.0-only
`timescale 1ns/1ps
// HP0 owns capture/scanout; the autonomous frame engine owns HP1. Software
// configures effects and reads diagnostics, while hardware schedules every
// frame in order. The manual ring interface remains for isolated diagnostics.
module multitini_video_framebuffer #(
    parameter bit DYNAMIC_DISPLAY=1'b0,
    parameter integer WIDTH=382,HEIGHT=270,VIEW_X=196,VIEW_Y=0,
    parameter integer ALT_WIDTH=WIDTH,ALT_HEIGHT=HEIGHT,
    parameter integer WIDE_WIDTH=WIDTH,WIDE_HEIGHT=HEIGHT,
    parameter integer SLOT_SHIFT=20,WIDE_SLOT_SHIFT=SLOT_SHIFT,
    parameter [31:0] CAPTURE_BASE=32'h22000000,OUTPUT_BASE=32'h22400000,HISTORY_BASE=32'h22800000,
    parameter [31:0] WIDE_CAPTURE_BASE=CAPTURE_BASE,WIDE_OUTPUT_BASE=OUTPUT_BASE,WIDE_HISTORY_BASE=HISTORY_BASE,
    parameter integer HISTORY_BYTES=2097152,WIDE_HISTORY_BYTES=HISTORY_BYTES,
    parameter integer SCALE_NUM=4,SCALE_DEN=1,
    parameter bit SHARED_PIXEL_RESET=1'b0,
    parameter bit IIGS_FLOOD=1'b0,
    parameter bit ENABLE_FRAME_EFFECTS=1'b1
)(
    input wire source_alt,pixel_source_alt,
    input wire [1:0] source_profile,pixel_source_profile,
    input wire [11:0] display_view_x, display_view_y, display_view_width, display_view_height,
    input wire [3:0] display_scale_num, display_scale_den,
    input wire [11:0] display_h_active,display_v_active,display_h_total,display_v_total,
    input wire [9:0] display_source_x0,display_source_y0,
    input wire [3:0] display_phase_x0,display_phase_y0,
    input wire [11:0] capture_display_view_x,capture_display_view_y,capture_display_view_width,capture_display_view_height,
    input wire [3:0] capture_display_scale_num,capture_display_scale_den,
    input wire [3:0] display_filter_scale_num,display_filter_scale_den,
    input wire display_pause,
    output wire display_quiescent,
    input wire clk,resetn,wr_en,
    input wire [11:0] wr_addr,rd_addr,
    input wire [31:0] wr_data,input wire [3:0] wr_strb,
    output reg [31:0] rd_data,
    input wire pixel_clk,pixel_resetn,shared_pixel_resetn,vblank_start,machine_ready,
    input wire [11:0] scan_x,scan_y,input wire [15:0] machine_rgb565,
    output wire pixel_use,pixel_running,output wire [15:0] pixel_rgb565,
    output wire [15:0] pixel_neighbor_rgb565,
    output wire [15:0] pixel_opposite_rgb565,
    output wire [7:0] pixel_neighbor_weight,
    output wire [31:0] awaddr,output wire [3:0] awlen,
    output wire [2:0] awsize,output wire [1:0] awburst,
    output wire awvalid,input wire awready,
    output wire [63:0] wdata,output wire [7:0] wstrb,
    output wire wlast,wvalid,input wire wready,
    input wire [1:0] bresp,input wire bvalid,output wire bready,
    output wire [31:0] araddr,output wire [3:0] arlen,
    output wire [2:0] arsize,output wire [1:0] arburst,
    output wire arvalid,input wire arready,
    input wire [63:0] rdata,input wire [1:0] rresp,
    input wire rlast,rvalid,output wire rready,
    output wire [31:0] fx_awaddr,output wire [3:0] fx_awlen,
    output wire [2:0] fx_awsize,output wire [1:0] fx_awburst,
    output wire fx_awvalid,input wire fx_awready,
    output wire [63:0] fx_wdata,output wire [7:0] fx_wstrb,
    output wire fx_wlast,fx_wvalid,input wire fx_wready,
    input wire [1:0] fx_bresp,input wire fx_bvalid,output wire fx_bready,
    output wire [31:0] fx_araddr,output wire [3:0] fx_arlen,
    output wire [2:0] fx_arsize,output wire [1:0] fx_arburst,
    output wire fx_arvalid,input wire fx_arready,
    input wire [63:0] fx_rdata,input wire [1:0] fx_rresp,
    input wire fx_rlast,fx_rvalid,output wire fx_rready
);
    reg [2:0] control;
    reg [7:0] options;
    reg [31:0] consumer,submit_value;
    reg submit,bad_write,clear_errors,autonomous_owned,capture_enable;
    reg [31:0] capture_error_base,read_error_base,drop_base,underrun_base;
    wire [31:0] producer,capture_drops,capture_errors,read_errors,underruns,active_value;
    wire capture_busy,capture_quiet,reader_busy,reader_quiet,active_valid,submit_ready;
    localparam bit HAS_WIDE=WIDE_WIDTH!=WIDTH || WIDE_HEIGHT!=HEIGHT;
    localparam bit HAS_ALT=ALT_WIDTH!=WIDTH || ALT_HEIGHT!=HEIGHT;
    wire [1:0] control_profile=HAS_WIDE ? (source_profile<=2 ? source_profile:2'd0):{1'b0,HAS_ALT && source_alt};
    wire [1:0] capture_profile=HAS_WIDE ? (pixel_source_profile<=2 ? pixel_source_profile:2'd0):{1'b0,HAS_ALT && pixel_source_alt};
    wire [7:0] capture_slot_profile;
    reg [7:0] output_slot_profile;
    wire scheduler_busy,scheduler_quiet,scheduler_error,hardware_submit;
    wire [31:0] hardware_consumer,hardware_value,processed_frames,deadline_misses;
    wire engine_start,engine_history_reset,engine_busy,engine_done,engine_error;
    wire [1:0] engine_input_slot,engine_output_slot;
    wire [7:0] engine_options;
    wire [15:0] last_pixel;
    wire [16:0] active_flood;
    reg [15:0] slot_color[0:3];
    reg flood_requested;
    // Keep the color with the output slot even when a second frame finishes
    // before the reader has switched to the first one at vertical blank.
    always @(posedge clk)
        if(IIGS_FLOOD && engine_done && !engine_error)
            slot_color[engine_output_slot]<=last_pixel;
    always @(posedge clk)
        if(!resetn)output_slot_profile<=0;
        else if(engine_start)output_slot_profile[engine_output_slot*2+:2]<=capture_slot_profile[engine_input_slot*2+:2];
    wire [31:0] engine_errors,engine_cycles,engine_max_stall;
    wire paused=DYNAMIC_DISPLAY && display_pause;
    wire automatic_mode=control[2] || autonomous_owned;
    wire [31:0] selected_consumer=automatic_mode ? hardware_consumer : consumer;
    wire selected_submit=control[1] && !paused && (automatic_mode ? hardware_submit : submit);
    wire [31:0] selected_value=automatic_mode ? hardware_value : submit_value;
    // The registered enable must have fallen before IDLE means drained:
    // otherwise a just-completed capture could re-arm on the next clock.
    wire all_quiet=!capture_enable && capture_quiet && reader_quiet && scheduler_quiet && !engine_busy;
    assign display_quiescent=all_quiet;
    wire transport_error=capture_errors!=capture_error_base || read_errors!=read_error_base ||
                         capture_drops!=drop_base || underruns!=underrun_base;
    wire [31:0] outstanding=producer-consumer;
    wire [31:0] released=wr_data-consumer;
    wire frame_tick;
    multitini_cdc_pulse_toggle frame_tick_i(
        .src_clk(pixel_clk),.src_resetn(SHARED_PIXEL_RESET ? shared_pixel_resetn : pixel_resetn),
        .src_pulse(vblank_start),.dst_clk(clk),.dst_resetn(resetn),.dst_pulse(frame_tick));
    always @(posedge clk)begin
        if(!resetn)begin
            control<=0;options<=0;flood_requested<=0;consumer<=0;submit<=0;submit_value<=0;bad_write<=0;clear_errors<=0;
            autonomous_owned<=0;
            capture_enable<=0;
            capture_error_base<=0;read_error_base<=0;drop_base<=0;underrun_base<=0;
        end
        else begin
            submit<=0;clear_errors<=0;
            // Launch a registered level into the pixel-domain synchronizer;
            // autonomous error/ownership logic must not precede that crossing.
            capture_enable<=control[0] && !paused && (!automatic_mode || !scheduler_error);
            if(control[2])autonomous_owned<=1;
            else if(scheduler_quiet && !engine_busy)autonomous_owned<=0;
            if(paused && all_quiet)begin
                capture_error_base<=capture_errors;read_error_base<=read_errors;
                drop_base<=capture_drops;underrun_base<=underruns;clear_errors<=1;
            end
            if(wr_en)begin
                if(wr_strb!=4'hf)bad_write<=1;
                else case(wr_addr)
                    12'h180:if(wr_data[31:3]==0 && (!wr_data[2] || wr_data[1:0]==3) &&
                               (!automatic_mode || wr_data==0 || wr_data==7))control<=wr_data[2:0];else bad_write<=1;
                    12'h18c:if(!automatic_mode && released[31:3]==0 && outstanding[31:3]==0 &&
                               released[2:0]<=outstanding[2:0] && outstanding[2:0]<=3'd4)consumer<=wr_data;else bad_write<=1;
                    12'h190:if(!automatic_mode && control[1] && submit_ready && !submit)begin submit<=1;submit_value<=wr_data;end
                             else bad_write<=1;
                    12'h1ac:if(wr_data==1 && control==0 && all_quiet)begin
                        bad_write<=0;capture_error_base<=capture_errors;read_error_base<=read_errors;
                        drop_base<=capture_drops;underrun_base<=underruns;clear_errors<=1;
                    end else bad_write<=1;
                    12'h1c8:if(IIGS_FLOOD && wr_data[31:1]==0)flood_requested<=wr_data[0];else bad_write<=1;
                    12'h1b0:if(wr_data[31:8]==0)options<=wr_data[7:0];else bad_write<=1;
                    default:bad_write<=1;
                endcase
            end
        end
    end
    always @*begin
        case(rd_addr)
            12'h180:rd_data={29'd0,control};
            12'h184:rd_data={24'd0,scheduler_error,engine_busy,1'b1,
                (bad_write || transport_error || engine_error || scheduler_error),
                (control==0 && all_quiet),active_valid,(control[1] && (!submit_ready || selected_submit)),capture_busy};
            12'h188:rd_data=producer;
            12'h18c:rd_data=selected_consumer;
            12'h194:rd_data=active_value;
            12'h198:rd_data=control_profile==2 ? (WIDE_HEIGHT<<16)|WIDE_WIDTH:
                control_profile==1 ? (ALT_HEIGHT<<16)|ALT_WIDTH:(HEIGHT<<16)|WIDTH;
            12'h19c:rd_data=control_profile==2 ? ((WIDE_WIDTH+63)/64)*128:
                control_profile==1 ? ((ALT_WIDTH+63)/64)*128:((WIDTH+63)/64)*128;
            12'h1a0:rd_data=capture_drops-drop_base;
            12'h1a4:rd_data=(capture_errors-capture_error_base)+(read_errors-read_error_base);
            12'h1a8:rd_data=underruns-underrun_base;
            12'h1b0:rd_data={24'd0,options};
            12'h1b4:rd_data=processed_frames;
            12'h1b8:rd_data=deadline_misses;
            12'h1bc:rd_data=engine_cycles;
            12'h1c0:rd_data=engine_max_stall;
            12'h1c4:rd_data=engine_errors;
            12'h1c8:rd_data=IIGS_FLOOD ? {active_flood[15:0],14'd0,active_flood[16],flood_requested}:32'd0;
            default:rd_data=0;
        endcase
    end
    multitini_video_capture #(.DYNAMIC_DISPLAY(DYNAMIC_DISPLAY),.WIDTH(WIDTH),.HEIGHT(HEIGHT),
        .ALT_WIDTH(ALT_WIDTH),.ALT_HEIGHT(ALT_HEIGHT),.WIDE_WIDTH(WIDE_WIDTH),.WIDE_HEIGHT(WIDE_HEIGHT),
        .SLOT_SHIFT(SLOT_SHIFT),.WIDE_SLOT_SHIFT(WIDE_SLOT_SHIFT),.BASE(CAPTURE_BASE),.WIDE_BASE(WIDE_CAPTURE_BASE),
        .VIEW_X(VIEW_X),.VIEW_Y(VIEW_Y),
        .SCALE_NUM(SCALE_NUM),.SCALE_DEN(SCALE_DEN),.SHARED_PIXEL_RESET(SHARED_PIXEL_RESET)) capture_i(
        .source_alt(capture_profile==1),.source_profile(capture_profile),.source_weave(1'b0),.slot_alt(),.slot_profile(capture_slot_profile),
        .display_view_x(capture_display_view_x),.display_view_y(capture_display_view_y),
        .display_view_width(capture_display_view_width),.display_view_height(capture_display_view_height),
        .display_scale_num(capture_display_scale_num),.display_scale_den(capture_display_scale_den),
        .clk(clk),.resetn(resetn),.enable(capture_enable),
        .consumer(selected_consumer),.producer(producer),
        .drops(capture_drops),.errors(capture_errors),.busy(capture_busy),.quiescent(capture_quiet),
        .pixel_running(pixel_running),
        .pixel_clk(pixel_clk),.pixel_resetn(pixel_resetn),.shared_pixel_resetn(shared_pixel_resetn),.vblank_start(vblank_start),
        // Machine reset/load/diagnostic intervals still have an output raster.
        // Supply a black native frame then, preserving the ordered cadence.
        .machine_ready(1'b1),.scan_x(scan_x),.scan_y(scan_y),
        .rgb565(machine_ready ? machine_rgb565 : 16'b0),
        .awaddr(awaddr),.awlen(awlen),.awsize(awsize),.awburst(awburst),.awvalid(awvalid),.awready(awready),
        .wdata(wdata),.wstrb(wstrb),.wlast(wlast),.wvalid(wvalid),.wready(wready),
        .bresp(bresp),.bvalid(bvalid),.bready(bready));
    multitini_video_frame_reader #(.DYNAMIC_DISPLAY(DYNAMIC_DISPLAY),.WIDTH(WIDTH),.HEIGHT(HEIGHT),
        .ALT_WIDTH(ALT_WIDTH),.ALT_HEIGHT(ALT_HEIGHT),.WIDE_WIDTH(WIDE_WIDTH),.WIDE_HEIGHT(WIDE_HEIGHT),
        .SLOT_SHIFT(SLOT_SHIFT),.WIDE_SLOT_SHIFT(WIDE_SLOT_SHIFT),.BASE(OUTPUT_BASE),.WIDE_BASE(WIDE_OUTPUT_BASE),
        .VIEW_X(VIEW_X),.VIEW_Y(VIEW_Y),
        .SCALE_NUM(SCALE_NUM),.SCALE_DEN(SCALE_DEN),.SHARED_PIXEL_RESET(SHARED_PIXEL_RESET),
        .SHARED_PIXEL_LIVENESS(1'b1),.IIGS_FLOOD(IIGS_FLOOD)) reader_i(
        .submit_flood(IIGS_FLOOD && automatic_mode && flood_requested ?
                      {1'b1,slot_color[selected_value[1:0]]}:17'd0),.active_flood(active_flood),
        .source_alt(output_slot_profile[selected_value[1:0]*2+:2]==1),
        .source_profile(output_slot_profile[selected_value[1:0]*2+:2]),.active_alt(),.active_profile(),
        .display_view_x(display_view_x),.display_view_y(display_view_y),
        .display_view_width(display_view_width),.display_view_height(display_view_height),
        .display_scale_num(display_scale_num),.display_scale_den(display_scale_den),
        .display_h_active(display_h_active),.display_v_active(display_v_active),
        .display_h_total(display_h_total),.display_v_total(display_v_total),
        .display_source_x0(display_source_x0),.display_source_y0(display_source_y0),
        .display_phase_x0(display_phase_x0),.display_phase_y0(display_phase_y0),
        .clk(clk),.resetn(resetn),.enable(control[1] && !paused),.submit(selected_submit),.submit_value(selected_value),
        .submit_ready(submit_ready),.active_value(active_value),.active_valid(active_valid),
        .busy(reader_busy),.quiescent(reader_quiet),.error_count(read_errors),.underrun_count(underruns),
        .pixel_clk(pixel_clk),.pixel_resetn(pixel_resetn),.shared_pixel_resetn(shared_pixel_resetn),.scan_x(scan_x),.scan_y(scan_y),.vblank_start(vblank_start),
        .shared_pixel_running(pixel_running),
        .pixel_use(pixel_use),.pixel_rgb565(pixel_rgb565),
        .pixel_neighbor_rgb565(pixel_neighbor_rgb565),.pixel_opposite_rgb565(pixel_opposite_rgb565),.pixel_neighbor_weight(pixel_neighbor_weight),
        .araddr(araddr),.arlen(arlen),.arsize(arsize),.arburst(arburst),.arvalid(arvalid),.arready(arready),
        .rdata(rdata),.rresp(rresp),.rlast(rlast),.rvalid(rvalid),.rready(rready));

    multitini_video_frame_scheduler scheduler_i(
        .clk(clk),.resetn(resetn),.enable(control[2] && !paused),.clear_errors(clear_errors),
        .options(ENABLE_FRAME_EFFECTS ? options : 8'd0),
        .frame_tick(frame_tick),.capture_producer(producer),
        .capture_consumer(hardware_consumer),.reader_submit_ready(submit_ready),
        .reader_active_valid(active_valid),.reader_active_value(active_value),.reader_quiescent(reader_quiet),
        .display_submit(hardware_submit),.display_value(hardware_value),
        .engine_start(engine_start),.engine_input_slot(engine_input_slot),.engine_output_slot(engine_output_slot),
        .engine_options(engine_options),.engine_history_reset(engine_history_reset),
        .engine_busy(engine_busy),.engine_done(engine_done),.engine_error(engine_error),
        .transport_error(transport_error),.busy(scheduler_busy),.quiescent(scheduler_quiet),
        .processed_frames(processed_frames),.deadline_misses(deadline_misses),.sticky_error(scheduler_error));

    multitini_video_frame_engine #(.DYNAMIC_DISPLAY(DYNAMIC_DISPLAY),.ENABLE_FRAME_EFFECTS(ENABLE_FRAME_EFFECTS),
        .WIDTH(WIDTH),.HEIGHT(HEIGHT),
        .ALT_WIDTH(ALT_WIDTH),.ALT_HEIGHT(ALT_HEIGHT),.WIDE_WIDTH(WIDE_WIDTH),.WIDE_HEIGHT(WIDE_HEIGHT),
        .SLOT_SHIFT(SLOT_SHIFT),.WIDE_SLOT_SHIFT(WIDE_SLOT_SHIFT),
        .CAPTURE_BASE(CAPTURE_BASE),.OUTPUT_BASE(OUTPUT_BASE),.HISTORY_BASE(HISTORY_BASE),
        .WIDE_CAPTURE_BASE(WIDE_CAPTURE_BASE),.WIDE_OUTPUT_BASE(WIDE_OUTPUT_BASE),.WIDE_HISTORY_BASE(WIDE_HISTORY_BASE),
        .HISTORY_BYTES(HISTORY_BYTES),.WIDE_HISTORY_BYTES(WIDE_HISTORY_BYTES),.STRIDE(((WIDTH+63)/64)*128),
        .SCALE_NUM(SCALE_NUM),.SCALE_DEN(SCALE_DEN)) engine_i(
        .source_alt(capture_slot_profile[engine_input_slot*2+:2]==1),
        .source_profile(capture_slot_profile[engine_input_slot*2+:2]),
        .display_scale_num(display_filter_scale_num),.display_scale_den(display_filter_scale_den),
        .clk(clk),.resetn(resetn),.start(engine_start),.clear_errors(clear_errors),
        .input_slot(engine_input_slot),.output_slot(engine_output_slot),
        .options(engine_options),.history_reset(engine_history_reset),
        .last_pixel(last_pixel),.busy(engine_busy),.done(engine_done),.error(engine_error),.error_count(engine_errors),
        .cycles(engine_cycles),.max_stall(engine_max_stall),
        .awaddr(fx_awaddr),.awlen(fx_awlen),.awsize(fx_awsize),.awburst(fx_awburst),
        .awvalid(fx_awvalid),.awready(fx_awready),.wdata(fx_wdata),.wstrb(fx_wstrb),
        .wlast(fx_wlast),.wvalid(fx_wvalid),.wready(fx_wready),
        .bresp(fx_bresp),.bvalid(fx_bvalid),.bready(fx_bready),
        .araddr(fx_araddr),.arlen(fx_arlen),.arsize(fx_arsize),.arburst(fx_arburst),
        .arvalid(fx_arvalid),.arready(fx_arready),.rdata(fx_rdata),.rresp(fx_rresp),
        .rlast(fx_rlast),.rvalid(fx_rvalid),.rready(fx_rready));
endmodule
