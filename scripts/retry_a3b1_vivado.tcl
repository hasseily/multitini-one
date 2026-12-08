# SPDX-License-Identifier: GPL-3.0-only
# Retry the original build after a failed Vivado out-of-context IP run.
lassign $argv project
set project [file normalize $project]
set ::env(XILINX_TCLSTORE_USERAREA) [file join $project tclstore]
set ::env(TEMP) [file join $project temp]
set ::env(TMP) $::env(TEMP)
open_project [file join $project multitini_one.xpr]
foreach r [get_runs -filter {IS_SYNTHESIS == 1}] {
    if {[regexp -nocase {error|fail} [get_property STATUS $r]]} {
        puts "Retrying failed synthesis run $r"
        reset_run $r
    }
}
close_project
source [file join $project build.tcl]
