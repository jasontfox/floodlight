import json
from pathlib import Path
import runpy
import os
import re
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch


SCRIPT = Path(__file__).resolve().parents[1] / "scripts/simulator-timing.py"
MILESTONE = re.compile(rb"^Delivery timeline: (\w+) \d{4}-\d\d-\d\dT[\d:.]+Z$", re.M)
BUILD = b"Build description signature: sample\nPruneExplicitPrecompiledModules /sample\n"
RUNNER = b"2026-12-20 03:28:30.700660+0000 FloodlightUITests-Runner[14556:43576] [Default] Running tests...\n"


class SimulatorTimingTests(unittest.TestCase):
    def observe(self, raw, summary):
        result = subprocess.run(
            [sys.executable, "-B", SCRIPT, "observe", ""],
            input=raw,
            capture_output=True,
            check=True,
            env={**os.environ, "GITHUB_STEP_SUMMARY": str(summary)},
        )
        forwarded = b"".join(line for line in result.stdout.splitlines(keepends=True)
                             if not MILESTONE.fullmatch(line.rstrip(b"\r\n")))
        self.assertEqual(forwarded, raw)
        return [event.decode() for event in MILESTONE.findall(result.stdout)]

    def test_recorded_shapes_and_duplicate_suite_lines(self):
        raw = BUILD + RUNNER + (
            b"Test Suite 'FloodlightUITests.xctest' started at 2026-12-20 03:28:52.302.\n"
            b"Test Suite 'FloodlightUITests' started at 2026-12-20 03:28:52.303.\n"
            b"Test Suite 'FloodlightUITests.xctest' passed at 2026-12-20 03:32:09.540.\n"
            b"Test Suite 'FloodlightTests.xctest' started at 2026-12-20 03:32:14.903.\n"
            b"Test Suite 'FloodlightTests.xctest' failed at 2026-12-20 03:32:55.315.\n"
        )
        with tempfile.TemporaryDirectory() as temp:
            summary = Path(temp) / "summary"
            events = self.observe(raw, summary)
            self.assertEqual(MILESTONE.findall(summary.read_bytes().replace(b"- ", b"")),
                             [event.encode() for event in events])
        self.assertEqual(events, [
            "build_started", "build_finished", "runner_started", "ui_tests_started",
            "ui_tests_finished", "unit_tests_started", "unit_tests_finished",
        ])

    def test_build_failure_and_unavailable_summary(self):
        with tempfile.TemporaryDirectory() as temp:
            self.assertEqual(self.observe(BUILD + b"** TEST FAILED **\n", temp), ["build_started"])

    def test_no_inferred_build_markers_when_only_a_suite_starts(self):
        raw = b"Test Suite 'FloodlightTests.xctest' started at 2026-12-20 03:32:14.903.\n"
        with tempfile.TemporaryDirectory() as temp:
            self.assertEqual(self.observe(raw, Path(temp) / "summary"), [
                "runner_started", "unit_tests_started",
            ])

    def test_boot_observation_matches_selected_device(self):
        boot = runpy.run_path(str(SCRIPT))["watch_boot"]
        simulator_id = "12AB3456-1234-1234-1234-123456789012"

        def inventory(state):
            return json.dumps({"devices": {"runtime": [
                {"udid": "another-device", "state": "Booted"},
                {"udid": simulator_id, "state": state},
            ]}}).encode()

        stop = Mock()
        stop.is_set.return_value = False
        failed = Mock()
        failed.poll.return_value = 1
        status = Mock()
        status.poll.side_effect = [None, 0, 0]
        with patch("subprocess.check_output", side_effect=[
            subprocess.TimeoutExpired("simctl", 3), inventory("Booting"), inventory("Booted"),
        ]), patch("subprocess.Popen", side_effect=[failed, status]) as command, \
                patch.dict(os.environ, {"GITHUB_STEP_SUMMARY": "/"}), \
                patch("os.write") as output:
            boot(simulator_id, stop)
        self.assertEqual(command.call_count, 2)
        self.assertEqual(command.call_args.args[0], ["xcrun", "simctl", "bootstatus", simulator_id])
        self.assertEqual(
            [event for call in output.call_args_list for event in MILESTONE.findall(call.args[1])],
            [b"simulator_boot_started", b"simulator_ready"],
        )

    def test_boot_observer_reaps_unfinished_status_process(self):
        boot = runpy.run_path(str(SCRIPT))["watch_boot"]
        stop = Mock()
        stop.is_set.side_effect = [False, True]
        status = Mock()
        status.poll.return_value = None
        status.wait.side_effect = [subprocess.TimeoutExpired("simctl", 1), -9]
        with patch("subprocess.Popen", return_value=status), \
                patch("subprocess.check_output", return_value=b"{}"), patch("os.write") as output:
            boot("12AB3456-1234-1234-1234-123456789012", stop)
        status.terminate.assert_called_once()
        status.kill.assert_called_once()
        self.assertEqual(status.wait.call_count, 2)
        output.assert_not_called()

    def test_install_uses_earliest_action_log_interval(self):
        record = runpy.run_path(str(SCRIPT))["record_install"]
        first = {"title": "Installing built products", "startTime": 1780000000.25, "duration": 1.5}
        action = {"subsections": [
            first | {"startTime": first["startTime"] + 60},
            {"subsections": [
                first | {"duration": "unavailable"},
                first | {"title": "Installing private payload", "startTime": 100},
                first,
            ]},
        ]}
        with patch("subprocess.check_output", return_value=json.dumps(action)) as query, \
                patch.dict(record.__globals__, {"emit": Mock()}) as scope:
            record("test.xcresult")
            self.assertEqual([call.args for call in scope["emit"].call_args_list], [
                ("install_started", "2026-05-28T20:26:40.250Z"),
                ("install_finished", "2026-05-28T20:26:41.750Z"),
            ])
        self.assertEqual(query.call_args.args[0],
                         ["xcrun", "xcresulttool", "get", "log", "--path", "test.xcresult", "--type", "action"])

    def test_install_ignores_missing_or_invalid_action_log(self):
        record = runpy.run_path(str(SCRIPT))["record_install"]
        with patch("subprocess.check_output", side_effect=[
            FileNotFoundError(), subprocess.TimeoutExpired("xcresulttool", 15), b"malformed", b"{}",
        ]), patch.dict(record.__globals__, {"emit": Mock()}) as scope:
            for _ in range(4):
                record("test.xcresult")
            scope["emit"].assert_not_called()

    def test_test_step_preserves_xcodebuild_status(self):
        workflow = SCRIPT.parents[1] / "workflows/internal-testflight.yml"
        body = workflow.read_text().split("          set -o pipefail\n", 1)[1]
        command = body.split("      # A recording error", 1)[0]
        for xcode_status, observer_status in ((0, 0), (65, 0), (0, 1), (65, 1)):
            result = subprocess.run(
                ["bash", "-ec", f"""set -o pipefail
                xcodebuild() {{ printf '%s\n' 'xcodebuild output'; return {xcode_status}; }}
                python3() {{
                    if [[ $3 == install ]]; then return 1; fi
                    if [[ {observer_status} == 0 ]]; then cat; else return 1; fi
                }}
                {command}"""],
                capture_output=True,
            )
            self.assertEqual(result.returncode, xcode_status, result.stderr)
            self.assertEqual(result.stdout, b"xcodebuild output\n")
