# Unfiltered diagnostic reports are written before applying any signoff gate.
proc report_c903 {dir fast native} {
    file mkdir $dir
    report_clocks -file [file join $dir c903_clocks.rpt]
    report_timing_summary -max_paths 10 -report_unconstrained -file [file join $dir c903_timing.rpt]
    foreach {label source destination} [list cpu $fast $fast cpu_to_native $fast $native native_to_cpu $native $fast] {
        report_timing -from $source -to $destination -max_paths 30 -file [file join $dir c903_${label}.rpt]
    }
    report_utilization -hierarchical -file [file join $dir c903_util.rpt]
    report_route_status -file [file join $dir c903_route_status.rpt]
    report_pulse_width -file [file join $dir c903_pulse_width.rpt]
    report_methodology -file [file join $dir c903_methodology.rpt]
}
