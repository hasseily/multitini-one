set here [file dirname [file normalize [info script]]]
set_param general.maxThreads 6
open_checkpoint [file join $here alternate-routed.dcp]
proc by_name {name} {
    set cells [get_cells -quiet -hierarchical -filter [format {NAME == "%s"} $name]]
    if {[llength $cells] != 1} {error "Expected one cell $name"}
    return $cells
}
proc logic_value {tree bits} {
    if {[lindex $tree 0] eq "input"} {return [expr {($bits >> [lindex $tree 1]) & 1}]}
    lassign $tree init children
    set addr 0
    set shift 0
    foreach child $children {
        set addr [expr {$addr | ([logic_value $child $bits] << $shift)}]
        incr shift
    }
    return [expr {($init >> $addr) & 1}]
}
proc tree_for {cell inline_nets netlist_var} {
    upvar 1 $netlist_var netlist
    set ref [get_property REF_NAME $cell]
    if {![regexp {^LUT([1-6])$} $ref -> n]} {error "Unexpected primitive $ref"}
    if {![regexp {^[0-9]+'h([[:xdigit:]]+)$} [get_property INIT $cell] -> hex]} {error "Bad INIT"}
    set children {}
    for {set k 0} {$k < $n} {incr k} {
        set net [get_nets -of_objects [get_pins $cell/I$k]]
        if {[dict exists $inline_nets $net]} {
            lappend children [tree_for [dict get $inline_nets $net] {} netlist]
        } else {
            set index [lsearch -exact $netlist $net]
            if {$index < 0} {set index [llength $netlist]; lappend netlist $net}
            lappend children [list input $index]
        }
    }
    return [list [expr "0x$hex"] $children]
}
proc fold {name sources} {
    set original [by_name $name]
    set inline [dict create]
    foreach src $sources {
        set producer [by_name $src]
        dict set inline [get_nets -of_objects [get_pins $producer/O]] $producer
    }
    set nets {}
    set oldexpr [tree_for $original $inline nets]
    set count [llength $nets]
    if {$count < 1 || $count > 6} {error "Cannot fold $name with $count independent variables"}
    set entries [expr {1 << $count}]
    set init 0
    for {set i 0} {$i < $entries} {incr i} {
        set init [expr {$init | ([logic_value $oldexpr $i] << $i)}]
    }
    set hex ""
    for {set pos 0} {$pos < $entries} {incr pos 4} {
        set hex [format %X [expr {($init >> $pos) & 15}]]$hex
    }
    set out [get_nets -of_objects [get_pins $original/O]]
    set location [get_property LOC $original]/[get_property BEL $original]
    set location [string map {SLICEL. {} SLICEM. {} SLICE. {}} $location]
    set newname [file dirname $name]/a945_combined_[string map [list {[} _ {]} _] [file tail $name]]
    set fresh [create_cell -reference LUT$count $newname]
    set_property INIT "${entries}'h$hex" $fresh
    set index 0
    foreach net $nets {
        connect_net -net $net -objects [get_pins $fresh/I$index]
        incr index
    }
    set check_nets {}
    set newexpr [tree_for $fresh {} check_nets]
    if {$check_nets ne $nets} {error "Changed input order on $name"}
    for {set i 0} {$i < $entries} {incr i} {
        if {[logic_value $oldexpr $i] != [logic_value $newexpr $i]} {error "Boolean mismatch on $name at $i produced INIT=$hex read [get_property INIT $fresh]"}
    }
    route_design -unroute -nets [get_nets -segments $out]
    disconnect_net -net $out -objects [get_pins $original/O]
    remove_cell $original
    connect_net -net $out -objects [get_pins $fresh/O]
    if {[catch {place_cell $fresh $location} issue]} {
        regexp {SLICE_X([0-9]+)Y([0-9]+)} $location -> x y
        set legal 0
        for {set r 0} {$r < 16 && !$legal} {incr r} {
            for {set dx [expr {-$r}]} {$dx <= $r && !$legal} {incr dx} {
                for {set dy [expr {-$r}]} {$dy <= $r && !$legal} {incr dy} {
                    if {abs($dx) != $r && abs($dy) != $r} continue
                    set site SLICE_X[expr {$x+$dx}]Y[expr {$y+$dy}]
                    foreach bel [get_bels -quiet $site/*6LUT] {
                        if {[llength [get_cells -quiet -of_objects $bel]]} continue
                        if {![catch {place_cell -quiet $fresh $bel} why] && [get_property LOC $fresh] ne ""} {
                            set legal 1
                            break
                        }
                    }
                }
            }
        }
        if {!$legal} {error "Could not legalize $fresh after $issue"}
    }
    if {[get_property LOC $fresh] eq ""} {error "Unplaced $fresh"}
    puts "A945_FOLD $name -> $fresh LUT$count INIT=$hex proved all $entries input combinations; out=$out"
}
fold video_framebuffer/reader_i/multitini_video9_LUT2_39_replica {
    video_framebuffer/reader_i/multitini_video9_LUT2_37
    video_framebuffer/reader_i/multitini_video9_LUT2_38
}
fold g_amiga_machine.video_bridge/reader_i/multitini_video1_LUT1_122_comp {
    g_amiga_machine.video_bridge/reader_i/multitini_video1_LUT2_16
    g_amiga_machine.video_bridge/reader_i/multitini_video1_LUT2_17
}
fold video_framebuffer/engine_i/output_fifo/done_i_1 {
    video_framebuffer/engine_i/output_fifo/multitini_video7_LUT5
}
fold {axi_regs/s_axi_rdata[25]_i_17} {axi_regs/multitini_axi3__LUT4_58}
route_design -preserve
phys_opt_design -directive AggressiveExplore
set w [get_property SLACK [get_timing_paths -delay_type max -max_paths 1]]
set h [get_property SLACK [get_timing_paths -delay_type min -max_paths 1]]
puts "A945_REMAP $w $h"
report_timing -max_paths 10 -file [file join $here fold-final.rpt]
write_checkpoint -force [file join $here fold-routed.dcp]
if {$w <= 0.010 || $h < 0} {error "Further optimization required"}
