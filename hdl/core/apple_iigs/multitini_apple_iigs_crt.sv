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
    input wire [11:0] rgb,
    output reg out_valid,out_pal,out_de,out_hs,out_vs,
    output reg [9:0] out_x,
    output reg [8:0] out_y,
    output reg [23:0] out_rgb,
    output reg [16:0] out_native         // SHR flag and unscaled RGB565
);
    // Keep the monitor's position in Q8 on the common 640-dot grid. A
    // reversal before settling starts from the position already reached.
    // Sample once per line, including blanking, before vertical doubling.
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

    // Allow lookahead for both the 560 -> 640 expansion and a left shift.
    // Keep the sync/coordinate delay fixed. The last 80 pixels of each
    // 912-dot line occupy addresses 64..143. The first 80 of the next line
    // cannot overtake their reads. No history RAM needs reset.
    localparam integer DELAY=80;
    reg [41:0] timing [0:DELAY-1];
    (* ram_style="distributed" *) reg [11:0] history [0:255];
    reg [6:0] filled;
    integer i;
    always @(posedge clk) if(valid) begin
        history[x[7:0]]<=rgb;
        timing[0]<={rgb,left,x,y,pal,de,hs,vs};
        for(i=1;i<DELAY;i=i+1)timing[i]<=timing[i-1];
    end
    wire [6:0] origin;
    wire [9:0] column;
    wire [12:0] other;
    wire [11:0] raw;
    assign {raw,origin,column,other}=timing[DELAY-1];
    // Read ahead for entry to SHR (picture moves left), behind for
    // return to legacy. Clamp at the left border. Leave HBL alone.
    wire [14:0] nominal={1'b0,column,4'b0};
    wire [14:0] shifted=column>=726 ? nominal :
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
    reg [16:0] raw1,raw2,raw3;
    reg [13:0] u1;
    reg [6:0] start1;
    reg [7:0] addr2,next2;
    reg [11:0] a3,b3;
    // Mixed candidate only. A destination dot covers 7/8 of a legacy
    // dot. Integrate both source dots in that interval, including the
    // fractional CRT shift, in one pass. Phase is in 1/128 of a dot.
    wire [16:0] scaled={u1,3'b0}-17'(u1)+{3'd0,start1,7'd0}-17'd4928;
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
            out_rgb<=0;out_native<=0;
        end else begin
            if(valid && filled<7'(DELAY))filled<=filled+1'b1;
            v1<=valid && filled==7'(DELAY);
            v2<=v1;v3<=v2;out_valid<=v3;
            if(valid) begin
                meta1<={column,other};u1<=source;
                raw1<={origin==44,raw[11:8],raw[11],raw[7:4],raw[7:6],raw[3:0],raw[3]};
                start1<=column>=726 ? 7'd44 : origin;
            end
            if(v1) begin
                meta2<=meta1;raw2<=raw1;frac2<=u1[3:0];
                legacy2<=start1!=44;overlap2<=overlap;
                addr2<=start1==44 ? u1[11:4] : scaled[14:7];
                next2<=(start1==44 ? u1[11:4] : scaled[14:7])+1'b1;
            end
            if(v2) begin
                meta3<=meta2;raw3<=raw2;
                frac3<=legacy2 ? 5'((overlap2+7'd3)/7'd7) : {1'b0,frac2};
                a3<=history[addr2];b3<=history[next2];
            end
            if(v3) begin
                {out_x,out_y,out_pal,out_de,out_hs,out_vs}<=meta3;
                out_native<=raw3;
                out_rgb<={blend(a3[11:8],b3[11:8],frac3),
                          blend(a3[7:4],b3[7:4],frac3),
                          blend(a3[3:0],b3[3:0],frac3)};
            end
        end
    end
endmodule
