# SPDX-License-Identifier: GPL-3.0-only
# Preserve the passing pixel route and optimize the native-to-CPU enable path.
lassign $argv input out scripts
file mkdir $out
set_param general.maxThreads 4
open_checkpoint $input
source [file join $scripts check_c64_turbo_synthesis.tcl]
proc crossing_score {} {
    set fast [get_clocks clk_out1_zynq_ps_bd_clk_wiz_c64_0]
    set native [get_clocks clk_out2_zynq_ps_bd_clk_wiz_c64_0]
    set scores {}
    foreach {from to} [list $fast $fast $native $fast $fast $native] {
        set p [get_timing_paths -delay_type max -from $from -to $to -max_paths 1]
        if {[llength $p]!=1 || [get_property EXCEPTION $p] ne ""} {error "Missing unexcepted C64 path"}
        lappend scores [get_property SLACK $p]
    }
    return [concat $scores [get_property SLACK [get_timing_paths -delay_type max -max_paths 1]] \
                [get_property SLACK [get_timing_paths -delay_type min -max_paths 1]]]
}
proc merit {scores} {
    lassign $scores cpu inward outward overall hold
    return [expr {min($cpu-0.050,$inward-0.050,$outward-0.050,$overall,$hold)}]
}
set best $input
set best_score [merit [crossing_score]]
puts "INITIAL_C64 cpu_native_pairs_global_hold=[crossing_score]"
foreach margin {0.100 0.180 0.300} {
    set fast [get_clocks clk_out1_zynq_ps_bd_clk_wiz_c64_0]
    set native [get_clocks clk_out2_zynq_ps_bd_clk_wiz_c64_0]
    set path [get_timing_paths -from $native -to $fast -max_paths 1]
    set before [get_property USER_UNCERTAINTY $path]
    if {$before ne "" && abs($before)>0.0005} {error "Unexpected native-to-CPU uncertainty"}
    set_clock_uncertainty -setup -from $native -to $fast $margin
    if {$margin<0.200} {
        phys_opt_design -directive AggressiveExplore
    } else {
        phys_opt_design -directive AlternateReplication
    }
    set_clock_uncertainty -setup -from $native -to $fast 0.000
    set after [get_property USER_UNCERTAINTY [get_timing_paths -from $native -to $fast -max_paths 1]]
    if {$after ne "" && abs($after)>0.0005} {error "Native-to-CPU margin was not restored"}
    set scores [crossing_score]
    set score [merit $scores]
    puts "C64_CROSS_NOMINAL margin=$margin cpu_native_pairs_global_hold=$scores"
    if {$score>=-0.0000001} {
        check_c64_turbo_timing implementation $fast $native 0.050 1 0.200 false
        report_route_status -file [file join $out route.rpt]
        report_timing_summary -delay_type min_max -max_paths 20 -file [file join $out timing.rpt]
        write_checkpoint -force [file join $out candidate.dcp]
        puts "PASS candidate for full project signoff"
        return
    }
    if {$score>$best_score} {
        set best [file join $out trial-$margin.dcp]
        write_checkpoint -force $best
        set best_score $score
    } else {
        close_design
        open_checkpoint $best
    }
}
error "C64 clock-pair repair did not meet the release margins; best deficit $best_score ns"
