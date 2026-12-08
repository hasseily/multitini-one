// SPDX-License-Identifier: GPL-3.0-only
`timescale 1ns / 1ps

// 1920x1080p60 timing, diagnostic fallback, and physical DVI output stage for
// a 148.5 MHz pixel clock. The machine framebuffer is selected only when its
// bridge has latched machine_enable at vblank; otherwise diagnostics remain on.
module multitini_video_test #(
    parameter bit DYNAMIC_DISPLAY=1'b0,
    parameter bit SIGNED_VIEWPORT=1'b0,
    parameter int H_ACTIVE = 1920,
    parameter int H_FRONT  = 88,
    parameter int H_SYNC   = 44,
    parameter int H_TOTAL  = 2200,
    parameter int V_ACTIVE = 1080,
    parameter int V_FRONT  = 4,
    parameter int V_SYNC   = 5,
    parameter int V_TOTAL  = 1125,
    parameter bit ENABLE_EFFECTS = 1'b0,
    parameter integer SOURCE_SCALE_NUM = 4,
    parameter integer SOURCE_SCALE_DEN = 1,
    parameter bit SHARED_PIXEL_RESET = 1'b0,
    parameter bit SHARED_PIXEL_LIVENESS = 1'b0
) (
    input wire [11:0] display_h_active,display_h_front,display_h_sync,display_h_total,
    input wire [11:0] display_v_active,display_v_front,display_v_sync,display_v_total,
    input wire display_h_positive,display_v_positive,
    input wire [3:0] display_scale_num,display_scale_den,
    input  logic       pixel_clk,
    input  logic       resetn,
    input  logic       enable,
    input  logic       machine_enable,
    input  wire control_clk, control_resetn, shared_pixel_resetn, shared_pixel_running,
    input  wire effect_write,
    input  wire [9:0] effect_address,
    input  wire [31:0] effect_data,
    input  wire effect_commit,
    input  wire [31:0] effect_commit_sequence,
    output wire effect_busy, effect_active_valid, effect_rejected,
    output wire [31:0] effect_active_sequence,
    input wire [11:0] viewport_x, viewport_y, viewport_width, viewport_height,
    input  logic [15:0] machine_rgb565,
    input wire [15:0] machine_neighbor_rgb565,
    input wire [15:0] machine_opposite_rgb565,
    input wire machine_dot_valid,
    input wire [7:0] machine_neighbor_weight,
    input  logic        border_opaque,
    input  logic [15:0] border_rgb565,
    input  logic       ui_opaque,
    input  logic [15:0] ui_rgb565,
    output logic [11:0] scan_x,
    output logic [11:0] scan_y,
    output logic        vblank_start,
    (* IOB = "TRUE" *) output logic [4:0] dvi_red,
    (* IOB = "TRUE" *) output logic [5:0] dvi_grn,
    (* IOB = "TRUE" *) output logic [4:0] dvi_blu,
    output logic       dvi_clk,
    (* IOB = "TRUE" *) output logic       dvi_de,
    (* IOB = "TRUE" *) output logic       dvi_hsync,
    (* IOB = "TRUE" *) output logic       dvi_vsync
);
    localparam int MAIN_X0 = 384;
    localparam int MAIN_Y0 = 408;
    localparam int MAIN_WIDTH = 1152;
    localparam int MAIN_HEIGHT = 112;
    localparam int ONE_X0 = 864;
    localparam int ONE_Y0 = 568;
    localparam int ONE_WIDTH = 192;
    localparam int ONE_HEIGHT = 56;
    localparam int HINT_X0 = 672;
    localparam int HINT_Y0 = 680;
    localparam int HINT_WIDTH = 576;
    localparam int HINT_HEIGHT = 28;

    logic [11:0] x;
    logic [11:0] y;
    logic [15:0] diagnostic_rgb565;
    logic [15:0] diagnostic_rgb565_q;
    logic [15:0] selected_rgb565;
    logic active;
    logic use_machine;
    logic unused_enable;
    wire [11:0] h_active=DYNAMIC_DISPLAY ? display_h_active : H_ACTIVE;
    wire [11:0] v_active=DYNAMIC_DISPLAY ? display_v_active : V_ACTIVE;
    // Mode-derived origins settle in the pixel domain while reset
    // remains asserted. There is no reset on these registers, so geometry can
    // continue to propagate while all pixel consumers are held at frame start.
    wire [11:0] h_total=DYNAMIC_DISPLAY ? display_h_total : H_TOTAL;
    wire [11:0] v_total=DYNAMIC_DISPLAY ? display_v_total : V_TOTAL;
    logic [11:0] next_x, next_y;
    always_comb begin
        next_x = resetn ? x + 12'd1 : 12'd0;
        next_y = resetn ? y : 12'd0;
        if (resetn && x == h_total - 1) begin
            next_x = 12'd0;
            next_y = (y == v_total - 1) ? 12'd0 : y + 12'd1;
        end
    end
    wire compact_next = DYNAMIC_DISPLAY && h_active < 12'd1920;
    wire [11:0] next_render_x = compact_next ? {next_x[10:0],1'b0} : next_x;
    wire [11:0] next_render_y = compact_next ? {next_y[10:0],1'b0} : next_y;
    logic [11:0] brand_x, brand_y;
    wire [11:0] brand_x_origin = compact_next ? h_active - 12'd962 : 12'd0;
    wire [11:0] brand_y_origin = compact_next ? v_active - 12'd540 : 12'd0;
    wire [11:0] main_dx_origin = compact_next ? h_active - 12'd554 : 12'd384;
    wire [11:0] main_dy_origin = compact_next ? v_active - 12'd150 : 12'd408;
    wire [11:0] one_dx_origin = compact_next ? h_active - 12'd86 : 12'd864;
    wire [11:0] one_dy_origin = compact_next ? v_active + 12'd10 : 12'd568;
    wire [11:0] hint_dx_origin = compact_next ? h_active - 12'd284 : 12'd672;
    wire [11:0] hint_dy_origin = compact_next ? v_active + 12'd122 : 12'd680;
    logic [11:0] main_dx;
    logic [11:0] main_dy;
    logic [11:0] one_dx;
    logic [11:0] one_dy;
    logic [11:0] hint_dx;
    logic [11:0] hint_dy;
    logic [3:0] main_index;
    logic [1:0] one_index;
    logic [4:0] hint_index;
    logic [2:0] main_column;
    logic [2:0] main_row;
    logic [2:0] one_column;
    logic [2:0] one_row;
    logic [2:0] hint_column;
    logic [2:0] hint_row;
    logic [63:0] main_glyph;
    logic [63:0] one_glyph;
    logic [63:0] hint_glyph;
    logic main_pixel;
    logic one_pixel;
    logic hint_pixel;

    // Register the eight local coordinates on the edge that advances x/y.
    // The following glyph lookup and live-video output retain their phases.
    always_ff @(posedge pixel_clk) begin
        brand_x <= next_render_x - brand_x_origin;
        brand_y <= next_render_y - brand_y_origin;
        main_dx <= next_render_x - main_dx_origin;
        main_dy <= next_render_y - main_dy_origin;
        one_dx <= next_render_x - one_dx_origin;
        one_dy <= next_render_y - one_dy_origin;
        hint_dx <= next_render_x - hint_dx_origin;
        hint_dy <= next_render_y - hint_dy_origin;
    end

    function automatic logic [34:0] standby_glyph_5x7(input logic [6:0] character);
        case (character)
            7'h31: standby_glyph_5x7 = {5'b00100, 5'b01100, 5'b00100,
                                    5'b00100, 5'b00100, 5'b00100,
                                    5'b01110};
            7'h32: standby_glyph_5x7 = {5'b01110, 5'b10001, 5'b00001,
                                    5'b00010, 5'b00100, 5'b01000,
                                    5'b11111};
            7'h45: standby_glyph_5x7 = {5'b11111, 5'b10000, 5'b10000,
                                    5'b11110, 5'b10000, 5'b10000,
                                    5'b11111};
            7'h46: standby_glyph_5x7 = {5'b11111, 5'b10000, 5'b10000,
                                    5'b11110, 5'b10000, 5'b10000,
                                    5'b10000};
            7'h49: standby_glyph_5x7 = {5'b11111, 5'b00100, 5'b00100,
                                    5'b00100, 5'b00100, 5'b00100,
                                    5'b11111};
            7'h4C: standby_glyph_5x7 = {5'b10000, 5'b10000, 5'b10000,
                                    5'b10000, 5'b10000, 5'b10000,
                                    5'b11111};
            7'h4D: standby_glyph_5x7 = {5'b10001, 5'b11011, 5'b10101,
                                    5'b10101, 5'b10001, 5'b10001,
                                    5'b10001};
            7'h4E: standby_glyph_5x7 = {5'b10001, 5'b11001, 5'b10101,
                                    5'b10011, 5'b10001, 5'b10001,
                                    5'b10001};
            7'h4F: standby_glyph_5x7 = {5'b01110, 5'b10001, 5'b10001,
                                    5'b10001, 5'b10001, 5'b10001,
                                    5'b01110};
            7'h50: standby_glyph_5x7 = {5'b11110, 5'b10001, 5'b10001,
                                    5'b11110, 5'b10000, 5'b10000,
                                    5'b10000};
            7'h52: standby_glyph_5x7 = {5'b11110, 5'b10001, 5'b10001,
                                    5'b11110, 5'b10100, 5'b10010,
                                    5'b10001};
            7'h53: standby_glyph_5x7 = {5'b01111, 5'b10000, 5'b10000,
                                    5'b01110, 5'b00001, 5'b00001,
                                    5'b11110};
            7'h54: standby_glyph_5x7 = {5'b11111, 5'b00100, 5'b00100,
                                    5'b00100, 5'b00100, 5'b00100,
                                    5'b00100};
            7'h55: standby_glyph_5x7 = {5'b10001, 5'b10001, 5'b10001,
                                    5'b10001, 5'b10001, 5'b10001,
                                    5'b01110};
            default: standby_glyph_5x7 = 35'd0;
        endcase
    endfunction

    // Pad each original row to eight columns at elaboration time. The runtime
    // glyph address is just {row,column}, avoiding a multiplier and subtractor
    // on the 148.5 MHz standby color path. The original 5x7 pixels are unchanged.
    function automatic logic [63:0] standby_glyph(input logic [6:0] character);
        logic [34:0] glyph;
        glyph = standby_glyph_5x7(character);
        standby_glyph = 64'd0;
        for (int row_index = 0; row_index < 7; row_index++)
            for (int column_index = 0; column_index < 5; column_index++)
                standby_glyph[row_index*8+column_index] = glyph[34-row_index*5-column_index];
    endfunction

    function automatic logic [6:0] main_character(input logic [3:0] index);
        case (index)
            4'd0: main_character = 7'h4D;
            4'd1: main_character = 7'h55;
            4'd2: main_character = 7'h4C;
            4'd3: main_character = 7'h54;
            4'd4: main_character = 7'h49;
            4'd5: main_character = 7'h54;
            4'd6: main_character = 7'h49;
            4'd7: main_character = 7'h4E;
            4'd8: main_character = 7'h49;
            default: main_character = 7'h20;
        endcase
    endfunction

    function automatic logic [6:0] one_character(input logic [1:0] index);
        case (index)
            2'd0: one_character = 7'h4F;
            2'd1: one_character = 7'h4E;
            2'd2: one_character = 7'h45;
            default: one_character = 7'h20;
        endcase
    endfunction

    function automatic logic [6:0] hint_character(input logic [4:0] index);
        case (index)
            5'd0:  hint_character = 7'h50;
            5'd1:  hint_character = 7'h52;
            5'd2:  hint_character = 7'h45;
            5'd3:  hint_character = 7'h53;
            5'd4:  hint_character = 7'h53;
            5'd6:  hint_character = 7'h46;
            5'd7:  hint_character = 7'h31;
            5'd8:  hint_character = 7'h32;
            5'd10: hint_character = 7'h46;
            5'd11: hint_character = 7'h4F;
            5'd12: hint_character = 7'h52;
            5'd14: hint_character = 7'h4D;
            5'd15: hint_character = 7'h45;
            5'd16: hint_character = 7'h4E;
            5'd17: hint_character = 7'h55;
            default: hint_character = 7'h20;
        endcase
    endfunction

    wire [11:0] h_front=DYNAMIC_DISPLAY ? display_h_front : H_FRONT;
    wire [11:0] h_sync=DYNAMIC_DISPLAY ? display_h_sync : H_SYNC;
    wire [11:0] v_front=DYNAMIC_DISPLAY ? display_v_front : V_FRONT;
    wire [11:0] v_sync=DYNAMIC_DISPLAY ? display_v_sync : V_SYNC;
    wire h_positive=!DYNAMIC_DISPLAY || display_h_positive;
    wire v_positive=!DYNAMIC_DISPLAY || display_v_positive;
    assign scan_x = x;
    assign scan_y = y;
    assign vblank_start = resetn && x == 0 && y == v_active;
    assign unused_enable = enable;

    always_ff @(posedge pixel_clk) begin
        x <= next_x;
        y <= next_y;
    end

    always_comb begin
        active = x < h_active && y < v_active;
        // machine_enable is the bridge's vblank-latched mode decision. The raw
        // diagnostic request must not override it here or DVI can change source
        // in the middle of an active scan.
        use_machine = machine_enable;
        main_index = main_dx[10:7];
        main_column = main_dx[6:4];
        main_row = main_dy[6:4];
        one_index = one_dx[7:6];
        one_column = one_dx[5:3];
        one_row = one_dy[5:3];
        hint_index = hint_dx[9:5];
        hint_column = hint_dx[4:2];
        hint_row = hint_dy[4:2];
        main_glyph = standby_glyph(main_character(main_index));
        one_glyph = standby_glyph(one_character(one_index));
        hint_glyph = standby_glyph(hint_character(hint_index));
        main_pixel = main_dx < 12'(MAIN_WIDTH) &&
                     main_dy < 12'(MAIN_HEIGHT) &&
                     main_column < 5 &&
                     main_glyph[{main_row, main_column}];
        one_pixel = one_dx < 12'(ONE_WIDTH) &&
                    one_dy < 12'(ONE_HEIGHT) &&
                    one_column < 5 &&
                    one_glyph[{one_row, one_column}];
        hint_pixel = hint_dx < 12'(HINT_WIDTH) &&
                     hint_dy < 12'(HINT_HEIGHT) &&
                     hint_column < 5 &&
                     hint_glyph[{hint_row, hint_column}];

        // Branded standby instead of failure-like color bars. Power-of-two
        // cell sizes keep this path shallow enough for the 148.5 MHz output.
        diagnostic_rgb565 = 16'h0842;
        if (x < h_active && y < v_active &&
            (brand_x[6:0] == 7'd0 || brand_y[6:0] == 7'd0))
            diagnostic_rgb565 = 16'h1063;
        if (brand_x >= 12'd256 && brand_x < 12'd1664 &&
            brand_y >= 12'd300 && brand_y < 12'd780)
            diagnostic_rgb565 = 16'h1084;
        if (brand_x >= 12'd384 && brand_x < 12'd960 &&
            brand_y >= 12'd352 && brand_y < 12'd360)
            diagnostic_rgb565 = 16'h2DFF;
        if (brand_x >= 12'd960 && brand_x < 12'd1536 &&
            brand_y >= 12'd352 && brand_y < 12'd360)
            diagnostic_rgb565 = 16'hF15F;
        if (main_pixel)
            diagnostic_rgb565 = main_index < 4'd5 ? 16'h2DFF : 16'hF15F;
        if (one_pixel) diagnostic_rgb565 = 16'hFFFF;
        if (hint_pixel) diagnostic_rgb565 = 16'hBDF7;
        selected_rgb565 = ui_opaque ? ui_rgb565 :
                          (use_machine ? (border_opaque ? border_rgb565 : machine_rgb565) :
                                         diagnostic_rgb565_q);
    end

    // The standby glyph renderer contains coordinate compares, character
    // lookup, and a variable glyph-bit selection. Register its result before
    // the final DVI stage so that decorative diagnostics cannot become the
    // critical 148.5 MHz output path. Live machine and overlay pixels retain
    // their existing single-stage latency.
    always_ff @(posedge pixel_clk) begin
        if (!resetn)
            diagnostic_rgb565_q <= 16'h0842;
        else
            diagnostic_rgb565_q <= diagnostic_rgb565;
    end

    generate if (ENABLE_EFFECTS) begin : g_effects
        wire [15:0] processed_rgb;
        wire processed_de, processed_hsync, processed_vsync;
        wire signed [13:0] relative_x=$signed({2'b0,scan_x})-
            $signed({{2{viewport_x[11]}},viewport_x});
        wire signed [13:0] relative_y=$signed({2'b0,scan_y})-
            $signed({{2{viewport_y[11]}},viewport_y});
        wire in_unsigned_viewport = scan_x >= viewport_x && scan_y >= viewport_y &&
            {1'b0,scan_x} < {1'b0,viewport_x}+{1'b0,viewport_width} &&
            {1'b0,scan_y} < {1'b0,viewport_y}+{1'b0,viewport_height};
        wire in_viewport = SIGNED_VIEWPORT ?
            relative_x>=0 && relative_y>=0 &&
            relative_x<$signed({2'b0,viewport_width}) &&
            relative_y<$signed({2'b0,viewport_height}) : in_unsigned_viewport;
        // Inside the full image these offsets are nonnegative and below 4096.
        // Cropping therefore retains the original scanline, mask and dot phase.
        wire [11:0] effect_x=SIGNED_VIEWPORT ? relative_x[11:0] : scan_x-viewport_x;
        wire [11:0] effect_y=SIGNED_VIEWPORT ? relative_y[11:0] : scan_y-viewport_y;
        multitini_video_effects #(.DYNAMIC_DISPLAY(DYNAMIC_DISPLAY),.SOURCE_SCALE_NUM(SOURCE_SCALE_NUM),
            .SOURCE_SCALE_DEN(SOURCE_SCALE_DEN),.SHARED_PIXEL_RESET(SHARED_PIXEL_RESET),
            .SHARED_PIXEL_LIVENESS(SHARED_PIXEL_LIVENESS)) effects_i (
            .display_scale_num(display_scale_num),.display_scale_den(display_scale_den),
            .control_clk(control_clk),.control_resetn(control_resetn),
            .effect_write(effect_write),.effect_address(effect_address),.effect_data(effect_data),
            .effect_commit(effect_commit),.effect_commit_sequence(effect_commit_sequence),
            .effect_busy(effect_busy),.effect_active_valid(effect_active_valid),
            .effect_rejected(effect_rejected),.effect_active_sequence(effect_active_sequence),
            .pixel_clk(pixel_clk),.pixel_resetn(resetn),.shared_pixel_resetn(shared_pixel_resetn),
            .shared_pixel_running(shared_pixel_running),.vblank_start(vblank_start),
            .pixel_rgb565(selected_rgb565),
            .pixel_neighbor_rgb565(machine_neighbor_rgb565),
            .pixel_opposite_rgb565(machine_opposite_rgb565),.pixel_dot_valid(machine_dot_valid),.pixel_neighbor_weight(machine_neighbor_weight),
            .pixel_effect_enable(active && use_machine && !ui_opaque && !border_opaque && in_viewport),
            .pixel_x(effect_x),.pixel_y(effect_y),
            .pixel_de(active),
            .pixel_hsync((x >= h_active+h_front && x < h_active+h_front+h_sync) ^ !h_positive),
            .pixel_vsync((y >= v_active+v_front && y < v_active+v_front+v_sync) ^ !v_positive),
            .output_rgb565(processed_rgb),.output_de(processed_de),
            .output_hsync(processed_hsync),.output_vsync(processed_vsync)
        );
        // Preserve the physical IOB stage and forwarded DVI-clock relation.
        // Every selected pixel, including unmodified text/borders/standby,
        // travels through the same nine stages as DE and both sync signals.
        always_ff @(posedge pixel_clk) begin
            if (!resetn) begin
                dvi_red<=0;dvi_grn<=0;dvi_blu<=0;dvi_de<=0;dvi_hsync<=0;dvi_vsync<=0;
            end else begin
                dvi_red<=processed_de ? processed_rgb[15:11] : 0;
                dvi_grn<=processed_de ? processed_rgb[10:5] : 0;
                dvi_blu<=processed_de ? processed_rgb[4:0] : 0;
                dvi_de<=processed_de;dvi_hsync<=processed_hsync;dvi_vsync<=processed_vsync;
            end
        end
    end else begin : g_direct
        assign effect_busy=1'b0, effect_active_valid=1'b0, effect_rejected=1'b0;
        assign effect_active_sequence=32'd0;
    always_ff @(posedge pixel_clk) begin
        if (!resetn) begin
            dvi_red   <= 5'd0;
            dvi_grn   <= 6'd0;
            dvi_blu   <= 5'd0;
            dvi_de    <= 1'b0;
            dvi_hsync <= 1'b0;
            dvi_vsync <= 1'b0;
        end else begin
            dvi_red   <= active ? selected_rgb565[15:11] : 5'd0;
            dvi_grn   <= active ? selected_rgb565[10:5] : 6'd0;
            dvi_blu   <= active ? selected_rgb565[4:0] : 5'd0;
            dvi_de    <= active;
            dvi_hsync <= (x >= h_active + h_front &&
                         x < h_active + h_front + h_sync) ^ !h_positive;
            dvi_vsync <= (y >= v_active + v_front &&
                         y < v_active + v_front + v_sync) ^ !v_positive;
        end
    end

    end endgenerate

    ODDR #(
        .DDR_CLK_EDGE("OPPOSITE_EDGE"),
        .INIT(1'b0),
        .SRTYPE("SYNC")
    ) dvi_clk_oddr (
        .Q(dvi_clk), .C(pixel_clk), .CE(1'b1),
        .D1(1'b0), .D2(1'b1), .R(1'b0), .S(1'b0)
    );

endmodule
