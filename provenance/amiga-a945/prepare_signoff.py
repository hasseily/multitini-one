"""Use the project's normal signoff and export for a physically refined route."""
from pathlib import Path
import shutil
import sys

here = Path(__file__).resolve().parent
root = here.parents[1]
directory = here / "amiga-aga-040"
repair = directory / "reports" / "repair"
checkpoint = Path(sys.argv[1]).resolve()
if not checkpoint.is_file() or checkpoint.parent != here:
    raise SystemExit("Pass the local, timing-qualified, routed checkpoint")
original = directory / "multitini_one.runs/impl_1/multitini_one_top_routed.dcp"
backup = here / "before-repair"
backup.mkdir(exist_ok=True)
repair.mkdir(exist_ok=True)
for file in (original, original.with_name("multitini_one_top.bit"), directory / "build.log",
             here / "core-selection.json"):
    if not (backup / file.name).exists():
        shutil.copy2(file, backup / file.name)
shutil.copy2(checkpoint, original)
script = (root / "scripts/build_and_export_xsa.tcl").read_text()
def replace(old, new):
    global script
    assert script.count(old) == 1, old
    script = script.replace(old, new)
resume = r'''
proc require_completed_checkpoint_run {name build_dir python script_dir} {
    set original_log [file join [file dirname $build_dir] before-repair build.log]
    set fp [open $original_log r]
    set transcript [read $fp]
    close $fp
    set directory [get_property DIRECTORY [get_runs $name]]
    if {![file exists [file join $directory .vivado.end.rst]] ||
        [file exists [file join $directory .vivado.error.rst]] ||
        [get_property PROGRESS [get_runs $name]] ne "100%" ||
        ![string match "*$name finished*" $transcript] ||
        ![string match {*AP68040_PROCESSOR_CLOCK_PASS period=*} $transcript]} {
        error "No successful original $name run and routed clock receipt"
    }
    puts [exec {*}$python [file join $script_dir capture_vectrex_build_inputs.py] --verify --output [file join $build_dir source-inputs.json]]
    puts "Resuming verified finished $name: project status [get_property STATUS [get_runs $name]]"
}
'''
replace("set script_dir [file dirname [file normalize [info script]]]",
        f"set script_dir {{{(root / 'scripts').as_posix()}}}\n" + resume)
for run, options in (("synth_1", ""), ("impl_1", " -to_step write_bitstream")):
    replace(f"reset_run {run}\nlaunch_runs {run}{options} -jobs $jobs\nwait_on_run {run}\n", "")
    replace(f"\nrequire_complete_run {run}\n", f"\nrequire_completed_checkpoint_run {run} $build_dir $python $script_dir\n")
replace("write_hw_platform -fixed", "write_bitstream -force [file join $build_dir multitini_one.runs impl_1 multitini_one_top.bit]\nwrite_hw_platform -fixed")
env = (directory / "build.tcl").read_text().split("source {")[0]
output = repair / "signoff.tcl"
output.write_text(env + script)
print(checkpoint.name, "prepared for full signoff using", output)
