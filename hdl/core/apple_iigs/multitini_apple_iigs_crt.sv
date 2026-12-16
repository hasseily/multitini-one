// SPDX-License-Identifier: GPL-3.0-only
`timescale 1ns/1ps
// Display-only correction. No feedback into the Mega II counters, RAM,
// floating bus or interrupt timing. One sample per VGC pixel enable.
module multitini_apple_iigs_crt #(
    parameter integer STEP_320 = 9,       // measured in 320-mode dots
    parameter integer RETAIN_64 = 53     // fraction left after one source row
) (
    input wire clk,reset,valid,pal,de,hs,vs,
    input wire [9:0] x,
    input wire [8:0] y,
    input wire [6:0] left,              // VGC first dot (44 SHR, 83/84/89 legacy)
    input wire [11:0] rgb,border_rgb,
    output reg out_valid,out_pal,out_de,out_hs,out_vs,
    output reg [9:0] out_x,
    output reg [8:0] out_y,
    output reg [23:0] out_rgb
);
    // Keep the monitor's position in Q8 on the common 640-dot grid. A
    // reversal before settling starts from the position already reached.
    // Advance through blanking. A late switch can still displace the
    // first visible rows even when the whole image uses one mode.
    localparam [12:0] STEP = 13'(STEP_320*2*256);
    reg initialized,last_pal,shr_line;
    reg [12:0] position,distance;
    wire shr = left==44;
    wire [18:0] product = distance * 6'(RETAIN_64);
    wire [12:0] residual = product[18:6];
    wire [9:0] amount = {1'b0,distance[12:4]} + 10'(distance[3]);
    always @(posedge clk) begin
        if(reset) begin
            initialized<=0;
            distance<=0;
        end else if(valid && x==0) begin
            initialized<=1;
            last_pal<=pal;
            shr_line<=shr;
            distance<=(!initialized || pal!=last_pal) ? 13'd0 :
                      shr ? position : STEP-position;
        end else if(valid && x==1) begin
            position<=shr_line ? residual : STEP-residual;
        end
    end

    // Capture columns 2..833 with the picture at 98..737. The leftmost
    // sample needs at most H=45 on entry to SHR. At the right edge the
    // 64-dot delay leaves the taps on this line, before the next X=0
    // updates the CRT position. Both histories fit in 256 live samples.
    localparam integer DELAY=64;
    localparam integer FIRST=98, END_PICTURE=FIRST+640, END_FRAME=834;
    reg [29:0] timing [0:DELAY-1];
    (* ram_style="distributed" *) reg [11:0] history [0:255];
    (* ram_style="distributed" *) reg [11:0] border_history [0:255];
    // C034 follows the slow bus in either mode. The Split capture puts
    // its changes two cells ahead of the picture. A write at H first
    // reaches the registered VGC color at H+1. Remove the two extra
    // ticks in the last PH0 when mapping the right border past H=645.
    localparam [7:0] BORDER_LEAD = 2*14+1;
    wire [7:0] border_write=x[7:0]-(x>=647 ? BORDER_LEAD+8'd2 : BORDER_LEAD);
    reg [6:0] filled;
    integer i;
    always @(posedge clk) if(valid) begin
        history[x[7:0]]<=rgb;
        border_history[border_write]<=border_rgb;
        timing[0]<={left,x,y,pal,de,hs,vs};
        for(i=1;i<DELAY;i=i+1)timing[i]<=timing[i-1];
    end
    wire [6:0] origin;
    wire [9:0] column;
    wire [12:0] other;
    assign {origin,column,other}=timing[DELAY-1];
    // Read ahead for entry to SHR (picture moves left), behind for
    // return to legacy. Clamp at the left border. Leave HBL alone.
    wire [14:0] nominal={1'b0,column,4'b0};
    wire [14:0] shifted=column>=END_FRAME ? nominal :
                        shr_line ? nominal+15'(amount) : nominal-15'(amount);
    wire [13:0] source=shifted[14] ? 14'd0 : shifted[13:0];
    function automatic [7:0] blend(input [3:0] a,b,input [4:0] f);
        reg [12:0] sum;
        begin
            sum={a,a}*(13'd16-13'(f))+{b,b}*f+13'd8;
            blend=sum[11:4];
        end
    endfunction
    reg [22:0] meta1,meta2,meta3;
    reg [13:0] u1;
    reg [6:0] start1;
    reg [7:0] addr2,next2;
    reg [7:0] border_addr2,border_next2;
    reg visible1,blank_row1,border_a2,border_b2;
    reg [11:0] a3,b3;
    // All legacy modes span 640 dots. A display dot covers 7/8 of a legacy
    // dot. Integrate both source dots in that interval, including the
    // fractional CRT shift, in one pass. Phase is in 1/128 of a dot.
    wire [16:0] scaled={u1,3'b0}-17'(u1)-17'(FIRST*112);
    wire [7:0] picture_addr=start1==44 ? u1[11:4]-(visible1 ? 8'(FIRST-44) : 8'd0) : scaled[14:7]+8'(start1);
    wire [7:0] border_addr=scaled[14:7]+8'd84;
    // Select each filter tap separately at the two picture edges.
    // The legacy and SHR grids both have exact edges at 98 and 738.
    wire border_a=visible1 && (blank_row1 || u1[13:4]<FIRST || u1[13:4]>=END_PICTURE);
    wire border_b=visible1 && (blank_row1 || u1[13:4]<FIRST-1 || u1[13:4]>=END_PICTURE-1);
    wire [6:0] overlap=scaled[6:0]>16 ? scaled[6:0]-7'd16 : 7'd0;
    reg [6:0] overlap2;
    reg legacy2;
    reg [3:0] frac2;
    reg [4:0] frac3;
    reg v1,v2,v3;
    always @(posedge clk) begin
        if(reset) begin
            filled<=0;v1<=0;v2<=0;v3<=0;out_valid<=0;
            {out_x,out_y,out_pal,out_de,out_hs,out_vs}<=0;
            out_rgb<=0;
        end else begin
            if(valid && filled<7'(DELAY))filled<=filled+1'b1;
            v1<=valid && filled==7'(DELAY);
            v2<=v1;v3<=v2;out_valid<=v3;
            if(valid) begin
                meta1<={column,other};u1<=source;
                start1<=column>=END_FRAME ? 7'd44 : origin;
                visible1<=column<END_FRAME;
                blank_row1<=other[12:4]<256 || other[12:4]>=(origin==44 ? 456 : 448);
            end
            if(v1) begin
                meta2<=meta1;frac2<=u1[3:0];
                legacy2<=start1!=44 || border_a;overlap2<=overlap;
                addr2<=picture_addr;next2<=picture_addr+1'b1;
                border_a2<=border_a;border_b2<=border_b;
                border_addr2<=border_addr;border_next2<=border_addr+1'b1;
            end
            if(v2) begin
                meta3<=meta2;
                frac3<=legacy2 ? 5'((overlap2+7'd3)/7'd7) : {1'b0,frac2};
                a3<=border_a2 ? border_history[border_addr2] : history[addr2];
                b3<=border_b2 ? border_history[border_next2] : history[next2];
            end
            if(v3) begin
                {out_x,out_y,out_pal,out_de,out_hs,out_vs}<=meta3;
                out_rgb<={blend(a3[11:8],b3[11:8],frac3),
                          blend(a3[7:4],b3[7:4],frac3),
                          blend(a3[3:0],b3[3:0],frac3)};
            end
        end
    end
endmodule
