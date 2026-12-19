import importlib.util
import json
import os
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch


REPO_ROOT = Path(__file__).resolve().parents[2]
SCRIPTS = REPO_ROOT / ".github/scripts"
sys.path.insert(0, str(SCRIPTS))

from simulator_evidence import expected_cases, hosted_policy


spec = importlib.util.spec_from_file_location(
    "publish_owner_simulator_evidence", SCRIPTS / "publish-owner-simulator-evidence.py"
)
publisher = importlib.util.module_from_spec(spec)
spec.loader.exec_module(publisher)

COMMIT = "a" * 40
TREE = "b" * 40
GIT_OBJECT = {"sha": COMMIT, "tree": {"sha": TREE}}


def owner_report(suite="full"):
    return {
        "schema": 1,
        "kind": "owner-mac",
        "repository": "jasontfox/floodlight",
        "commit": COMMIT,
        "tree": TREE,
        "suite": suite,
        "cases": expected_cases(REPO_ROOT, suite),
        "xcode_build": "27B53",
        "ios_sdk": "27.2",
        "simulator_sdk": "27.2",
        "device_type": "com.apple.CoreSimulator.SimDeviceType.iPhone-17e",
        "ios_version": "27.2",
        "runtime_build": "24B8117",
        "architecture": "arm64",
        "elapsed_ms": 15945,
        "result_sha256": "c" * 64,
    }


class PublicationTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.event = Path(directory.name) / "event.json"
        self.report = Path(directory.name) / "simulator-evidence.json"

    def test_validate_owner_report_against_exact_git_object(self):
        for suite in ("full", "ui"):
            with self.subTest(suite=suite):
                manifest = owner_report(suite)
                self.report.write_text(json.dumps(manifest))
                with patch.object(publisher, "github_api", return_value=GIT_OBJECT) as api:
                    self.assertEqual(publisher.verify_report(self.report), manifest)
                    api.assert_called_once_with("GET", f"repos/jasontfox/floodlight/git/commits/{COMMIT}")

    def test_reject_git_object_mismatch_or_unexpected_response(self):
        self.report.write_text(json.dumps(owner_report()))
        for response in (
            None,
            [],
            {"sha": COMMIT, "tree": TREE},
            {"sha": "d" * 40, "tree": {"sha": TREE}},
            {"sha": COMMIT, "tree": {"sha": "d" * 40}},
        ):
            with self.subTest(response=response), patch.object(publisher, "github_api", return_value=response):
                with self.assertRaises(publisher.EvidenceError):
                    publisher.verify_report(self.report)

    def test_reject_invalid_case_or_hosted_evidence_before_api_call(self):
        hosted = {
            **owner_report(), **hosted_policy(REPO_ROOT),
            "kind": "hosted", "run_id": 12, "run_attempt": 1,
        }
        wrong_case = {**owner_report(), "cases": ["FloodlightTests/Unlisted/testCase"]}
        for report in (hosted, wrong_case):
            with self.subTest(kind=report["kind"]), patch.object(publisher, "github_api") as api:
                self.report.write_text(json.dumps(report))
                with self.assertRaises((publisher.EvidenceError, ValueError)):
                    publisher.verify_report(self.report)
                api.assert_not_called()

    def test_prepare_extracts_one_bounded_manifest_from_dispatch(self):
        data = json.dumps(owner_report())
        self.event.write_text(json.dumps({"inputs": {"manifest": data}}))
        publisher.extract_manifest(self.event, self.report)
        self.assertEqual(self.report.read_text(), data)
        with self.assertRaises(FileExistsError):
            publisher.extract_manifest(self.event, self.report)

    def test_reject_invalid_or_oversized_dispatch(self):
        for event in ({}, {"inputs": {"manifest": {}}}, {"inputs": {"manifest": "é" * 33000}}):
            with self.subTest(inputs=type(event.get("inputs"))):
                self.event.write_text(json.dumps(event))
                with self.assertRaises(publisher.EvidenceError):
                    publisher.extract_manifest(self.event, self.report)
                self.assertFalse(self.report.exists())
        self.event.write_bytes(b" " * (publisher.MAX_EVENT_BYTES + 1))
        with self.assertRaises(publisher.EvidenceError):
            publisher.extract_manifest(self.event, self.report)

    def test_posts_only_advisory_status_with_fixed_repo_and_run_url(self):
        with patch.object(publisher, "github_api") as api:
            publisher.publish(owner_report("ui"), "123")
        api.assert_called_once_with("POST", f"repos/jasontfox/floodlight/statuses/{COMMIT}", {
            "context": "Floodlight simulator / owner Mac evidence",
            "description": "Owner Mac ui suite passed (advisory)",
            "state": "success",
            "target_url": "https://github.com/jasontfox/floodlight/actions/runs/123",
        })

    def test_invalid_run_id_never_posts_status(self):
        with patch.object(publisher, "github_api") as api:
            with self.assertRaises(publisher.EvidenceError):
                publisher.publish(owner_report(), "123/extra")
            api.assert_not_called()

    def test_workflow_identity_step_checks_rerun_actor_before_checkout(self):
        workflow = (REPO_ROOT / ".github/workflows/publish-owner-simulator-evidence.yml").read_text()
        guard, checkout = workflow.split("      - uses: actions/checkout", 1)
        self.assertIn("github.ref == 'refs/heads/main'", guard)
        self.assertIn("github.ref_protected", guard)
        self.assertIn("github.actor_id == '4161622'", guard)
        self.assertIn("github.triggering_actor == 'jasontfox'", guard)
        self.assertIn("ref: ${{ github.sha }}", checkout)
        script = guard.split("        run: |\n", 1)[1]
        for actor_id, triggering_actor, api_id, allowed in (
            ("4161622", "jasontfox", "4161622", True),
            ("4161622", "other", "4161622", False),
            ("other", "jasontfox", "4161622", False),
            ("4161622", "jasontfox", "other", False),
        ):
            with self.subTest(actor_id=actor_id, triggering_actor=triggering_actor, api_id=api_id):
                result = subprocess.run(
                    ["bash", "-ec", 'gh() { printf "%s\\n" "$MOCK_OWNER_ID"; }\n' + script],
                    env={
                        **os.environ, "GITHUB_ACTOR_ID": actor_id,
                        "TRIGGERING_ACTOR": triggering_actor, "MOCK_OWNER_ID": api_id,
                    },
                    check=False,
                )
                self.assertEqual(result.returncode == 0, allowed)


