set here [file dirname [file normalize [info script]]]
set_param general.maxThreads 4
set best [file join $here amiga-aga-040/multitini_one.runs/impl_1/multitini_one_top_routed.dcp]
open_checkpoint $best
set pixel [get_clocks amiga_cpu_3x]
proc score {} {
    set ps [get_timing_paths -delay_type max -slack_lesser_than 0.011 -max_paths 400]
    set sum 0
    foreach p $ps {set sum [expr {$sum+[get_property SLACK $p]-0.011}]}
    list [get_property SLACK [get_timing_paths -delay_type max -max_paths 1]] [get_property SLACK [get_timing_paths -delay_type min -max_paths 1]] $sum
}
lassign [score] bw bh bs
foreach r {1 2 3} {
    set window [dict create]
    set ps [get_timing_paths -delay_type max -slack_lesser_than 0.018 -max_paths 25]
    foreach p $ps {
        set data 0
        foreach line [split [report_timing -of_objects $p -return_string] "\n"] {
            if {[regexp {\(Prop_(fdre|fdse)_C_Q\)} $line]} {set data 1}
            if {[regexp {data arrival time} $line]} {set data 0}
            if {$data && [regexp {^\s*SLICE_X(\d+)Y(\d+)\s+(LUT[1-6]|CARRY4)\s+\(Prop_} $line -> x y]} {
                for {set dx [expr {-$r}]} {$dx<=$r} {incr dx} {
                    for {set dy [expr {-$r}]} {$dy<=$r} {incr dy} {
                        dict set window SLICE_X[expr {$x+$dx}]Y[expr {$y+$dy}] 1
                    }
                }
            }
        }
    }
    set sites [get_sites -quiet [dict keys $window]]
    if {![llength $sites]} {error "Empty local routing window"}
    set cells [get_cells -quiet -of_objects $sites -filter {IS_PRIMITIVE && REF_NAME =~ LUT*}]
    set signals [get_nets -quiet -of_objects [get_pins -quiet -of_objects $cells -filter {DIRECTION == OUT}] -filter {TYPE == SIGNAL}]
    set nets {}
    foreach s $signals {if {[get_property FLAT_PIN_COUNT $s]<=12} {lappend nets $s}}
    puts "A946_PIXEL_WINDOW radius=$r sites=[llength $sites] nets=[llength $nets]"
    set_clock_uncertainty -setup 0.075 -from $pixel -to $pixel
    route_design -unroute -nets $nets
    route_design -preserve
    set_clock_uncertainty -setup 0 -from $pixel -to $pixel
    lassign [score] w h s
    puts "A946_PIXEL_LOCAL radius=$r nominal_setup=$w nominal_hold=$h sum=$s"
    if {$w>0.010 && $h>=0} {
        report_route_status -file [file join $here cpu-local-route.rpt]
        report_timing_summary -max_paths 5 -file [file join $here cpu-local.rpt]
        write_checkpoint -force [file join $here cpu-local-qualified.dcp]
        return
    }
    if {$h>=0 && ($w>$bw || ($w==$bw && $s>$bs+0.001))} {
        set best [file join $here cpu-local-$r.dcp]
        write_checkpoint -force $best
        set bw $w; set bs $s
    } else {
        close_design
        open_checkpoint $best
        set pixel [get_clocks amiga_cpu_3x]
    }
}
error "Further timing closure required"
