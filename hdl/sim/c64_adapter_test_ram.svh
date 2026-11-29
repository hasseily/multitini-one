// SPDX-License-Identifier: GPL-3.0-only
// Test-only byte access to the adapter's four interleaved BRAM lanes.
function automatic logic [7:0] read_test_ram(input logic [15:0] address);
    case (address[1:0])
        0: read_test_ram = dut.main_ram_i.ram_lanes[0].bytes[address[15:2]];
        1: read_test_ram = dut.main_ram_i.ram_lanes[1].bytes[address[15:2]];
        2: read_test_ram = dut.main_ram_i.ram_lanes[2].bytes[address[15:2]];
        3: read_test_ram = dut.main_ram_i.ram_lanes[3].bytes[address[15:2]];
    endcase
endfunction

task automatic write_test_ram(input logic [15:0] address, input logic [7:0] data);
    case (address[1:0])
        0: dut.main_ram_i.ram_lanes[0].bytes[address[15:2]] = data;
        1: dut.main_ram_i.ram_lanes[1].bytes[address[15:2]] = data;
        2: dut.main_ram_i.ram_lanes[2].bytes[address[15:2]] = data;
        3: dut.main_ram_i.ram_lanes[3].bytes[address[15:2]] = data;
    endcase
endtask
