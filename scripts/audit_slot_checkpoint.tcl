# SPDX-License-Identifier: GPL-3.0-only
# vivado -mode batch -source audit_slot_checkpoint.tcl -tclargs design.dcp report.txt
lassign $argv checkpoint output
open_checkpoint $checkpoint
set f [open $output w]
set design [current_design]
set unused [get_property BITSTREAM.CONFIG.UNUSEDPIN $design]
set axss [get_property BITSTREAM.CONFIG.USR_ACCESS $design]
if {![string equal -nocase $unused Pullnone] || $axss != 0x41334231} {
    error "Unsafe unused-pin bias or wrong USR_ACCESS"
}
puts $f "part=[get_property PART $design] unused=$unused usr_access=$axss"
set active {
    a2ctrl_irq_n   {U19 POWER}
    a2ctrl_nmi_n   {T21 POWER}
    a2ctrl_rdy_n   {U21 POWER}
    a2ctrl_dma_n   {T22 POWER}
    a2ctrl_inh_n   {W22 POWER}
    a2ctrl_reset_n {W20 POWER}
    a2fpga_dir_a   {U17 GROUND}
    a2fpga_dir_d   {V17 GROUND}
}
set ports [get_ports {a2fpga_* a2ctrl_*}]
if {[llength $ports] != 47} {error "Unexpected slot port inventory: $ports"}
foreach port $ports {
    set pin [get_property PACKAGE_PIN $port]
    set pull [get_property PULLTYPE $port]
    set cells [get_cells -quiet -of_objects [get_nets -quiet -of_objects $port]]
    set types [get_property -quiet REF_NAME $cells]
    if {$pull ni {NONE {}}} {error "$pin has internal bias $pull"}
    if {[dict exists $active $port]} {
        lassign [dict get $active $port] ball polarity
        if {$pin ne $ball || $types ne "OBUF" ||
            [get_property TYPE [get_nets -of_objects [get_pins $cells/I]]] ne $polarity} {
            error "$pin output must drive $polarity through one OBUF"
        }
        puts $f "$pin $port OBUF $polarity"
    } elseif {$port in {a2fpga_oe_n a2fpga_oe_n_aux}} {
        set expected [expr {$port eq "a2fpga_oe_n" ? "V18" : "Y20"}]
        if {$pin ne $expected || $types ne "IBUF" || [get_property LOC $cells] eq ""} {
            error "$port must have one placed input buffer on $expected"
        }
        puts $f "$pin $port IBUF no pull"
    } else {
        if {$types ni {{} IBUF}} {error "$port has an unexpected driver or bias: $types"}
        puts $f "$pin $port high impedance, no pull"
    }
}
foreach ball {V13 W13 Y13} {
    if {[llength [get_ports -quiet -filter "PACKAGE_PIN == $ball"]]} {
        error "Unexpected user IO on B1-only input $ball"
    }
    puts $f "$ball B1-only input, unused PULLNONE"
}
puts $f "PASS routed standalone slot"
close $f
