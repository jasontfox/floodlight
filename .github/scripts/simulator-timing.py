"""Forward xcodebuild output and record observed hosted simulator milestones."""

from datetime import datetime, timezone
import json
import os
import re
import subprocess
import sys
from threading import Event, Thread


RUNNER = re.compile(
    rb"^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d+\+\d{4} "
    rb"Floodlight(?:UI)?Tests-Runner\[\d+:\d+\] \[Default\] Running tests\.\.\.$"
)
SUITE = re.compile(
    rb"^Test Suite 'Floodlight(UI)?Tests\.xctest' "
    rb"(started|passed|failed) at \d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d+\.$"
)


def utc_timestamp(at):
    return at.isoformat(timespec="milliseconds").replace("+00:00", "Z")


def utc_now():
    return utc_timestamp(datetime.now(timezone.utc))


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


def selected_state(simulator_id):
    try:
        inventory = json.loads(subprocess.check_output(
            ["xcrun", "simctl", "list", "devices", "--json"],
            stderr=subprocess.DEVNULL, timeout=3,
        ))
        return next((device["state"]
                     for devices in inventory["devices"].values()
                     for device in devices if device["udid"] == simulator_id), None)
    except (OSError, ValueError, AttributeError, KeyError, TypeError, subprocess.SubprocessError):
        return None


def watch_boot(simulator_id, stop):
    if not re.fullmatch(r"[a-fA-F0-9]{8}(?:-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}", simulator_id):
        return
    status = None
    started = False
    try:
        while not stop.is_set():
            if status is None:
                # Without -b this waits for boot completion without requesting boot.
                status = subprocess.Popen(
                    ["xcrun", "simctl", "bootstatus", simulator_id],
                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                )
            if not started and selected_state(simulator_id) == "Booting":
                emit("simulator_boot_started", utc_now())
                started = True
            result = status.poll()
            if result == 0:
                emit("simulator_ready", utc_now())
                return
            if result is not None:
                status = None
            stop.wait(1)
    except OSError:
        return
    finally:
        if status is not None and status.poll() is None:
            status.terminate()
            try:
                status.wait(timeout=1)
            except subprocess.TimeoutExpired:
                status.kill()
                status.wait()


def install_interval(action_log):
    intervals = []
    pending = [action_log]
    while pending:
        section = pending.pop()
        if not isinstance(section, dict):
            continue
        subsections = section.get("subsections")
        if isinstance(subsections, list):
            pending.extend(subsections)
        if section.get("title") != "Installing built products":
            continue
        start = section.get("startTime")
        duration = section.get("duration")
        if type(start) not in (int, float) or type(duration) not in (int, float):
            continue
        if not start > 0 or not duration > 0:
            continue
        try:
            intervals.append((
                datetime.fromtimestamp(start, timezone.utc),
                datetime.fromtimestamp(start + duration, timezone.utc),
            ))
        except (ValueError, OverflowError, OSError):
            continue
    # Repeated install phases can straddle test execution. Report a single interval.
    return min(intervals, default=None)


def record_install(bundle):
    try:
        action_log = json.loads(subprocess.check_output(
            ["xcrun", "xcresulttool", "get", "log", "--path", bundle, "--type", "action"],
            stderr=subprocess.DEVNULL, timeout=15,
        ))
    except (OSError, ValueError, RecursionError, subprocess.SubprocessError):
        return
    interval = install_interval(action_log)
    if interval:
        emit("install_started", utc_timestamp(interval[0]))
        emit("install_finished", utc_timestamp(interval[1]))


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
        stop = Event()
        observer = Thread(target=watch_boot, args=(sys.argv[2], stop))
        observer.start()
        try:
            observe()
        finally:
            stop.set()
            observer.join()
    elif len(sys.argv) == 3 and sys.argv[1] == "install":
        record_install(sys.argv[2])
    elif sys.argv[1:] == ["selection-start"]:
        emit("simulator_selection_started", utc_now())
    elif sys.argv[1:] == ["selection-finish"]:
        emit("simulator_selection_finished", utc_now())
