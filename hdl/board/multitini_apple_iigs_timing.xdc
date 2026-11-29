# SPDX-License-Identifier: GPL-3.0-only
# CLK14 is a resettable divide-by-seven of the primary clock. Reserved
# CLK28 is the continuous /38.5 MMCM sibling of the /11 primary. Its
# frequency and phase come from the MMCM. No sequential logic uses it,
# so no crossing depends on the native counter's phase at reset release.
set_property DONT_TOUCH TRUE [get_cells -hierarchical -quiet -regexp \
    {.*g_apple_iigs_machine[/.]machine_adapter/clk28_buffer_i$}]
# SYNC BUFGCE passes the positive primary edge selected by phase6.
# The high pulse is one primary half-cycle, repeated every seven periods.
set apple_iigs_clk14_source [get_pins -hierarchical -quiet -regexp \
    {.*g_apple_iigs_machine[/.]machine_adapter/clk14_buffer_i/(I|I0)$}]
set apple_iigs_clk14_output [get_pins -hierarchical -quiet -regexp \
    {.*g_apple_iigs_machine[/.]machine_adapter/clk14_buffer_i/O$}]
create_generated_clock -name apple_iigs_clk14 \
    -source $apple_iigs_clk14_source -edges {1 2 15} $apple_iigs_clk14_output

# The accelerated CPU and both cache levels run on the primary clock.
# Every CPU/cache address, tag, data and retirement path keeps ordinary
# single-cycle timing. Native-only phase exceptions below do not select it.

# The IWM, flux engines and WOZ buffers use the primary clock with explicit
# native/fast enables. Their RAM, CPU and eject paths keep ordinary one-cycle
# primary setup/hold timing in both modes. The exporter checks clock identity
# and Normal-mode eject sampling; regressions check native edge equivalence.
# No floppy multicycle or generated-clock exception is introduced for Fast.

# Configuration publishes only on loader phase0. The following native phase6
# edge is six primary clocks later. Select only those launch registers;
# primary-to-CPU paths retain single-cycle setup and normal hold.
set apple_iigs_config_registers [get_cells -hierarchical -quiet -regexp \
    {.*g_apple_iigs_machine[/.]machine_adapter/loader_i/config_bytes_reg(\[[0-9]+\])?(_rep[^/]*)?$}]
set_multicycle_path 6 -setup -start \
    -from [get_pins -of_objects $apple_iigs_config_registers -filter {REF_PIN_NAME == C}] \
    -to [get_clocks apple_iigs_clk14]
set_multicycle_path 5 -hold -start \
    -from [get_pins -of_objects $apple_iigs_config_registers -filter {REF_PIN_NAME == C}] \
    -to [get_clocks apple_iigs_clk14]

# Complete file-service tuples and native reset release publish on phase0.
# Native reset's global assertion uses its asynchronous PRE pin; the clocked
# release/local-update path is phase0-qualified. ACK/image fields are still
# timed through these exact publication registers, without clock-group cuts.
set apple_iigs_phase0_registers [get_cells -hierarchical -quiet -regexp \
    {.*g_apple_iigs_machine[/.]machine_adapter/(machine_i/native_(snd_(cxxx|match|write|addr|data)|scc_match)_q|native_(reset|cold)_q|woz_(sd_(addr|data|ack|write)|mount|readonly|size)_q|hdd_(sd_(addr|data|ack|write|error)|mount|readonly|size)_q)_reg(\[[0-9]+\])*(_rep[^/]*)?$}]
set_multicycle_path 6 -setup -start \
    -from [get_pins -of_objects $apple_iigs_phase0_registers -filter {REF_PIN_NAME == C}] \
    -to [get_clocks apple_iigs_clk14]
set_multicycle_path 5 -hold -start \
    -from [get_pins -of_objects $apple_iigs_phase0_registers -filter {REF_PIN_NAME == C}] \
    -to [get_clocks apple_iigs_clk14]

# The entire native hold tuple is sampled only on phase4, five primary
# periods after native state changes on phase6. Its primary-to-native output
# keeps ordinary single-cycle timing and cannot change on native phase6.
set apple_iigs_native_stall_register [get_cells -hierarchical -quiet -regexp \
    {.*g_apple_iigs_machine[/.]machine_adapter/native_stall_q_reg$}]
set_multicycle_path 5 -setup -end -from [get_clocks apple_iigs_clk14] \
    -to [get_pins -of_objects $apple_iigs_native_stall_register -filter {REF_PIN_NAME == D}]
set_multicycle_path 4 -hold -end -from [get_clocks apple_iigs_clk14] \
    -to [get_pins -of_objects $apple_iigs_native_stall_register -filter {REF_PIN_NAME == D}]
