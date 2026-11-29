// SPDX-License-Identifier: GPL-3.0-only
// Included by the native-versus-accelerated bus ordering testbench.
wire turbo = lane[1].dut.island_turbo;
wire write_cycle = lane[1].dut.accelerated.cpu_island_i.cpu_write;
wire [15:0] bus_addr = lane[1].dut.accelerated.cpu_island_i.cpu_address;
wire retire = lane[1].dut.accelerated.cpu_island_i.cpu_enable;
wire write_ram = lane[1].dut.accelerated.cpu_island_i.cpu_mem_ram_we;
wire write_colour = lane[1].dut.accelerated.cpu_island_i.cpu_mem_colour_we;
wire memory_slot = lane[1].dut.accelerated.cpu_island_i.cpu_mem_ce &&
                   lane[1].dut.accelerated.cpu_island_i.mem_opportunity;

bit allow_high;
integer selection;
integer ram_native_edges, colour_native_edges, ram_blocked_slots, colour_blocked_slots;
integer ram_writes, colour_writes, ff00_retired, ff00_forwarded, ff00_writes;
integer toggled_reads, toggled_writes;

// Start the competing native write at a granted CPU memory slot, then
// hold it through three native rising edges. This covers sparse governors.
wire inject_ram = comparing && turbo && write_cycle && bus_addr == 16'h31c0 &&
                  ram_native_edges < 3 && (memory_slot || ram_blocked_slots != 0);
wire inject_colour = comparing && turbo && write_cycle && bus_addr == 16'hd8c0 &&
                     colour_native_edges < 3 && (memory_slot || colour_blocked_slots != 0);

always @(posedge clk) if (comparing) begin
    if (inject_ram) ram_native_edges++;
    if (inject_colour) colour_native_edges++;
    if (lane[1].dut.ext_cpu_bus_valid && lane[1].dut.ext_cpu_we &&
            lane[1].dut.ext_cpu_addr == 16'hff00)
        ff00_forwarded++;
    // A native register changes the diagnostic arm immediately after its
    // rising edge. Exercise read-only, write-only and unrestricted switches.
    if (turbo && trace_started[1] && !trace_finished[1] && selection >= 17 &&
            (selection == 19 || (selection == 18) == write_cycle)) begin
        allow_high <= !allow_high;
        if (write_cycle) toggled_writes++;
        else toggled_reads++;
    end
end

always @(posedge fastclk) if (comparing) begin
    if (inject_ram && memory_slot) ram_blocked_slots <= ram_blocked_slots + 1;
    if (inject_colour && memory_slot) colour_blocked_slots <= colour_blocked_slots + 1;
    if (write_ram && bus_addr == 16'h31c0) ram_writes++;
    if (write_colour && bus_addr == 16'hd8c0) colour_writes++;
    if (retire && write_cycle && bus_addr == 16'hff00) ff00_retired++;
    if (write_ram && bus_addr == 16'hff00) ff00_writes++;
    if ((inject_ram || inject_colour) && retire)
        $fatal(1, "retired a blocked store at %h, NTSC=%0d selection=%0d BA=%0d",
               bus_addr, ntsc, selection, badline);
end

task automatic start_safety_case(input integer index);
    selection = index;
    rate = index < 16 ? index : 15;
    allow_high = index == 16 || index == 18;
    ram_native_edges = 0;
    colour_native_edges = 0;
    ram_blocked_slots = 0;
    colour_blocked_slots = 0;
    ram_writes = 0;
    colour_writes = 0;
    ff00_retired = 0;
    ff00_forwarded = 0;
    ff00_writes = 0;
    toggled_reads = 0;
    toggled_writes = 0;
endtask

task automatic verify_safety_case;
    bit expect_turbo;
    expect_turbo = !(badline && selection == 0);
    if (turbo !== expect_turbo ||
            (expect_turbo && lane[1].dut.island_active_index !== rate))
        $fatal(1, "selected CPU policy was not adopted");
    if (ff00_retired != 1 || ff00_forwarded != 1 || ff00_writes != expect_turbo)
        $fatal(1, "FF00 writes retired=%0d native=%0d local=%0d",
               ff00_retired, ff00_forwarded, ff00_writes);
    if (ram_writes != expect_turbo || colour_writes != expect_turbo ||
            ram_native_edges != (expect_turbo ? 3 : 0) ||
            colour_native_edges != (expect_turbo ? 3 : 0) ||
            (expect_turbo && (ram_blocked_slots == 0 || colour_blocked_slots == 0)))
        $fatal(1, "CPU/native store coverage failed, selection=%0d", selection);
    if (selection >= 17 &&
            ((selection != 18 && toggled_reads < 2) || (selection != 17 && toggled_writes < 2)))
        $fatal(1, "missing live arm transitions during the guest bus trace");
    // The guest reads all three targets through the C64 map and stores the
    // resulting bytes at $2140..42. Read physical RAM independently here.
    if (lane[1].dut.accelerated.main_ram_i.ram_lanes[0].bytes['h850] !== 8'ha6 ||
        lane[1].dut.accelerated.main_ram_i.ram_lanes[1].bytes['h850] !== 8'h0b ||
        lane[1].dut.accelerated.main_ram_i.ram_lanes[2].bytes['h850] !== 8'h5c)
        $fatal(1, "RAM, colour or FF00 readback failed");
endtask
