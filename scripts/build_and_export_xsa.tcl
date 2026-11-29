# SPDX-License-Identifier: GPL-3.0-only
# Build, report, gate timing, and export the tracked Multitini hardware platform.

set script_dir [file dirname [file normalize [info script]]]
set repo_root [file normalize [file join $script_dir ".."]]
set build_dir [file join $repo_root build vivado]
if {[info exists ::env(MULTITINI_VIVADO_DIR)]} {
    set requested_dir [string trim $::env(MULTITINI_VIVADO_DIR)]
    if {$requested_dir eq ""} {
        error "MULTITINI_VIVADO_DIR must not be empty"
    }
    if {[file pathtype $requested_dir] eq "absolute"} {
        set build_dir [file normalize $requested_dir]
    } else {
        set build_dir [file normalize [file join $repo_root $requested_dir]]
    }
}
set report_dir [file join $build_dir reports]
set project_file [file join $build_dir multitini_one.xpr]
set xsa_file [file join $build_dir multitini_one.xsa]

proc require_complete_run {run_name} {
    set run [get_runs $run_name]
    set progress [get_property PROGRESS $run]
    set status [get_property STATUS $run]
    if {$progress ne "100%" || ![string match "*Complete*" $status]} {
        error "$run_name did not complete: progress=$progress status=$status"
    }
}

proc require_one_object {description objects} {
    set count [llength $objects]
    if {$count != 1} {
        error "Expected exactly one $description; found $count"
    }
}

