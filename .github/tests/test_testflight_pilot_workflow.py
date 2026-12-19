import itertools
import os
from pathlib import Path
import re
import runpy
import subprocess
import tempfile
import textwrap
import unittest
from unittest.mock import patch


GITHUB = Path(__file__).resolve().parents[1]
WORKFLOW = (GITHUB / "workflows/internal-testflight.yml").read_text()
JOBS = dict(re.findall(
    r"(?ms)^  ([a-z_]+):\n(.*?)(?=^  [a-z_]+:\n|\Z)", WORKFLOW.split("\njobs:\n", 1)[1],
))
RERUN = runpy.run_path(str(GITHUB / "scripts/testflight-rerun.py"))


def step_body(job, step):
    body = JOBS[job].split(f"      - name: {step}\n", 1)[1]
    return body.split("\n      - ", 1)[0]


def step_script(job, step):
    return textwrap.dedent(step_body(job, step).split("        run: |\n", 1)[1])


def run_step(script, *, break_summary=False, **env):
    with tempfile.TemporaryDirectory() as directory:
        output = Path(directory) / "output"
        summary = Path(directory) / "summary"
        output.touch()
        if break_summary:
            summary.mkdir()
        else:
            summary.touch()
        run = subprocess.run(
            ["bash", "-e", "-c", script],
            cwd=directory,
            env={**os.environ, **env, "GITHUB_OUTPUT": str(output), "GITHUB_STEP_SUMMARY": str(summary)},
            capture_output=True,
            text=True,
            check=False,
        )
        return run, output.read_text(), "" if break_summary else summary.read_text()


