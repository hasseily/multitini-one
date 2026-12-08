# SPDX-License-Identifier: GPL-3.0-only
# These two LUTs lie between the vertical-counter carry chains and all five
# failing C906 NTSC endpoints. Move only a LUT and reroute its incident nets.
lassign $argv original out mode
file mkdir $out
set_param general.maxThreads 4
proc score {} {
    set w [get_property SLACK [get_timing_paths -delay_type max -max_paths 1]]
    set h [get_property SLACK [get_timing_paths -delay_type min -max_paths 1]]
    set total 0
    foreach p [get_timing_paths -quiet -delay_type max -slack_lesser_than 0 -max_paths 128] {
        set total [expr {$total + [get_property SLACK $p]}]
    }
    return [list $w $h $total]
}
proc unused_luts {site} {
    set choices {}
    foreach bank {A B C D} {
        set b [get_bels -quiet ${site}/${bank}6LUT]
        set pair [get_bels -quiet ${site}/${bank}5LUT]
        if {[llength $b] && ![llength [get_cells -quiet -of_objects $b]] &&
            ![llength [get_cells -quiet -of_objects $pair]]} {lappend choices $b}
    }
    return $choices
}
set best $original
open_checkpoint $best
lassign [score] best_w best_h best_total
puts "INITIAL setup=$best_w hold=$best_h deficit=$best_total"
if {$best_w < -0.5 || $best_h < 0} {error "Unexpected initial C64 timing"}
set trial 0
if {$mode eq "swap"} {
    foreach name {{video_test/y[4]_i_1} {video_test/y[1]_i_1}} {
        set choices {}
        foreach xy {{51 29} {50 29} {51 30} {50 30} {52 29} {51 28} {49 29} {52 30}
                    {50 28} {50 31} {49 30} {52 28} {53 29} {51 31}} {
            lassign $xy x y
            set site SLICE_X${x}Y${y}
            foreach bank {A B C D} {
                set b [get_bels -quiet ${site}/${bank}6LUT]
                set donor [get_cells -quiet -of_objects $b]
                if {[llength $donor]!=1 || ![string match LUT* [get_property REF_NAME $donor]] ||
                    [llength [get_cells -quiet -of_objects [get_bels ${site}/${bank}5LUT]]] ||
                    [get_property NAME $donor] eq $name || [get_property IS_LOC_FIXED $donor]} {continue}
                set op [get_pins -of_objects $donor -filter {DIRECTION == OUT}]
                set path [get_timing_paths -quiet -through $op -delay_type max -max_paths 1]
                if {[llength $path]!=1 || [get_property SLACK $path] < 0.650} {continue}
                lappend choices [list [get_property NAME $donor] $b]
            }
        }
        puts "Exchange candidates for $name: $choices"
        foreach choice [lrange $choices 0 15] {
            lassign $choice other new_bel
            set cell [get_cells -hier -filter [format {NAME == "%s"} $name]]
            set donor [get_cells -hier -filter [format {NAME == "%s"} $other]]
            set old_bel [get_bels -of_objects $cell]
            if {[llength $old_bel]!=1 || [get_bels -of_objects $donor] ne $new_bel} {continue}
            set objects [concat $cell $donor]
            set nets [get_nets -of_objects [get_pins -of_objects $objects] -filter {TYPE == SIGNAL}]
            incr trial
            puts "EXCHANGE $trial target=$cell donor=$donor bel=$new_bel"
            set failed [catch {
                route_design -unroute -nets $nets
                unplace_cell $objects
                place_cell $cell $new_bel
                place_cell $donor $old_bel
                route_design -nets $nets
                set r [report_route_status -return_string]
                if {![regexp {# of routable nets\.+\s*:\s*([0-9]+)} $r -> n] ||
                    ![regexp {# of fully routed nets\.+\s*:\s*([0-9]+)} $r -> done] || $n!=$done ||
                    ![regexp {# of nets with routing errors\.+\s*:\s*0\s*:} $r]} {error "Incomplete route"}
                lassign [score] w h total
                puts "RESULT $trial setup=$w hold=$h deficit=$total"
            } reason]
            if {!$failed && $h>=0 && ($w>$best_w || ($w==$best_w && $total>$best_total))} {
                set best [file join $out trial-$trial.dcp]
                write_checkpoint -force $best
                set best_w $w
                set best_total $total
                if {$w>=0} {
                    file copy -force $best [file join $out candidate.dcp]
                    report_route_status -file [file join $out route.rpt]
                    report_timing_summary -delay_type min_max -max_paths 20 -file [file join $out timing.rpt]
                    puts "PASS candidate for full project signoff"
                    return
                }
            } else {
                if {$failed} {puts "Rejected exchange: $reason"}
                close_design
                open_checkpoint $best
            }
        }
    }
    error "No qualified exchange; best setup $best_w, deficit $best_total"
}
foreach name {{video_test/y[4]_i_1} {video_test/y[1]_i_1}} {
    set choices {}
    foreach xy {{50 29} {51 29} {51 30} {50 30} {52 29} {51 28} {49 29} {52 30}
                {50 28} {50 31} {49 30} {52 28} {53 29} {51 31} {49 28} {53 30}
                {48 29} {52 31} {53 28} {51 27} {50 27} {49 31} {54 30} {54 29}
                {48 30} {50 32} {51 32} {53 31} {54 28} {48 28} {52 32}} {
        lassign $xy x y
        lappend choices {*}[unused_luts SLICE_X${x}Y${y}]
    }
    set unplaced 0
    foreach b $choices {
        set cell [get_cells -hier -filter "NAME == \"$name\""]
        if {[llength $cell] != 1 || ![string match LUT* [get_property REF_NAME $cell]]} {
            error "Unexpected C64 counter logic: $name"
        }
        set nets [get_nets -of_objects [get_pins -of_objects $cell] -filter {TYPE == SIGNAL}]
        incr trial
        puts "TRIAL $trial cell=$cell bel=$b nets=[llength $nets]"
        if {!$unplaced} {
            route_design -unroute -nets $nets
            unplace_cell $cell
            set unplaced 1
        }
        # A logical BEL vacancy can still have an occupied live site wire.
        if {[catch {place_cell $cell $b} reason]} {
            puts "Unavailable BEL: $reason"
            if {[get_property LOC $cell] ne ""} {unplace_cell $cell}
            continue
        }
        set unplaced 0
        set failed [catch {
            route_design -nets $nets
            set status [report_route_status -return_string]
            if {![regexp {# of routable nets\.+\s*:\s*([0-9]+)} $status -> n] ||
                ![regexp {# of fully routed nets\.+\s*:\s*([0-9]+)} $status -> routed] ||
                $n != $routed || ![regexp {# of nets with routing errors\.+\s*:\s*0\s*:} $status]} {
                error "Incomplete candidate route"
            }
            lassign [score] w h total
            puts "RESULT $trial setup=$w hold=$h deficit=$total"
        } reason]
        if {!$failed && $h >= 0 && ($w>$best_w || ($w==$best_w && $total>$best_total))} {
            set best [file join $out trial-$trial.dcp]
            write_checkpoint -force $best
            set best_w $w
            set best_total $total
            if {$w >= 0} {
                file copy -force $best [file join $out candidate.dcp]
                report_route_status -file [file join $out route.rpt]
                report_timing_summary -delay_type min_max -max_paths 20 -file [file join $out timing.rpt]
                puts "PASS candidate for full project signoff"
                return
            }
        } else {
            if {$failed} {puts "Rejected placement: $reason"}
            close_design
            open_checkpoint $best
        }
    }
    if {$unplaced} {close_design; open_checkpoint $best}
}
error "No passing C64 video placement; best setup $best_w, deficit $best_total"
