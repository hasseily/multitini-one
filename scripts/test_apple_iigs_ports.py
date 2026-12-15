#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Qualify portable IIgs RAM, ROM, CPU and peripheral behavior."""
from __future__ import annotations
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys

from test_apple_iigs_cpu import production_cpu_sources

ROOT=Path(__file__).resolve().parents[1]
UPSTREAM=ROOT/"third_party/apple-iigs/upstream"
PORTS=ROOT/"hdl/core/apple_iigs/ports"
DOC_IRQ=PORTS.parent/"multitini_apple_iigs_doc_irq.sv"

def machine_sources() -> list[Path]:
    result = production_cpu_sources()
    result += sorted(path for path in PORTS.glob("*.sv") if path not in result)
    result.append(DOC_IRQ)
    result.append(PORTS.parent/"multitini_apple_iigs_crt.sv")
    result += [UPSTREAM/"rtl"/relative for relative in ("syncram.v",
        "paddle_timer.v","video_timing.v")]
    return result

def main() -> int:
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build-dir", type=Path, default=ROOT/"build/apple-iigs-import-tests")
    parser.add_argument("--skip-cpu", action="store_true", help="omit compiled CPU simulation")
    parser.add_argument("--test",choices=("ports","stall","interrupts","mcode","addsub","boundaries","doc-oir","docgrade","sound-glu","scc","vgc-irq"),action="append",help="run selected directed simulations")
    args=parser.parse_args()
    build=args.build_dir.resolve();build.mkdir(parents=True,exist_ok=True)
    runtime=Path(os.environ.get("MULTITINI_UCRT_BIN","C:/msys64/ucrt64/bin"))
    env=os.environ.copy()
    if os.name=="nt":
        env["PATH"]=str(runtime)+os.pathsep+str(runtime.parents[1]/"usr/bin")+os.pathsep+env.get("PATH","")
        env["VERILATOR_ROOT"]=(runtime.parent/"share/verilator").as_posix()
    def tool(name):
        return str(runtime/(name+".exe")) if os.name=="nt" else shutil.which(name)
    def run(command,name):
        path=build/(name+".log")
        with path.open("w") as stream:
            proc=subprocess.run([str(part).replace('\\','/') for part in command],cwd=build,env=env,stdout=stream,stderr=subprocess.STDOUT)
        diagnostic=path.read_text(errors="replace")
        if proc.returncode or re.search(r"%Warning-(?:IMPLICIT|MULTIDRIVEN|UNOPTFLAT|LATCH):|%Fatal|\bFATAL\b|Assertion failed",diagnostic):
            print(diagnostic[-14000:]);raise ValueError(f"IIgs {name} failed: {path}")
        return diagnostic
    sources=machine_sources()
    captured=sources+[ROOT/"hdl/sim/tb_apple_iigs_alu.sv",UPSTREAM/"rtl/65C816/ALU.sv",UPSTREAM/"rtl/65C816/AddSubBCD.sv",ROOT/"hdl/sim/tb_apple_iigs_addsub.sv",UPSTREAM/"rtl/dhr_lut.vh",Path(__file__).resolve(),ROOT/"scripts/port_apple_iigs_core.py",
        ROOT/"hdl/sim/tb_apple_iigs_ports.sv",ROOT/"hdl/sim/tb_apple_iigs_cpu_stall.sv",
        ROOT/"hdl/sim/tb_apple_iigs_interrupts.sv",ROOT/"hdl/sim/tb_apple_iigs_mcode.sv",
        ROOT/"hdl/sim/tb_apple_iigs_cpu_boundaries.sv",ROOT/"hdl/sim/tb_apple_iigs_doc_oir.sv",
        ROOT/"hdl/sim/tb_apple_iigs_docgrade.sv",ROOT/"hdl/sim/tb_apple_iigs_sound_glu.sv",
        ROOT/"hdl/sim/tb_apple_iigs_sound_phase.sv",ROOT/"hdl/sim/tb_apple_iigs_scc.sv",ROOT/"hdl/sim/tb_apple_iigs_vgc_irq.sv"]
    def hashes():return {path.relative_to(ROOT).as_posix():hashlib.sha256(path.read_bytes()).hexdigest() for path in captured}
    before=hashes()
    verilator=tool("verilator_bin") if os.name=="nt" else tool("verilator")
    def compile_sim(top,hdl):
        directory=build/top
        run([verilator,"--cc","--exe","--main","--timing","-Wno-fatal","--top-module",top,
             "--Mdir",directory,*hdl],top+"-generate")
        executable=directory/("V"+top+(".exe" if os.name=="nt" else ""))
        if os.name=="nt":
            # Avoid the MSYS make/Perl runtime; it cannot create its object
            # namespace in this sandbox. Compile the generated C++ directly.
            include=runtime.parent/"share/verilator/include"
            run([tool("g++"),"-std=c++20","-O1","-pthread","-DVL_TIME_CONTEXT",
                 "-I"+str(include),"-I"+str(include/"vltstd"),"-I"+str(directory),
                 *sorted(directory.glob("*.cpp")),include/"verilated.cpp",
                 include/"verilated_timing.cpp",include/"verilated_threads.cpp","-o",executable],top+"-compile")
        else:
            run([tool("make"),"-C",directory,"-f","V"+top+".mk","-j8"],top+"-compile")
        return executable
    run([verilator,"--lint-only","-Wno-fatal","--top-module","iigs","-I"+str(UPSTREAM/"rtl"),*sources],"machine-lint")
    peripheral_tests=["ports","doc-oir","docgrade","sound-glu","scc","vgc-irq"]
    selected=args.test or (peripheral_tests if args.skip_cpu else peripheral_tests+["stall","interrupts","mcode","addsub","boundaries"])
    checks=["complete machine source lint"]
    if "addsub" in selected:
        cpu_dir = UPSTREAM / "rtl/65C816"
        reference = build / "AddSubBCD_reference.sv"
        original = (cpu_dir / "AddSubBCD.sv").read_text()
        reference.write_text(original.replace("module AddSubBCD", "module AddSubBCD_reference", 1))
        executable = compile_sim("tb_apple_iigs_addsub", [
            cpu_dir / "bit_adder.v", cpu_dir / "adder4.v", cpu_dir / "BCDAdder.v",
            reference, PORTS / "AddSubBCD.sv", ROOT / "hdl/sim/tb_apple_iigs_addsub.sv"])
        result = run([executable], "addsub-simulate")
        if "PASS: 1179648" not in result:
            raise ValueError("IIgs arithmetic equivalence test did not complete")
        print(result.strip(), flush=True)
        checks.append("binary and decimal arithmetic equivalence, both widths and invalid BCD inputs")
        alu_reference = build / "ALU_reference.sv"
        upstream_alu = (cpu_dir / "ALU.sv").read_text()
        alu_reference.write_text(upstream_alu.replace("module ALU", "module ALU_reference", 1)
                                 .replace("AddSubBCD AddSub", "AddSubBCD_reference AddSub", 1))
        executable = compile_sim("tb_apple_iigs_alu", [
            cpu_dir / "P65C816_pkg.sv", cpu_dir / "bit_adder.v", cpu_dir / "adder4.v",
            cpu_dir / "BCDAdder.v", reference, alu_reference, PORTS / "AddSubBCD.sv",
            PORTS / "ALU.sv", ROOT / "hdl/sim/tb_apple_iigs_alu.sv"])
        result = run([executable], "alu-simulate")
        if "PASS: 262144" not in result:
            raise ValueError("IIgs ALU equivalence test did not complete")
        print(result.strip(), flush=True)
        checks.append("all encoded ALU controls and flag inputs against pinned RTL")
    if "mcode" in selected:
        reference=build/"mcode_reference.sv"
        original=(UPSTREAM/"rtl/65C816/mcode.sv").read_text()
        if original.count("module mcode\n")!=1:raise ValueError("Pinned microcode entry point changed")
        reference.write_text(original.replace("module mcode\n","module mcode_reference\n"))
        executable=compile_sim("tb_apple_iigs_mcode",[UPSTREAM/"rtl/65C816/P65C816_pkg.sv",PORTS/"mcode.sv",reference,ROOT/"hdl/sim/tb_apple_iigs_mcode.sv"])
        output=run([executable],"mcode-simulate")
        if "PASS:" not in output:raise ValueError("IIgs microcode equivalence did not report PASS")
        print(output.strip(),flush=True);checks.append("microcode all2048 words and EN/reset/state0 equivalence")
    if "ports" in selected:
        executable=compile_sim("tb_apple_iigs_ports",[PORTS/"bram.sv",PORTS/"runtime_rom.sv",PORTS/"prtc.sv",ROOT/"hdl/sim/tb_apple_iigs_ports.sv"])
        output=run([executable],"ports-simulate")
        if "PASS:" not in output:raise ValueError("IIgs RAM/ROM test did not report PASS")
        print(output.strip(),flush=True)
        checks += ["inferred BRAM latency/enable/write-first", "runtime ROM loading",
                   "PRAM power-up and reset persistence, concurrent guest and backup reads/writes"]
    if "doc-oir" in selected:
        executable=compile_sim("tb_apple_iigs_doc_oir",[DOC_IRQ,PORTS/"es5503.sv",PORTS/"soundglu.sv",ROOT/"hdl/sim/tb_apple_iigs_doc_oir.sv"])
        output=run([executable],"doc-oir-simulate")
        if "PASS:" not in output:raise ValueError("IIgs DOC OIR test did not report PASS")
        print(output.strip(),flush=True);checks.append("DOC IRQ order, release, cancellation and host read overlap")
    if "docgrade" in selected:
        executable=compile_sim("tb_apple_iigs_docgrade",[
            DOC_IRQ,PORTS/"es5503.sv",PORTS/"soundglu.sv",ROOT/"hdl/sim/tb_apple_iigs_docgrade.sv"])
        output=run([executable],"docgrade-simulate")
        if "PASS:" not in output:raise ValueError("IIgs DOCGRADE regression did not report PASS")
        print(output.strip(),flush=True)
        checks.append("DOCGRADE register, oscillator mode, scan re-entry, retention and IRQ behavior through the sound GLU")
    if "sound-glu" in selected:
        executable=compile_sim("tb_apple_iigs_sound_glu",[PORTS/"soundglu.sv",
            UPSTREAM/"rtl/syncram.v",ROOT/"hdl/sim/tb_apple_iigs_sound_glu.sv"])
        output=run([executable],"sound-glu-simulate")
        if "PASS:" not in output:raise ValueError("IIgs Sound GLU regression did not report PASS")
        print(output.strip(),flush=True)
        checks.append("Sound GLU pending access priority, pointer visibility and synchronous readback")
        executable=compile_sim("tb_apple_iigs_sound_phase",[
            DOC_IRQ,PORTS/"es5503.sv",PORTS/"soundglu.sv",PORTS/"sound.sv",PORTS/"iir_filter.sv",
            UPSTREAM/"rtl/syncram.v",ROOT/"hdl/sim/tb_apple_iigs_sound_phase.sv"])
        output=run([executable],"sound-phase-simulate")
        if "PASS:" not in output:raise ValueError("IIgs Sound GLU phase check did not report PASS")
        print(output.strip(),flush=True)
        checks.append("ROM 01/03 Sound GLU service phase and mode collision at stock host cadence")
    if "vgc-irq" in selected:
        name = "tb_apple_iigs_vgc_irq"
        executable = compile_sim(name, ["-Wno-PINMISSING", "-I"+str(UPSTREAM/"rtl"), *sources,
                                        ROOT/"hdl/sim"/(name+".sv")])
        output = run([executable], "vgc-irq-simulate")
        passed = next((line for line in output.splitlines() if line.startswith("PASS: VGC IRQ")), None)
        if not passed:
            raise ValueError("Native VGC IRQ comparison did not finish")
        print(passed, flush=True)
        checks.append(passed.removeprefix("PASS: "))
    if "scc" in selected:
        executable=compile_sim("tb_apple_iigs_scc",[
            PORTS/"scc8530.sv",PORTS/"rxuart.sv",PORTS/"txuart.sv",
            PORTS/"scc_iigs_wrapper.sv",ROOT/"hdl/sim/tb_apple_iigs_scc.sv"])
        output=run([executable],"scc-simulate")
        if "PASS:" not in output:raise ValueError("IIgs SCC test did not report PASS")
        print(output.strip(),flush=True);checks.append("SCC WR0 pointer and clocked WR9 reset on both channels")
    if any(test in selected for test in ("stall","interrupts","boundaries")):
        cpu=production_cpu_sources()
        for test in ("stall","interrupts","boundaries"):
            if test not in selected:continue
            name={"stall":"tb_apple_iigs_cpu_stall","interrupts":"tb_apple_iigs_interrupts","boundaries":"tb_apple_iigs_cpu_boundaries"}[test]
            executable=compile_sim(name,cpu+[ROOT/("hdl/sim/"+name+".sv")])
            output=run([executable],test+"-simulate")
            if "PASS:" not in output:raise ValueError("IIgs CPU directed test did not report PASS")
            print(output.strip(),flush=True);checks.append("65C816 "+test)
    if hashes()!=before:raise ValueError("IIgs inputs changed while testing")
    (build/"validation.json").write_text(json.dumps({"schema_version":1,"files":before,"checks":checks,
        "limits":["No Apple ROM boot, synthesis/timing, emulator media or physical board tests are implied."]},indent=2)+"\n")
    return 0

if __name__=="__main__":
    try:raise SystemExit(main())
    except (OSError,ValueError,subprocess.CalledProcessError) as error:
        print(f"ERROR: {error}",file=sys.stderr);raise SystemExit(1)