proc require_c64_local_ram {stage} {
    check_c64_turbo_memory $stage
    set capture [get_cells -hierarchical -quiet -filter {NAME =~ *audio_capture_i/*}]
    set bram [filter $capture {REF_NAME =~ RAMB*}]
    set distributed [filter $capture {REF_NAME =~ RAMD* || REF_NAME =~ RAMS* || REF_NAME =~ RAM32* || REF_NAME =~ RAM64* || REF_NAME =~ RAM128* || REF_NAME =~ RAM256*}]
    if {[llength $bram] != 1 || [get_property REF_NAME $bram] ne "RAMB18E1" || [llength $distributed] != 0} {
        error "C64 $stage: audio capture must retain one RAMB18 and no distributed RAM"
    }
    puts "C64_AUDIO_CAPTURE_MEMORY_PASS stage=$stage bram18=1 lutram=0"
}

proc require_nes_save_ram {stage} {
    set storage [get_cells -hierarchical -quiet -filter \
        {NAME =~ *g_nes_machine*machine_adapter*memory_service*save_lanes*lane_ram* && REF_NAME =~ RAM*}]
    set registers [get_cells -hierarchical -quiet -filter \
        {NAME =~ *g_nes_machine*machine_adapter*memory_service*lane_ram* && REF_NAME =~ FD*}]
    # Vivado exposes RAM64M macro cells and their four RAMD64E atoms at once.
    # Count the physical atoms when expanded, so capacity is not doubled.
    set atoms [filter $storage {REF_NAME =~ RAMD* || REF_NAME =~ RAMS*}]
    if {[llength $atoms] != 0} {
        set storage [concat $atoms [filter $storage {REF_NAME =~ RAMB*}]]
    }
    set storage_bits 0
    foreach cell $storage {
        set reference [get_property REF_NAME $cell]
        switch -- $reference {
            RAM32M -
            RAM64M {incr storage_bits 256}
            RAMD32 -
            RAMS32 {incr storage_bits 32}
            RAMD64E -
            RAMS64E {incr storage_bits 64}
            RAMB18E1 {incr storage_bits 18432}
            RAMB36E1 {incr storage_bits 36864}
            default {
                if {![regexp {^RAM([0-9]+)X([0-9]+)} $reference -> depth width]} {
                    error "Unreviewed NES battery RAM primitive: $reference"
                }
                incr storage_bits [expr {$depth * $width}]
            }
        }
    }
    if {$storage_bits < 65536 || [llength $registers] != 0} {
        error "NES battery SRAM must retain at least 8 KiB of RAM and zero flip-flop storage: RAM_bits=$storage_bits FF=[llength $registers]"
    }
    puts "NES_SAVE_RAM_PASS stage=$stage memory_primitives=[llength $storage] storage_bits=$storage_bits storage_flipflops=[llength $registers]"
}

proc require_atari_bram_capacity {stage memory storage expected} {
    set ramb36 [llength [filter $storage {REF_NAME == RAMB36E1}]]
    set ramb18 [llength [filter $storage {REF_NAME == RAMB18E1}]]
    if {2*$ramb36 + $ramb18 != 2*$expected || [llength $storage] != $ramb36 + $ramb18} {
        error "Atari 320XE $stage $memory requires $expected BRAM36 equivalents and no other storage: RAMB36=$ramb36 RAMB18=$ramb18 total=[llength $storage]"
    }
    return [list $ramb36 $ramb18]
}

proc require_atari_320xe_ram {stage} {
    set base [get_cells -hierarchical -quiet -filter \
        {NAME =~ *g_atari_xt.machine_adapter/ram_reg* && (REF_NAME =~ RAM* || REF_NAME =~ FD*)}]
    lassign [require_atari_bram_capacity $stage ram $base 16] ramb36 ramb18
    puts "ATARI_320XE_RAM_PASS stage=$stage array=ram ramb36=$ramb36 ramb18=$ramb18"

    set expansion [get_cells -hierarchical -quiet -filter \
        {NAME =~ *g_atari_xt.machine_adapter/g_expanded.*expanded_ram_reg* && (REF_NAME =~ RAM* || REF_NAME =~ FD*)}]
    set cascaded [filter $expansion {REF_NAME == RAMB36E1 && (RAM_EXTENSION_A != NONE || RAM_EXTENSION_B != NONE)}]
    if {[llength $cascaded]} {error "Atari 320XE $stage expansion BRAMs must not cascade: $cascaded"}
    set banks [dict create]
    foreach cell $expansion {
        set name [get_property NAME $cell]
        if {![regexp {/g_expanded[.]g_bank\[([0-9]+)\][.]expanded_ram_reg} $name -> bank]} {
            error "Atari 320XE $stage found unmapped expansion bank: $name"
        }
        dict lappend banks $bank $cell
    }
    if {[dict size $banks] != 16} {error "Atari 320XE $stage must map exactly 16 expansion banks"}
    for {set bank 0} {$bank < 16} {incr bank} {
        lassign [require_atari_bram_capacity $stage "bank $bank" [dict get $banks $bank] 4] ramb36 ramb18
        puts "ATARI_320XE_BANK_PASS stage=$stage bank=$bank ramb36=$ramb36 ramb18=$ramb18"
    }
    lassign [require_atari_bram_capacity $stage expanded_ram $expansion 64] ramb36 ramb18
    puts "ATARI_320XE_RAM_PASS stage=$stage array=expanded_ram ramb36=$ramb36 ramb18=$ramb18"
}

proc require_iigs_phase_fanin {description pins marker} {
    if {[llength $pins] == 0} {error "IIgs phase gate has no $description pins"}
    foreach pin $pins {
        set cone [all_fanin -quiet -flat -to $pin]
        set nets [get_nets -quiet -of_objects $cone]
        if {[lsearch -exact $nets $marker] < 0} {
            error "IIgs $description lost its reviewed phase qualification: $pin ($marker)"
        }
    }
}

proc require_packed_iob_registers {description pattern expected_count {site_pattern "OLOGIC_*"}} {
    set registers [get_cells -hierarchical -quiet -regexp $pattern]
    set count [llength $registers]
    if {$count != $expected_count} {
        error "Expected $expected_count $description I/O registers; found $count: $registers"
    }
    foreach register $registers {
        if {[get_property IOB $register] ne "TRUE"} {
            error "$description register is not marked for I/O packing: $register"
        }
        if {![string match $site_pattern [get_property LOC $register]]} {
            error "$description register is not physically packed into $site_pattern: $register"
        }
    }
}

if {![file isfile $project_file]} {
    error "Project is absent. Run scripts/create_project.tcl first: $project_file"
}
file mkdir $report_dir
open_project $project_file
source [file join $script_dir configure_vivado_run_profile.tcl]

puts "Checking HDL syntax and compile order"
update_compile_order -fileset sources_1
check_syntax

set jobs 8
if {[info exists ::env(MULTITINI_VIVADO_JOBS)]} {
    set jobs $::env(MULTITINI_VIVADO_JOBS)
    if {![string is integer -strict $jobs] || $jobs < 1} {
        error "MULTITINI_VIVADO_JOBS must be a positive integer"
    }
}

set build_generics [get_property GENERIC [get_filesets sources_1]]
if {[string match "*ACTIVE_MACHINE=2*" $build_generics]} {
    set image_kind "SUPERVISOR"
} elseif {[string match "*ACTIVE_MACHINE=0*" $build_generics]} {
    set image_kind "C64"
} elseif {[string match "*ACTIVE_MACHINE=1*" $build_generics]} {
    set image_kind "GBC"
} elseif {[string match "*ACTIVE_MACHINE=3*" $build_generics]} {
    set image_kind "VECTREX"
} elseif {[string match "*ACTIVE_MACHINE=4*" $build_generics]} {
    set image_kind "GENESIS"
} elseif {[string match "*ACTIVE_MACHINE=5*" $build_generics]} {
    set image_kind "APPLE_IIGS"
} elseif {[string match "*ACTIVE_MACHINE=6*" $build_generics]} {
    set image_kind "NES"
} elseif {[string match "*ACTIVE_MACHINE=7*" $build_generics]} {
    set image_kind "AMIGA"
} elseif {[regexp {(^|[[:space:]])ACTIVE_MACHINE=8($|[[:space:]])} $build_generics]} {
    set image_kind "ZX_SPECTRUM"
} elseif {[regexp {(^|[[:space:]])ACTIVE_MACHINE=9($|[[:space:]])} $build_generics]} {
    set image_kind "ATARI_XT"
} else {
    error "Build generic has no recognized ACTIVE_MACHINE value: $build_generics"
}
set atari_320xe [expr {$image_kind eq "ATARI_XT" && {ATARI_320XE=1'b1} in $build_generics}]
set psram_active [expr {
    [string match "*ACTIVE_MACHINE=0*" $build_generics] ||
    [string match "*ACTIVE_MACHINE=3*" $build_generics] ||
    [string match "*ACTIVE_MACHINE=4*" $build_generics] ||
    [string match "*ACTIVE_MACHINE=6*" $build_generics] ||
    [string match "*ENABLE_GBC_PSRAM=1'b1*" $build_generics]
}]
set c64_requested_timing_policy default
if {[info exists ::env(MULTITINI_C64_TIMING_POLICY)]} {
    set c64_requested_timing_policy $::env(MULTITINI_C64_TIMING_POLICY)
}
source [file join $script_dir c64_timing_policy.tcl]
set c64_timing_policy [c64_resolve_timing_policy $image_kind $build_generics $c64_requested_timing_policy]
if {$image_kind eq "C64"} {
    source [file join $script_dir check_c64_turbo_synthesis.tcl]
}

# Capture dirty source bytes as well as the commit before launching workers.
# A second check before export detects edits during the implementation run.
set python [auto_execok python3]
if {$python eq ""} {set python [auto_execok python]}
if {[info exists ::env(MULTITINI_PYTHON)]} {set python [list $::env(MULTITINI_PYTHON)]}
if {$python eq ""} {error "Python is required to capture exact build inputs"}
# Vivado sets PYTHONHOME/PYTHONPATH for its own Python runtime. An explicitly
# selected host interpreter must not import that runtime's standard library.
lappend python -I
set capture_dir [file join $repo_root build input-captures "[pid]-[clock clicks]"]
set inputs_file [file join $capture_dir build_inputs.json]
set capture_command [concat $python [list [file join $script_dir capture_vectrex_build_inputs.py] \
    --machine $image_kind --output $inputs_file]]
if {[string match {*C64_NTSC_MODE=1'b1*} $build_generics]} {
    lappend capture_command --c64-video-standard NTSC
}
if {$image_kind eq "C64"} {
    lappend capture_command --c64-timing-policy [dict get $c64_timing_policy policy]
}
if {$image_kind eq "GBC" && $psram_active} {lappend capture_command --gbc-psram}
if {$image_kind eq "GENESIS" && [string match {*GENESIS_PAL_MODE=1'b1*} $build_generics]} {
    lappend capture_command --genesis-pal
}
if {$image_kind eq "AMIGA" && [string match {*AMIGA_AGA_PAL=1'b1*} $build_generics]} {
    lappend capture_command --amiga-aga-pal
}
if {$image_kind eq "AMIGA" && [string match {*AMIGA_AP68040=1'b1*} $build_generics]} {
    lappend capture_command --amiga-ap68040
}
if {$atari_320xe} {
    lappend capture_command --atari-320xe
}
if {{ATARI_VCOUNT_COMPAT=1'b1} in $build_generics} {
    lappend capture_command --atari-vcount-compat
}
puts [exec {*}$capture_command]

reset_run synth_1
launch_runs synth_1 -jobs $jobs
wait_on_run synth_1
require_complete_run synth_1
if {$image_kind eq "AMIGA" && [string match {*AMIGA_AP68040=1'b1*} $build_generics]} {
    set synth_log [open [file join [get_property DIRECTORY [get_runs synth_1]] runme.log] r]
    set synth_text [read $synth_log]
    close $synth_log
    if {[regexp -line {\[Synth 8-(11241|605)\].*[/\\]ap68040[/\\]} $synth_text implicit]} {
        error "AP68040 elaborated an implicit net: $implicit"
    }
}
if {$image_kind eq "NES"} {
    open_run synth_1
    require_nes_save_ram synthesis
    close_design
} elseif {$image_kind eq "C64"} {
    open_run synth_1
    require_c64_local_ram synthesis
    close_design
} elseif {$atari_320xe} {
    open_run synth_1
    require_atari_320xe_ram synthesis
    close_design
}

reset_run impl_1
launch_runs impl_1 -to_step write_bitstream -jobs $jobs
wait_on_run impl_1
require_complete_run impl_1
open_run impl_1

if {$atari_320xe} {
    require_atari_320xe_ram implementation
}

if {$image_kind eq "C64"} {
    require_c64_local_ram implementation
    set native_clock [get_clocks -quiet -filter {NAME =~ *clk_out2*zynq_ps_bd_clk_wiz_c64*}]
    set cpu_clock [get_clocks -quiet -filter {NAME =~ *clk_out1*zynq_ps_bd_clk_wiz_c64*}]
    source [file join $script_dir report_c903.tcl]
    report_c903 $report_dir $cpu_clock $native_clock
    set c64_setup_paths [check_c64_turbo_timing implementation $cpu_clock $native_clock \
        [dict get $c64_timing_policy minimum_setup_ns] 1 0.200 \
        [dict get $c64_timing_policy minimum_exclusive]]
    c64_write_timing_policy [file join $report_dir c64_timing_policy.json] $c64_timing_policy $c64_setup_paths
    set c64_mmcm [get_cells -hierarchical -quiet -filter \
        {REF_NAME == MMCME2_ADV && NAME =~ *clk_wiz_c64*}]
    require_one_object "C64 related clock MMCM" $c64_mmcm
    if {[string match {*C64_NTSC_MODE=1'b1*} $build_generics]} {
        set c64_clock_plan {CLKFBOUT_MULT_F 24 DIVCLK_DIVIDE 5 CLKOUT0_DIVIDE_F 5.5 CLKOUT1_DIVIDE 22}
    } else {
        set c64_clock_plan {CLKFBOUT_MULT_F 38.25 DIVCLK_DIVIDE 7 CLKOUT0_DIVIDE_F 6.5 CLKOUT1_DIVIDE 26}
    }
    foreach {property expected} [concat $c64_clock_plan {CLKOUT0_PHASE 0 CLKOUT1_PHASE 0 CLKOUT0_DUTY_CYCLE 0.5 CLKOUT1_DUTY_CYCLE 0.5}] {
        if {abs([get_property $property $c64_mmcm] - $expected) > 0.000001} {
            error "C64 MMCM $property differs from the reviewed value $expected"
        }
    }
    puts "C64_MMCM_PLAN_PASS $c64_clock_plan"
}


# XDC files cannot contain Tcl control flow. Enforce every hierarchical timing
# query here, against the fully linked and implemented design, so hierarchy
# drift cannot silently remove a generated clock or asynchronous group.
require_one_object "audio BCLK divider source" [get_pins -hierarchical -quiet \
    -regexp {.*audio_test/audio_bclk_div_reg\[1\]/Q}]
require_one_object "DVI ODDR clock pin" [get_pins -hierarchical -quiet \
    -filter {NAME =~ *video_test/dvi_clk_oddr/C}]
set psram_oddr_pins [get_pins -hierarchical -quiet \
    -filter {NAME =~ */psram_clk_oddr_i/C}]
if {$psram_active} {
    require_one_object "PSRAM ODDR clock pin" $psram_oddr_pins
} elseif {[llength $psram_oddr_pins] != 0} {
    error "Inactive PSRAM build unexpectedly contains an ODDR clock pin"
}
foreach {description pattern} {
    "control root clock" {clk_fpga_0}
    "video root clock" {*clk_out1*zynq_ps_bd_clk_wiz_video*}
    "selected machine root clock" {*clk_out1*zynq_ps_bd_clk_wiz_c64*}
} {
    if {$description eq "selected machine root clock" && $image_kind eq "APPLE_IIGS"} {set pattern {*clk_out2*zynq_ps_bd_clk_wiz_c64*}}
    require_one_object $description [get_clocks -quiet -filter "NAME =~ $pattern"]
}
require_one_object "audio BCLK generated clock" [get_clocks -quiet audio_bclk]
require_one_object "forwarded audio BCLK" [get_clocks -quiet audio_bclk_out]
require_one_object "forwarded DVI clock" [get_clocks -quiet dvi_clk_out]
if {$image_kind eq "AMIGA"} {
    set amiga_clock [get_clocks -quiet -filter {NAME =~ *clk_out1*zynq_ps_bd_clk_wiz_c64*}]
    require_one_object "Amiga service clock" $amiga_clock
    set amiga_mmcm [get_cells -hierarchical -quiet -filter \
        {REF_NAME == MMCME2_ADV && NAME =~ *clk_wiz_c64*}]
    require_one_object "Amiga service MMCM" $amiga_mmcm
    if {[string match {*AMIGA_AP68040=1'b1*} $build_generics]} {
        lassign {56.75 10 30 28.375} amiga_m amiga_d amiga_o amiga_mhz
    } else {
        lassign {60.25 13 24.5 28.375160} amiga_m amiga_d amiga_o amiga_mhz
    }
    foreach {property expected} [list CLKFBOUT_MULT_F $amiga_m DIVCLK_DIVIDE $amiga_d CLKOUT0_DIVIDE_F $amiga_o \
                                     CLKOUT0_PHASE 0.0 CLKOUT0_DUTY_CYCLE 0.5] {
        if {abs([get_property $property $amiga_mmcm] - $expected) > 0.000001} {
            error "Amiga MMCM $property differs from the reviewed value $expected"
        }
    }
    set amiga_parent [get_clocks -quiet -of_objects [get_pins $amiga_mmcm/CLKIN1]]
    require_one_object "Amiga MMCM parent clock" $amiga_parent
    set amiga_parent_period [get_property PERIOD $amiga_parent]
    if {$amiga_parent ne "clk_fpga_2" || abs($amiga_parent_period - 1000.0 / 150.0) > 0.001} {
        error "Amiga MMCM requires the reviewed 150 MHz PS clock"
    }
    set amiga_period [get_property PERIOD $amiga_clock]
    set amiga_derived_period [expr {$amiga_parent_period * $amiga_d * $amiga_o / $amiga_m}]
    # Parent/generated clock periods have picosecond precision. Bound that
    # rounding separately from the exact MMCM divider properties above.
    if {abs($amiga_period - $amiga_derived_period) > 0.006 ||
        abs($amiga_period - 1000.0 / $amiga_mhz) > 0.007} {
        error "Amiga service clock differs from its reviewed MMCM ratio: $amiga_period ns"
    }
    puts "AMIGA_CLOCK_RATIO_PASS parent=$amiga_parent M=$amiga_m D=$amiga_d O_SERVICE=$amiga_o service_period=$amiga_period"
    set amiga_chip_clock [get_clocks -quiet amiga_chip]
    require_one_object "Amiga gated native clock" $amiga_chip_clock
    if {![get_property IS_GENERATED $amiga_chip_clock] ||
        ![get_property IS_USER_GENERATED $amiga_chip_clock] ||
        abs([get_property PERIOD $amiga_chip_clock] - $amiga_period) > 0.001} {
        error "Amiga native gate must retain its sibling service-clock period"
    }
    set amiga_gate [get_cells -hierarchical -quiet -regexp \
        {.*amiga_machine/machine_clock_gate$}]
    require_one_object "Amiga timeline clock gate" $amiga_gate
    set amiga_gate_ref [get_property REF_NAME $amiga_gate]
    if {$amiga_gate_ref ni {BUFGCE BUFGCTRL}} {
        error "Amiga timeline gate must retain its global clock primitive: $amiga_gate_ref"
    }
    if {$amiga_gate_ref eq "BUFGCE"} {
        if {[get_property CE_TYPE $amiga_gate] ne "SYNC" ||
            [get_property IS_I_INVERTED $amiga_gate] != 0 ||
            [get_property IS_CE_INVERTED $amiga_gate] != 0} {
            error "Amiga timeline BUFGCE must retain non-inverted SYNC behavior"
        }
        set amiga_gate_input [get_pins -quiet $amiga_gate/I]
    } else {
        foreach {pin expected_type} {I1 POWER CE1 GROUND S0 POWER S1 GROUND IGNORE0 GROUND IGNORE1 POWER} {
            set object [get_pins -quiet $amiga_gate/$pin]
            set nets [get_nets -of_objects $object]
            require_one_object "Amiga gate $pin pin" $object
            require_one_object "Amiga gate $pin constant net" $nets
            if {![get_property IS_TIED $object] || [get_property TYPE $nets] ne $expected_type} {
                error "Amiga mapped clock gate has unsafe $pin control"
            }
        }
        if {[get_property XILINX_LEGACY_PRIM $amiga_gate] ne "BUFGCE" ||
            [get_property CE_TYPE_CE0 $amiga_gate] ne "SYNC" ||
            ![get_property PRESELECT_I0 $amiga_gate] || [get_property PRESELECT_I1 $amiga_gate] ||
            [get_property INIT_OUT $amiga_gate] != 0} {
            error "Amiga mapped clock gate no longer retains BUFGCE behavior"
        }
        set amiga_gate_input [get_pins -quiet $amiga_gate/I0]
    }
    set amiga_gate_parent [get_clocks -quiet -of_objects $amiga_gate_input]
    set amiga_gate_output [get_clocks -quiet -of_objects [get_pins -quiet $amiga_gate/O]]
    if {$amiga_gate_parent ne $amiga_clock || $amiga_gate_output ne $amiga_chip_clock ||
        [get_property MASTER_CLOCK $amiga_chip_clock] ne $amiga_clock} {
        error "Amiga timeline gate must pass its service clock without a waveform change"
    }
    set amiga_ce_name [expr {$amiga_gate_ref eq "BUFGCTRL" ? "CE0" : "CE"}]
    set amiga_ce [get_pins -quiet $amiga_gate/$amiga_ce_name]
    require_one_object "Amiga timeline clock-enable pin" $amiga_ce
    set amiga_ce_paths [get_timing_paths -quiet -delay_type max -to $amiga_ce -max_paths 1]
    require_one_object "Amiga timeline clock-enable setup path" $amiga_ce_paths
    set amiga_ce_path [lindex $amiga_ce_paths 0]
    set amiga_ce_slack [get_property SLACK $amiga_ce_path]
    if {[get_property EXCEPTION $amiga_ce_path] ne "" ||
        ![string is double -strict $amiga_ce_slack] || $amiga_ce_slack <= 0.0} {
        error "Amiga clock-enable setup must retain positive, unexcepted timing: $amiga_ce_slack ns"
    }
    report_timing -delay_type max -to $amiga_ce -max_paths 10 \
        -file [file join $report_dir amiga_clock_enable_setup.rpt]
    puts "AMIGA_NATIVE_CLOCK_PASS period=[get_property PERIOD $amiga_chip_clock] gate=$amiga_gate_ref ce_slack=$amiga_ce_slack"
    if {[string match {*AMIGA_AP68040=1'b1*} $build_generics]} {
        foreach {property expected} {CLKOUT1_DIVIDE 15 CLKOUT1_PHASE 0.0 CLKOUT1_DUTY_CYCLE 0.5} {
            if {abs([get_property $property $amiga_mmcm] - $expected) > 0.000001} {
                error "AP68040 MMCM $property differs from $expected"
            }
        }
        set fast_root [get_clocks -quiet -filter {NAME =~ *clk_out2*zynq_ps_bd_clk_wiz_c64*}]
        require_one_object "AP68040 MMCM output" $fast_root
        set processor_gate [get_cells -quiet -hierarchical -regexp \
            {.*amiga_machine/ap_clock[.]processor_clock_gate$}]
        require_one_object "AP68040 clock gate" $processor_gate
        set processor_clock [get_clocks -quiet -of_objects [get_pins $processor_gate/O]]
        require_one_object "AP68040 gated clock" $processor_clock
        set fast_period [get_property PERIOD $processor_clock]
        if {abs(2.0*$fast_period - $amiga_period) > 0.003 || $processor_clock ne $fast_root} {
            error "AP68040 processor gate must pass the MMCM's phase-aligned 2x clock"
        }
        set processor_gate_ref [get_property REF_NAME $processor_gate]
        if {$processor_gate_ref eq "BUFGCE" && [get_property CE_TYPE $processor_gate] eq "SYNC"} {
            set processor_ce [get_pins $processor_gate/CE]
        } elseif {$processor_gate_ref eq "BUFGCTRL" &&
                  [get_property XILINX_LEGACY_PRIM $processor_gate] eq "BUFGCE" &&
                  [get_property CE_TYPE_CE0 $processor_gate] eq "SYNC"} {
            set processor_ce [get_pins $processor_gate/CE0]
        } else {
            error "AP68040 must use the synchronous global clock gate"
        }
        set processor_ce_path [get_timing_paths -quiet -delay_type max -to $processor_ce -max_paths 1]
        require_one_object "AP68040 gate enable timing" $processor_ce_path
        if {[get_property EXCEPTION $processor_ce_path] ne "" || [get_property SLACK $processor_ce_path] <= 0.0} {
            error "AP68040 gate enable requires positive, unexcepted setup timing"
        }
        set processor_registers [get_cells -quiet -hierarchical -filter \
            {IS_SEQUENTIAL && NAME =~ *ap040.bridge/cpu/*}]
        if {![llength $processor_registers]} {error "Missing AP68040 bus timing endpoints"}
        foreach {source dest direction} [list $processor_registers $amiga_chip_clock "CPU to chipset" \
            $amiga_chip_clock $processor_registers "chipset to CPU"] {
            set crossing [get_timing_paths -quiet -delay_type max -from $source -to $dest -max_paths 1]
            require_one_object "AP68040 related-clock crossing $direction" $crossing
            if {[get_property EXCEPTION $crossing] ne "" || [get_property SLACK $crossing] <= 0.0} {
                error "AP68040 bus crossing $direction requires positive, unexcepted timing"
            }
        }
        puts "AP68040_PROCESSOR_CLOCK_PASS period=$fast_period enable_slack=[get_property SLACK $processor_ce_path]"
    }
}
if {$image_kind in {ZX_SPECTRUM ATARI_XT}} {
    lassign [dict get {ZX_SPECTRUM {56.0 28 5 15} ATARI_XT {100.0 20 3 10}} $image_kind] native_mhz native_m native_d native_o
    set native_clock [get_clocks -quiet -filter {NAME =~ *clk_out1*zynq_ps_bd_clk_wiz_c64*}]
    require_one_object "$image_kind machine clock" $native_clock
    set native_mmcm [get_cells -hierarchical -quiet -filter \
        {REF_NAME == MMCME2_ADV && NAME =~ *clk_wiz_c64*}]
    require_one_object "$image_kind machine MMCM" $native_mmcm
    foreach {property expected} [list CLKFBOUT_MULT_F $native_m DIVCLK_DIVIDE $native_d CLKOUT0_DIVIDE_F $native_o \
                                    CLKOUT0_PHASE 0.0 CLKOUT0_DUTY_CYCLE 0.5] {
        if {abs([get_property $property $native_mmcm] - $expected) > 0.000001} {
            error "$image_kind MMCM $property differs from the reviewed value $expected"
        }
    }
    set native_parent [get_clocks -quiet -of_objects [get_pins $native_mmcm/CLKIN1]]
    require_one_object "$image_kind MMCM parent clock" $native_parent
    set native_parent_period [get_property PERIOD $native_parent]
    set native_period [get_property PERIOD $native_clock]
    # Vivado quantizes both periods at 1 ps. Scale the parent error by
    # the exact MMCM ratio before comparing the child to nominal frequency.
    set native_ratio [expr {double($native_d) * $native_o / $native_m}]
    set period_tick 0.001
    set nominal_tolerance [expr {$period_tick * (1.0 + $native_ratio)}]
    if {$native_parent ne "clk_fpga_2" || abs($native_parent_period - 1000.0 / 150.0) > $period_tick ||
        ![get_property IS_GENERATED $native_clock] ||
        [get_property MASTER_CLOCK $native_clock] ne $native_parent ||
        abs($native_period - $native_parent_period * $native_ratio) > $period_tick ||
        abs($native_period - 1000.0 / $native_mhz) > $nominal_tolerance} {
        error "$image_kind machine clock does not match its reviewed ratio: parent=$native_parent $native_parent_period ns, child=$native_period ns"
    }
    set native_registers [get_pins -hierarchical -quiet \
        -filter {NAME =~ *g_fixed_raster_machine*machine_adapter*/C}]
    if {[llength $native_registers] == 0 ||
        [get_clocks -quiet -of_objects $native_registers] ne $native_clock} {
        error "$image_kind machine state must use the single reviewed root clock"
    }
    puts "${image_kind}_CLOCK_RATIO_PASS parent=$native_parent parent_period=$native_parent_period M=$native_m D=$native_d O=$native_o period=$native_period"
}
if {$image_kind eq "NES"} {
    require_nes_save_ram implementation
    set nes_clock [get_clocks -quiet -filter {NAME =~ *clk_out1*zynq_ps_bd_clk_wiz_c64*}]
    require_one_object "NES service clock" $nes_clock
    set nes_period [get_property PERIOD $nes_clock]
    set nes_mmcm [get_cells -hierarchical -quiet -filter \
        {REF_NAME == MMCME2_ADV && NAME =~ *clk_wiz_c64*}]
    require_one_object "NES service MMCM" $nes_mmcm
    foreach {property expected} {CLKFBOUT_MULT_F 31.5 DIVCLK_DIVIDE 5 CLKOUT0_DIVIDE_F 22} {
        if {abs([get_property $property $nes_mmcm] - $expected) > 0.000001} {
            error "NES MMCM $property differs from the reviewed value $expected"
        }
    }
    set nes_parent [get_clocks -quiet -of_objects [get_pins $nes_mmcm/CLKIN1]]
    require_one_object "NES MMCM parent clock" $nes_parent
    set nes_parent_period [get_property PERIOD $nes_parent]
    if {$nes_parent ne "clk_fpga_2" || abs($nes_parent_period - 1000.0 / 150.0) > 0.001} {
        error "NES MMCM requires the reviewed 150 MHz PS clock: $nes_parent $nes_parent_period ns"
    }
    # PS7 and generated clocks use picosecond precision. Bound that rounding
    # independently from the exact physical MMCM ratio; never relax timing.
    set nes_ratio [expr {5.0 * 22.0 / 31.5}]
    set nes_derived_period [expr {$nes_parent_period * $nes_ratio}]
    set nes_nominal_tolerance [expr {0.001 * (1.0 + $nes_ratio)}]
    if {abs($nes_period - $nes_derived_period) > 0.001 ||
        abs($nes_period - 1000.0 / 42.954544) > $nes_nominal_tolerance} {
        error "NES service clock differs from its reviewed MMCM ratio: $nes_period ns"
    }
    puts "NES_CLOCK_RATIO_PASS parent=$nes_parent parent_period=$nes_parent_period M=31.5 D=5 O=22 derived_period=$nes_derived_period actual_period=$nes_period"
    set nes_register_pins [get_pins -hierarchical -quiet \
        -filter {NAME =~ *g_nes_machine*machine_adapter*/C}]
    if {[llength $nes_register_pins] == 0} {error "NES adapter has no clocked registers"}
    set nes_register_clocks [get_clocks -quiet -of_objects $nes_register_pins]
    if {$nes_register_clocks ne $nes_clock} {
        error "NES machine state must retain its single root clock and clock-enable stalls: $nes_register_clocks"
    }
    puts "NES_CLOCK_PASS root=$nes_clock period=$nes_period registers=[llength $nes_register_pins]"
}
if {$image_kind eq "APPLE_IIGS"} {
    # Both clocks originate at the reviewed MMCM. CLK28 has no sequential
    # consumers. The adapter's dedicated BUFG connects directly to CLKOUT0.
    set iigs_mmcm [get_cells -hierarchical -quiet -filter {NAME =~ *clk_wiz_c64* && REF_NAME == MMCME2_ADV}]
    require_one_object "IIgs shared MMCM" $iigs_mmcm
    foreach {property expected} {DIVCLK_DIVIDE 5 CLKFBOUT_MULT_F 36.75 CLKOUT0_DIVIDE_F 38.5 CLKOUT1_DIVIDE 11 CLKOUT0_PHASE 0.0 CLKOUT1_PHASE 0.0} {
        if {abs([get_property $property $iigs_mmcm]-$expected)>0.00001} {error "IIgs MMCM $property must equal $expected"}
    }
    set iigs_feedback [get_nets -quiet -segments -of_objects [get_pins $iigs_mmcm/CLKFBOUT]]
    if {![llength $iigs_feedback] || [lsort $iigs_feedback] ne
        [lsort [get_nets -quiet -segments -of_objects [get_pins $iigs_mmcm/CLKFBIN]]]} {
        error "IIgs MMCM feedback must remain directly connected inside the wizard"
    }
    set iigs_clk28_gate [get_cells -hierarchical -quiet -regexp {.*g_apple_iigs_machine[/.]machine_adapter/clk28_buffer_i$}]
    require_one_object "IIgs reserved CLK28 BUFG" $iigs_clk28_gate
    if {[get_property REF_NAME $iigs_clk28_gate] ne "BUFG"} {error "IIgs reserved CLK28 requires a dedicated BUFG"}
    set iigs_clk28_pin [get_pins $iigs_mmcm/CLKOUT0]
    set iigs_clk28_source_net [get_nets -quiet -segments -of_objects $iigs_clk28_pin]
    set iigs_clk28_input_net [get_nets -quiet -segments -of_objects [get_pins $iigs_clk28_gate/I]]
    if {[llength $iigs_clk28_source_net]==0 || [lsort $iigs_clk28_source_net] ne [lsort $iigs_clk28_input_net]} {
        error "IIgs reserved CLK28 no longer comes directly from MMCM CLKOUT0"
    }
    # A reserved BUFG output with no routed net has no propagated clock
    # object in Vivado. Verify the actual generated companion at the MMCM
    # source and its only sink, then check any connected BUFG output.
    set iigs_clk28_input [get_pins $iigs_clk28_gate/I]
    set iigs_clk28_output [get_pins $iigs_clk28_gate/O]
    set iigs_clk28 [get_clocks -quiet -of_objects $iigs_clk28_pin]
    require_one_object "IIgs MMCM companion generated clock" $iigs_clk28
    set iigs_clk28_driver [get_pins -quiet -leaf -of_objects $iigs_clk28_source_net -filter {DIRECTION == OUT}]
    set iigs_clk28_load [get_pins -quiet -leaf -of_objects $iigs_clk28_source_net -filter {DIRECTION == IN}]
    set iigs_clk28_master_pin [get_pins $iigs_mmcm/CLKIN1]
    set iigs_clk28_master [get_clocks -quiet -of_objects $iigs_clk28_master_pin]
    require_one_object "IIgs CLK28 MMCM input master" $iigs_clk28_master
    if {$iigs_clk28_driver ne $iigs_clk28_pin || $iigs_clk28_load ne $iigs_clk28_input ||
        [get_clocks -quiet -of_objects $iigs_clk28_input] ne $iigs_clk28 ||
        ![get_property IS_GENERATED $iigs_clk28] ||
        [get_property SOURCE_PINS $iigs_clk28] ne $iigs_clk28_pin ||
        [get_property SOURCE $iigs_clk28] ne $iigs_clk28_master_pin ||
        [get_property MASTER_CLOCK $iigs_clk28] ne $iigs_clk28_master ||
        abs([get_property PERIOD $iigs_clk28]-1000.0/28.636364)>0.005} {
        error "IIgs reserved CLK28 must originate at the 28.636364 MHz companion output and drive its own BUFG"
    }
    set iigs_clk28_output_nets [get_nets -quiet -segments -of_objects $iigs_clk28_output]
    set iigs_clk28_output_clock [get_clocks -quiet -of_objects $iigs_clk28_output]
    if {[llength $iigs_clk28_output_nets]} {
        if {$iigs_clk28_output_clock ne $iigs_clk28} {
            error "IIgs connected CLK28 BUFG output lost its generated clock"
        }
    } elseif {[llength $iigs_clk28_output_clock] ||
              [llength [all_fanout -quiet -flat -only_cells -from $iigs_clk28_output]]} {
        error "IIgs reserved CLK28 output has consumers or a clock despite its missing net"
    }
    puts "APPLE_IIGS_CLOCK_PASS name=clk28 clock=$iigs_clk28 period=[get_property PERIOD $iigs_clk28] output_nets=[llength $iigs_clk28_output_nets]"
# Ignored strict candidate: source/gate/waveform identity, no timing exceptions.
set iigs_gate [get_cells -hierarchical -quiet -regexp \
    {.*g_apple_iigs_machine[/.]machine_adapter/clk14_buffer_i$}]
require_one_object "IIgs native SYNC gate" $iigs_gate
set iigs_gate_ref [get_property REF_NAME $iigs_gate]
if {$iigs_gate_ref eq "BUFGCE"} {
    set iigs_gate_input [get_pins $iigs_gate/I]
    set iigs_gate_ce [get_pins $iigs_gate/CE]
    if {[get_property CE_TYPE $iigs_gate] ne "SYNC" ||
        [get_property IS_I_INVERTED $iigs_gate] != 0 ||
        [get_property IS_CE_INVERTED $iigs_gate] != 0} {
        error "IIgs BUFGCE must retain non-inverted SYNC behavior"
    }
} elseif {$iigs_gate_ref eq "BUFGCTRL"} {
    foreach {pin expected_type} {I1 POWER CE1 GROUND S0 POWER S1 GROUND IGNORE0 GROUND IGNORE1 POWER} {
        set object [get_pins $iigs_gate/$pin]
        set nets [get_nets -of_objects $object]
        require_one_object "IIgs gate $pin pin" $object
        require_one_object "IIgs gate $pin constant net" $nets
        if {![get_property IS_TIED $object] || [get_property TYPE $nets] ne $expected_type} {
            error "IIgs mapped clock gate has unsafe $pin control: expected $expected_type"
        }
    }
    if {[get_property XILINX_LEGACY_PRIM $iigs_gate] ne "BUFGCE" ||
        [get_property CE_TYPE_CE0 $iigs_gate] ne "SYNC" ||
        ![get_property PRESELECT_I0 $iigs_gate] || [get_property PRESELECT_I1 $iigs_gate] ||
        [get_property INIT_OUT $iigs_gate] != 0} {
        error "IIgs BUFGCTRL does not retain the reviewed BUFGCE behavior"
    }
    set iigs_gate_input [get_pins $iigs_gate/I0]
    set iigs_gate_ce [get_pins $iigs_gate/CE0]
} else {error "Unsupported IIgs native clock gate: $iigs_gate_ref"}
set iigs_gate_output [get_pins $iigs_gate/O]
require_one_object "IIgs native gate input" $iigs_gate_input
require_one_object "IIgs native gate enable" $iigs_gate_ce
require_one_object "IIgs native gate output" $iigs_gate_output
if {[get_property IS_INVERTED $iigs_gate_input] != 0 || [get_property IS_INVERTED $iigs_gate_ce] != 0} {
    error "IIgs native gate input/CE polarity changed"
}
set iigs_gate_parent [get_clocks -quiet -of_objects $iigs_gate_input]
require_one_object "IIgs native gate parent" $iigs_gate_parent
if {$iigs_gate_parent ne [get_clocks -quiet -of_objects [get_pins $iigs_mmcm/CLKOUT1]]} {
    error "IIgs native divider and CPU must use the MMCM CLKOUT1 primary"
}
set iigs_native_clock [get_clocks -quiet apple_iigs_clk14]
require_one_object "IIgs native pulse clock" $iigs_native_clock
set iigs_primary_period [get_property PERIOD $iigs_gate_parent]
set iigs_native_waveform [get_property WAVEFORM $iigs_native_clock]
if {abs($iigs_primary_period - 1000.0/100.227273) > 0.005} {
    error "IIgs primary frequency does not match the 100.227273 MHz implementation"
}
if {![get_property IS_GENERATED $iigs_native_clock] ||
    ![get_property IS_USER_GENERATED $iigs_native_clock] ||
    [get_property IS_INVERTED $iigs_native_clock] ||
    [get_property SOURCE $iigs_native_clock] ne $iigs_gate_input ||
    [get_property SOURCE_PINS $iigs_native_clock] ne $iigs_gate_output ||
    [get_property MASTER_CLOCK $iigs_native_clock] ne $iigs_gate_parent ||
    [get_property EDGES $iigs_native_clock] ne "1 2 15" ||
    abs([get_property PERIOD $iigs_native_clock]-7.0*$iigs_primary_period)>0.004 ||
    [llength $iigs_native_waveform]!=2 ||
    abs([lindex $iigs_native_waveform 0])>0.001 ||
    abs([lindex $iigs_native_waveform 1]-0.5*$iigs_primary_period)>0.003} {
    error "IIgs native clock must retain exact source I0/I, destination O and edges {1 2 15}"
}
puts "APPLE_IIGS_NATIVE_GATE_IDENTITY_PASS primitive=$iigs_gate_ref source=$iigs_gate_input output=$iigs_gate_output edges=[get_property EDGES $iigs_native_clock] waveform=$iigs_native_waveform"

    set primary [get_clocks -quiet -filter {NAME =~ *clk_out2*zynq_ps_bd_clk_wiz_c64*}]
    require_one_object "IIgs primary clock for accelerated CPU" $primary
    set cpu_registers [get_cells -hierarchical -quiet -regexp \
        {.*g_apple_iigs_machine[/.]machine_adapter/machine_i/cpu/(A|a_store|X|x_store|Y|y_store|P|p_store|D|SP|T|PBR|DBR|PC|IR|STATE)_reg(\[[0-9]+\])?(_rep[^/]*)?$}]
    if {[llength $cpu_registers] < 120} {error "IIgs accelerated CPU register census changed"}
    # Deferred arithmetic keeps the architectural value in the *_store
    # registers and forwards its pending result from these writeback registers.
    set cpu_writeback [get_cells -hierarchical -quiet -regexp \
        {.*g_apple_iigs_machine[/.]machine_adapter/machine_i/cpu/wb_[a-z_]+_reg(\[[0-9]+\])?(_rep[^/]*)?$}]
    foreach cell [concat $cpu_registers $cpu_writeback] {
        set pin [get_pins -quiet -of_objects $cell -filter {REF_PIN_NAME == C}]
        require_one_object "IIgs architectural CPU clock pin" $pin
        set clock [get_clocks -quiet -of_objects $pin]
        if {[llength $clock] != 1 || $clock ne $primary} {
            error "IIgs CPU architectural state is not on the primary clock: $cell ($clock)"
        }
    }
    set cpu_endpoints [get_pins -quiet -of_objects $cpu_registers -filter {REF_PIN_NAME == D}]
    set cpu_path [get_timing_paths -quiet -from $primary -to $cpu_endpoints -delay_type max -max_paths 1]
    require_one_object "IIgs single-cycle CPU path" $cpu_path
    if {abs([get_property REQUIREMENT $cpu_path]-[get_property PERIOD $primary])>0.004} {
        error "IIgs accelerated CPU must retain ordinary single-cycle primary timing"
    }
    set data_ram [get_cells -hierarchical -quiet -regexp \
        {.*g_apple_iigs_machine[/.]machine_adapter/cache_i/data_reg_[0-9]+$}]
    if {[llength $data_ram] < 1 || [llength $data_ram] > 8} {
        error "IIgs 32 KiB cache data RAM census changed: [llength $data_ram]"
    }
    foreach cell $data_ram {
        if {[get_property REF_NAME $cell] ni {RAMB36E1 RAMB18E1}} {
            error "IIgs cache data is no longer block RAM: $cell"
        }
    }
    puts "APPLE_IIGS_ACCEL_CLOCK_PASS cpu_registers=[llength $cpu_registers] writeback=[llength $cpu_writeback] data_ram=[llength $data_ram] period=[get_property PERIOD $primary]"
    source [file join $script_dir check_apple_iigs_phase_constraints.tcl]
}
if {$image_kind eq "GENESIS"} {
    set chip_gate [get_cells -hierarchical -quiet -regexp \
        {.*g_genesis_machine[/.]machine_adapter/chip_clock_i$}]
    require_one_object "Genesis glitch-free chip clock buffer" $chip_gate
    set chip_ref [get_property REF_NAME $chip_gate]
    if {$chip_ref eq "BUFGCE"} {
        set chip_input_pin [get_pins $chip_gate/I]
    } elseif {$chip_ref eq "BUFGCTRL"} {
        # A mapped BUFGCE uses input zero and retains hardware CE qualification.
        # Reject mux/bypass variants instead of treating every BUFGCTRL as a gate.
        foreach {pin expected_type} {I1 POWER CE1 GROUND S0 POWER S1 GROUND IGNORE0 GROUND IGNORE1 POWER} {
            set object [get_pins $chip_gate/$pin]
            set nets [get_nets -of_objects $object]
            require_one_object "Genesis gate $pin pin" $object
            require_one_object "Genesis gate $pin constant net" $nets
            if {![get_property IS_TIED $object] || [get_property TYPE $nets] ne $expected_type} {
                error "Genesis mapped clock gate has unsafe $pin control: expected $expected_type"
            }
        }
        if {[get_property XILINX_LEGACY_PRIM $chip_gate] ne "BUFGCE" ||
            [get_property CE_TYPE_CE0 $chip_gate] ne "SYNC" ||
            ![get_property PRESELECT_I0 $chip_gate] || [get_property PRESELECT_I1 $chip_gate] ||
            [get_property INIT_OUT $chip_gate] != 0} {
            error "Genesis BUFGCTRL does not retain the reviewed BUFGCE behavior"
        }
        set chip_input_pin [get_pins $chip_gate/I0]
    } else {
        error "Unsupported Genesis clock-gate primitive: $chip_ref"
    }
    set chip_input_clocks [get_clocks -of_objects $chip_input_pin]
    set chip_output_clocks [get_clocks -of_objects [get_pins $chip_gate/O]]
    require_one_object "Genesis chip parent clock" $chip_input_clocks
    require_one_object "Genesis chip gated clock" $chip_output_clocks
    if {$chip_input_clocks ne $chip_output_clocks} {error "Genesis clock gate changes the parent clock"}
    set audio_source [get_pins -hierarchical -quiet -regexp \
        {.*g_genesis_machine[/.]machine_adapter/machine_i/audio_divider_reg/C$}]
    set audio_output [get_pins -hierarchical -quiet -regexp \
        {.*g_genesis_machine[/.]machine_adapter/machine_i/audio_divider_reg/Q$}]
    require_one_object "Genesis audio divider source" $audio_source
    require_one_object "Genesis audio divider output" $audio_output
    set genesis_audio_clock [get_clocks -quiet genesis_audio_clk]
    require_one_object "Genesis related audio clock" $genesis_audio_clock
    # PERIOD properties are rounded to 1 ps. Verify the exact divider and pins,
    # then allow at most 1.5 ps for rounding two parent periods and one output.
    if {[get_clocks -of_objects $audio_source] ne $chip_input_clocks ||
        [get_clocks -of_objects $audio_output] ne $genesis_audio_clock ||
        ![get_property IS_GENERATED $genesis_audio_clock] ||
        ![get_property IS_USER_GENERATED $genesis_audio_clock] ||
        [get_property IS_INVERTED $genesis_audio_clock] ||
        [get_property DIVIDE_BY $genesis_audio_clock] ne "2" ||
        [get_property SOURCE $genesis_audio_clock] ne $audio_source ||
        [get_property SOURCE_PINS $genesis_audio_clock] ne $audio_output ||
        [get_property MASTER_CLOCK $genesis_audio_clock] ne $chip_input_clocks ||
        abs([get_property PERIOD $genesis_audio_clock] - 2.0 * [get_property PERIOD $chip_input_clocks]) > 0.0015} {
        error "Genesis audio clock must be related to and exactly half the chip parent frequency"
    }
    puts "GENESIS_CLOCK_GATE_PASS primitive=$chip_ref parent=$chip_input_clocks audio=$genesis_audio_clock period=[get_property PERIOD $genesis_audio_clock]"

}
set psram_forwarded_clocks [get_clocks -quiet psram_clk_out]
if {$psram_active} {
    require_one_object "forwarded PSRAM clock" $psram_forwarded_clocks
    require_packed_iob_registers "PSRAM A data" \
        {.*psram_a_o_reg\[[0-3]\]$} 4
    require_packed_iob_registers "PSRAM B data" \
        {.*psram_b_o_reg\[[0-3]\]$} 4
    require_packed_iob_registers "PSRAM chip-enable" \
        {.*psram_ce_n_reg$} 1
    # Each logical tri-state bit controls one pin in both four-bit PSRAM
    # banks. Synthesis must replicate all four registers into both IOBs.
    require_packed_iob_registers "PSRAM tri-state" \
        {.*psram_t_reg\[[0-3]\](_rep)?$} 8
} elseif {[llength $psram_forwarded_clocks] != 0} {
    error "Inactive PSRAM build unexpectedly contains a forwarded clock"
}

set lut_cells [get_cells -hierarchical -quiet -filter {REF_NAME =~ LUT*}]
set lut_outputs [get_pins -quiet -of_objects $lut_cells \
    -filter {DIRECTION == OUT}]
set lut_nets [get_nets -quiet -of_objects $lut_outputs]
set fabric_clock_sinks [get_pins -quiet -leaf -of_objects $lut_nets \
    -filter {IS_CLOCK == 1 && DIRECTION == IN}]
if {[llength $fabric_clock_sinks] != 0} {
    error "Fabric LUTs drive clock pins: $fabric_clock_sinks"
}

report_timing_summary -delay_type min_max -max_paths 100 -check_timing_verbose \
    -report_unconstrained \
    -file [file join $report_dir timing_summary.rpt]
report_clock_interaction -file [file join $report_dir clock_interaction.rpt]
set cdc_report [file join $report_dir cdc.rpt]
report_cdc -details -file $cdc_report
set cdc_stream [open $cdc_report r]
set cdc_text [read $cdc_stream]
close $cdc_stream

# report_cdc classifies each external PSRAM pin-to-IDDR path as CDC-13 even
# though the capture phase and IDELAY tap are selected dynamically and the
# external input path is explicitly false-pathed. Waive only those eight exact
# report rows. Every internal or otherwise unexpected Critical row remains a
# build failure, and the summary/detail counts must agree.
set cdc_summary_critical 0
set cdc_detail_critical 0
set cdc_psram_waived 0
set cdc_unexpected_critical {}
foreach cdc_line [split $cdc_text "\n"] {
    if {[regexp {^CDC-[0-9]+[ \t]+Critical[ \t]+([0-9]+)} \
            $cdc_line -> critical_count]} {
        incr cdc_summary_critical $critical_count
    }
    if {![regexp {^[ \t]*[0-9]+[ \t]+CDC-[0-9]+[ \t]+Critical[ \t]+} \
            $cdc_line]} {
        continue
    }
    incr cdc_detail_critical
    if {$psram_active && $image_kind ne "VECTREX" && [regexp \
            {CDC-13[ \t]+Critical.*False Path[ \t]+psram_[ab]_io\[[0-3]\][ \t]+.*u_[ab]_iddr/D[ \t]*$} \
            $cdc_line]} {
        incr cdc_psram_waived
    } else {
        lappend cdc_unexpected_critical [string trim $cdc_line]
    }
}
if {$cdc_summary_critical != $cdc_detail_critical} {
    error "CDC report summary/detail mismatch: summary=$cdc_summary_critical detail=$cdc_detail_critical"
}
set expected_psram_waivers [expr {$psram_active && $image_kind ne "VECTREX" ? 8 : 0}]
if {$cdc_psram_waived != $expected_psram_waivers} {
    error "Expected $expected_psram_waivers external PSRAM CDC waivers; found $cdc_psram_waived"
}
if {[llength $cdc_unexpected_critical] != 0} {
    error "CDC gate found unexpected critical crossings: $cdc_unexpected_critical"
}
if {$image_kind eq "VECTREX"} {
    if {[get_property DRIVE [get_ports psram_clk]] != 12 ||
        [get_property SLEW [get_ports psram_clk]] ne "FAST"} {
        error "Vectrex PSRAM clock requires the captured DRIVE12/FAST setting"
    }
    set capture_clock [get_clocks -quiet -filter {NAME =~ *clk_out2*zynq_ps_bd_clk_wiz_c64*}]
    set transmit_clock [get_clocks -quiet -filter {NAME =~ *clk_out1*zynq_ps_bd_clk_wiz_c64*}]
    require_one_object "Vectrex PSRAM capture clock" $capture_clock
    set capture_period [get_property PERIOD $capture_clock]
    set transmit_period [get_property PERIOD $transmit_clock]
    set capture_rise [lindex [get_property WAVEFORM $capture_clock] 0]
    if {abs($capture_period - $transmit_period) > 0.001 ||
        abs($capture_rise - $capture_period * 279.0 / 360.0) > 0.05} {
        error "Vectrex PSRAM capture clock must match the 279-degree machine clock phase"
    }
    require_packed_iob_registers "Vectrex PSRAM input" \
        {.*psram_i/sample_[ab]_reg\[[0-3]\]$} 8 "ILOGIC_*"
    # Unlike the tunable C64/GBC PHY, this fixed capture path is statically
    # timed. Every physical input must have both setup and hold paths; a
    # forgotten input delay or an overriding false path is a build failure.
    set vectrex_data_ports [get_ports {psram_a_io[*] psram_b_io[*]}]
    if {[llength $vectrex_data_ports] != 8} {
        error "Vectrex PSRAM timing requires all eight data pins"
    }
    report_timing -from $vectrex_data_ports \
        -delay_type max -max_paths 16 -nworst 1 \
        -file [file join $report_dir psram_input_setup.rpt]
    report_timing -from $vectrex_data_ports \
        -delay_type min -max_paths 16 -nworst 1 \
        -file [file join $report_dir psram_input_hold.rpt]
    foreach data_pin $vectrex_data_ports {
        foreach delay_type {max min} {
            set input_path [get_timing_paths -quiet -from $data_pin \
                -delay_type $delay_type -max_paths 1]
            require_one_object "Vectrex PSRAM $delay_type input path for $data_pin" $input_path
            if {[get_property SLACK $input_path] < 0} {
                error "Vectrex PSRAM $delay_type input timing failed for $data_pin"
            }
        }
    }
}
# Use the build metadata captured before open_run restores the checkpoint.
# XDC Tcl variables and non-RTL fileset generics are not checkpoint state.
set ::multitini_signoff_generics $build_generics
source [file join $script_dir check_video_bus_constraints.tcl]
report_bus_skew -warn_on_violation -file [file join $report_dir bus_skew.rpt]
set bus_skew_text [report_bus_skew -return_string]
if {[regexp -nocase {VIOLATED} $bus_skew_text]} {
    error "Bus-skew timing failed; see bus_skew.rpt"
}
report_drc -file [file join $report_dir drc.rpt]
report_methodology -file [file join $report_dir methodology.rpt]
if {$image_kind eq "C64"} {
    set methodology [report_methodology -return_string]
    if {[regexp {TIMING-1([^0-9]|$)[^\n]*Critical Warning} $methodology]} {
        error "C64 clock redefinition or invalid generated clock; see methodology.rpt"
    }
    set pulse_width [report_pulse_width -return_string]
    set pulse_file [open [file join $report_dir pulse_width.rpt] w]
    puts -nonewline $pulse_file $pulse_width
    close $pulse_file
    if {[regexp -nocase {VIOLATED} $pulse_width]} {
        error "C64 pulse-width timing failed; see pulse_width.rpt"
    }
}
report_route_status -file [file join $report_dir route_status.rpt]
report_utilization -hierarchical -file [file join $report_dir utilization.rpt]
report_power -file [file join $report_dir power.rpt]
report_clocks -file [file join $report_dir clocks.rpt]
report_exceptions -coverage -file [file join $report_dir exceptions.rpt]
check_timing -verbose -file [file join $report_dir check_timing.rpt]

# Make the checks that define missing timing coverage machine-fatal. Their
# report strings contain only violation counts for the selected categories.
set coverage_checks [check_timing -verbose -return_string -override_defaults \
    {no_clock no_input_delay no_output_delay partial_input_delay \
     partial_output_delay unconstrained_internal_endpoints}]
set coverage_stream [open [file join $report_dir timing_coverage_gate.rpt] w]
puts -nonewline $coverage_stream $coverage_checks
close $coverage_stream
set ethernet_checked false
if {$image_kind eq "C64"} {
    source [file join $script_dir check_w5100s_constraints.tcl]
    set ethernet_timing [check_w5100s_constraints]
    set ethernet_checked [dict get $ethernet_timing present]
    if {!$ethernet_checked} {error "C64 W5100S bridge is absent from the routed design"}
    set ethernet_stream [open [file join $report_dir w5100s_timing.rpt] w]
    puts $ethernet_stream $ethernet_timing
    close $ethernet_stream
}
source [file join $script_dir check_timing_coverage.tcl]
check_multitini_timing_coverage $coverage_checks $ethernet_checked

foreach delay_type {max min} {
    set path [get_timing_paths -quiet -delay_type $delay_type -max_paths 1]
    if {[llength $path] != 1} {
        error "No $delay_type timing path was available for signoff"
    }
    set slack [get_property SLACK $path]
    puts "Worst $delay_type slack: $slack ns"
    if {![string is double -strict $slack] || ![expr {abs($slack) < Inf}] || $slack < 0.0} {
        error "Negative $delay_type slack: $slack ns"
    }
    if {$image_kind eq "AMIGA" && $delay_type eq "max" && $slack <= 0.010} {
        error "Amiga final setup slack must exceed +0.010 ns: $slack ns"
    }
    if {$image_kind eq "APPLE_IIGS" && $delay_type eq "max" && $slack < 0.050} {
        error "IIgs final setup slack must be at least +0.050 ns: $slack ns"
    }
    # The C713-only authorization applies to final global setup as well as
    # the three C64 clock-path groups. Hold and all other policies are unchanged.
    if {$image_kind eq "C64" && $delay_type eq "max" &&
        [dict get $c64_timing_policy policy] eq "dev3-over-0.010" &&
        $slack <= [dict get $c64_timing_policy minimum_setup_ns]} {
        error "Final setup slack $slack ns must exceed +0.010 ns for C713"
    }
}

puts [exec {*}$python [file join $script_dir capture_vectrex_build_inputs.py] --verify --output $inputs_file]
file copy -force $inputs_file [file join $report_dir build_inputs.json]
file copy -force [file join $capture_dir build_inputs.sources.tar.gz] [file join $report_dir build_inputs.sources.tar.gz]
write_checkpoint -force [file join $build_dir multitini_one_impl.dcp]
write_hw_platform -fixed -include_bit -force -file $xsa_file

# The root firmware packager accepts only a supervisor-only bitstream. Machine
# builds use make_core_package.py and remain dynamically loadable SD payloads.
set bitstream_file [file join $build_dir multitini_one.runs impl_1 \
    multitini_one_top.bit]
if {![file isfile $bitstream_file]} {
    error "Implemented bitstream is absent: $bitstream_file"
}
set image_kind_stream [open "${bitstream_file}.kind" w]
puts $image_kind_stream $image_kind
close $image_kind_stream

set manifest [open [file join $report_dir build_manifest.txt] w]
puts $manifest "utc=[clock format [clock seconds] -gmt 1 -format {%Y-%m-%dT%H:%M:%SZ}]"
puts $manifest "vivado=[version -short]"
puts $manifest "part=[get_property PART [current_project]]"
puts $manifest "top=[get_property TOP [get_filesets sources_1]]"
puts $manifest "generic=$build_generics"
puts $manifest "image_kind=$image_kind"
puts $manifest "max_threads=[get_param general.maxThreads]"
puts $manifest "jobs=$jobs"
puts $manifest "inputs=build_inputs.json"
puts $manifest "sources=build_inputs.sources.tar.gz"
if {$image_kind eq "C64"} {
    foreach key {policy minimum_setup_ns minimum_exclusive duty_user_minimum_ns} {
        puts $manifest "c64_timing_$key=[dict get $c64_timing_policy $key]"
    }
}
foreach run_name {synth_1 impl_1} {
    set run [get_runs $run_name]
    foreach property [lsort [list_property $run]] {
        if {[string match {STEPS.*} $property] || $property in {STRATEGY AUTO_INCREMENTAL_CHECKPOINT INCREMENTAL_CHECKPOINT WRITE_INCREMENTAL_SYNTH_CHECKPOINT}} {
            puts $manifest "$run_name.$property=[get_property $property $run]"
        }
    }
}
if {![catch {exec git -C $repo_root rev-parse HEAD} commit]} {
    puts $manifest "commit=[string trim $commit]"
}
if {![catch {exec git -C $repo_root status --porcelain} dirty]} {
    puts $manifest "dirty=[expr {[string trim $dirty] ne ""}]"
}
close $manifest

puts "Timing gates passed and XSA exported: $xsa_file"