class PilotWorkflowTests(unittest.TestCase):
    def test_gate_evaluates_skips_and_only_accepts_coverage(self):
        self.assertIn("needs: [evidence, test]", JOBS["gate"])
        self.assertIn("if: ${{ !cancelled() }}", JOBS["gate"])
        self.assertIn("needs: evidence", JOBS["test"])
        self.assertIn("if: needs.evidence.outputs.decision == 'fresh'", JOBS["test"])
        script = step_script("gate", "Require simulator coverage")
        accepted = {("success", "fresh", "success"), ("success", "reuse", "skipped")}
        results = ("success", "skipped", "failure", "cancelled")
        for evidence, decision, test in itertools.product(results, ("fresh", "reuse", ""), results):
            with self.subTest(evidence=evidence, decision=decision, test=test):
                run, output, summary = run_step(
                    script, EVIDENCE_RESULT=evidence, DECISION=decision, TEST_RESULT=test,
                    AUTHORIZED="true",
                )
                self.assertEqual(summary, "")
                if (evidence, decision, test) in accepted:
                    self.assertEqual(run.returncode, 0)
                    self.assertEqual(output, "authorized=true\n")
                else:
                    self.assertEqual(run.returncode, 1)
                    self.assertEqual(output, "")

    def test_ordinary_fresh_checks_do_not_authorize_upload(self):
        script = step_script("gate", "Require simulator coverage")
        run, output, _ = run_step(
            script, EVIDENCE_RESULT="success", DECISION="fresh", TEST_RESULT="success", AUTHORIZED="",
        )
        self.assertEqual(run.returncode, 0)
        self.assertEqual(output, "")

    def test_bootstrap_falls_back_for_pull_requests_only(self):
        script = step_script("evidence", "Select hosted proof or fresh tests")
        for event in ("pull_request", "push", "workflow_dispatch"):
            with self.subTest(event=event):
                run, output, _ = run_step(
                    script, GITHUB_REPOSITORY="jasontfox/floodlight",
                    TESTFLIGHT_REPOSITORY="jasontfox/floodlight", GITHUB_EVENT_NAME=event,
                )
                if event != "pull_request":
                    self.assertNotEqual(run.returncode, 0)
                    self.assertEqual(output, "")
                else:
                    self.assertEqual(run.returncode, 0)
                    self.assertEqual(output, "decision=fresh\n")

        intent = step_script("evidence", "Verify release intent")
        run, output, _ = run_step(
            intent, GITHUB_REPOSITORY="jasontfox/floodlight", TESTFLIGHT_REPOSITORY="jasontfox/floodlight",
        )
        self.assertNotEqual(run.returncode, 0)
        self.assertEqual(output, "")

    def test_main_triggers_and_default_dry_run(self):
        triggers = WORKFLOW.split("\non:\n", 1)[1].split("\npermissions:", 1)[0]
        self.assertIn('  pull_request:\n    branches: ["main"]\n', triggers)
        self.assertEqual(
            re.findall(r"(?m)^  ([a-z_]+):", triggers),
            ["pull_request", "workflow_dispatch"],
        )
        self.assertRegex(
            triggers,
            r"(?m)^      dry_run:\n        description: .+\n        type: boolean\n        default: true$",
        )

    def test_upload_and_notes_require_protected_owner_dispatch(self):
        for job in ("upload", "notes"):
            condition = re.search(r"(?m)^    if: >-\n((?:      .+\n)+)", JOBS[job])[1]
            with self.subTest(job=job):
                for clause in (
                    "!cancelled()",
                    "github.repository == 'jasontfox/floodlight'",
                    "github.ref == 'refs/heads/main'",
                    "github.ref_protected",
                    "vars.TESTFLIGHT_UPLOAD_ENABLED == 'true'",
                    "github.event_name == 'workflow_dispatch' &&\n      toJSON(inputs.dry_run) == 'false' &&",
                    "github.actor_id == '4161622'",
                    "github.triggering_actor == 'jasontfox'",
                ):
                    self.assertIn(clause, condition)
                self.assertNotIn("||", condition)
                self.assertIn('environment: "testflight"', JOBS[job])
        self.assertIn("needs.gate.result == 'success'", JOBS["upload"])
        self.assertIn("needs.gate.outputs.authorized == 'true'", JOBS["upload"])
        self.assertIn("needs: upload", JOBS["notes"])
        self.assertIn("needs.upload.outputs.marketing_version == inputs.version", JOBS["notes"])
        self.assertNotIn("testflight-rerun.py", JOBS["notes"])

    def test_trusted_intent_and_rerun_checks_precede_secret_steps(self):
        upload = JOBS["upload"]
        repeat_intent, signing = upload.split("      - name: Prepare signing assets", 1)
        self.assertIn("ref: ${{ github.sha }}\n          path: source", repeat_intent)
        self.assertIn("ref: refs/heads/main\n          path: trusted-policy", repeat_intent)
        self.assertIn("working-directory: trusted-policy", repeat_intent)
        self.assertIn("testflight-rerun.py", repeat_intent)
        self.assertIn("check-testflight-intent.py", repeat_intent)
        self.assertNotIn("secrets.", repeat_intent)
        self.assertIn("TESTFLIGHT_EXPECTED_VERSION: ${{ inputs.version }}", signing)
        self.assertIn("check-testflight-intent.py", JOBS["evidence"])
        self.assertNotIn("inputs.dry_run", JOBS["evidence"] + JOBS["test"] + JOBS["gate"])
        self.assertNotIn("secrets.", JOBS["evidence"] + JOBS["test"] + JOBS["gate"])


