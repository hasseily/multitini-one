# SPDX-License-Identifier: GPL-3.0-only
# Reuse physical placement/routing with the newly synthesized Genesis netlist.
# Usage: -tclargs current_opt.dcp prior_route.dcp archived_scripts output_directory
lassign $argv current reference scripts out
file mkdir $out
set_param general.maxThreads 4
open_checkpoint $current
set current_part [get_property PART [current_design]]
if {$current_part ne "xc7z020clg484-2"} {error "Unexpected target device"}
source [file join $scripts check_standalone_slot.tcl]
set board [get_ports a2fpga_oe_n]
if {[get_property DIRECTION $board] ne "IN"} {error "Current netlist must release V18"}
read_checkpoint -incremental $reference
set cpu [get_clocks -filter {NAME =~ *clk_out1*zynq_ps_bd_clk_wiz_c64*}]
if {[llength $cpu] != 1} {error "Expected one Genesis clock"}
set cpu_path [get_timing_paths -delay_type max -from $cpu -to $cpu -max_paths 1]
set old [get_property USER_UNCERTAINTY $cpu_path]
if {$old ne "" && abs($old)>0.0005} {error "Expected nominal Genesis clock"}
place_design
set_clock_uncertainty -setup -from $cpu -to $cpu 0.180
phys_opt_design -directive Explore
route_design -directive Explore
report_incremental_reuse -file [file join $out incremental_reuse.rpt]
source [file join $scripts finish_video_timing.tcl]
set_clock_uncertainty -setup -from $cpu -to $cpu 0.000
set restored [get_property USER_UNCERTAINTY [get_timing_paths -from $cpu -to $cpu -max_paths 1]]
if {$restored ne "" && abs($restored)>0.0005} {error "Genesis margin was not restored"}
check_standalone_slot $out
report_timing_summary -delay_type min_max -max_paths 20 -file [file join $out timing.rpt]
report_route_status -file [file join $out route.rpt]
write_checkpoint -force [file join $out candidate.dcp]
foreach kind {max min} {
    set slack [get_property SLACK [get_timing_paths -delay_type $kind -max_paths 1]]
    puts "GENESIS_INCREMENTAL_NOMINAL $kind $slack"
    if {$slack < 0} {error "Genesis nominal $kind timing failed at $slack"}
}
puts "PASS candidate for full project signoff"
