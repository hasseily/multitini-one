// SPDX-License-Identifier: GPL-3.0-only
// Included inside tb_gs_acceleration only for the accepted-bus-cycle regression.
integer bus_trace_fd;
bit inject_interrupts, irq_pulled, nmi_pulled, irq_seen, nmi_seen;
wire [23:0] instruction_pc = {dut.machine_i.cpu.PBR, dut.machine_i.cpu.PC};

always @(negedge core_clk) begin
    if (inject_interrupts && !dut.machine_reset && dut.machine_i.cpu.STATE == 0) begin
        if (!irq_pulled && instruction_pc == 24'h021000 && dut.machine_i.cpu.Y == 3) begin
            irq_pulled = 1;
            force dut.machine_i.cpu.IRQ_N = 0;
        end
        if (!irq_seen && instruction_pc == 24'h00e700) begin
            irq_seen = 1;
            release dut.machine_i.cpu.IRQ_N;
        end
        if (!nmi_pulled && instruction_pc == 24'h021002 && dut.machine_i.cpu.Y == 5) begin
            nmi_pulled = 1;
            force dut.machine_i.cpu.NMI_N = 0;
        end
        if (!nmi_seen && instruction_pc == 24'h00e710) begin
            nmi_seen = 1;
            release dut.machine_i.cpu.NMI_N;
        end
    end
end

always @(posedge core_clk) begin
    if (dut.cpu_ce && dut.machine_i.cpu.RDY_IN && !dut.machine_reset && !dut.machine_i.cpu.STPExec)
        $fdisplay(bus_trace_fd, "BUS %06x %b%b%b%b%b %02x", dut.cpu_logical_addr,
            dut.machine_i.cpu.VPA, dut.machine_i.cpu.VDA, dut.machine_i.cpu.VPB,
            dut.machine_i.cpu.MLB, dut.bus_write,
            !dut.cpu_valid ? 8'd0 : dut.bus_write ? dut.bus_write_data : dut.cpu_read_data);
end

task automatic put_ram(input integer base, input byte unsigned bytes[]);
    for (integer i=0; i<bytes.size(); i++)
        memory[(base+i)>>3][((base+i)%8)*8 +: 8] = bytes[i];
endtask

task program_mixed_bus;
    // Enter bank 02 with an 8-bit accumulator after visiting a ROM subroutine.
    emit(8'he2); emit(8'h69);                         // SEP #$69
    emit(8'h20); emit(0); emit(8'he6);                // JSR $E600
    emit(8'h5c); emit(0); emit(8'h10); emit(2);       // JML $021000
    cursor=122880+'h600;
    repeat(4) emit(8'hea);
    emit(8'ha9); emit(8'h34); emit(8'h60);             // LDA #$34 / RTS
    rom[131050]=8'h10; rom[131051]=8'he7;             // Native NMI vector
    rom[131054]=8'h00; rom[131055]=8'he7;             // Native IRQ vector
    rom[122880+'h700]=8'h40; rom[122880+'h710]=8'h40; // RTI

    put_ram('h021000, '{
        8'ha9,8'h80,8'h30,8'h01,8'hdb,                // LDA #$80 / BMI over STP
        8'ha9,8'h00,8'ha9,8'h7f,8'hd0,8'h01,8'hdb,    // Cross-word immediate / BNE
        8'ha9,8'h00,8'hf0,8'h01,8'hdb,                // LDA #0 / BEQ
        8'ha9,8'he3,8'h8f,8'h70,8'h00,8'h02,          // First signature byte
        8'hc2,8'h20,8'ha9,8'hc2,8'hb6,8'he2,8'h20,    // REP / 16-bit LDA / SEP
        8'h38,8'hfb,8'hea,8'hea,8'ha9,8'hee,          // Enter emulation / LDA
        8'h18,8'hfb,8'hc2,8'h10,8'hea,8'hea,          // Restore native / 16-bit X,Y
        8'ha9,8'h2c,8'h8f,8'h33,8'h10,8'h02,          // Patch next immediate operand
        8'hea,8'hea,8'ha9,8'h99,8'h8f,8'h71,8'h00,8'h02,
        8'hc8,8'hc0,8'h20,8'h00,8'hd0,8'hc2,          // INY / CPY #32 / BNE
        8'h5c,8'hf8,8'hff,8'h02});                   // JML $02FFF8
    put_ram('h02fff8, '{8'hea,8'hea,8'hea,8'hea,8'hea,8'hea,8'ha9,8'h55});
    put_ram('h020000, '{8'hea,8'h5c,8'h00,8'h13,8'h02}); // PC wrapped in bank 02
    put_ram('h021300, '{
        8'hc9,8'h55,8'hd0,8'h0a,                      // CMP #$55 / BNE finish
        8'ha9,8'ha9,8'h8f,8'hff,8'hff,8'h02,          // Patch $02FFFF to LDA
        8'h5c,8'hff,8'hff,8'h02,                      // Fetch operand at $020000
        8'h8f,8'h72,8'h00,8'h02,8'hdb});             // Third signature byte / STP
endtask

task run_mixed_bus_trace;
    string trace_path;
    integer polls;
    if (!$value$plusargs("BUS_TRACE=%s", trace_path)) $fatal(1,"Missing bus trace path");
    bus_trace_fd = $fopen(trace_path,"w");
    if (!bus_trace_fd) $fatal(1,"Cannot create bus trace %s",trace_path);
    inject_interrupts = $test$plusargs("INTERRUPTS");
    start_machine(7);
    for (polls=0; !dut.machine_i.cpu.STPExec && polls<7500000; polls++) @(negedge core_clk);
    if (!dut.machine_i.cpu.STPExec || load_error) $fatal(1,"Mixed bus program failed to stop");
    for (polls=0; memory_busy && polls<100000; polls++) @(negedge core_clk);
    if (memory_busy || dut.machine_i.cpu.A!==16'hb6ea || dut.machine_i.cpu.Y!==32 ||
        instruction_pc!==24'h021313 || memory[24'h020070>>3][23:0]!==24'hea2ce3 ||
        (inject_interrupts && (!irq_seen || !nmi_seen)))
        $fatal(1,"Mixed bus program A=%h Y=%h PC=%h signature=%h IRQ=%b NMI=%b",
            dut.machine_i.cpu.A,dut.machine_i.cpu.Y,instruction_pc,
            memory[24'h020070>>3][23:0],irq_seen,nmi_seen);
    $fclose(bus_trace_fd);
endtask
