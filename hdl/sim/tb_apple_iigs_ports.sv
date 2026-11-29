// SPDX-License-Identifier: GPL-3.0-only
`timescale 1ns/1ps
module tb_apple_iigs_ports;
    reg clk=0, load_clk=0;
    always #5 clk=~clk;
    always #7 load_clk=~load_clk;
    reg ea=0,eb=0,wa=0,wb=0;
    reg [3:0] aa=0,ab=0;
    reg [7:0] da=0,db=0;
    wire [7:0] qa,qb;
    bram #(.widthad_a(4)) memory(.clock_a(clk),.enable_a(ea),.wren_a(wa),.address_a(aa),.data_a(da),.q_a(qa),
        .clock_b(load_clk),.enable_b(eb),.wren_b(wb),.address_b(ab),.data_b(db),.q_b(qb));
    reg ce=0,lwe=0;
    reg [3:0] address=0,laddr=0;
    reg [7:0] ldata=0;
    wire [7:0] rom_q;
    apple_iigs_runtime_rom #(.AW(4)) rom(.clock(clk),.ce(ce),.address(address),.q(rom_q),
        .load_clk(load_clk),.load_we(lwe),.load_addr(laddr),.load_data(ldata));
    reg [7:0] pram_addr=0,pram_data=0;
    reg pram_write=0;
    wire [7:0] pram_q;
    reg rtc_reset=1,rtc_addr=0,rtc_rw=1,rtc_strobe=0;
    reg [7:0] rtc_din=0;
    wire [7:0] rtc_dout;
    reg [7:0] expected_pram[0:255];
    prtc rtc(.CLK_14M(clk),.cen(1'b1),.reset(rtc_reset),.addr(rtc_addr),.timestamp(33'b0),.din(rtc_din),
        .dout(rtc_dout),.onesecond_irq(),.qtrsecond_irq(),.rw(rtc_rw),.strobe(rtc_strobe),
        .bk_addr(pram_addr),.bk_wr(pram_write),.bk_data(pram_data),.bk_q(pram_q));

    task automatic rtc_write(input bit control, input logic [7:0] data);
        @(negedge clk);
        rtc_addr=control; rtc_rw=0; rtc_din=data; rtc_strobe=1;
        @(posedge clk); #1;
        rtc_strobe=0; rtc_rw=1;
    endtask

    task automatic select_pram(input logic [7:0] address);
        rtc_write(0, {5'b00111,address[7:5]});
        rtc_write(1, 8'h80);
        rtc_write(0, {1'b0,address[4:0],2'b00});
        rtc_write(1, 8'h80);
    endtask

    initial begin
        #1;
        if (qa!==0 || qb!==0) $fatal(1,"BRAM zero initialization");
        for (integer i=0;i<256;i=i+1) begin
            pram_addr=i; #1;
            if (pram_q!==0) $fatal(1,"PRAM embeds initial data instead of invalid zero state");
        end
        @(negedge clk); ea=1;wa=1;aa=3;da=8'hA5;
        @(posedge clk); #1;
        if(qa!==8'hA5) $fatal(1,"BRAM port A must be write-first");
        @(negedge clk); ea=0;aa=4;da=8'h22;
        @(posedge clk); #1;
        if(qa!==8'hA5) $fatal(1,"BRAM port A CE must hold output and suppress write");
        @(negedge load_clk); eb=1;ab=3;wb=0;
        @(posedge load_clk); #1;
        if(qb!==8'hA5) $fatal(1,"BRAM second clock synchronous read");
        @(negedge load_clk); wb=1;ab=4;db=8'h5A;
        @(posedge load_clk); #1;
        if(qb!==8'h5A) $fatal(1,"BRAM port B must be write-first");
        @(negedge load_clk); eb=0;wb=0;
        @(negedge clk); ea=1;wa=0;aa=4;
        @(posedge clk); #1;
        if(qa!==8'h5A) $fatal(1,"BRAM cross-clock write/read");
        @(negedge load_clk); lwe=1;laddr=1;ldata=8'h77;
        @(posedge load_clk); #1;
        @(negedge load_clk); laddr=2;ldata=8'h88;
        @(posedge load_clk); #1;
        @(negedge load_clk); lwe=0;
        @(negedge clk); ce=1;address=1;
        @(posedge clk); #1;
        if(rom_q!==8'h77) $fatal(1,"Runtime ROM read after upload");
        @(negedge clk); ce=0;address=2;
        @(posedge clk); #1;
        if(rom_q!==8'h77) $fatal(1,"Runtime ROM read CE hold");
        @(negedge clk); ce=1;
        @(posedge clk); #1;
        if(rom_q!==8'h88) $fatal(1,"Runtime ROM one-edge read latency");
        @(negedge clk); pram_addr=8'h42;pram_data=8'hCD;pram_write=1;
        @(posedge clk); #1;
        if(pram_q!==8'hCD) $fatal(1,"Runtime PRAM backup restore");
        pram_write=0; rtc_reset=0;
        for (integer i=0; i<256; i=i+1) expected_pram[i]=0;
        expected_pram[8'h42]=8'hCD;

        for (integer i=0; i<256; i=i+1) begin
            select_pram(i[7:0]);
            rtc_write(0, i[7:0] ^ 8'h3C);
            pram_addr=i[0] ? i[7:0] : ~i[7:0];
            pram_data=i[7:0] ^ 8'hA5; pram_write=1;
            rtc_write(1, 8'h80);
            pram_write=0;
            expected_pram[i]=i[7:0] ^ 8'h3C;
            expected_pram[pram_addr]=pram_data;
            if (pram_q!==expected_pram[pram_addr]) $fatal(1,"PRAM backup write at %h",pram_addr);
            pram_addr=i[7:0]; #1;
            if (pram_q!==expected_pram[i]) $fatal(1,"Concurrent PRAM writes at %h",pram_addr);
        end

        for (integer i=0; i<256; i=i+1) begin
            select_pram(i[7:0]);
            pram_addr=i[7:0]; pram_data=~expected_pram[i]; pram_write=1;
            rtc_write(1, 8'hC0);
            pram_write=0; rtc_addr=0; #1;
            if (rtc_dout!==expected_pram[i]) $fatal(1,"Guest PRAM read sampled wrong byte at %h",pram_addr);
            if (pram_q!==pram_data) $fatal(1,"Backup read after concurrent guest read at %h",pram_addr);
            expected_pram[i]=pram_data;
        end

        rtc_reset=1;
        @(posedge clk); #1;
        for (integer i=0; i<256; i=i+1) begin
            pram_addr=i[7:0]; #1;
            if (pram_q!==expected_pram[i]) $fatal(1,"PRAM changed at reset at %h",pram_addr);
        end
        $display("PASS: IIgs inferred RAM, runtime ROM, PRAM persistence and simultaneous guest/backup accesses");
        $finish;
    end
    initial begin #100000; $fatal(1,"timeout"); end
endmodule
