# SPDX-License-Identifier: GPL-3.0-only
# The global mux selects one processor clock during guest reset. Exclude only
# transfers between the two clock waveforms downstream of that mux. Each
# waveform remains timed against itself, its control logic and the chipset.
set ap_mux [get_cells -hierarchical -regexp {.*amiga_machine/ap_clock[.]processor_clock_gate$}]
create_generated_clock -name amiga_cpu_2x -source [get_pins $ap_mux/I0] -divide_by 1 [get_pins $ap_mux/O]
create_generated_clock -name amiga_cpu_3x -source [get_pins $ap_mux/I1] \
    -master_clock [get_clocks -of_objects [get_pins $ap_mux/I1]] -divide_by 1 -add [get_pins $ap_mux/O]
set_clock_groups -physically_exclusive -group [get_clocks amiga_cpu_2x] -group [get_clocks amiga_cpu_3x]
