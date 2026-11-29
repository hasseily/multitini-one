# SPDX-License-Identifier: GPL-3.0-only
# Called by run.py from a new build directory.
set here [file normalize [file dirname [info script]]]
set root [file normalize [file join $here ../..]]
set port [file join $root hdl/core/c64]
lassign $argv design period
set_param general.maxThreads 3
foreach file {T65_Pack.vhd T65_ALU.vhd T65_MCode.vhd} {
    read_vhdl -vhdl2008 [file join $root third_party/c64/upstream/rtl/t65 $file]
}
foreach file {ports/T65.vhd multitini_c64_6510_port.vhd ports/cpu_6510.vhd} {
    read_vhdl -vhdl2008 [file join $port $file]
}
read_verilog [file join $design c64_word_cpu.v]
set xdc [open clock.xdc w]
puts $xdc "create_clock -period $period -name cpu_clk \[get_ports clk\]"
puts $xdc {set_property HD.CLK_SRC BUFGCTRL_X0Y0 [get_ports clk]}
puts $xdc {set_clock_uncertainty -setup 0.200 [get_clocks cpu_clk]}
close $xdc
read_xdc clock.xdc
synth_design -top c64_word_cpu -mode out_of_context -part xc7z020clg484-2
opt_design
place_design
phys_opt_design -directive Explore
route_design -directive Explore
report_route_status -file route_status.rpt
report_timing_summary -file timing.rpt
report_timing -max_paths 20 -file setup.rpt
report_utilization -hierarchical -file utilization.rpt

set fd [open route_status.rpt r]
set status [read $fd]
close $fd
foreach {key label} {total {routable nets} routed {fully routed nets} errors {nets with routing errors}} {
    if {![regexp [format {# of %s[. ]*:[ ]*([0-9]+)} $label] $status -> count]} {
        error "Could not read $label from route_status.rpt"
    }
    set nets($key) $count
}
if {$nets(total) < 1 || $nets(total) != $nets(routed) || $nets(errors) != 0} {
    error "Incomplete route: $nets(routed)/$nets(total) routed with $nets(errors) errors"
}
foreach {kind delay} {setup max hold min} {
    set paths [get_timing_paths -delay_type $delay -max_paths 1]
    if {[llength $paths] != 1} {error "No post-route $kind path found"}
    set slack($kind) [get_property SLACK $paths]
    if {![string is double -strict $slack($kind)] || $slack($kind) < 0.0} {
        error "Post-route $kind slack failed: $slack($kind) ns"
    }
}
puts "OOC_ROUTE_PASS period_ns=$period setup_ns=$slack(setup) hold_ns=$slack(hold) routed_nets=$nets(routed)"
