// SPDX-License-Identifier: GPL-3.0-only
// Check every pair of 8-bit inputs, including invalid packed decimal.
// Repeating each operand byte in the upper half makes every case exercise
// both upper digits and both widths. The second pass uses independent bytes.
module tb_apple_iigs_addsub;
    logic [15:0] a, b;
    logic carry_in, add, decimal, wide;
    wire [17:0] result, reference;
    AddSubBCD dut (.A(a), .B(b), .CI(carry_in), .ADD(add), .BCD(decimal),
        .w16(wide), .ZO(zero), .S(result[15:0]), .CO(result[16]), .VO(result[17]));
    AddSubBCD_reference upstream (.A(a), .B(b), .CI(carry_in), .ADD(add),
        .BCD(decimal), .w16(wide), .S(reference[15:0]),
        .CO(reference[16]), .VO(reference[17]));
    wire zero;
    integer checks;
    task automatic compare_outputs;
        #1;
        if (zero !== (wide ? reference[15:0]==0 : reference[7:0]==0) || result !== reference)
            $fatal(1, "A=%h B=%h CI=%b ADD=%b BCD=%b W16=%b got %h expected %h",
                   a, b, carry_in, add, decimal, wide, result, reference);
        checks++;
    endtask
    logic [31:0] prng;
    initial begin
        checks = 0;
        for (int mode=0; mode<16; mode++) begin
            {carry_in,add,decimal,wide} = mode[3:0];
            for (int lhs=0; lhs<256; lhs++) begin
                a = {lhs[7:0],lhs[7:0]};
                for (int rhs=0; rhs<256; rhs++) begin
                    b = {rhs[7:0],rhs[7:0]};
                    compare_outputs();
                end
            end
        end
        prng = 32'h891e_6581;
        for (int i=0; i<131072; i++) begin
            prng = prng ^ (prng << 13);
            prng = prng ^ (prng >> 17);
            prng = prng ^ (prng << 5);
            {carry_in,add,decimal,wide} = i[3:0];
            {a,b} = prng;
            compare_outputs();
        end
        $display("PASS: %0d binary and decimal arithmetic comparisons", checks);
        $finish;
    end
endmodule
