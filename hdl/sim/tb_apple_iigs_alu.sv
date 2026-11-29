// SPDX-License-Identifier: GPL-3.0-only
// Compare every encoded ALU control and flag combination to the import.
import P65C816_pkg::*;
module tb_apple_iigs_alu;
    logic [15:0] lhs, rhs;
    ALUCtrl_r control;
    logic wide, decimal, carry_in, overflow_in, sign_in;
    wire [35:0] actual, expected;
    ALU dut(.L(lhs),.R(rhs),.CTRL(control),.w16(wide),.BCD(decimal),
        .CI(carry_in),.VI(overflow_in),.SI(sign_in),.CO(actual[35]),.VO(actual[34]),
        .SO(actual[33]),.ZO(actual[32]),.RES(actual[31:16]),.IntR(actual[15:0]));
    wire [35:0] cpu_result;
    ALU #(.CPU_CONTROL_TABLE(1)) cpu_alu(.L(lhs),.R(rhs),.CTRL(control),.w16(wide),.BCD(decimal),
        .CI(carry_in),.VI(overflow_in),.SI(sign_in),.CO(cpu_result[35]),.VO(cpu_result[34]),
        .SO(cpu_result[33]),.ZO(cpu_result[32]),.RES(cpu_result[31:16]),.IntR(cpu_result[15:0]));
    ALU_reference original(.L(lhs),.R(rhs),.CTRL(control),.w16(wide),.BCD(decimal),
        .CI(carry_in),.VI(overflow_in),.SI(sign_in),.CO(expected[35]),.VO(expected[34]),
        .SO(expected[33]),.ZO(expected[32]),.RES(expected[31:16]),.IntR(expected[15:0]));
    logic [31:0] sample;
    integer checks /* verilator public_flat_rw */;
    initial begin
        checks=0;
        sample=32'h6581_6789;
        for (int op=0; op<256; op++) begin
            control=ALUCtrl_r'(op[7:0]);
            for (int flags=0; flags<32; flags++) begin
                {wide,decimal,carry_in,overflow_in,sign_in}=flags[4:0];
                for (int pattern=0; pattern<32; pattern++) begin
                    sample=sample ^ (sample<<13);
                    sample=sample ^ (sample>>17);
                    sample=sample ^ (sample<<5);
                    {lhs,rhs}=sample;
                    case (pattern)
                        0: rhs=0;
                        1: rhs=1;
                        2: rhs=16'hffff;
                        3: rhs=16'h8000;
                        4: rhs=16'h0080;
                        5: rhs=16'h0100;
                        6: rhs=16'h00ff;
                        7: rhs=lhs;
                        8: rhs=~lhs;
                        9: rhs=16'd0-lhs;
                        10: rhs=lhs-1;
                        11: begin lhs=0; rhs=0; end
                        12: begin lhs=16'h9999; rhs=1; end
                        13: begin lhs=1; rhs=16'h9999; end
                        default: ;
                    endcase
                    #1;
                    if (actual !== expected || ((control.fstOp==4 || control.secOp==4) && cpu_result!==expected))
                        $fatal(1,"ALU ctrl=%h flags=%h A=%h B=%h got %h expected %h",
                               control,flags,lhs,rhs,actual,expected);
                    checks++;
                end
            end
        end
        $display("PASS: %0d complete ALU comparisons",checks);
        $finish;
    end
endmodule
