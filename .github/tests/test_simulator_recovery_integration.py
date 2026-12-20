import importlib.util
import os
import subprocess
import sys
import tempfile
from copy import deepcopy
from pathlib import Path
import unittest

from test_publish_protected_simulator_status import Candidate
from test_testflight_pilot_workflow import JOBS, step_body, step_script
from test_verify_simulator_evidence import BASE, HEAD, MERGE, ROOT, RUN, TREE, VERIFIER


def load_script(name):
    spec = importlib.util.spec_from_file_location(name, ROOT / ".github/scripts" / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


# PR 76 job 156052474438 and PR 78 job 156106131627, with hosted paths sanitized.
FIXTURES = Path(__file__).with_name("fixtures")
RESULT = "/fixture/runner-temp/floodlight-simulator.xcresult"
HEADER = "Test session results, code coverage, and logs:"


class ObservedXcodeFailures(unittest.TestCase):
    def setUp(self):
        self.retry = load_script("simulator-retry")
        self.crash_log = (FIXTURES / "pr76-runner-crash.log").read_text()

    def matches(self, log, status=65):
        return self.retry.failure_matches(log, status, RESULT, 164)

    def test_real_pr76_failure_and_variable_pid(self):
        self.assertTrue(self.matches(self.crash_log))
        self.assertTrue(self.matches(self.crash_log.replace("(16678)", "(7)")))
        self.assertTrue(self.matches(self.crash_log.replace(HEADER, "").replace(RESULT, "")))
        self.assertFalse(self.matches(self.crash_log, status=1))

    def test_single_line_mutations_and_mixed_failures(self):
        changes = (
            ("Testing failed:", "Testing failed."),
            ("crashed while preparing", "crashed after preparing"),
            ("handleStalledWait:", "handleStalledWait"),
            ("** TEST FAILED **", "** BUILD FAILED **"),
            (HEADER, ""),
            (RESULT, ""),
            (RESULT, RESULT + "-elsewhere"),
            ("Executed 164 tests", "Executed 163 tests"),
            ("** TEST FAILED **", "Assertion failed\n** TEST FAILED **"),
        )
        for original, altered in changes:
            with self.subTest(original=original, altered=altered):
                self.assertFalse(self.matches(self.crash_log.replace(original, altered)))

    def test_real_pr78_launch_timeout_and_mixed_pr76_pr78_failures(self):
        timeout_log = (FIXTURES / "pr78-launch-timeout.log").read_text()
        self.assertFalse(self.matches(timeout_log))
        launch_failure = timeout_log.splitlines()[0]
        self.assertIn("Timed out while launching application via Xcode.", launch_failure)
        self.assertFalse(self.matches(launch_failure + "\n" + self.crash_log))


class CancellationAndPublication(unittest.TestCase):
    def setUp(self):
        self.cancellation = load_script("cancel-obsolete-simulator")
        self.candidate = Candidate()
        self.client = self.candidate
        self.client.cancel = self.cancel
        self.canceled = []
        self.current = dict(self.candidate.run, status="in_progress", conclusion=None,
                            run_attempt=1, pull_requests=[{"number": 57}])
        self.old_head = "9" * 40
        self.old = dict(
            self.current, id=RUN - 1, head_sha=self.old_head, run_number=4,
            created_at="2026-12-19T11:00:30Z",
        )
        self.release = dict(self.old, id=RUN - 2, event="workflow_dispatch")
        self.history = {"total_count": 2, "workflow_runs": [self.current, self.old]}
        self.history_path = (
            f"actions/workflows/{VERIFIER.WORKFLOW_ID}/runs"
            "?event=pull_request&branch=release%2F0.12.2&per_page=100&page=1"
        )
        self.client.responses.update({
            self.history_path: self.history,
            f"actions/runs/{RUN}": self.current,
            f"actions/runs/{RUN - 1}": self.old,
            f"actions/runs/{RUN - 2}": self.release,
        })
        self.event = {
            "action": "in_progress",
            "repository": {"id": VERIFIER.REPOSITORY_ID},
            "workflow_run": self.current,
        }

    def cancel(self, run_id):
        self.canceled.append(run_id)
        self.old["status"] = "completed"
        return True

    def run_cancellation(self):
        return self.cancellation.cancel_obsolete(self.client, self.event)

    def test_only_displaced_run_is_canceled_and_duplicate_event_does_not_repeat(self):
        self.assertEqual(self.run_cancellation(), [RUN - 1])
        self.assertEqual(self.run_cancellation(), [])
        self.assertEqual(self.canceled, [RUN - 1])
        self.event["workflow_run"] = self.release
        self.assertEqual(self.run_cancellation(), [])
        self.assertEqual(self.canceled, [RUN - 1])

    def test_displaced_completion_has_no_publication_authority(self):
        self.assertEqual(self.run_cancellation(), [RUN - 1])
        # The cancellation and the publisher can observe different points in the race.
        self.candidate.pull["head"]["sha"] = "8" * 40
        self.assertIsNone(self.candidate.run_publisher())
        self.candidate.publish.assert_not_called()

    def test_moving_base_and_closed_pull_request_block_cancellation(self):
        branch = self.client.responses["branches/main"]["commit"]
        branch["sha"] = HEAD
        self.assertEqual(self.run_cancellation(), [])
        branch["sha"] = BASE
        self.candidate.pull["state"] = "closed"
        self.assertEqual(self.run_cancellation(), [])
        self.assertEqual(self.canceled, [])

    def test_unavailable_or_partial_history_blocks_cancellation(self):
        self.history["total_count"] = 1000
        self.assertEqual(self.run_cancellation(), [])
        self.history["total_count"] = 4
        self.assertEqual(self.run_cancellation(), [])
        completed = [
            dict(self.old, id=100 + offset, run_number=100 + offset, status="completed")
            for offset in range(98)
        ]
        self.history.update(total_count=101, workflow_runs=[self.current, self.old, *completed])
        self.assertEqual(self.run_cancellation(), [])
        del self.client.responses[self.history_path]
        self.assertEqual(self.run_cancellation(), [])
        self.assertEqual(self.canceled, [])

    def test_ambiguous_or_missing_old_head_membership_blocks_cancellation(self):
        self.old["pull_requests"] = [{"number": 57}, {"number": 58}]
        self.assertEqual(self.run_cancellation(), [])
        self.old["pull_requests"] = []
        self.client.responses[f"commits/{self.old_head}/pulls?per_page=100"] = [self.candidate.pull]
        self.candidate.pull["commits"] = 1
        self.client.responses["pulls/57/commits?per_page=100&page=1"] = [{"sha": HEAD}]
        self.assertEqual(self.run_cancellation(), [])
        self.assertEqual(self.canceled, [])


class RetryEligibility(unittest.TestCase):
    def setUp(self):
        self.retry = load_script("simulator-retry")
        self.candidate = Candidate()
        self.run = self.candidate.run
        self.run.update(status="in_progress", conclusion=None, run_attempt=1)
        self.event = {
            "number": 57, "pull_request": deepcopy(self.candidate.pull),
            "repository": {"id": VERIFIER.REPOSITORY_ID},
            "sender": {"id": VERIFIER.OWNER_ID},
        }
        self.path = (
            f"actions/workflows/{VERIFIER.WORKFLOW_ID}/runs"
            f"?event=pull_request&head_sha={HEAD}&per_page=100&page=1"
        )
        self.history = {"total_count": 1, "workflow_runs": [self.run]}
        self.candidate.responses[self.path] = self.history

    def require_eligible(self):
        self.retry.require_eligible(self.candidate.api, RUN, MERGE, TREE, "refs/pull/57/merge", self.event)

    def test_original_unique_run_is_eligible(self):
        self.require_eligible()

    def test_rerun_release_and_ambiguous_association_are_ineligible(self):
        original = self.run.copy()
        for mutation in (
            {"run_attempt": 2},
            {"event": "workflow_dispatch"},
            {"pull_requests": [{"number": 57}, {"number": 58}]},
        ):
            with self.subTest(mutation=mutation):
                self.run.update(original | mutation)
                with self.assertRaises(self.retry.verifier.Rejection):
                    self.require_eligible()

    def test_duplicate_and_incomplete_history_are_ineligible(self):
        duplicate = dict(self.run, id=RUN + 1)
        for total, records in ((2, [self.run, duplicate]), (2, [self.run]), (1001, [self.run])):
            with self.subTest(total=total, records=len(records)):
                self.history.update(total_count=total, workflow_runs=records)
                with self.assertRaises(self.retry.verifier.Rejection):
                    self.require_eligible()
        del self.candidate.responses[self.path]
        with self.assertRaises(KeyError):
            self.require_eligible()

    def test_moved_base_or_closed_pr_is_ineligible(self):
        branch = self.candidate.responses["branches/main"]["commit"]
        branch["sha"] = HEAD
        with self.assertRaises(self.retry.verifier.Rejection):
            self.require_eligible()
        branch["sha"] = BASE
        self.candidate.pull["state"] = "closed"
        with self.assertRaises(self.retry.verifier.Rejection):
            self.require_eligible()


class RetryWorkflow(unittest.TestCase):
    def run_step(self, second_status, *, token="offline-token", assertion=False):
        with tempfile.TemporaryDirectory() as directory:
            temp = Path(directory)
            for name, script in {
                "git": 'echo "stub-commit-or-tree"',
                "xcrun": 'echo "27.2"',
                "xcodebuild": """
if [[ "$1" == -version ]]; then
    echo "Build version 27B52"
    exit 0
fi
[[ -z "${GH_TOKEN:-}${SIMULATOR_RETRY_TOKEN:-}" ]] || exit 99
echo "$*" >> "$RUNNER_TEMP/calls"
while [[ "$1" != -resultBundlePath ]]; do shift; done
mkdir "$2"
case "$2" in
    */floodlight-simulator-retry.xcresult) exit "$SECOND_STATUS" ;;
    *) cat "$XCODE_FIXTURE"; exit 65 ;;
esac
""",
                "python3": """
case "$*" in
    *"simulator-retry.py"*)
        [[ "$GH_TOKEN" == offline-token ]] || exit 1
        shift 2
        "$REAL_PYTHON" -B -c '
import importlib, pathlib, sys
sys.path.insert(0, ".github/scripts")
retry = importlib.import_module("simulator-retry")
log, status, result = sys.argv[1:4]
sys.exit(not retry.failure_matches(pathlib.Path(log).read_text(), int(status), result, 164))
' "$@"
        ;;
    *"testflight-simulator.py --fresh"*) echo fresh-device ;;
    *"testflight-simulator.py"*) echo original-device ;;
    *"simulator-timing.py observe"*) cat ;;
esac
""",
            }.items():
                executable = temp / name
                executable.write_text("#!/bin/bash\n" + script)
                executable.chmod(0o755)
            fixture = temp / "fixture.log"
            diagnostic = (FIXTURES / "pr76-runner-crash.log").read_text().replace(
                RESULT, f"{temp}/floodlight-simulator.xcresult",
            )
            if assertion:
                diagnostic = diagnostic.replace("Testing failed:", "Testing failed:\nAssertion failed")
            fixture.write_text(diagnostic)
            env = {
                **os.environ, "PATH": f"{temp}:{os.environ['PATH']}", "RUNNER_TEMP": directory,
                "GITHUB_OUTPUT": str(temp / "output"), "GITHUB_STEP_SUMMARY": str(temp / "summary"),
                "GITHUB_RUN_ID": "42", "GITHUB_RUN_ATTEMPT": "1",
                "TESTFLIGHT_XCODE_BUILD": "27B52", "TESTFLIGHT_IOS_SDK": "27.2",
                "SECOND_STATUS": str(second_status), "SIMULATOR_RETRY_TOKEN": token,
                "GH_TOKEN": "", "XCODE_FIXTURE": str(fixture), "REAL_PYTHON": sys.executable,
            }
            result = subprocess.run(
                ["bash", "-e", "-c", step_script("test", "Test on iOS simulator")],
                cwd=ROOT, env=env, capture_output=True, text=True, check=False, timeout=10,
            )
            self.assertTrue((temp / "floodlight-simulator.xcresult").is_dir())
            return (
                result, (temp / "calls").read_text().splitlines(),
                (temp / "output").read_text(), (temp / "summary").read_text(),
            )

    def test_retry_runs_exactly_twice_with_distinct_destinations_and_results(self):
        for status in (0, 65):
            with self.subTest(status=status):
                result, calls, output, summary = self.run_step(status)
                self.assertEqual(result.returncode, status, result.stderr)
                self.assertEqual(len(calls), 2)
                self.assertIn("id=original-device", calls[0])
                self.assertIn("/floodlight-simulator.xcresult ", calls[0])
                self.assertIn("id=fresh-device", calls[1])
                self.assertIn("/floodlight-simulator-retry.xcresult ", calls[1])
                self.assertIn("invocation 1 for run 42 attempt 1", summary)
                self.assertIn("invocation 2 for run 42 attempt 1", summary)
                if status == 0:
                    self.assertIn("simulator_id=fresh-device\n", output)
                    self.assertIn("result_name=floodlight-simulator-retry.xcresult\n", output)
                else:
                    self.assertNotIn("result_name=", output)

    def test_disabled_release_and_assertion_preserve_the_original_failure(self):
        simulator = step_body("test", "Test on iOS simulator")
        self.assertIn("github.event_name == 'pull_request' && github.run_attempt == 1", simulator)
        self.assertIn("vars.SIMULATOR_RETRY_DISABLED != 'true'", simulator)
        for params in ({"token": ""}, {"assertion": True}):
            with self.subTest(params=params):
                result, calls, output, _ = self.run_step(0, **params)
                self.assertEqual(result.returncode, 65, result.stderr)
                self.assertEqual(len(calls), 1)
                self.assertNotIn("result_name=", output)

    def test_uploads_and_signing_keep_their_separate_steps(self):
        self.assertEqual(JOBS["test"].count("uses: actions/upload-artifact@"), 1)
        self.assertIn("steps.simulator.outputs.result_name", step_body("test", "Record simulator evidence"))
        self.assertNotIn("Prepare signing assets", JOBS["test"])
        self.assertNotIn("Upload to App Store Connect", JOBS["test"])
        self.assertIn("needs: gate", JOBS["upload"])
        self.assertEqual(JOBS["upload"].count("name: Prepare signing assets"), 1)
        self.assertEqual(JOBS["upload"].count("name: Upload to App Store Connect"), 1)

    def test_kill_switches_exit_without_a_live_event_or_git_repository(self):
        with tempfile.TemporaryDirectory() as directory:
            for module, switch, expected in (
                ("cancel-obsolete-simulator", "SIMULATOR_CANCEL_DISABLED", 0),
                ("simulator-retry", "SIMULATOR_RETRY_DISABLED", 1),
            ):
                with self.subTest(module=module):
                    result = subprocess.run(
                        [sys.executable, "-B", ROOT / ".github/scripts" / f"{module}.py"],
                        cwd=directory,
                        env={switch: "true", "GITHUB_EVENT_NAME": "pull_request",
                             "GITHUB_RUN_ATTEMPT": "1", "GITHUB_REPOSITORY": VERIFIER.REPOSITORY,
                             "GH_TOKEN": "offline-token"},
                        capture_output=True, text=True, check=False, timeout=10,
                    )
                    self.assertEqual((result.returncode, result.stdout, result.stderr), (expected, "", ""))
