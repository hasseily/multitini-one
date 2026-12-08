# SPDX-License-Identifier: GPL-3.0-only
# Repeat physical implementation from the build's optimized netlist. The
# margin influences placement and routing only. The original signoff follows.
lassign $argv netlist scripts out kind margin reference profile
if {$reference eq "-"} {set reference ""}
switch $profile {
    "" {set placement Explore; set optimization AggressiveExplore; set routing Explore}
    wire-delay {set placement ExtraNetDelay_high; set optimization AggressiveFanoutOpt; set routing AggressiveExplore}
    default {error "Unknown physical implementation profile: $profile"}
}
file mkdir $out
set_param general.maxThreads 4
open_checkpoint $netlist
if {[get_property PART [current_design]] ne "xc7z020clg484-2" ||
    [get_property DIRECTION [get_ports a2fpga_oe_n]] ne "IN"} {error "Unexpected board netlist"}
switch $kind {
    apple-iigs {
        set root [get_clocks -filter {NAME =~ *clk_out2*zynq_ps_bd_clk_wiz_c64*}]
        set dest [concat $root [get_clocks apple_iigs_clk14]]
        set floor 0.050
    }
    genesis-ntsc {
        set root [get_clocks -filter {NAME =~ *clk_out1*zynq_ps_bd_clk_wiz_c64*}]
        set dest $root
        set floor 0.000
    }
    c64-ntsc - c64-pal {
        set root [get_clocks -filter {NAME =~ *clk_out1*zynq_ps_bd_clk_wiz_video*}]
        set dest {}
        set floor 0.000
    }
    default {error "Unsupported candidate: $kind"}
}
proc margin_pair {src dst value} {
    set_clock_uncertainty -setup -from $src -to $dst $value
    set p [get_timing_paths -delay_type max -from $src -to $dst -max_paths 1]
    if {[llength $p] != 1} {error "Missing clock pair $src $dst"}
    set actual [get_property USER_UNCERTAINTY $p]
    if {$actual eq ""} {set actual 0}
    if {abs($actual - $value) > 0.0005} {error "Setup uncertainty on $src $dst = $actual"}
}
if {[llength $root]!=1 || $margin<=0 || $margin>1} {error "Unexpected clock or placement margin"}
if {$reference ne ""} {
    if {$kind ne "c64-ntsc"} {error "Video placement targets are specific to C906 NTSC"}
    # Keep the two selector LUTs between their driving carry chains and the
    # overlay counters. The incremental placer moves the prior occupants.
    foreach {name site bel} {{video_test/y[4]_i_1} SLICE_X51Y30 B6LUT
                              {video_test/y[1]_i_1} SLICE_X52Y29 A6LUT} {
        set c [get_cells -hierarchical -filter [format {NAME == "%s"} $name]]
        if {[llength $c]!=1 || ![string match LUT* [get_property REF_NAME $c]]} {
            error "Unexpected C64 selector: $name"
        }
        set_property BEL $bel $c
        set_property LOC $site $c
    }
    read_checkpoint -incremental $reference
}
if {[string match c64-* $kind]} {
    source [file join $scripts c64_placement_margin.tcl]
    c64_placement_margin::require 0.200 0.000 0.200
    c64_placement_margin::set_values $margin 0.350
    c64_placement_margin::require 0.200 $margin 0.350
}
foreach d $dest {
    set p [get_timing_paths -delay_type max -from $root -to $d -max_paths 1]
    set old [get_property USER_UNCERTAINTY $p]
    if {$old ne "" && abs($old)>0.0005} {error "Expected nominal $root to $d"}
    margin_pair $root $d $margin
}
place_design -directive $placement
if {$reference ne ""} {
    foreach {name site bel} {{video_test/y[4]_i_1} SLICE_X51Y30 B6LUT
                              {video_test/y[1]_i_1} SLICE_X52Y29 A6LUT} {
        set c [get_cells -hierarchical -filter [format {NAME == "%s"} $name]]
        if {[get_property LOC $c] ne $site || [get_bels -of_objects $c] ne "$site/$bel"} {
            error "Selector placement could not be retained: $name"
        }
    }
    report_incremental_reuse -file [file join $out incremental-reuse.rpt]
}
phys_opt_design -directive $optimization
route_design -directive $routing
if {[string match c64-* $kind]} {
    c64_placement_margin::set_values 0.300 0.300
    source [file join $scripts finish_c64_timing.tcl]
} else {
    source [file join $scripts finish_video_timing.tcl]
}
foreach d $dest {margin_pair $root $d 0.000}
source [file join $scripts check_standalone_slot.tcl]
check_standalone_slot $out
report_route_status -file [file join $out route.rpt]
report_timing_summary -delay_type min_max -max_paths 20 -file [file join $out timing.rpt]
set w [get_property SLACK [get_timing_paths -delay_type max -max_paths 1]]
set h [get_property SLACK [get_timing_paths -delay_type min -max_paths 1]]
puts "PLACEMENT_NOMINAL setup=$w hold=$h"
write_checkpoint -force [file join $out candidate.dcp]
if {$w < $floor || $h < 0} {error "Candidate misses nominal timing"}
if {[string match c64-* $kind]} {
    source [file join $scripts check_c64_turbo_synthesis.tcl]
    check_c64_turbo_timing implementation [get_clocks clk_out1_zynq_ps_bd_clk_wiz_c64_0] \
        [get_clocks clk_out2_zynq_ps_bd_clk_wiz_c64_0] 0.050 1 0.200 false
}
puts "PASS candidate for full project signoff"
