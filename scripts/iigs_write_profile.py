#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Control the Multitini IIgs SmartPort write profiler and save its UART report."""

import argparse
from datetime import datetime
from pathlib import Path
import sys
import time


SYNC_IO = {
    "dir_write": "Directory writes",
    "other_write": "Other writes",
    "disk_read": "Disk reads",
    "ctrl_sync": "CTRL_SYNC",
}


def print_sync_detail(scope, details, parent_ticks, parent_calls, frequency):
    if details.keys() != SYNC_IO.keys():
        raise ValueError(f"Incomplete I/O breakdown for {scope}")
    io_ticks = sum(row["ticks"] for row in details.values())
    wait_ticks = sum(row["wait_ticks"] for row in details.values())
    cmd_ticks = sum(row["cmd_ticks"] for row in details.values())
    if io_ticks > parent_ticks or any(row["wait_ticks"] + row["cmd_ticks"] > row["ticks"]
                                      for row in details.values()):
        raise ValueError(f"Inconsistent I/O timing for {scope}")
    if not parent_calls and not parent_ticks:
        return

    print(f"\nInside {scope} ({parent_calls} calls, {parent_ticks * 1000 / frequency:.3f} ms total)")
    print(f"{'I/O operation':18} {'Calls':>8} {'Sectors':>9} {'Total ms':>12} "
          f"{'Cmd polls':>10} {'Cmd ms':>10} {'Xfer polls':>11} {'Xfer ms':>10}")
    for kind, label in SYNC_IO.items():
        row = details[kind]
        print(f"{label:18} {row['calls']:>8} {row['sectors']:>9} "
              f"{row['ticks'] * 1000 / frequency:12.3f} {row['cmd_calls']:>10} "
              f"{row['cmd_ticks'] * 1000 / frequency:10.3f} {row['wait_calls']:>11} "
              f"{row['wait_ticks'] * 1000 / frequency:10.3f}")
    print("Cmd and Xfer measure command-response and transfer-complete polling within each I/O operation.")
    directory = details["dir_write"]
    directory_other = directory["ticks"] - directory["cmd_ticks"] - directory["wait_ticks"]
    exclusive = (
        ("SD command-response wait", cmd_ticks),
        ("SD transfer-complete wait", wait_ticks),
        ("Directory writes outside both waits", directory_other),
        ("Other I/O outside both waits", io_ticks - cmd_ticks - wait_ticks - directory_other),
        ("Remaining f_sync work", parent_ticks - io_ticks),
    )
    print(f"{'Exclusive share of f_sync':40} {'Total ms':>12} {'ms/sync':>12} {'% of sync':>10}")
    for label, ticks in exclusive:
        ms = ticks * 1000 / frequency
        mean = f"{ms / parent_calls:.3f}" if parent_calls else "-"
        percent = ticks * 100 / parent_ticks if parent_ticks else 0
        print(f"{label:40} {ms:12.3f} {mean:>12} {percent:9.1f}%")


def capture(port, action, unit, timeout):
    command = ":gswrite " + action
    if unit is not None:
        command += f" {unit}"
    port.reset_input_buffer()
    port.write((command + "\r").encode("ascii"))
    port.flush()
    deadline = time.monotonic() + timeout
    lines = []
    pending = bytearray()
    while time.monotonic() < deadline:
        pending.extend(port.readline())
        if not pending.endswith(b"\n"):
            continue
        line = pending.decode("ascii", errors="replace").strip()
        pending.clear()
        if not line.startswith("[gswrite] "):
            continue
        if action == "start":
            if line.split()[:3] == ["[gswrite]", "started", f"unit={unit or 0}"]:
                return [line]
            raise ValueError(line)
        if not lines and not line.startswith("[gswrite] state="):
            raise ValueError(line)
        lines.append(line)
        if line == "[gswrite] end":
            return lines
    raise TimeoutError("Incomplete profiler reply. Check the port, diagnostic firmware and active IIgs core.")


def print_breakdown(lines):
    fields = {}
    phases = []
    sync_details = {}
    for line in lines[:-1]:
        row = dict(pair.split("=", 1) for pair in line.split()[1:])
        if "phase" in row:
            phases.append((row["phase"], int(row["ticks"]), int(row["calls"])))
        elif "sync" in row:
            details = sync_details.setdefault(row["sync"], {})
            if row["detail"] in details:
                raise ValueError(f"Duplicate {row['sync']} detail {row['detail']}")
            details[row["detail"]] = {key: int(row[key]) for key in
                                      ("ticks", "calls", "sectors", "wait_ticks", "wait_calls", "cmd_ticks", "cmd_calls")}
        else:
            fields.update(row)
    frequency = int(fields["timer_hz"])
    service = int(fields["service_ticks"])
    other = int(fields["other_service_ticks"])
    phases.append(("other_service", other, None))
    print(lines[0])
    print(f"HDD writes: {fields['writes_ok']} successful, {fields['writes_error']} failed")
    print(f"{'Phase':20} {'Calls':>8} {'Total ms':>12} {'Mean ms/call':>13} {'% of service':>13}")
    for name, ticks, calls in phases:
        ms = ticks * 1000 / frequency
        percent = ticks * 100 / service if service else 0
        average = f"{ms / calls:.3f}" if calls else "-"
        print(f"{name:20} {calls if calls is not None else '-':>8} {ms:12.3f} {average:>13} {percent:12.1f}%")
    if fields.get("sync_probes") == "0":
        print("Directory I/O and SD wait timing unavailable with this BSP.")
        return
    if fields.get("sync_probes") == "1" and sync_details.keys() != {"temp_sync", "journal_sync", "image_sync"}:
        raise ValueError("Incomplete BSP sync detail in profiler report")
    for name, ticks, calls in phases:
        if name in sync_details:
            print_sync_detail(name, sync_details[name], ticks, calls, frequency)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["start", "status", "stop"])
    parser.add_argument("--port", required=True, help="ARM console port, such as COM13")
    parser.add_argument("--unit", type=int, choices=range(9), metavar="0..8",
                        help="Hard disk number to profile on start (default: all hard disks)")
    parser.add_argument("--output", type=Path, help="new report file for status or stop")
    args = parser.parse_args()
    if args.unit is not None and args.action != "start":
        parser.error("--unit applies to start")
    if args.output is not None and args.action == "start":
        parser.error("--output applies to status or stop")
    if args.output is not None and args.output.exists():
        parser.error(f"report file already exists: {args.output}")
    try:
        import serial
    except ImportError:
        parser.exit(1, "pyserial is required (python -m pip install pyserial)\n")

    port = serial.Serial(port=None, baudrate=921600, timeout=0.25, write_timeout=2)
    port.dtr = False
    port.rts = False
    port.port = args.port
    with port:
        lines = capture(port, args.action, args.unit, timeout=10)
    if args.action == "start":
        print(lines[0])
        return
    stamp = datetime.now().strftime("%Y%m%d-%H%M%S-%f")
    output = args.output or Path("build") / "gswrite-reports" / f"gswrite-{stamp}.txt"
    output.parent.mkdir(parents=True, exist_ok=True)
    with output.open("x", encoding="utf-8") as stream:
        stream.write("\n".join(lines) + "\n")
    print(f"Saved {output.resolve()}")
    print_breakdown(lines)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError) as exc:
        sys.exit(str(exc))
