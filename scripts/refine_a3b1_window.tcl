# SPDX-License-Identifier: GPL-3.0-only
# Reroute short-fanout signals near nominally critical carry/LUT paths.
# This follows the A947 local routing experiment, keeping placements fixed.
proc refine_route_window {domain margin radius} {
    set sites_by_name [dict create]
    set paths [get_timing_paths -delay_type max -from $domain -to $domain -max_paths 25]
    foreach path $paths {
        set data 0
        foreach line [split [report_timing -of_objects $path -return_string] "\n"] {
            if {[regexp {\(Prop_(fdre|fdse)_C_Q\)} $line]} {set data 1}
            if {[string first "data arrival time" $line] >= 0} {set data 0}
            if {$data && [regexp {^\s*SLICE_X(\d+)Y(\d+)\s+(LUT[1-6]|CARRY4)\s+\(Prop_} $line -> x y]} {
                for {set dx -$radius} {$dx <= $radius} {incr dx} {
                    for {set dy -$radius} {$dy <= $radius} {incr dy} {
                        dict set sites_by_name SLICE_X[expr {$x+$dx}]Y[expr {$y+$dy}] 1
                    }
                }
            }
        }
    }
    if {![dict size $sites_by_name]} {error "Empty local routing window"}
    set sites [get_sites -quiet [dict keys $sites_by_name]]
    set cells [get_cells -quiet -of_objects $sites -filter {IS_PRIMITIVE && REF_NAME =~ LUT*}]
    set signals [get_nets -quiet -of_objects [get_pins -quiet -of_objects $cells -filter {DIRECTION == OUT}] -filter {TYPE == SIGNAL}]
    set nets {}
    foreach signal $signals {
        if {[get_property FLAT_PIN_COUNT $signal] <= 12} {lappend nets $signal}
    }
    if {![llength $nets]} {error "No eligible signal nets"}
    puts "Rerouting [llength $nets] local nets in [llength $sites] sites, radius $radius"
    set_clock_uncertainty -setup -from $domain -to $domain $margin
    route_design -unroute -nets $nets
    route_design -preserve
    set_clock_uncertainty -setup -from $domain -to $domain 0.000
    set restored [get_property USER_UNCERTAINTY [get_timing_paths -from $domain -to $domain -max_paths 1]]
    if {$restored ne "" && abs($restored)>0.0005} {error "Temporary routing margin remains"}
}
