# SPDX-License-Identifier: GPL-3.0-only
# Call on the routed design that supplies the configuration frames.
proc check_standalone_slot {report_dir} {
    set design [current_design]
    if {![string equal -nocase [get_property BITSTREAM.CONFIG.UNUSEDPIN $design] Pullnone] ||
        [get_property BITSTREAM.CONFIG.USR_ACCESS $design] != 0x41334231} {
        error "Wrong unused-pad bias or A3/B1 configuration ID"
    }
    report_io -file [file join $report_dir routed_io.rpt]
    set f [open [file join $report_dir slot_pads.rpt] w]
    foreach p [get_ports {a2fpga_* a2ctrl_*}] {
        set pin [get_property PACKAGE_PIN $p]
        set pull [get_property PULLTYPE $p]
        set cells [get_cells -quiet -of_objects [get_nets -quiet -of_objects $p]]
        set types [get_property -quiet REF_NAME $cells]
        puts $f "$p $pin pull=$pull cells=$cells types=$types"
        if {$pull ni {NONE {}} || [regexp {PULLUP|PULLDOWN|KEEPER} $types]} {
            error "Unexpected bias on $p at $pin"
        }
    }
    foreach {p pin} {a2fpga_oe_n V18 a2fpga_oe_n_aux Y20} {
        set port [get_ports $p]
        set cell [get_cells -of_objects [get_nets -of_objects $port]]
        if {[get_property PACKAGE_PIN $port] ne $pin ||
            [get_property DIRECTION $port] ne "IN" || [llength $cell] != 1 ||
            [get_property REF_NAME $cell] ne "IBUF" || [get_property LOC $cell] eq ""} {
            error "$pin must contain only a placed input buffer"
        }
    }
    puts $f "PASS V18/Y20 input only; UNUSEDPIN=Pullnone; USR_ACCESS=0x41334231"
    close $f
}
