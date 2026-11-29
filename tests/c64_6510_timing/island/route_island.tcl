# SPDX-License-Identifier: GPL-3.0-only
# Route the CPU, RAM and native interface using the selected real MMCM ratio.
set root [lindex $argv 0]
set src [lindex $argv 1]
set ntsc [lindex $argv 2]
set port [file join $root hdl/core/c64]
set_param general.maxThreads 3
foreach name {T65_Pack T65_ALU T65_MCode} {
    read_vhdl -vhdl2008 [file join $root third_party/c64/upstream/rtl/t65 ${name}.vhd]
}
read_vhdl -vhdl2008 [file join $src T65.vhd]
read_vhdl -vhdl2008 [file join $port multitini_c64_6510_port.vhd]
read_vhdl -vhdl2008 [file join $src cpu_6510.vhd]
foreach block {island_map island_governor cpu_island island_memory} {
    read_verilog -sv [file join $src multitini_c64_${block}.sv]
}
read_verilog -sv [file join $port multitini_c64_nmi_delivery.sv]
read_verilog -sv [file join [file dirname [info script]] route_top.sv]
set fd [open clock.xdc w]
puts $fd {create_clock -name fabric_input -period 6.666667 [get_ports clk150]}
puts $fd {set_property HD.CLK_SRC BUFGCTRL_X0Y0 [get_ports clk150]}
close $fd
read_xdc clock.xdc
synth_design -top integrated_top -generic NTSC=$ntsc -mode out_of_context -part xc7z020clg484-2
set fast [get_clocks -of_objects [get_pins c64_clocks/CLKOUT0]]
set native [get_clocks -of_objects [get_pins c64_clocks/CLKOUT1]]
set_clock_uncertainty -setup 0.360 -from $fast -to $fast
opt_design
place_design
phys_opt_design -directive Explore
route_design -directive Explore
phys_opt_design -directive AggressiveExplore
set_clock_uncertainty -setup 0.200 -from $fast -to $fast
write_checkpoint -force routed_nominal.dcp
report_clocks -file clocks.rpt
report_timing_summary -file timing.rpt
report_timing -from $fast -to $fast -max_paths 15 -file cpu.rpt
report_timing -from $fast -to $native -max_paths 8 -file cpu-native.rpt
report_timing -from $native -to $fast -max_paths 8 -file native-cpu.rpt
report_utilization -hierarchical -file util.rpt
report_route_status -file routes.rpt
set setup [get_property SLACK [get_timing_paths -delay_type max -max_paths 1]]
set hold [get_property SLACK [get_timing_paths -delay_type min -max_paths 1]]
if {![string is double -strict $setup] || ![string is double -strict $hold]} {
    error "missing worst setup or hold path"
}
set routes [report_route_status -return_string]
if {![regexp {# of nets with routing errors[^:]*:[ \t]*0[ \t]*:} $routes]
    || ![regexp {# of routable nets[^:]*:[ \t]*([0-9]+)} $routes -> needed]
    || ![regexp {# of fully routed nets[^:]*:[ \t]*([0-9]+)} $routes -> finished]
    || $needed == 0 || $needed != $finished} {
    error "incomplete routing"
}
puts "C64_ISLAND_ROUTE ntsc=$ntsc period_ns=[get_property PERIOD $fast] setup_ns=$setup hold_ns=$hold"
if {$setup < 0.100 || $hold < 0.000} {
    error "island missed the setup or hold target"
}
