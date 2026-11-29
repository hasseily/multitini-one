# Apply a setup-only implementation margin to the two failing clock pairs.
# Restore both nominal uncertainties and measure the full board before retaining a checkpoint.
set_param general.maxThreads 4
open_checkpoint original.dcp
set mmcm [get_cells -hierarchical -filter {REF_NAME == MMCME2_ADV && NAME =~ *clk_wiz_c64*}]
set primary [get_clocks -of_objects [get_pins $mmcm/CLKOUT1]]
set native [get_clocks apple_iigs_clk14]
if {[llength $primary]!=1 || [llength $native]!=1 || [get_property MASTER_CLOCK $native] ne $primary} {error "Unexpected clocks"}
proc score {label} {
    set setup [get_timing_paths -delay_type max -max_paths 1]
    set hold [get_timing_paths -delay_type min -max_paths 1]
    puts "BOARD_SCORE $label [get_property SLACK $setup] [get_property SLACK $hold] [get_property STARTPOINT_PIN $setup] [get_property ENDPOINT_PIN $setup]"
    return [list [get_property SLACK $setup] [get_property SLACK $hold]]
}
lassign [score original] start_setup start_hold
if {$start_setup < -0.001 || $start_setup > 0.001 || abs($start_hold-0.048)>0.001} {error "Unexpected GS919 nominal starting point"}
foreach to [list $primary $native] {
    set path [get_timing_paths -quiet -from $primary -to $to -max_paths 1]
    set before [get_property USER_UNCERTAINTY $path]
    if {$before ne "" && abs($before)>0.0005} {error "Unexpected initial uncertainty $before"}
    set_clock_uncertainty -setup -from $primary -to $to 0.115
    set tightened [get_timing_paths -from $primary -to $to -max_paths 1]
    if {abs([get_property USER_UNCERTAINTY $tightened]-0.115)>0.0005} {error "Margin missing"}
}
score tightened
phys_opt_design -directive AggressiveExplore
foreach to [list $primary $native] {
    set_clock_uncertainty -setup -from $primary -to $to 0.000
    set restored [get_timing_paths -from $primary -to $to -max_paths 1]
    set value [get_property USER_UNCERTAINTY $restored]
    if {$value ne "" && abs($value)>0.0005} {error "Nominal uncertainty not restored"}
}
lassign [score refined] setup hold
report_timing_summary -delay_type min_max -max_paths 10 -file nominal_timing.rpt
report_route_status -file route.rpt
set route [open route.rpt];set route_text [read $route];close $route
if {![regexp {# of nets with routing errors\.+\s*:\s*0\s*:} $route_text]} {error "Incomplete routing"}
if {$setup>=$start_setup && $hold>=0} {
    write_checkpoint -force refined.dcp
    if {$setup>=0.050} {puts "MARGIN_CANDIDATE_PASS setup=$setup hold=$hold"}
}
