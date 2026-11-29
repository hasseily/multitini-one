#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Run production serial handlers and shared USB pacing delegation."""
import argparse,os,re,subprocess,sys
from contextlib import redirect_stdout
from io import StringIO
from pathlib import Path
from unittest.mock import Mock, call

from iigs_write_profile import capture, print_breakdown

ROOT=Path(__file__).resolve().parents[1]
def extract(source,name):
    match=re.search(r"^static\s+(?:void\s+|bool\s+|uint64_t\s+|const char\s*\*\s*)"+name+r"\([^;]*?\)\s*\{",source,re.M)
    if match is None:raise ValueError("production handler missing: "+name)
    depth=1;end=match.end()
    while depth:
        if source[end]=="{":depth+=1
        elif source[end]=="}":depth-=1
        end+=1
    return source[match.start():end]

def verify_profile_capture(transcript, output):
    port = Mock()
    port.readline.side_effect = transcript.read_bytes().splitlines(keepends=True)
    start = capture(port, "start", 2, timeout=1)
    assert start[0].startswith("[gswrite] started unit=2 speed=4 ")
    status = capture(port, "status", None, timeout=1)
    stop = capture(port, "stop", None, timeout=1)
    unavailable = capture(port, "status", None, timeout=1)
    assert status[0].startswith("[gswrite] state=running unit=2 ")
    assert stop[0].startswith("[gswrite] state=stopped unit=2 ")
    assert status[1:] == stop[1:] and stop[-1] == "[gswrite] end"
    assert port.write.call_args_list == [call(b":gswrite start 2\r"),
                                         call(b":gswrite status\r"), call(b":gswrite stop\r"),
                                         call(b":gswrite status\r")]
    assert "[gswrite] sync_probes=1" in stop and "[gswrite] sync_probes=0" in unavailable
    assert sum(line.startswith("[gswrite] sync=") for line in stop) == 12
    with redirect_stdout(StringIO()) as report:
        print_breakdown(stop)
    summary = report.getvalue()
    assert "HDD writes: 18446744073709551615 successful, 2 failed" in summary
    rows = [line.split() for line in summary.splitlines()]
    assert ["fifo", "18446744073709551615", "15000.000", "0.000", "55.6%"] in rows
    assert ["image_sync", "3", "1000.000", "333.333", "3.7%"] in rows
    assert ["other_service", "-", "8000.000", "-", "29.6%"] in rows
    assert "Inside journal_sync (4 calls, 3000.000 ms total)" in summary
    assert "Inside image_sync (3 calls, 1000.000 ms total)" in summary
    assert "Inside temp_sync" not in summary
    image = [line.split() for line in summary.split("Inside image_sync", 1)[1].splitlines()]
    assert ["Directory", "writes", "2", "3", "600.000", "2", "45.000", "2", "300.000"] in image
    assert ["SD", "command-response", "wait", "60.000", "20.000", "6.0%"] in image
    assert ["SD", "transfer-complete", "wait", "345.000", "115.000", "34.5%"] in image
    assert ["Directory", "writes", "outside", "both", "waits", "255.000", "85.000", "25.5%"] in image
    assert ["Other", "I/O", "outside", "both", "waits", "93.000", "31.000", "9.3%"] in image
    assert ["Remaining", "f_sync", "work", "247.000", "82.333", "24.7%"] in image
    with redirect_stdout(StringIO()) as legacy:
        print_breakdown([line for line in stop if not line.startswith(("[gswrite] sync=", "[gswrite] sync_probes="))])
    assert legacy.getvalue().rstrip() == summary.split("\nInside ", 1)[0].rstrip()
    with redirect_stdout(StringIO()) as plain:
        print_breakdown(unavailable)
    assert plain.getvalue() == legacy.getvalue() + "Directory I/O and SD wait timing unavailable with this BSP.\n"
    inconsistent = [line.replace("cmd_ticks=15000000 ", "cmd_ticks=150000000 ") for line in stop]
    with redirect_stdout(StringIO()):
        try:
            print_breakdown(inconsistent)
        except ValueError as error:
            assert "Inconsistent I/O timing for image_sync" in str(error)
        else:
            raise AssertionError("Accepted command and transfer waits exceeding directory write time")
    output.write_text(summary, encoding="utf-8")
    print("PASS IIgs PC capture and timing breakdown from firmware UART responses")

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("--cc",default="C:/msys64/ucrt64/bin/gcc.exe" if os.name=="nt" else "cc")
    p.add_argument("--build-dir",type=Path,default=ROOT/"build/iigs-serial-tests")
    a=p.parse_args();out=a.build_dir.resolve();out.mkdir(parents=True,exist_ok=True)
    source=(ROOT/"firmware/platform/xilinx/main.c").read_text()
    common = ("monotonic_ms", "iigs_transfer_progress", "print_iigs_media_status")
    profile = ("profile_timer_ticks", "profile_decimal", "profile_microseconds",
               "print_iigs_sync_detail", "print_iigs_write_profile", "iigs_write_profile_command")
    dispatch = ("legacy_c64_media_command", "handle_extended_command")
    env=os.environ.copy()
    if os.name=="nt":env["PATH"]="C:/msys64/ucrt64/bin"+os.pathsep+env.get("PATH","")
    transcript = out / "firmware-uart.txt"
    for profiling in (False, True):
        mode = out / ("profile" if profiling else "production")
        mode.mkdir(exist_ok=True)
        handlers = common + (profile if profiling else ()) + dispatch
        (mode / "iigs_serial_handlers.inc").write_text("\n\n".join(extract(source, name) for name in handlers))
        binary = mode / ("test_iigs_serial.exe" if os.name == "nt" else "test_iigs_serial")
        flags = ["-DMT_SD_SYNC_PROFILE=1"] if profiling else []
        command = [a.cc, "-std=c11", "-Wall", "-Wextra", "-Werror", *flags,
                   "-I"+str(mode), "-I"+str(ROOT/"firmware/include"),
                   "-I"+str(ROOT/"firmware/platform/xilinx"), str(ROOT/"tests/host/test_iigs_serial.c"),
                   "-o", str(binary)]
        subprocess.run(command, cwd=ROOT, env=env, check=True)
        subprocess.run([str(binary), *([str(transcript)] if profiling else [])], cwd=ROOT, env=env, check=True)
    verify_profile_capture(transcript, out / "pc-report.txt")
    return 0
if __name__=="__main__":raise SystemExit(main())
