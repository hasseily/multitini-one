# SPDX-License-Identifier: GPL-3.0-only
# Re-route individual branches on the measured worst paths. All clocks and
# constraints remain as recorded in the source checkpoint.
lassign $argv original out floor mode clock_name
file mkdir $out
set_param general.maxThreads 4
proc route_score {floor} {
    set w [get_property SLACK [get_timing_paths -delay_type max -max_paths 1]]
    set h [get_property SLACK [get_timing_paths -delay_type min -max_paths 1]]
    set t 0
    foreach p [get_timing_paths -quiet -delay_type max -slack_lesser_than $floor -max_paths 128] {
        set t [expr {$t + [get_property SLACK $p] - $floor}]
    }
    return [list $w $h $t]
}
proc complete_route {} {
    set r [report_route_status -return_string]
    return [expr {[regexp {# of routable nets\.+\s*:\s*([0-9]+)} $r -> n] &&
                  [regexp {# of fully routed nets\.+\s*:\s*([0-9]+)} $r -> done] && $n==$done &&
                  [regexp {# of nets with routing errors\.+\s*:\s*0\s*:} $r]}]
}
set best $original
open_checkpoint $best
if {![complete_route]} {error "Expected a fully routed checkpoint"}
lassign [route_score $floor] best_w h best_t
puts "INITIAL setup=$best_w hold=$h deficit=$best_t"
if {$mode eq "physical"} {
    foreach margin {0.250 0.550} {
        set clk [get_clocks -filter [format {NAME == "%s"} $clock_name]]
        if {[llength $clk]!=1} {error "Expected one selected clock"}
        set u [get_property USER_UNCERTAINTY [get_timing_paths -from $clk -to $clk -max_paths 1]]
        if {$u ne "" && abs($u)>0.0005} {error "Unexpected original clock-pair margin"}
        set_clock_uncertainty -setup -from $clk -to $clk $margin
        phys_opt_design -critical_pin_opt -placement_opt -routing_opt -path_groups $clk
        set_clock_uncertainty -setup -from $clk -to $clk 0.000
        set u [get_property USER_UNCERTAINTY [get_timing_paths -from $clk -to $clk -max_paths 1]]
        if {$u ne "" && abs($u)>0.0005} {error "Temporary margin was not restored"}
        lassign [route_score $floor] w h t
        puts "PHYSICAL_PIN nominal_setup=$w hold=$h deficit=$t"
        if {[complete_route] && $h>=0 && ($w>$best_w || ($w==$best_w && $t>$best_t))} {
            set best [file join $out trial-$margin.dcp]
            write_checkpoint -force $best
            set best_w $w
            set best_t $t
            if {$w>=$floor} {
                file copy -force $best [file join $out candidate.dcp]
                report_route_status -file [file join $out route.rpt]
                report_timing_summary -delay_type min_max -max_paths 20 -file [file join $out timing.rpt]
                puts "PASS candidate for full project signoff"
                return
            }
        } else {
            close_design
            open_checkpoint $best
        }
    }
}
# Full timing reports identify the logical input pin of every primitive arc.
# Ignore dedicated carry connections, clock nets and very short connections.
set timing [report_timing -delay_type max -slack_lesser_than $floor -max_paths 32 \
            -path_type full -nets -input_pins -return_string]
set fp [open [file join $out initial-paths.rpt] w]
puts $fp $timing
close $fp
set frequency {}
set order {}
foreach line [split $timing "\n"] {
    if {[regexp {net \(fo=([0-9]+), routed\)\s+([0-9.]+)} $line -> fo delay]} {
        set interesting [expr {$fo<=1500 && $delay>=0.32}]
        continue
    }
    # -input_pins prints a separate line naming each logical load pin.
    if {[info exists interesting] && $interesting &&
        [regexp {\s[rf]\s+(\S+/(?:I[0-5]|S\[[0-3]\]|DI\[[0-3]\]|CI|CYINIT|D|CE))\s*$} $line -> pin]} {
        if {![dict exists $frequency $pin]} {lappend order $pin}
        dict incr frequency $pin
        set interesting 0
    }
}
if {![llength $order]} {error "No slow routed data-pin arcs in timing report"}
set ranked {}
foreach pin $order {lappend ranked [list [dict get $frequency $pin] $pin]}
set trial 0
foreach pair [lrange [lsort -integer -decreasing -index 0 $ranked] 0 25] {
    lassign $pair count name
    set pin [get_pins -hierarchical -filter [format {NAME == "%s"} $name]]
    if {[llength $pin]!=1 || [get_property DIRECTION $pin] ne "IN"} {error "Unexpected timing input $name"}
    incr trial
    puts "PIN_TRIAL $trial pin=$name endpoints=$count"
    set failed [catch {
        route_design -unroute -pins $pin
        route_design -delay -pins $pin
        if {![complete_route]} {error "Route is incomplete or overlaps"}
        lassign [route_score $floor] w h t
        puts "RESULT $trial setup=$w hold=$h deficit=$t"
    } msg]
    if {!$failed && $h>=0 && ($w>$best_w || ($w==$best_w && $t>$best_t))} {
        set best [file join $out trial-$trial.dcp]
        write_checkpoint -force $best
        set best_w $w
        set best_t $t
        if {$w>=$floor} {
            file copy -force $best [file join $out candidate.dcp]
            report_route_status -file [file join $out route.rpt]
            report_timing_summary -delay_type min_max -max_paths 20 -file [file join $out timing.rpt]
            puts "PASS candidate for full project signoff"
            return
        }
    } elseif {$failed || $w<$best_w || $t<$best_t} {
        if {$failed} {puts "Rejected route: $msg"}
        close_design
        open_checkpoint $best
    }
}
error "No fully qualified pin-route candidate; best nominal setup $best_w, deficit $best_t"
