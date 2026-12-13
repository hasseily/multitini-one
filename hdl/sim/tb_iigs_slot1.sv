// SPDX-License-Identifier: GPL-3.0-only
`timescale 1ns/1ps
module tb_iigs_slot1;
    reg clk=0; always #3.75 clk=~clk;
    reg resetn=0,run=0,eth_int_n=1; wire access_valid;
    wire [31:0] access_word;
    wire [31:0] status;wire access_error;
    wire [1:0] eth_a;wire eth_rd_n,eth_wr_n,eth_cs_n,eth_rst_n;
    wire [7:0] eth_d_o,eth_d_oe;
    reg [7:0] ram[0:32767];reg [15:0] pointer=0;reg[7:0] mr=0;
    wire [7:0] eth_d_i=eth_a==0 ? mr : eth_a==3 ? ram[pointer[14:0]] : 8'hff;
    multitini_w5100s_bridge #(.RESET_HOLD_US(1),.READY_WAIT_US(2)) dut(.*);
    integer clocks=0,last_setup=0,last_end=-999,last_start=0,bus_count=0;
    reg[1:0] old_a=0;reg[7:0] old_data=0;reg old_cs=1,old_wr=1,old_rst=0;
    always @(posedge clk) begin
        #1;clocks=clocks+1;
        if(eth_a!=old_a || eth_d_o!=old_data)last_setup=clocks;
        if(!eth_cs_n && old_cs)begin
            if(clocks-last_setup<3)$fatal(1,"setup below three clocks");
            if(clocks-last_end<5)$fatal(1,"recovery below five clocks");
            if(!eth_rst_n)$fatal(1,"access during reset");
            if(eth_rd_n==eth_wr_n)$fatal(1,"ambiguous strobe");
            last_start=clocks;
        end
        if(eth_cs_n && !old_cs && run)begin
            if(clocks-last_start!=16)$fatal(1,"strobe length %0d",clocks-last_start);
            last_end=clocks;bus_count=bus_count+1;
            if(!old_wr)begin
                if(eth_d_oe!=8'hff)$fatal(1,"write hold missing");
                case(eth_a)
                0:mr=eth_d_o;
                1:pointer[15:8]=eth_d_o;
                2:pointer[7:0]=eth_d_o;
                3:begin ram[pointer[14:0]]=eth_d_o;pointer=pointer+1;end
                endcase
            end else if(eth_a==3)pointer=pointer+1;
        end
        if(!run && (!eth_cs_n || !eth_rd_n || !eth_wr_n || eth_d_oe))
            $fatal(1,"RUN cancellation does not release bus");
        if(eth_rst_n && !old_rst && clocks<134)$fatal(1,"short reset hold");
        old_a=eth_a;old_data=eth_d_o;old_cs=eth_cs_n;old_wr=eth_wr_n;old_rst=eth_rst_n;
    end

    reg native_clk=0,guest_reset=0,valid=0,printer_valid=0,host_valid=0;
    always #35 native_clk=~native_clk;
    reg [21:0] request;
    reg [7:0] printer_byte;
    reg [31:0] host_word;
    wire [31:0] host_status;
    wire ready,reply_valid;
    wire [7:0] reply;
    multitini_iigs_slot1 card(.bridge_valid(access_valid),.bridge_word(access_word),.bridge_status(status),.*);
    task host(input [31:0] op);
        @(negedge clk);host_valid=1;host_word=op;@(negedge clk);host_valid=0;repeat(3) @(negedge clk);
    endtask
    task trans(input [15:0] a,input bit wr,input [7:0] data,input [7:0] expected);
        @(negedge native_clk);
        while(!ready) @(negedge native_clk);
        valid=1;request={a[11:8]!=0,wr,a[11:0],data};
        @(negedge native_clk);valid=0;
        while(!reply_valid) @(negedge native_clk);
        if(!wr && reply!==expected)$fatal(1,"addr %h got %h expected %h",a,reply,expected);
        if(access_error)$fatal(1,"bridge rejected request");
    endtask
    task addr(input [15:0] a);
        trans('hc095,1,a[15:8],0);trans('hc096,1,a[7:0],0);
    endtask
    initial begin #20000000; $fatal(1,"slot 1 test timeout");end
    initial begin
        repeat(6) @(negedge clk);resetn=1;run=1;
        host('h10000001);wait(status[0]);
        trans('hc100,0,0,'h2c);trans('hc800,0,0,'h20);
        trans('hc091,0,0,'he2);trans('hc092,0,0,'h20);
        trans('hc099,0,0,'h10);trans('hc09a,1,'h52,0);trans('hc09e,0,0,'h52);
        trans('hc098,1,'h41,0);
        @(negedge native_clk);printer_valid=1;printer_byte='h42;
        @(negedge native_clk);printer_valid=0;
        trans('hc094,1,1,0);trans('hc094,0,0,1);
        if(mr!=3 || host_status[21:0]!={1'b1,13'd2,8'h41})$fatal(1,"fifo/mode %h",host_status);
        host('h20000000);
        if(host_status[7:0]!=8'h42)$fatal(1,"native printer");
        host('h20000000);
        addr('h8123);trans('hc097,1,'hff,0);trans('hc097,0,0,0);
        addr('h8400);trans('hc097,1,'hda,0);trans('hc097,0,0,'hda);
        trans('hc094,1,3,0);addr('h5fff);trans('hc097,1,'h12,0);
        trans('hc095,0,0,'h40);trans('hc096,0,0,0);
        trans('hc097,1,'h34,0);addr('h4000);trans('hc097,0,0,'h34);
        addr('h7fff);trans('hc097,1,'h55,0);trans('hc095,0,0,'h60);
        addr('hffff);trans('hc097,1,'h66,0);trans('hc095,0,0,'he0);
        run=0;trans('hc094,0,0,'hff);trans('hc091,0,0,'he2);
        // Fill the FIFO, then demonstrate SSC backpressure and restart.
        for(integer i=0;i<4096;i++)trans('hc098,1,i[7:0],0);
        trans('hc099,0,0,0);
        if(host_status[22:8]!={2'b01,13'd4096})$fatal(1,"full FIFO status %h",host_status);
        fork
            trans('hc098,1,'h5a,0);
            begin
                repeat(14) @(negedge native_clk);
                if(reply_valid || host_status[7:0]!=0)$fatal(1,"full FIFO accepted SSC");
                @(negedge native_clk);printer_valid=1;printer_byte='h43;
                @(negedge native_clk);printer_valid=0;
                repeat(14) @(negedge native_clk);
                if(!host_status[22])$fatal(1,"SCC overflow not reported");
                host('h30000000);
                host('h20000000);
            end
        join
        for(integer i=1;i<=4096;i++)begin
            if(host_status[22:21]!=2'b01 || host_status[7:0]!=(i==4096 ? 8'h5a:i[7:0]))
                $fatal(1,"FIFO order %0d %h",i,host_status);
            host('h20000000);
        end
        if(host_status[22:8]!=0)$fatal(1,"FIFO did not empty");
        guest_reset=1;repeat(4) @(negedge native_clk);
        guest_reset=0;repeat(4) @(negedge native_clk);
        trans('hc09a,0,0,0);trans('hc099,0,0,'h10);
        host('h10000000);trans('hc100,0,0,'hff);
        $display("PASS GS slot 1 ROM, ACIA, native printer, FIFO and Uthernet bridge");$finish;
    end
endmodule