class SimulatorSummaryTests(unittest.TestCase):
    step = "Write simulator decision summary"
    fields = {
        "EVENT_NAME": "pull_request",
        "RUN_REF": "refs/pull/17/merge",
        "PR_BASE": "main",
        "REF_PROTECTED": "false",
        "CANDIDATE_SHA": "a" * 40,
        "EVIDENCE_RESULT": "success",
        "DECISION": "fresh",
        "TEST_RESULT": "success",
        "COVERAGE_RESULT": "success",
        "FRESH_TREE": "b" * 40,
        "ARTIFACT_RECORD_RESULT": "success",
        "ARTIFACT_UPLOAD_RESULT": "success",
        "REUSED_TREE": "c" * 40,
        "SOURCE_RUN": "100",
        "SOURCE_ATTEMPT": "2",
    }

    def render(self, **env):
        run, output, summary = run_step(step_script("gate", self.step), **(self.fields | env))
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertEqual(output, "")
        self.assertEqual(run.stdout, summary)
        heading, blank, columns, separator, *lines = summary.splitlines()
        self.assertEqual((heading, blank), ("## Simulator decision", ""))
        self.assertRegex(columns, r"^\| [^|]+ \| [^|]+ \|$")
        self.assertRegex(separator, r"^\|\s*-+\s*\|\s*-+\s*\|$")
        self.assertEqual(len(lines), 16)
        rows = {}
        for line in lines:
            match = re.fullmatch(r"\| ([^|]+) \| ([^|]+) \|", line)
            self.assertIsNotNone(match, line)
            label, value = match.groups()
            self.assertNotIn(label, rows)
            rows[label] = value
        return rows

    def test_summary_step_runs_after_failure_and_uses_actual_outcomes(self):
        gate = JOBS["gate"]
        self.assertIn("runs-on: ubuntu-latest", gate)
        self.assertIn('runs-on: "xcode-27"', JOBS["test"])
        self.assertLess(gate.index("Require simulator coverage"), gate.index(self.step))
        writer = step_body("gate", self.step).split("        run: |\n", 1)[0]
        self.assertIn("        if: ${{ !cancelled() }}\n", writer)
        self.assertIn("        continue-on-error: true\n", writer)
        sources = {
            "EVENT_NAME": "github.event_name",
            "RUN_REF": "github.ref",
            "PR_BASE": "github.base_ref",
            "REF_PROTECTED": "github.ref_protected",
            "CANDIDATE_SHA": "github.sha",
            "EVIDENCE_RESULT": "needs.evidence.result",
            "DECISION": "needs.evidence.outputs.decision",
            "TEST_RESULT": "needs.test.result",
            "COVERAGE_RESULT": "steps.verify.outcome",
            "FRESH_TREE": "needs.test.outputs.checkout_tree",
            "ARTIFACT_RECORD_RESULT": "needs.test.outputs.artifact_record_result",
            "ARTIFACT_UPLOAD_RESULT": "needs.test.outputs.artifact_upload_result",
            "REUSED_TREE": "needs.evidence.outputs.tested_tree",
            "SOURCE_RUN": "needs.evidence.outputs.source_run",
            "SOURCE_ATTEMPT": "needs.evidence.outputs.source_attempt",
        }
        simulator = step_body("test", "Test on iOS simulator")
        recorder = step_body("test", "Record simulator evidence")
        uploader = step_body("test", "Upload simulator evidence")
        self.assertIn("        if: success() && steps.evidence.outcome == 'success'\n", uploader)
        self.assertIn("        continue-on-error: true\n", recorder)
        self.assertIn("        continue-on-error: true\n", uploader)
        self.assertIn("name: simulator-evidence-${{ github.run_attempt }}", uploader)
        self.assertIn("        id: upload\n", uploader)
        self.assertLess(simulator.index("HEAD^{tree}"), simulator.index("xcodebuild test"))
        for mapping in (
            "checkout_tree: ${{ steps.simulator.outputs.checkout_tree }}",
            "artifact_record_result: ${{ steps.evidence.outcome }}",
            "artifact_upload_result: ${{ steps.upload.outcome }}",
        ):
            self.assertIn(mapping, JOBS["test"])
        self.assertEqual(
            dict(re.findall(r"(?m)^          ([A-Z_]+): \$\{\{ (.+) \}\}$", writer)),
            sources,
        )

    def test_fresh_pull_request_summary(self):
        self.assertEqual(self.render(), {
            "Event": "pull_request",
            "Run ref": "refs/pull/17/merge",
            "PR base": "main",
            "Run ref protected": "false",
            "Candidate commit": "a" * 40,
            "Evidence selection": "fresh",
            "Selection reason": "No prior hosted result was reused.",
            "Evidence job": "success",
            "Simulator job": "success",
            "Checkout tree": "b" * 40,
            "Reused tested tree": "Unset",
            "Reused source": "Unset",
            "Artifact recording": "success",
            "Artifact upload": "success",
            "Coverage gate": "success",
            "Coverage reason": "Coverage requirements met.",
        })

    def test_reused_dispatch_summary(self):
        rows = self.render(
            EVENT_NAME="workflow_dispatch", RUN_REF="refs/heads/main", PR_BASE="",
            REF_PROTECTED="true", DECISION="reuse", TEST_RESULT="skipped",
        )
        self.assertEqual(rows["Event"], "workflow_dispatch")
        self.assertEqual(rows["Run ref"], "refs/heads/main")
        self.assertEqual(rows["PR base"], "Unset")
        self.assertEqual(rows["Run ref protected"], "true")
        self.assertEqual(rows["Evidence selection"], "reuse")
        self.assertEqual(rows["Selection reason"], "Hosted evidence matched this tree.")
        self.assertEqual(rows["Simulator job"], "skipped")
        self.assertEqual(rows["Reused tested tree"], "c" * 40)
        self.assertEqual(
            rows["Reused source"],
            "[Run 100, attempt 2](https://github.com/jasontfox/floodlight/actions/runs/100/attempts/2)",
        )
        for field in ("Checkout tree", "Artifact recording", "Artifact upload"):
            self.assertEqual(rows[field], "Unset")
        self.assertEqual(rows["Coverage gate"], "success")
        self.assertEqual(rows["Coverage reason"], "Coverage requirements met.")

    def test_reuse_requires_complete_valid_provenance(self):
        for field, malformed in (
            ("SOURCE_RUN", "100\n"),
            ("SOURCE_ATTEMPT", "2](https://example.com)"),
            ("REUSED_TREE", "C" * 40),
        ):
            for value, label in (("", "Unset"), (malformed, "Unexpected")):
                with self.subTest(field=field, value=value):
                    rows = self.render(DECISION="reuse", TEST_RESULT="skipped", **{field: value})
                    self.assertEqual(rows["Reused source"], label)

    def test_failed_evidence_and_failed_fresh_tests_remain_visible(self):
        rows = self.render(
            EVIDENCE_RESULT="failure", DECISION="", TEST_RESULT="skipped", COVERAGE_RESULT="failure",
        )
        self.assertEqual(rows["Evidence selection"], "Unset")
        self.assertEqual(rows["Selection reason"], "See Select simulator evidence for the reason.")
        self.assertEqual(rows["Evidence job"], "failure")
        self.assertEqual(rows["Simulator job"], "skipped")
        self.assertEqual(rows["Checkout tree"], "Unset")
        self.assertEqual(rows["Coverage gate"], "failure")
        self.assertEqual(rows["Coverage reason"], "Evidence selection did not succeed.")

        rows = self.render(
            TEST_RESULT="failure", ARTIFACT_RECORD_RESULT="skipped",
            ARTIFACT_UPLOAD_RESULT="skipped", COVERAGE_RESULT="failure",
        )
        self.assertEqual(rows["Checkout tree"], "b" * 40)
        self.assertEqual(rows["Simulator job"], "failure")
        self.assertEqual(rows["Artifact upload"], "skipped")
        self.assertEqual(rows["Coverage gate"], "failure")
        self.assertEqual(rows["Coverage reason"], "Simulator tests did not succeed.")

    def test_artifact_failures_leave_fresh_coverage_success_visible(self):
        for recorder, uploader in (("failure", "skipped"), ("success", "failure")):
            with self.subTest(recorder=recorder, uploader=uploader):
                rows = self.render(ARTIFACT_RECORD_RESULT=recorder, ARTIFACT_UPLOAD_RESULT=uploader)
                self.assertEqual(rows["Artifact recording"], recorder)
                self.assertEqual(rows["Artifact upload"], uploader)
                self.assertEqual(rows["Coverage gate"], "success")
                self.assertEqual(rows["Coverage reason"], "Coverage requirements met.")

    def test_malformed_fields_use_fixed_labels(self):
        fields = {
            "EVENT_NAME": ("Event", "push"),
            "RUN_REF": ("Run ref", "refs/heads/topic|status"),
            "PR_BASE": ("PR base", "main\n"),
            "REF_PROTECTED": ("Run ref protected", "TRUE"),
            "CANDIDATE_SHA": ("Candidate commit", "A" * 40),
            "DECISION": ("Evidence selection", "fresh|extra"),
            "EVIDENCE_RESULT": ("Evidence job", "success\n"),
            "TEST_RESULT": ("Simulator job", "passed"),
            "COVERAGE_RESULT": ("Coverage gate", "passed"),
            "FRESH_TREE": ("Checkout tree", "b" * 41),
            "ARTIFACT_RECORD_RESULT": ("Artifact recording", "success|other"),
            "ARTIFACT_UPLOAD_RESULT": ("Artifact upload", "done"),
        }
        for field, (label, malformed) in fields.items():
            for value, expected in ((malformed, "Unexpected"), ("", "Unset")):
                with self.subTest(field=field, value=value):
                    rows = self.render(**{field: value})
                    self.assertEqual(rows[label], expected)

    def test_coverage_reason_follows_actual_step_outcome(self):
        for outcome, reason in (
            ("failure", "The simulator result did not meet the coverage gate."),
            ("skipped", "Coverage was not confirmed."),
            ("cancelled", "Coverage was not confirmed."),
            ("invalid", "Coverage was not confirmed."),
            ("", "Coverage was not confirmed."),
        ):
            with self.subTest(outcome=outcome):
                rows = self.render(COVERAGE_RESULT=outcome)
                self.assertEqual(rows["Coverage reason"], reason)

    def test_unwritable_summary_warns_after_gate_success_or_failure(self):
        gate = step_script("gate", "Require simulator coverage")
        writer = step_script("gate", self.step)
        for test_result, exit_code, coverage, authorization in (
            ("success", 0, "success", "authorized=true\n"),
            ("failure", 1, "failure", ""),
        ):
            with self.subTest(test_result=test_result):
                env = self.fields | {"TEST_RESULT": test_result, "COVERAGE_RESULT": coverage}
                run, output, _ = run_step(gate, AUTHORIZED="true", break_summary=True, **env)
                self.assertEqual(run.returncode, exit_code)
                self.assertEqual(output, authorization)
                report, output, _ = run_step(writer, break_summary=True, **env)
                self.assertIn("::warning", report.stdout + report.stderr)
                self.assertEqual(output, "")


class PilotRerunTests(unittest.TestCase):
    def test_new_jobs_are_known_but_prior_upload_attempts_still_block(self):
        check = RERUN["check_attempt"]
        job = {"run_id": 100, "head_sha": "f" * 40, "status": "completed", "conclusion": "success"}
        evidence = dict(job, name="Select simulator evidence")
        gate = dict(job, name="Simulator gate")
        upload = dict(job, name="Upload internal TestFlight build", runner_id=1)
        for upload_step, allowed in (("skipped", True), ("success", False), ("failure", False)):
            jobs = [evidence, gate, dict(
                upload, conclusion="failure",
                steps=[{"name": "Upload to App Store Connect", "status": "completed", "conclusion": upload_step}],
            )]
            with self.subTest(upload_step=upload_step), patch.dict(
                check.__globals__, {"github_api": lambda _: {"jobs": jobs, "total_count": len(jobs)}},
            ):
                if allowed:
                    check(100, "f" * 40, 1)
                else:
                    with self.assertRaisesRegex(ValueError, "may have reached"):
                        check(100, "f" * 40, 1)


if __name__ == "__main__":
    unittest.main()
