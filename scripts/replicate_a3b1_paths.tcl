# SPDX-License-Identifier: GPL-3.0-only
# Rebuild high-fanout interconnect from the placed cells of the current
# routed design. The selected nets occur on multiple failing setup paths.
lassign $argv original out kind sequence
file mkdir $out
set_param general.maxThreads 4
open_checkpoint $original
if {[get_property PART [current_design]] ne "xc7z020clg484-2" ||
    [get_property DIRECTION [get_ports a2fpga_oe_n]] ne "IN"} {error "Unexpected board netlist"}
switch $kind {
    genesis-ntsc {
        set root [get_clocks -filter {NAME =~ *clk_out1*zynq_ps_bd_clk_wiz_c64*}]
        set dest $root
        set prefix g_genesis_machine.machine_adapter/machine_i/board_i/m68k/
        set names {pc1 {r1[13][15]_i_4_n_0}}
        set margin 0.250
        set floor 0.000
    }
    apple-iigs {
        set root [get_clocks -filter {NAME =~ *clk_out2*zynq_ps_bd_clk_wiz_c64*}]
        set dest [concat $root [get_clocks apple_iigs_clk14]]
        set prefix g_apple_iigs_machine.machine_adapter/machine_i/cpu/
        set names {{AddrGen/p_11_in_1[13]} {MCode/g_staged_address.computed_addr_reg[23][10]}
                   MCode/DMA_reg_rep__1 {MCode/LOW_MODE_reg[9]_0[4]}}
        set margin 0.300
        set floor 0.050
    }
    default {error "Unrecognized machine: $kind"}
}
set selected {}
if {$sequence eq "published"} {
    if {$kind ne "genesis-ntsc"} {error "The published two-pass repair is specific to Genesis NTSC"}
    # M0.8.3 pass-1 overwrote its starting checkpoint before pass-2 opened it.
    # Reproduce that first optimization as well as the final fanout repair.
    phys_opt_design -directive AggressiveExplore
    set names {pc1}
    set margin 0.100
}
foreach name $names {
    set net [get_nets -hierarchical -filter [format {NAME == "%s%s"} $prefix $name]]
    if {[llength $net]!=1} {error "Expected one routed net: $prefix$name"}
    puts "Selected $net for fanout replication"
    lappend selected $net
}
if {[llength $root]!=1} {error "Unknown machine clock"}
foreach d $dest {
    set p [get_timing_paths -delay_type max -from $root -to $d -max_paths 1]
    if {[llength $p]!=1} {error "Missing setup path to $d"}
    set u [get_property USER_UNCERTAINTY $p]
    if {$u ne "" && abs($u)>0.0005} {error "Expected nominal source checkpoint"}
    if {$sequence eq "published"} {
        set_clock_uncertainty -setup $margin $root
    } else {
        set_clock_uncertainty -setup -from $root -to $d $margin
    }
}
route_design -unroute
phys_opt_design -force_replication_on_nets $selected
phys_opt_design -directive Explore
route_design -directive Explore
phys_opt_design -directive AggressiveExplore
foreach d $dest {
    if {$sequence eq "published"} {
        set_clock_uncertainty -setup 0.000 $root
    } else {
        set_clock_uncertainty -setup -from $root -to $d 0.000
    }
    set p [get_timing_paths -from $root -to $d -max_paths 1]
    set u [get_property USER_UNCERTAINTY $p]
    if {$u ne "" && abs($u)>0.0005} {error "Nominal clock pair was not restored"}
}
report_route_status -file [file join $out route.rpt]
report_timing_summary -delay_type min_max -max_paths 20 -file [file join $out timing.rpt]
set w [get_property SLACK [get_timing_paths -delay_type max -max_paths 1]]
set h [get_property SLACK [get_timing_paths -delay_type min -max_paths 1]]
puts "REPLICATION_NOMINAL setup=$w hold=$h"
write_checkpoint -force [file join $out candidate.dcp]
if {$w < $floor || $h < 0} {error "Candidate misses nominal timing"}
puts "PASS candidate for full project signoff"
