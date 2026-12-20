"""Forward xcodebuild output and record observed hosted simulator milestones."""

from datetime import datetime, timezone
import json
import os
import re
import subprocess
import sys
from threading import Thread
from time import sleep


RUNNER = re.compile(
    rb"^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d+\+\d{4} "
    rb"Floodlight(?:UI)?Tests-Runner\[\d+:\d+\] \[Default\] Running tests\.\.\.$"
)
SUITE = re.compile(
    rb"^Test Suite 'Floodlight(UI)?Tests\.xctest' "
    rb"(started|passed|failed) at \d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d+\.$"
)


def utc_now():
    return datetime.now(timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z")


def emit(event, at):
    line = f"Delivery timeline: {event} {at}\n"
    # The boot observer may emit while the main thread forwards xcodebuild output.
    try:
        os.write(sys.stdout.fileno(), line.encode("ascii"))
    except OSError:
        pass
    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary:
        try:
            with open(summary, "a", encoding="utf-8") as output:
                output.write(f"- {line}")
        except OSError:
            pass


def watch_boot(simulator_id):
    if not re.fullmatch(r"[a-fA-F0-9-]{36}", simulator_id):
        return
    while True:
        try:
            inventory = json.loads(subprocess.check_output(
                ["xcrun", "simctl", "list", "devices", "--json"],
                stderr=subprocess.DEVNULL, timeout=5,
            ))
            booted = any(
                device["udid"] == simulator_id and device["state"] == "Booted"
                for devices in inventory["devices"].values() for device in devices
            )
        except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError):
            return
        if booted:
            emit("simulator_ready", utc_now())
            return
        sleep(5)


def observe():
    seen = set()
    last_build_marker = None

    def once(event, at):
        if event not in seen:
            seen.add(event)
            emit(event, at)

    for raw in sys.stdin.buffer:
        sys.stdout.buffer.write(raw)
        sys.stdout.buffer.flush()
        line = raw.rstrip(b"\r\n")
        if line.startswith(b"Build description signature: "):
            once("build_started", utc_now())
        if line.startswith(b"PruneExplicitPrecompiledModules ") and "build_started" in seen:
            last_build_marker = utc_now()
        suite = SUITE.fullmatch(line)
        if "runner_started" not in seen and (RUNNER.fullmatch(line) or (suite and suite[2] == b"started")):
            # This build-system marker is a proxy for the end of compilation.
            if last_build_marker:
                once("build_finished", last_build_marker)
            once("runner_started", utc_now())
        if suite:
            name = "ui_tests" if suite[1] else "unit_tests"
            if suite[2] == b"started":
                once(f"{name}_started", utc_now())
            elif f"{name}_started" in seen:
                once(f"{name}_finished", utc_now())


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "observe":
        Thread(target=watch_boot, args=(sys.argv[2],), daemon=True).start()
        observe()
    elif sys.argv[1:] == ["selection-start"]:
        emit("simulator_selection_started", utc_now())
    elif sys.argv[1:] == ["selection-finish"]:
        emit("simulator_selection_finished", utc_now())
