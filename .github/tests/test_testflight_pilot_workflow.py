import itertools
import json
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


def run_step(script, *, break_summary=False, event_json=None, **env):
    with tempfile.TemporaryDirectory() as directory:
        output = Path(directory) / "output"
        summary = Path(directory) / "summary"
        event_path = Path(directory) / "event.json"
        if event_json is not None:
            event_path.write_text(event_json)
        output.touch()
        if break_summary:
            summary.mkdir()
        else:
            summary.touch()
        run = subprocess.run(
            ["bash", "-e", "-c", script],
            cwd=directory,
            env={
                **os.environ, **env,
                "GITHUB_EVENT_PATH": str(event_path),
                "GITHUB_OUTPUT": str(output),
                "GITHUB_STEP_SUMMARY": str(summary),
            },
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

    def test_documentation_only_gate_accepts_pull_requests_without_authorizing_upload(self):
        script = step_script("gate", "Require simulator coverage")
        self.assertIn("name: Accept documentation-only merge ${{ github.sha }}", JOBS["gate"])
        for event, authorized, expected in (
            ("pull_request", "", 0),
            ("pull_request", "true", 1),
            ("workflow_dispatch", "", 1),
        ):
            with self.subTest(event=event, authorized=authorized):
                run, output, _ = run_step(
                    script, EVIDENCE_RESULT="success", DECISION="documentation-only", TEST_RESULT="skipped",
                    AUTHORIZED=authorized, GITHUB_EVENT_NAME=event,
                )
                self.assertEqual(run.returncode, expected)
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
            with self.subTest(job=job):
                self.assertIn('environment: "testflight"', JOBS[job])
        self.assertIn("needs: gate", JOBS["upload"])
        self.assertIn("needs: upload", JOBS["notes"])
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
        coverage_authority = JOBS["gate"].split("      - name: Write simulator decision summary", 1)[0]
        self.assertNotIn("inputs.dry_run", JOBS["evidence"] + JOBS["test"] + coverage_authority)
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

    def test_documentation_summary_explains_skipped_simulator(self):
        rows = self.render(DECISION="documentation-only", TEST_RESULT="skipped")
        self.assertEqual(rows["Evidence selection"], "documentation-only")
        self.assertIn("Only documentation changed", rows["Selection reason"])
        self.assertEqual(rows["Simulator job"], "skipped")
        self.assertEqual(rows["Reused source"], "Unset")
        self.assertIn("Simulator tests skipped", rows["Coverage reason"])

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


class TestFlightSummaryTests(unittest.TestCase):
    gate_step = "Write TestFlight decision summary"
    upload_step = "Write TestFlight upload summary"
    notes_step = "Write What to Test summary"
    gate_fields = {
        "DELIVERY_EVENT": ("github.event_name", "Delivery event", "workflow_dispatch"),
        "DELIVERY_REPOSITORY": (
            "github.repository == 'jasontfox/floodlight'", "Canonical repository", "true",
        ),
        "DELIVERY_REF": ("github.ref == 'refs/heads/main'", "Exact release ref", "true"),
        "DELIVERY_PROTECTED": ("github.ref_protected", "Ref protected", "true"),
        "DELIVERY_OWNER": ("github.actor_id == '4161622'", "Owner actor", "true"),
        "DELIVERY_TRIGGER": ("github.triggering_actor == 'jasontfox'", "Owner triggering actor", "true"),
        "DELIVERY_DRY_RUN": ("toJSON(inputs.dry_run)", "Dry run", "false"),
        "DELIVERY_UPLOAD_ENABLED": (None, "Upload switch", "true"),
        "INTENT_RESULT": ("needs.evidence.outputs.intent_result", "Release intent", "success"),
        "PROOF_RESULT": ("needs.evidence.outputs.proof_result", "Evidence selection", "success"),
        "GATE_RESULT": ("steps.verify.outcome", "Simulator gate", "success"),
        "GATE_AUTHORIZED": ("steps.verify.outputs.authorized", "Gate authorization", "true"),
    }
    upload_fields = {
        "RERUN_RESULT": ("steps.rerun_guard.outcome", "Rerun guard", "skipped"),
        "AUTHORIZATION_RESULT": ("steps.authorization.outcome", "Release recheck", "success"),
        "SIGNING_RESULT": ("steps.signing_assets.outcome", "Signing preparation", "success"),
        "ARCHIVE_RESULT": ("steps.archive.outcome", "Archive verification", "success"),
        "UPLOAD_RESULT": ("steps.upload.outcome", "App Store Connect upload", "success"),
        "CLEANUP_RESULT": ("steps.cleanup.outcome", "Signing cleanup", "success"),
        "UPLOAD_JOB_RESULT": ("job.status", "Upload job status", "success"),
        "ARCHIVE_VERSION": ("steps.archive.outputs.marketing_version", "Verified version", "0.12.7"),
        "ARCHIVE_BUILD": ("steps.archive.outputs.build_number", "Verified build", "1050"),
        "ARCHIVE_HAS_NOTES": ("steps.archive.outputs.has_notes", "Notes present", "true"),
        "NOTES_VERSION_MATCH": ("steps.archive.outputs.marketing_version == inputs.version", None, "true"),
    }
    notes_fields = {
        "NOTES_VERSION": ("needs.upload.outputs.marketing_version", "Verified version", "0.12.7"),
        "NOTES_BUILD": ("needs.upload.outputs.build_number", "Verified build", "1050"),
        "NOTES_RESULT": ("steps.publish_notes.outcome", "Notes publication", "success"),
    }

    def reporter_sources(self, job, step, fields):
        body = step_body(job, step)
        header = body.split("        run: |\n", 1)[0]
        self.assertEqual(re.findall(r"(?m)^        if: (.+)$", header), ["${{ !cancelled() }}"])
        self.assertIn("        continue-on-error: true\n", header)
        self.assertNotRegex(body, r"secrets\.|github\.token|GITHUB_TOKEN|GH_TOKEN|GITHUB_OUTPUT")
        keys = re.findall(r"(?m)^          ([A-Z_]+): ", header)
        self.assertCountEqual(keys, fields.keys())
        folded = re.sub(r": >-\n +", ": ", header)
        folded = re.sub(r"\n {12,}", " ", folded)
        sources = dict(re.findall(r"(?m)^          ([A-Z_]+): \$\{\{ (.+) \}\}$", folded))
        self.assertEqual(set(sources), set(fields))
        for field, (source, _, _) in fields.items():
            if source is not None:
                self.assertEqual(sources[field], source, field)
        return sources

    def test_reporters_observe_exact_release_guards(self):
        gate = self.reporter_sources("gate", self.gate_step, self.gate_fields)
        upload = self.reporter_sources("upload", self.upload_step, self.upload_fields)
        self.reporter_sources("notes", self.notes_step, self.notes_fields)
        upload_switch = "vars.TESTFLIGHT_UPLOAD_ENABLED == 'true'"
        self.assertEqual(
            gate["DELIVERY_UPLOAD_ENABLED"],
            f"{upload_switch} && 'true' || "
            "vars.TESTFLIGHT_UPLOAD_ENABLED == 'false' && 'false' || "
            "vars.TESTFLIGHT_UPLOAD_ENABLED == '' && 'Unset' || 'Unexpected'",
        )
        shared = {
            "!cancelled()",
            gate["DELIVERY_REPOSITORY"],
            gate["DELIVERY_REF"],
            gate["DELIVERY_PROTECTED"],
            gate["DELIVERY_OWNER"],
            gate["DELIVERY_TRIGGER"],
            f"{gate['DELIVERY_EVENT']} == 'workflow_dispatch'",
            f"{gate['DELIVERY_DRY_RUN']} == 'false'",
            upload_switch,
        }
        clauses = {
            "upload": {
                "needs.gate.result == 'success'",
                "needs.gate.outputs.authorized == 'true'",
            },
            "notes": {
                "needs.upload.result == 'success'",
                f"{upload['ARCHIVE_HAS_NOTES'].replace('steps.archive', 'needs.upload')} == 'true'",
                upload["NOTES_VERSION_MATCH"].replace("steps.archive", "needs.upload"),
            },
        }
        for job, extra in clauses.items():
            with self.subTest(job=job):
                condition = re.search(r"(?m)^    if: >-\n((?:      .+\n)+)", JOBS[job])[1]
                actual = [clause.strip() for clause in condition.split("&&")]
                self.assertCountEqual(actual, shared | extra)

        rerun = "Verify TestFlight rerun eligibility"
        recheck = "Recheck release intent before signing"
        signing = "Prepare signing assets"
        self.assertIn("        if: github.run_attempt != '1'\n", step_body("upload", rerun))
        for job, steps in {
            "evidence": {
                "Verify release intent": "intent",
                "Select hosted proof or fresh tests": "proof",
            },
            "gate": {"Require simulator coverage": "verify"},
            "upload": {
                rerun: "rerun_guard", recheck: "authorization", signing: "signing_assets",
                "Archive and verify signed package": "archive",
                "Upload to App Store Connect": "upload",
                "Remove signing and build files": "cleanup",
            },
            "notes": {"Set and verify What to Test": "publish_notes"},
        }.items():
            offsets = [JOBS[job].index(f"- name: {name}\n") for name in steps]
            self.assertEqual(offsets, sorted(offsets))
            for name, step_id in steps.items():
                self.assertIn(f"        id: {step_id}\n", step_body(job, name))
        self.assertIn("      authorized: ${{ steps.verify.outputs.authorized }}", JOBS["gate"])
        for output in ("marketing_version", "build_number", "has_notes"):
            self.assertIn(f"      {output}: ${{{{ steps.archive.outputs.{output} }}}}", JOBS["upload"])
        for field, step_id in (("intent_result", "intent"), ("proof_result", "proof")):
            self.assertIn(f"      {field}: ${{{{ steps.{step_id}.outcome }}}}", JOBS["evidence"])
        for job, after, report in (
            ("gate", "Write simulator decision summary", self.gate_step),
            ("upload", "Remove signing and build files", self.upload_step),
            ("notes", "Set and verify What to Test", self.notes_step),
        ):
            self.assertLess(JOBS[job].index(after), JOBS[job].index(report))
            self.assertEqual(
                re.findall(r"(?m)^      - name: (.+)$", JOBS[job])[-1], report,
            )
        self.assertIn('    runs-on: "xcode-27"\n', JOBS["upload"])
        self.assertIn("    runs-on: ubuntu-latest\n", JOBS["notes"])
        self.assertIn("    permissions:\n      actions: read\n      contents: read\n", JOBS["upload"])
        self.assertNotIn("    permissions:", JOBS["gate"] + JOBS["notes"])

    def render(self, job, step, heading, fields, *, event_json=None, **env):
        defaults = {name: value for name, (_, _, value) in fields.items()}
        run, output, summary = run_step(
            step_script(job, step), event_json=event_json, **(defaults | env),
        )
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertEqual(output, "")
        self.assertEqual(run.stdout, summary)
        title, blank, columns, separator, *lines = summary.splitlines()
        self.assertEqual((title, blank), (f"## {heading}", ""))
        self.assertRegex(columns, r"^\| [^|]+ \| [^|]+ \|$")
        self.assertRegex(separator, r"^\|\s*-+\s*\|\s*-+\s*\|$")
        rows = {}
        for line in lines:
            match = re.fullmatch(r"\| ([^|]+) \| ([^|]+) \|", line)
            self.assertIsNotNone(match, line)
            label, value = match.groups()
            self.assertNotIn(label, rows)
            rows[label] = value
        return rows

    def gate(self, *, event_json='{"inputs":{"version":"0.12.7"}}', **env):
        return self.render(
            "gate", self.gate_step, "TestFlight decision", self.gate_fields, event_json=event_json, **env,
        )

    def upload(self, **env):
        return self.render("upload", self.upload_step, "TestFlight archive and upload", self.upload_fields, **env)

    def notes(self, **env):
        return self.render("notes", self.notes_step, "What to Test outcome", self.notes_fields, **env)

    def test_live_gate_report(self):
        expected = {label: value for _, label, value in self.gate_fields.values()}
        self.assertEqual(self.gate(), expected | {
            "Requested version": "0.12.7",
            "Signing decision": "Eligible at gate",
            "Signing reason": "The release inputs and simulator gate passed.",
            "What to Test scheduling": "Follows a successful upload and the notes job guards.",
        })

    def test_noneligible_gate_decisions(self):
        cases = [
            ({"DELIVERY_EVENT": "pull_request", "DELIVERY_REF": "false", "INTENT_RESULT": "skipped"},
             "Skipped", "Pull request runs do not deliver to TestFlight."),
            ({"DELIVERY_EVENT": "push"}, "Rejected", "Expected an explicit workflow dispatch."),
            ({"INTENT_RESULT": "failure", "PROOF_RESULT": "skipped", "GATE_RESULT": "failure"},
             "Rejected", "Release intent did not verify."),
            ({"PROOF_RESULT": "failure", "GATE_RESULT": "failure", "DELIVERY_DRY_RUN": "true"},
             "Rejected", "Simulator evidence selection did not succeed."),
            ({"GATE_RESULT": "failure", "GATE_AUTHORIZED": "", "DELIVERY_DRY_RUN": "true"},
             "Blocked", "Simulator coverage or gate authorization did not pass."),
            ({"GATE_AUTHORIZED": ""}, "Blocked", "Simulator coverage or gate authorization did not pass."),
            ({"DELIVERY_DRY_RUN": "true", "DELIVERY_UPLOAD_ENABLED": "false"}, "Skipped", "Dry run requested."),
            ({"DELIVERY_DRY_RUN": "true"}, "Skipped", "Dry run requested."),
            *[({"DELIVERY_DRY_RUN": value}, "Blocked", "The dry-run value could not be verified.")
              for value in ("", "null", '"false"')],
            *[({"DELIVERY_UPLOAD_ENABLED": value}, "Skipped", "Uploads are disabled by the repository switch.")
              for value in ("false", "Unset", "Unexpected")],
            *[({field: "false"}, "Rejected", "The request did not match the protected repository, ref, and owner requirements.")
              for field in ("DELIVERY_REPOSITORY", "DELIVERY_REF", "DELIVERY_PROTECTED", "DELIVERY_OWNER", "DELIVERY_TRIGGER")],
        ]
        for env, decision, reason in cases:
            with self.subTest(env=env):
                rows = self.gate(**env)
                self.assertEqual(rows["Signing decision"], decision)
                self.assertEqual(rows["Signing reason"], reason)
                self.assertEqual(rows["What to Test scheduling"], "Skipped with signing.")
                if env.get("DELIVERY_EVENT") == "pull_request":
                    self.assertEqual(rows["Requested version"], "Unset")
                    self.assertEqual(rows["Dry run"], "Unset")

    def test_event_file_only_displays_valid_requested_version(self):
        injection = "0.12.7|\n::error::not-for-logs\n\x00"
        for version in (injection, "0.12.7\n", "01.12.7", "０.12.7", "1." + "9" * 61 + ".7", 127, [], None):
            with self.subTest(version=version):
                event_json = json.dumps({"inputs": {"version": version, "commit": injection}})
                self.assertEqual(self.gate(event_json=event_json)["Requested version"], "Unexpected")
        for event_json, expected in (
            (None, "Unexpected"),
            ("{}", "Unset"),
            ('{"inputs":{}}', "Unset"),
            ('{"inputs":{"version":""}}', "Unset"),
            ('{"inputs":', "Unexpected"),
            ('{"inputs":[]}', "Unexpected"),
            ("[]", "Unexpected"),
        ):
            with self.subTest(event_json=event_json):
                self.assertEqual(self.gate(event_json=event_json)["Requested version"], expected)
        self.assertEqual(
            self.gate(event_json=json.dumps({"inputs": {"version": "0.12.7", "commit": injection}})),
            self.gate(),
        )
        boundary_version = "0." + "9" * 60 + ".0"
        event_json = json.dumps({"inputs": {"version": boundary_version}})
        self.assertEqual(self.gate(event_json=event_json)["Requested version"], boundary_version)

    def test_gate_malformed_status_and_boolean_fields(self):
        for field, (_, label, _) in self.gate_fields.items():
            for value, expected in (("", "Unset"), ("true|\n::warning::injected", "Unexpected")):
                with self.subTest(field=field, value=value):
                    self.assertEqual(self.gate(**{field: value})[label], expected)

    def test_archive_and_upload_outcomes(self):
        ready = "Ready for the notes job guards."
        expected = {label: value for _, label, value in self.upload_fields.values() if label}
        self.assertEqual(self.upload(), expected | {"What to Test scheduling": ready})
        for signing, archive, upload, cleanup in (
            ("failure", "skipped", "skipped", "success"),
            ("success", "failure", "skipped", "success"),
            ("success", "success", "failure", "success"),
            ("success", "success", "success", "failure"),
        ):
            with self.subTest(signing=signing, archive=archive, upload=upload, cleanup=cleanup):
                rows = self.upload(
                    SIGNING_RESULT=signing, ARCHIVE_RESULT=archive, UPLOAD_RESULT=upload,
                    CLEANUP_RESULT=cleanup, UPLOAD_JOB_RESULT="failure",
                )
                self.assertEqual(rows["Signing preparation"], signing)
                self.assertEqual(rows["Archive verification"], archive)
                self.assertEqual(rows["App Store Connect upload"], upload)
                self.assertEqual(rows["Signing cleanup"], cleanup)
                self.assertEqual(rows["Upload job status"], "failure")
                self.assertEqual(rows["What to Test scheduling"], "Blocked by the upload job status.")
                for label in ("Verified version", "Verified build", "Notes present"):
                    self.assertEqual(rows[label], expected[label] if archive == "success" else "Unset")
        for env, reason in (
            ({"ARCHIVE_HAS_NOTES": "false", "NOTES_VERSION_MATCH": "false"},
             "Skipped because the archive has no verified notes."),
            ({"NOTES_VERSION_MATCH": "false"}, "Blocked because the archive version did not match the request."),
        ):
            with self.subTest(env=env):
                self.assertEqual(self.upload(**env)["What to Test scheduling"], reason)

    def test_notes_outcome_is_independent_of_upload_success(self):
        for outcome in ("success", "failure", "skipped", "cancelled"):
            with self.subTest(outcome=outcome):
                self.assertEqual(self.notes(NOTES_RESULT=outcome), {
                    "Verified version": "0.12.7",
                    "Verified build": "1050",
                    "Notes publication": outcome,
                })

    def test_unwritable_summary_leaves_sanitized_report_in_log(self):
        for job, step, heading, fields, failure in (
            ("gate", self.gate_step, "TestFlight decision", self.gate_fields, {"GATE_RESULT": "failure"}),
            ("upload", self.upload_step, "TestFlight archive and upload", self.upload_fields,
             {"UPLOAD_JOB_RESULT": "failure"}),
            ("notes", self.notes_step, "What to Test outcome", self.notes_fields, {"NOTES_RESULT": "failure"}),
        ):
            with self.subTest(job=job):
                env = {name: value for name, (_, _, value) in fields.items()} | failure
                run, output, _ = run_step(step_script(job, step), break_summary=True, **env)
                self.assertEqual(run.returncode, 0, run.stderr)
                self.assertEqual(output, "")
                self.assertTrue(run.stdout.startswith(f"## {heading}\n"))
                self.assertIn("::warning::", run.stdout + run.stderr)

    def test_upload_and_notes_metadata_is_safe(self):
        for render, fields in ((self.upload, self.upload_fields), (self.notes, self.notes_fields)):
            for field, (_, label, _) in fields.items():
                if label is None:
                    continue
                for value, expected in (("", "Unset"), ("0.12.7|\n::error::injected", "Unexpected")):
                    with self.subTest(field=field, value=value):
                        self.assertEqual(render(**{field: value})[label], expected)
        for build in ("0", "01050", "1" * 21, "１０５０", "1050\n"):
            with self.subTest(build=build):
                self.assertEqual(self.upload(ARCHIVE_BUILD=build)["Verified build"], "Unexpected")
                self.assertEqual(self.notes(NOTES_BUILD=build)["Verified build"], "Unexpected")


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
