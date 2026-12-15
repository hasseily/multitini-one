// SPDX-License-Identifier: GPL-3.0-only
`timescale 1ns/1ps
module tb_apple_iigs_crt;
    reg clk=0,reset=1,valid=0,pal=0;
    reg [9:0] x=0;
    reg [8:0] y=0;
    reg [6:0] left;
    reg [11:0] rgb;
    wire out_valid,out_pal,out_de,out_hs,out_vs;
    wire [9:0] out_x;
    wire [8:0] out_y;
    wire [23:0] out_rgb;
    wire [16:0] out_native;
    wire de=x<704, hs=x>=750 && x<819, vs=y==320;
    always #5 clk=~clk;
    multitini_apple_iigs_crt dut(.*);

    // Independent expected samples in sixteenths, before line doubling.
    localparam [296:0] PROFILE={
        9'd288,9'd239,9'd198,9'd164,9'd135,9'd112,9'd93,9'd77,9'd64,
        9'd53,9'd44,9'd36,9'd30,9'd25,9'd20,9'd17,9'd14,9'd12,9'd10,
        9'd8,9'd6,9'd5,9'd4,9'd4,9'd3,9'd2,9'd2,9'd2,9'd1,9'd1,9'd1,9'd1,9'd1};
    function automatic integer shift(input integer n);
        if(n>=2 && n<35)shift=-int'(PROFILE[(34-n)*9+:9]);
        else if(n>=42 && n<75)shift=int'(PROFILE[(74-n)*9+:9]);
        else case(n)
            82:shift=-288;83:shift=-239;84:shift=91;85:shift=-213;
            default:shift=0;
        endcase
    endfunction
    function automatic integer origin(input integer n);
        if((n>=2 && n<42) || n==82 || n==83 || n==85)origin=44;
        else if(n==1 || n==42 || n==84)origin=89;
        else if(n==47)origin=83;
        else origin=84;
    endfunction
    function automatic [11:0] pattern(input integer n,h);
        pattern={4'(h+n),4'((h/16)^n),4'((h/42)+n)};
    endfunction
    integer checked=0;
    always @(negedge clk) if(out_valid && !reset)begin : check
        integer n,h,src,f,k,first,last;
        reg [11:0] a,b,raw;
        reg [23:0] expected;
        n=checked/912;h=checked%912;
        if(out_x!==h[9:0] || out_y!==9'(256+n) || out_pal!==(n>=86) ||
           out_de!==(h<704) || out_hs!==(h>=750 && h<819) || out_vs!==(n==64))
            $fatal(1,"CRT timing mismatch at line %0d pixel %0d",n,h);
        raw=pattern(n,h);
        if(out_native!=={origin(n)==44,raw[11:8],raw[11],raw[7:4],raw[7:6],raw[3:0],raw[3]})
            $fatal(1,"Native path changed at line %0d pixel %0d",n,h);
        src=h*16-(h<726 ? shift(n) : 0);
        if(src<0)src=0;
        f=src%16;
        if(h>=726 || origin(n)==44)begin
            a=pattern(n,src/16);b=pattern(n,src/16+1);
        end else begin
            first=origin(n)*128+(src-44*16)*7;
            last=first+112;
            a=pattern(n,first/128);b=pattern(n,first/128+1);
            f=first/128==last/128 ? 0 : (last%128+3)/7;
        end
        for(k=0;k<3;k=k+1)
            expected[8*k+:8]=8'((17*((16-f)*int'(a[4*k+:4])+f*int'(b[4*k+:4]))+8)/16);
        if(out_rgb!==expected)
            $fatal(1,"CRT line %0d H=%0d shift=%0d got=%h expected=%h",n,h,shift(n),out_rgb,expected);
        checked=checked+1;
    end
    integer i,n;
    initial begin
        repeat(110)@(negedge clk); // also allow Xilinx global reset to release
        reset=0;
        for(i=0;i<88*912+80;i=i+1)begin
            n=i/912;pal=n>=86;x=10'(i%912);y=9'(n+256);
            left=7'(origin(n));rgb=pattern(n,int'(x));valid=1;
            @(negedge clk);valid=0;
            repeat(6)@(negedge clk);
        end
        if(checked!=88*912)$fatal(1,"Incomplete CRT test %0d",checked);
        $display("PASS IIgs CRT: %0d pixels, both directions, rapid reversals, PAL restart",checked);
        $finish;
    end
endmodule
