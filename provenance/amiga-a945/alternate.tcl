set here [file dirname [file normalize [info script]]]
set rtlroot [file normalize [file join $here ../..]]
set_param general.maxThreads 8
open_checkpoint [file join $here amiga-aga-040 multitini_one.runs impl_1 multitini_one_top_physopt.dcp]
route_design -directive NoTimingRelaxation
source [file join $rtlroot scripts finish_video_timing.tcl]
set wns [get_property SLACK [get_timing_paths -delay_type max -max_paths 1]]
set whs [get_property SLACK [get_timing_paths -delay_type min -max_paths 1]]
puts "A945_ALTERNATE $wns $whs"
report_timing -max_paths 12 -file [file join $here alternate-final.rpt]
write_checkpoint -force [file join $here alternate-routed.dcp]
if {$wns <= 0.010 || $whs < 0} {error "Alternate route requires further optimization"}
