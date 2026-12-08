# SPDX-License-Identifier: GPL-3.0-only
# Optimize the worst remaining IIgs clock pair, retaining only an improved
# nominal route. The release floor is +0.050 ns for the entire design.
lassign $argv input out
file mkdir $out
set_param general.maxThreads 4
proc iigs_nominal {} {
    set w [get_timing_paths -delay_type max -max_paths 1]
    set h [get_timing_paths -delay_type min -max_paths 1]
    set t 0
    foreach p [get_timing_paths -quiet -delay_type max -slack_lesser_than 0.050 -max_paths 300] {
        set t [expr {$t+[get_property SLACK $p]-0.050}]
    }
    return [list [get_property SLACK $w] [get_property SLACK $h] $t \
            [get_property STARTPOINT_CLOCK $w] [get_property ENDPOINT_CLOCK $w]]
}
set best $input
open_checkpoint $best
set primary [get_clocks clk_out2_zynq_ps_bd_clk_wiz_c64_0]
if {[llength $primary]!=1 || abs([get_property PERIOD $primary]-9.977)>0.003} {
    error "Expected the 100.227 MHz GS919 machine clock"
}
lassign [iigs_nominal] best_w best_h best_t
puts "INITIAL_IIGS_DATAPATH [iigs_nominal]"
set trial 0
foreach {margin directive} {0.140 AlternateReplication 0.220 AggressiveExplore
                            0.300 AggressiveFanoutOpt 0.170 Explore 0.260 AggressiveExplore} {
    incr trial
    lassign [iigs_nominal] w h t launch capture
    set from [get_clocks [list $launch]]
    set to [get_clocks [list $capture]]
    if {[llength $from]!=1 || [llength $to]!=1} {error "Unexpected critical clock pair"}
    set p [get_timing_paths -from $from -to $to -max_paths 1]
    set before [get_property USER_UNCERTAINTY $p]
    if {$before ne "" && abs($before)>0.0005} {error "Unexpected initial clock pair uncertainty"}
    puts "IIGS_PHYSICAL_PASS trial=$trial from=$from to=$to margin=$margin directive=$directive"
    set_clock_uncertainty -setup -from $from -to $to $margin
    phys_opt_design -directive $directive
    set_clock_uncertainty -setup -from $from -to $to 0.000
    set after [get_property USER_UNCERTAINTY [get_timing_paths -from $from -to $to -max_paths 1]]
    if {$after ne "" && abs($after)>0.0005} {error "Pair did not return to nominal"}
    lassign [iigs_nominal] w h t
    puts "IIGS_NOMINAL trial=$trial setup=$w hold=$h total_deficit=$t"
    if {$h>=0 && ($w>$best_w || ($w==$best_w && $t>$best_t))} {
        set best [file join $out trial-$trial.dcp]
        write_checkpoint -force $best
        set best_w $w
        set best_t $t
        if {$w>=0.050} {
            report_route_status -file [file join $out route.rpt]
            report_timing_summary -delay_type min_max -max_paths 20 -file [file join $out timing.rpt]
            write_checkpoint -force [file join $out candidate.dcp]
            puts "PASS candidate for full project signoff"
            return
        }
    } else {
        close_design
        open_checkpoint $best
    }
}
error "IIgs clock-pair optimization missed +0.050 ns; best nominal setup $best_w"
