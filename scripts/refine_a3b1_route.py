#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Reclose a selected routed build and replay that image's complete signoff."""
import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess

import package_cpu1_video_test as p


def once(text, old, new):
    p.require(text.count(old) == 1, "Cannot identify one build step: " + old)
    return text.replace(old, new)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("project", type=Path)
    parser.add_argument("--vivado", type=Path, required=True)
    parser.add_argument("--strategy", choices=("genesis-pc", "physical", "clock-margin", "local-route",
                                               "gs919-margin", "candidate"), required=True)
    parser.add_argument("--candidate", type=Path, help="Candidate DCP produced by a physical repair in this project")
    parser.add_argument("--reference", type=Path, help="Reference DCP used by an incremental placement")
    parser.add_argument("--clock", help="Exact name of the failing clock for a margin pass")
    parser.add_argument("--margin", type=float, default=0.250)
    parser.add_argument("--directive", choices=("AggressiveExplore", "Explore", "AlternateReplication", "AggressiveFanoutOpt"),
                        default="AggressiveExplore")
    args = parser.parse_args()
    project = args.project.resolve()
    tag = args.strategy if args.strategy == "candidate" else args.strategy + "-" + args.directive
    prefix = "refine-" + tag
    attempt = 1
    while (project / "reports" / (prefix + "-" + str(attempt))).exists():
        attempt += 1
    meta = project / "reports" / (prefix + "-" + str(attempt))
    meta.mkdir(exist_ok=False, parents=True)
    wrapper = (project / "build.tcl").read_text()
    match, = re.findall(r"^source \{(.+?build_and_export_xsa\.tcl)\}$", wrapper, re.M)
    script = Path(match)
    run = project / "multitini_one.runs/impl_1"
    checkpoint = run / "multitini_one_top_routed.dcp"
    completed = []
    for path in (project / "build.log", project / "build-retry.log"):
        if path.is_file():
            contents = path.read_text(errors="replace")
            if all(re.search(r"^\[.+?\] " + name + r" finished$", contents, re.M)
                   for name in ("synth_1", "impl_1")):
                completed.append((path, contents))
    p.require(completed, "No original synthesis and implementation completed in this project")
    initial_log, initial_text = completed[-1]
    for run_name in ("synth_1", "impl_1"):
        p.require((run.parent / run_name / ".vivado.end.rst").is_file() and
                  not (run.parent / run_name / ".vivado.error.rst").exists(), "Incomplete initial run: " + run_name)
    first, = re.findall(r"^Captured \d+ \w+ build inputs in (.+?build_inputs.json)$",
                        initial_text, re.M)
    initial_capture = Path(first)
    src = json.loads(initial_capture.read_text())
    p.require(p.sha(script) == src["files"]["scripts/build_and_export_xsa.tcl"],
              "Build script differs from the original synthesis inputs")
    hook = ""
    if args.strategy == "genesis-pc":
        p.require(src["machine"] == "GENESIS", "The Genesis replication target is machine-specific")
        # The original M0.8.3 NTSC repair replicated this exact 68000 PC net.
        hook = """set repair_clock [get_clocks -filter {NAME =~ *clk_out1*zynq_ps_bd_clk_wiz_c64*}]
require_one_object "Genesis clock" $repair_clock
set path [get_timing_paths -from $repair_clock -to $repair_clock -max_paths 1]
require_one_object "Genesis path" $path
set bias [get_property USER_UNCERTAINTY $path]
if {$bias ne "" && abs(double($bias)) > 0.0005} {error "Expected nominal Genesis clock"}
set_clock_uncertainty -setup 0.100 $repair_clock
route_design -unroute
set pc [get_nets -hierarchical -filter {NAME == "g_genesis_machine.machine_adapter/machine_i/board_i/m68k/pc1"}]
require_one_object "Genesis PC replication net" $pc
phys_opt_design -force_replication_on_nets $pc
phys_opt_design -directive Explore
route_design -directive Explore
"""
    if args.strategy in {"clock-margin", "local-route"}:
        p.require(args.clock and re.fullmatch(r"[a-zA-Z0-9_]+", args.clock) and 0 < args.margin <= 1.0,
                  "Specify a positive setup margin and exact clock name")
        hook += (f"set repair_clock [get_clocks -filter {{NAME == {args.clock}}}]\n"
                 "require_one_object \"margin clock\" $repair_clock\n"
                 "set path [get_timing_paths -delay_type max -from $repair_clock -to $repair_clock -max_paths 1]\n"
                 "require_one_object \"margin path\" $path\n"
                 "set bias [get_property USER_UNCERTAINTY $path]\n"
                 "if {$bias ne \"\" && abs(double($bias)) > 0.0005} {error \"Expected nominal clock pair\"}\n")
    if args.strategy == "clock-margin":
        hook += f"set_clock_uncertainty -setup -from $repair_clock -to $repair_clock {args.margin:.3f}\n"
    if args.strategy == "gs919-margin":
        p.require(src["machine"] == "APPLE_IIGS" and 0 < args.margin <= 1, "Expected the IIgs clock domains")
        # Reapply the published GS919 implementation recipe to this route.
        hook += """set mmcm [get_cells -hierarchical -filter {REF_NAME == MMCME2_ADV && NAME =~ *clk_wiz_c64*}]
set primary [get_clocks -of_objects [get_pins $mmcm/CLKOUT1]]
set native [get_clocks apple_iigs_clk14]
if {[llength $primary]!=1 || [llength $native]!=1 || [get_property MASTER_CLOCK $native] ne $primary} {error "Unexpected IIgs clocks"}
foreach to [list $primary $native] {
    set path [get_timing_paths -delay_type max -from $primary -to $to -max_paths 1]
    set u [get_property USER_UNCERTAINTY $path]
    if {$u ne "" && abs($u)>0.0005} {error "Expected nominal IIgs clock pair"}
    set_clock_uncertainty -setup -from $primary -to $to MARGIN
}
""".replace("MARGIN", f"{args.margin:.3f}")
    if args.strategy == "local-route":
        helper = meta / "window.tcl"
        shutil.copyfile(Path(__file__).with_name("refine_a3b1_window.tcl"), helper)
        floor = 0.050 if src["machine"] == "APPLE_IIGS" else 0.011 if src["machine"] == "AMIGA" else 0.000
        hook += ("source {" + helper.as_posix() + "}\n"
                 "foreach radius {1 2 3} {\n"
                 f"    refine_route_window $repair_clock {args.margin:.3f} $radius\n"
                 "    set w [get_property SLACK [get_timing_paths -delay_type max -max_paths 1]]\n"
                 "    set h [get_property SLACK [get_timing_paths -delay_type min -max_paths 1]]\n"
                 '    puts "NOMINAL_WINDOW radius=$radius setup=$w hold=$h"\n'
                 f"    if {{$w >= {floor:.3f} && $h >= 0}} {{break}}\n"
                 "}\n")
    elif args.strategy != "candidate":
        hook += "phys_opt_design -directive " + args.directive + "\n"
    if args.strategy == "genesis-pc":
        hook += "set_clock_uncertainty -setup 0.000 $repair_clock\n"
    if args.strategy == "clock-margin":
        hook += "set_clock_uncertainty -setup -from $repair_clock -to $repair_clock 0.000\n"
    if args.strategy == "gs919-margin":
        hook += """foreach to [list $primary $native] {
    set_clock_uncertainty -setup -from $primary -to $to 0.000
    set u [get_property USER_UNCERTAINTY [get_timing_paths -from $primary -to $to -max_paths 1]]
    if {$u ne "" && abs($u)>0.0005} {error "IIgs nominal uncertainty not restored"}
}
"""
    candidates = project / "route-candidates"
    candidates.mkdir(exist_ok=True)
    candidate = candidates / (meta.name + ".dcp")
    if args.strategy != "candidate":
        hook += "write_checkpoint -force {" + candidate.as_posix() + "}\n"
    original = script.read_text()
    original = once(original, "set script_dir [file dirname [file normalize [info script]]]",
                    "set script_dir {" + script.parent.as_posix() + "}")
    start = original.index("set capture_dir ")
    end = original.index("puts [exec {*}$capture_command]\n", start) + len("puts [exec {*}$capture_command]\n")
    original = original[:start] + (
        "set capture_dir {" + initial_capture.parent.as_posix() + "}\n"
        "set inputs_file [file join $capture_dir build_inputs.json]\n"
        "puts [exec {*}$python [file join $script_dir capture_vectrex_build_inputs.py] --verify --output $inputs_file]\n"
    ) + original[end:]
    for name in ("synth_1", "impl_1"):
        for line in ("reset_run " + name, "wait_on_run " + name, "require_complete_run " + name,
                     "launch_runs " + name + (" -to_step write_bitstream" if name == "impl_1" else "") + " -jobs $jobs"):
            original = once(original, "\n" + line + "\n", "\n")
    original = once(original, "\nopen_run impl_1\n", "\nopen_run impl_1\n" + hook)
    original = once(original, "write_hw_platform -fixed", "write_bitstream -force {" +
                    (run / "multitini_one_top.bit").as_posix() + "}\nwrite_hw_platform -fixed")
    tcl = meta / "refine.tcl"
    tcl.write_text(once(wrapper, "source {" + match + "}", original), encoding="utf-8")
    shutil.copyfile(initial_log, meta / "initial-build.log")
    for file in ("timing_summary.rpt", "route_status.rpt"):
        if (project / "reports" / file).exists():
            shutil.copyfile(project / "reports" / file, meta / ("initial-" + file))
    log = project / ("build-" + tag + "-" + str(attempt) + ".log")
    cmd = [args.vivado, "-mode", "batch", "-source", tcl, "-log", log, "-nojournal"]
    environment = dict(os.environ, XILINX_TCLSTORE_USERAREA=str(project / "tclstore"),
                       TEMP=str(project / "temp"), TMP=str(project / "temp"))
    receipt = {"source_capture_sha256": p.sha(initial_capture), "input_checkpoint_sha256": p.sha(checkpoint),
               "strategy": args.strategy, "directive": None if args.strategy == "candidate" else args.directive,
               "signoff_source_sha256": p.sha(script),
               "driver_sha256": p.sha(tcl), "commands": list(map(str, cmd))}
    p.write_json(meta / "refinement.json", receipt)
    backup = {}
    if args.strategy == "candidate":
        p.require(args.candidate, "Specify a physically qualified candidate")
        selected = args.candidate.resolve()
        p.require(selected.name == "candidate.dcp" and selected.parent.parent == project and
                  not (project / "multitini_one.xsa").exists(), "Expected an unpublished local candidate")
        logs = [file for file in selected.parent.glob("*.log") if "console" not in file.name]
        p.require(len(logs) == 1, "Expected the original physical-repair log")
        transcript = logs[0].read_text(errors="replace").replace("\\", "/")
        initial_paths = re.findall(r"^Command: open_checkpoint (.+\.dcp)$", transcript, re.M)
        p.require("\nPASS candidate for full project signoff\n" in transcript and initial_paths,
                  "Candidate did not pass its physical checks")
        starting = Path(initial_paths[0]).resolve()
        if starting.name == "candidate.dcp" and starting.parent.parent == project:
            previous_logs = [f for f in starting.parent.glob("*.log") if "console" not in f.name]
            p.require(len(previous_logs) == 1, "Missing first-stage physical log")
            prior = previous_logs[0].read_text(errors="replace").replace("\\", "/")
            roots = re.findall(r"^Command: open_checkpoint (.+\.dcp)$", prior, re.M)
            p.require(roots and Path(roots[0]).resolve() in {checkpoint, run / "multitini_one_top_opt.dcp"}
                      and f"The checkpoint '{starting.as_posix()}' has been generated." in prior
                      and "Command: read_checkpoint -incremental " not in prior,
                      "Cannot trace the standalone placement to its original netlist")
            saved_stage = meta / "previous-implementation"
            saved_stage.mkdir()
            for item in [*previous_logs, starting.parent / "driver.tcl", *starting.parent.glob("*.rpt")]:
                shutil.copyfile(item, saved_stage / item.name)
            receipt["intermediate_implementation"] = {
                "recipe": starting.parent.name, "checkpoint_sha256": p.sha(starting),
                "initial_netlist_sha256": p.sha(Path(roots[0])), "driver_sha256": p.sha(saved_stage / "driver.tcl")}
        elif starting not in {checkpoint, run / "multitini_one_top_opt.dcp"}:
            p.require(starting.parent == candidates and starting.stem.startswith("refine-"),
                      "Physical repair did not start from this project's implementation")
            previous = project / "reports" / starting.stem
            previous_receipt = json.loads((previous / "refinement.json").read_text())
            previous_log = project / ("build-" + starting.stem.removeprefix("refine-") + ".log")
            p.require(previous_receipt["input_checkpoint_sha256"] == p.sha(checkpoint) and
                      previous_receipt["source_capture_sha256"] == p.sha(initial_capture) and
                      previous_receipt["driver_sha256"] == p.sha(previous / "refine.tcl") and
                      f"The checkpoint '{starting.as_posix()}' has been generated." in
                      previous_log.read_text(errors="replace").replace("\\", "/"),
                      "Cannot trace the intermediate physical checkpoint to the original build")
            shutil.copyfile(previous_log, meta / "previous-implementation.log")
            receipt["intermediate_implementation"] = {
                "recipe": previous.name, "checkpoint_sha256": p.sha(starting)}
        for item in [*logs, selected.parent / "driver.tcl", *selected.parent.glob("*.rpt")]:
            shutil.copyfile(item, meta / item.name)
        receipt["candidate_sha256"] = p.sha(selected)
        receipt["optimized_netlist_sha256"] = p.sha(run / "multitini_one_top_opt.dcp")
        receipt["physical_driver_sha256"] = p.sha(meta / "driver.tcl")
        seed_paths = re.findall(r"^Command: read_checkpoint -incremental (.+\.dcp)$", transcript, re.M)
        if seed_paths or args.reference:
            p.require(len(seed_paths) == 1, "Expected exactly one incremental reference in the physical log")
            ref = Path(seed_paths[0]).resolve()
            p.require(ref.is_file() and (ref == checkpoint or
                      (args.reference and ref == args.reference.resolve())), "Unverified incremental reference")
            receipt["incremental_reference"] = {"path": ref.as_posix(), "sha256": p.sha(ref)}
            shutil.copyfile(ref, meta / "incremental-reference.dcp")
        p.write_json(meta / "refinement.json", receipt)
        for file in (checkpoint, run / "multitini_one_top.bit"):
            saved = candidates / (meta.name + "-original-" + file.name)
            shutil.copy2(file, saved)
            backup[file] = saved
        shutil.copyfile(selected, checkpoint)
    try:
        with (project / (log.stem + "-console.log")).open("w") as console:
            subprocess.run(list(map(str, cmd)), check=True, cwd=project, env=environment,
                           stdout=console, stderr=subprocess.STDOUT)
    except BaseException:
        for file, saved in backup.items():
            shutil.copy2(saved, file)
        raise
    print("PASS", project.name, log, flush=True)


if __name__ == "__main__":
    main()