class OwnerMacCliTests(unittest.TestCase):
    def test_ssh_stream_is_bounded_and_bound_to_requested_commit_and_suite(self):
        valid = json.dumps(owner_report("ui")).encode()
        for report, accepted in (
            (valid, True),
            (valid + b" " * 65536, False),
            (json.dumps(owner_report()).encode(), False),
            (valid.replace(COMMIT.encode(), b"d" * 40), False),
        ):
            with self.subTest(size=len(report), accepted=accepted), tempfile.TemporaryDirectory() as temp:
                directory = Path(temp)
                (directory / "remote.json").write_bytes(report)
                ssh = directory / "ssh"
                ssh.write_text(
                    "#!/usr/bin/env bash\n"
                    '[[ " $* " == *" -o ForwardAgent=no "* ]] || exit 3\n'
                    '[[ " $* " == *" -o StrictHostKeyChecking=yes "* ]] || exit 3\n'
                    'remote_script=$(cat)\n'
                    '[[ "$remote_script" == *"export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer"* ]] || exit 3\n'
                    "echo 'Private Mac evidence directory: /mock/private' >&2\n"
                    f"cat {shlex.quote(str(directory / 'remote.json'))}\n"
                )
                ssh.chmod(0o700)
                result = subprocess.run(
                    [str(REPO_ROOT / "scripts/test-simulator-on-mac.sh"), "standard-mac", COMMIT, "ui"],
                    env={**os.environ, "PATH": f"{directory}:{os.environ['PATH']}", "TMPDIR": temp},
                    capture_output=True,
                    check=False,
                )
                self.assertEqual(result.returncode == 0, accepted, result.stderr)
                self.assertEqual(list(directory.glob("floodlight-evidence.*")), [])
                self.assertIn(b"Private Mac evidence directory: /mock/private", result.stderr)
                if accepted:
                    self.assertEqual(json.loads(result.stdout), owner_report("ui"))
                else:
                    self.assertEqual(result.stdout, b"")
