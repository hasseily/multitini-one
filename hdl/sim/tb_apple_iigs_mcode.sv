// SPDX-License-Identifier: GPL-3.0-only
`timescale 1ns/1ps
import P65C816_pkg::*;
module tb_apple_iigs_mcode;
    reg clk=0,reset_n=0,enable=0;
    reg [7:0] opcode=0;
    reg [3:0] state=0;
    MCode_r actual,expected,held;
    integer checks=0;
    always #5 clk=~clk;
    mcode port(.CLK(clk),.RST_N(reset_n),.EN(enable),.IR(opcode),.STATE(state),.M(actual));
    mcode_reference original(.CLK(clk),.RST_N(reset_n),.EN(enable),.IR(opcode),.STATE(state),.M(expected));
    reg select_l0=0;
    wire fetch=state==1;
    wire force_brk=fetch && opcode==0;
    wire [7:0] l0_byte=(select_l0 && !force_brk) ? opcode : ~opcode;
    wire [7:0] other_byte=(!select_l0 && !force_brk) ? opcode : ~opcode;
    MCode_r fetch_actual;
    wire [9:0] selected_mode;
    wire [3:0] selected_bank;
    mcode #(.FETCH_LANES(1)) fetch_port(.CLK(clk),.RST_N(reset_n),.EN(enable),
        .IR(fetch ? ~opcode : opcode),.STATE(state),.M(fetch_actual),.FETCH(fetch),
        .FORCE_BRK(force_brk),.USE_L0(select_l0),.OP_L0(l0_byte),.OP_OTHER(other_byte),.LOW_MODE(selected_mode),
        .STAGED_BANK(selected_bank));
    function automatic logic [9:0] address_mode(input MCode_r micro);
        case(micro.ADDR_BUS)
            0: return 10'd1;
            1,2,5,6: return 10'd2 << micro.ADDR_INC;
            3,7: return 10'd16 << micro.ADDR_INC;
            8,12: return 10'd128;
            15: return 10'd512;
            default: return 10'd0;
        endcase
    endfunction
    function automatic logic [3:0] expected_bank(input MCode_r micro);
        if(micro.ADDR_BUS==0)return 1;
        if(micro.ADDR_INC!=0)return 8;
        case(micro.ADDR_BUS)
            1:return 2;
            2:return 1;
            5:return 4;
            3,6,7:return 0;
            default:return 8;
        endcase
    endfunction
    task check;
        begin
            #1;
            if(actual!==expected)$fatal(1,"Microcode mismatch IR=%x STATE=%x EN=%b reset=%b actual=%x expected=%x",opcode,state,enable,reset_n,actual,expected);
            if(fetch_actual!==expected || selected_mode!==address_mode(expected) || selected_bank!==expected_bank(expected))
                $fatal(1,"Fetch lanes or registered address predecode differ: op=%02x state=%x select=%b",opcode,state,select_l0);
            checks=checks+1;
        end
    endtask
    initial begin
        @(negedge clk);check();reset_n=1;
        for(integer op=0;op<256;op=op+1)begin
            for(integer step=1;step<=8;step=step+1)begin
                @(negedge clk);opcode=op;state=step;enable=1;
                @(posedge clk);check();held=actual;
                @(negedge clk);enable=0;opcode=~opcode;state=0;
                @(posedge clk);check();
                if(actual!==held)$fatal(1,"Microcode advanced with EN=0");
                @(negedge clk);enable=1;
                @(posedge clk);check();
            end
        end
        for(integer op=0;op<256;op=op+1)begin
            @(negedge clk);select_l0=1;state=1;opcode=op;enable=1;
            @(posedge clk);check();
        end
        // Assert reset between edges after a non-default lookup.
        @(negedge clk);enable=1;opcode=8'h69;state=1;
        @(posedge clk);check();
        #2;reset_n=0;check();
        #1;reset_n=1;enable=0;
        @(posedge clk);check();
        $display("PASS: %0d microcode equivalence checks cover all2048 entries, EN hold, STATE0 and asynchronous reset",checks);
        $finish;
    end
endmodule
