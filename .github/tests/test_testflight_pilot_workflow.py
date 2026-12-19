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


def step_script(job, step):
    body = JOBS[job].split(f"      - name: {step}\n", 1)[1]
    body = body.split("\n      - ", 1)[0]
    return textwrap.dedent(body.split("        run: |\n", 1)[1])


def run_step(script, **env):
    with tempfile.TemporaryDirectory() as directory:
        output = Path(directory) / "output"
        summary = Path(directory) / "summary"
        output.touch()
        summary.touch()
        run = subprocess.run(
            ["bash", "-e", "-c", script],
            cwd=directory,
            env={**os.environ, **env, "GITHUB_OUTPUT": str(output), "GITHUB_STEP_SUMMARY": str(summary)},
            capture_output=True,
            text=True,
            check=False,
        )
        return run, output.read_text(), summary.read_text()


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
                    AUTHORIZED="true", SOURCE_RUN="100", SOURCE_ATTEMPT="2", TESTED_TREE="f" * 40,
                )
                if (evidence, decision, test) in accepted:
                    self.assertEqual(run.returncode, 0)
                    self.assertEqual(output, "authorized=true\n")
                    if decision == "fresh":
                        self.assertIn("The fresh simulator suite passed", summary)
                    else:
                        self.assertIn("/actions/runs/100/attempts/2", summary)
                        self.assertIn("f" * 40, summary)
                else:
                    self.assertNotEqual(run.returncode, 0)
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
