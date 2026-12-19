from copy import deepcopy
import importlib.util
from io import BytesIO
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest
from unittest.mock import patch
from urllib.error import HTTPError


ROOT = Path(__file__).resolve().parents[2]
SCRIPTS = ROOT / ".github/scripts"
SPEC = importlib.util.spec_from_file_location(
    "check_testflight_intent", SCRIPTS / "check-testflight-intent.py"
)
INTENT = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(INTENT)

VERSION = "0.12.3"
TAG_SHA = "b" * 40
RUN_PATH = "actions/runs/42"
ATTEMPT_PATH = f"{RUN_PATH}/attempts/2"
TAG_PATH = f"git/ref/tags/v{VERSION}"
TAG_OBJECT_PATH = f"git/tags/{TAG_SHA}"


class IntentTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.repo = Path(tmp.name)
        self.git("init", "--quiet")
        self.git("config", "user.name", "Test")
        self.git("config", "user.email", "test@example.com")
        self.git("config", "commit.gpgsign", "false")
        self.put(INTENT.WORKFLOW_PATH, "workflow\n")
        self.put(
            INTENT.PROJECT_PATH,
            re.sub(
                r"MARKETING_VERSION = [0-9.]+;",
                f"MARKETING_VERSION = {VERSION};",
                (ROOT / INTENT.PROJECT_PATH).read_text(),
            ),
        )
        self.notes = f"release-notes/{VERSION}.md"
        self.put(self.notes, "Notes\n")
        self.git("add", ".")
        self.git("commit", "-qm", "Release")
        self.policy = self.git("rev-parse", "HEAD")
        self.git("commit", "--allow-empty", "-qm", "Reconcile")
        self.commit = self.git("rev-parse", "HEAD")
        self.git("checkout", "--quiet", "--detach", self.policy)
        self.set_pinned_records()

    def set_pinned_records(self):
        self.env = {
            "GITHUB_REPOSITORY": INTENT.REPOSITORY,
            "GITHUB_REF": "refs/heads/develop",
            "GITHUB_REF_PROTECTED": "true",
            "GITHUB_EVENT_NAME": "workflow_dispatch",
            "GITHUB_SHA": self.commit,
            "GITHUB_WORKFLOW_SHA": self.commit,
            "GITHUB_RUN_ID": "42",
            "GITHUB_RUN_ATTEMPT": "2",
        }
        repository = {"id": INTENT.REPOSITORY_ID, "full_name": INTENT.REPOSITORY}
        run = {
            "id": 42, "run_attempt": 2, "workflow_id": INTENT.WORKFLOW_ID,
            "path": INTENT.WORKFLOW_PATH, "head_sha": self.commit,
            "head_branch": "develop", "event": "workflow_dispatch",
            "repository": repository, "head_repository": deepcopy(repository),
            "actor": {"id": INTENT.OWNER_ID},
            "triggering_actor": {"id": INTENT.OWNER_ID},
        }
        self.tree = self.git("rev-parse", "HEAD^{tree}")
        self.records = {
            RUN_PATH: run,
            ATTEMPT_PATH: deepcopy(run),
            TAG_PATH: {"ref": f"refs/tags/v{VERSION}", "object": {"type": "tag", "sha": TAG_SHA}},
            TAG_OBJECT_PATH: {
                "sha": TAG_SHA, "tag": f"v{VERSION}",
                "object": {"type": "commit", "sha": self.policy},
            },
            f"git/commits/{self.policy}": {"sha": self.policy, "tree": {"sha": self.tree}},
            f"git/commits/{self.commit}": {"sha": self.commit, "tree": {"sha": self.tree}},
            f"contents/{INTENT.WORKFLOW_PATH}?ref={self.commit}": {
                "path": INTENT.WORKFLOW_PATH, "type": "file",
                "sha": self.git("rev-parse", f"HEAD:{INTENT.WORKFLOW_PATH}"),
            },
            "branches/main": {
                "name": "main", "protected": True, "commit": {"sha": self.policy},
            },
            "branches/develop": {
                "name": "develop", "protected": True, "commit": {"sha": self.commit},
            },
        }

    def git(self, *args):
        return INTENT.git(self.repo, *args).strip()

    def put(self, path, content):
        file = self.repo / path
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(content)

    def verify(self, *, version=VERSION, api=None):
        INTENT.verify_intent(
            api or self.records.__getitem__, self.repo, self.env, self.policy, self.commit, version,
        )

    def replace_record(self, path, fields, value):
        record = self.records[path]
        for part in fields[:-1]:
            record = record[part]
        old, record[fields[-1]] = record[fields[-1]], value
        return record, old

    def test_accepts_different_commits_with_identical_release_tree(self):
        self.assertNotEqual(self.commit, self.policy)
        self.verify()

    def test_rejects_runner_context_mismatch_before_api(self):
        for key, value in (
            ("GITHUB_REPOSITORY", "other/floodlight"),
            ("GITHUB_REF", "refs/heads/main"),
            ("GITHUB_REF_PROTECTED", "false"),
            ("GITHUB_EVENT_NAME", "push"),
            ("GITHUB_SHA", self.policy),
            ("GITHUB_WORKFLOW_SHA", self.policy),
            ("GITHUB_RUN_ID", "../42"),
            ("GITHUB_RUN_ATTEMPT", "0"),
        ):
            with self.subTest(key=key), patch.dict(self.env, {key: value}):
                with self.assertRaises(INTENT.Rejection):
                    self.verify(api=lambda path: self.fail(f"Unexpected API call {path}"))

    def test_rejects_noncanonical_numeric_versions_before_api(self):
        for version in ("0.12", "0.12.3-rc.1", "00.12.3", "../0.12.3", "0.１２.3", "0.12.3\n"):
            with self.subTest(version=version), self.assertRaises(INTENT.Rejection):
                self.verify(version=version, api=lambda path: self.fail(f"Unexpected API call {path}"))

    def test_rejects_run_and_attempt_identity_drift(self):
        for path in (RUN_PATH, ATTEMPT_PATH):
            for fields, value in (
                (("id",), 41), (("run_attempt",), 1), (("workflow_id",), 123),
                (("path",), ".github/workflows/other.yml"),
                (("repository", "id"), 1), (("head_repository", "full_name"), "other/floodlight"),
                (("actor", "id"), 1), (("triggering_actor", "id"), 1),
                (("head_sha",), self.policy), (("head_branch",), "main"), (("event",), "push"),
            ):
                with self.subTest(path=path, fields=fields):
                    record, old = self.replace_record(path, fields, value)
                    with self.assertRaisesRegex(INTENT.Rejection, "GitHub run and attempt"):
                        self.verify()
                    record[fields[-1]] = old

    def test_rejects_branch_tag_tree_and_workflow_drift_on_second_check(self):
        self.verify()
        for path, fields, value in (
            ("branches/main", ("protected",), False),
            ("branches/develop", ("protected",), False),
            ("branches/main", ("commit", "sha"), self.commit),
            ("branches/develop", ("commit", "sha"), self.policy),
            (TAG_PATH, ("ref",), "refs/tags/v0.12.2"),
            (TAG_PATH, ("object", "type"), "commit"),
            (TAG_PATH, ("object", "sha"), "../../../wrong"),
            (TAG_OBJECT_PATH, ("sha",), "a" * 40),
            (TAG_OBJECT_PATH, ("tag",), "v0.12.2"),
            (TAG_OBJECT_PATH, ("object", "type"), "tag"),
            (TAG_OBJECT_PATH, ("object", "sha"), self.commit),
            (f"git/commits/{self.policy}", ("tree", "sha"), "c" * 40),
            (f"git/commits/{self.commit}", ("tree", "sha"), "c" * 40),
            (f"contents/{INTENT.WORKFLOW_PATH}?ref={self.commit}", ("sha",), "c" * 40),
        ):
            with self.subTest(path=path, fields=fields):
                record, old = self.replace_record(path, fields, value)
                with self.assertRaises(INTENT.Rejection):
                    self.verify()
                record[fields[-1]] = old

    def test_rejects_wrong_policy_checkout(self):
        self.git("checkout", "--quiet", "--detach", self.commit)
        with self.assertRaisesRegex(INTENT.Rejection, "policy checkout"):
            self.verify()

    def recommit(self):
        self.git("add", "-A")
        self.git("commit", "-qm", "Edited release")
        self.policy = self.git("rev-parse", "HEAD")
        self.commit = self.policy
        self.set_pinned_records()

    def test_ignores_working_tree_notes_and_project_edits(self):
        (self.repo / self.notes).unlink()
        self.put(INTENT.PROJECT_PATH, "Bad project\n")
        self.verify()

    def test_rejects_missing_or_symlinked_committed_notes(self):
        (self.repo / self.notes).unlink()
        self.recommit()
        self.put(self.notes, "Working tree only\n")
        with self.assertRaisesRegex(INTENT.Rejection, "regular committed file"):
            self.verify()
        (self.repo / self.notes).unlink()
        (self.repo / self.notes).symlink_to("../README.md")
        self.recommit()
        with self.assertRaisesRegex(INTENT.Rejection, "regular committed file"):
            self.verify()

    def test_rejects_either_app_configuration_disagreeing(self):
        path = self.repo / INTENT.PROJECT_PATH
        original = path.read_text()
        first = f"MARKETING_VERSION = {VERSION};"
        wrong = "MARKETING_VERSION = 0.12.2;"
        path.write_text(original.replace(first, wrong, 1))
        self.recommit()
        with self.assertRaisesRegex(INTENT.Rejection, "configuration disagrees"):
            self.verify()
        before, after = original.rsplit(first, 1)
        path.write_text(before + wrong + after)
        self.recommit()
        with self.assertRaisesRegex(INTENT.Rejection, "configuration disagrees"):
            self.verify()

    def test_cli_sanitizes_response_errors(self):
        error = HTTPError("https://private.example/token", 403, "private reason", {}, BytesIO(b"private body"))
        self.addCleanup(error.close)
        args = ["intent", "--policy-commit", self.policy, "--commit", self.commit, "--version", VERSION]
        with (
            patch.object(INTENT.sys, "argv", args),
            patch.dict(INTENT.os.environ, self.env | {"GH_TOKEN": "token"}, clear=True),
            patch.object(INTENT.GitHub, "get", side_effect=error),
            patch.object(INTENT, "git", return_value=self.policy),
            self.assertRaises(SystemExit) as result,
        ):
            INTENT.main()
        self.assertEqual(
            str(result.exception),
            "TestFlight intent blocked: could not verify the GitHub run or committed release data.",
        )

    def test_client_uses_fixed_https_get_without_redirects(self):
        client = INTENT.GitHub("test-token")
        with patch.object(client.opener, "open") as open_api:
            response = open_api.return_value.__enter__.return_value
            response.status = 200
            response.read.return_value = json.dumps(self.records[RUN_PATH])
            self.assertEqual(client.get(RUN_PATH), self.records[RUN_PATH])
            request = open_api.call_args.args[0]
            self.assertEqual(request.get_method(), "GET")
            self.assertEqual(request.full_url, f"https://api.github.com/repos/{INTENT.REPOSITORY}/{RUN_PATH}")
            self.assertEqual(request.get_header("Authorization"), "Bearer test-token")
        self.assertIsNone(INTENT.NoRedirect().redirect_request(None, None, 302, "", {}, "https://other.example"))


class ArchiveVersionTest(unittest.TestCase):
    def test_archive_version_is_checked_after_reading_settings_before_archiving(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            work = root / "ios-testflight"
            work.mkdir()
            for field in ("profile-uuid", "profile-name", "certificate-sha1", "certificate-name"):
                (work / field).write_text("dummy")
            marker = root / "archive-called"
            xcode = root / "xcodebuild"
            xcode.write_text(
                "#!/bin/bash\n"
                "if [[ \" $* \" == *' -showBuildSettings '* ]]; then\n"
                f"  echo '[{{\"target\":\"Floodlight\",\"buildSettings\":{{\"MARKETING_VERSION\":\"{VERSION}\"}}}}]'\n"
                "  exit 0\n"
                "fi\n"
                'touch "$ARCHIVE_MARKER"\n'
                "exit 1\n"
            )
            xcode.chmod(0o755)
            env = {
                "PATH": f"{root}:{os.environ['PATH']}",
                "HOME": os.environ["HOME"],
                "RUNNER_TEMP": str(root),
                "ARCHIVE_MARKER": str(marker),
                "GITHUB_RUN_NUMBER": "1",
                "TESTFLIGHT_BUILD_OFFSET": "1000",
                "TESTFLIGHT_BUNDLE_ID": INTENT.APP_BUNDLE,
                "TESTFLIGHT_TEAM_ID": "DUMMY",
                "TESTFLIGHT_XCODE_FLAG": "-project",
                "TESTFLIGHT_XCODE_CONTAINER": "Floodlight.xcodeproj",
                "TESTFLIGHT_SCHEME": "Floodlight",
                "TESTFLIGHT_CONFIGURATION": "Release",
                "TESTFLIGHT_TARGET": "Floodlight",
            }
            for expected, reaches_archive in (("", False), ("0.12.2", False), (VERSION, True), (None, True)):
                with self.subTest(expected=expected):
                    run_env = dict(env)
                    if expected is not None:
                        run_env["TESTFLIGHT_EXPECTED_VERSION"] = expected
                    result = subprocess.run(
                        ["bash", str(SCRIPTS / "internal-testflight.sh"), "archive"],
                        env=run_env,
                        capture_output=True,
                        text=True,
                        timeout=15,
                    )
                    self.assertEqual(marker.exists(), reaches_archive)
                    if reaches_archive:
                        self.assertIn("archive failed", result.stderr)
                        marker.unlink()
                    else:
                        self.assertIn("does not match the requested TestFlight version", result.stderr)


if __name__ == "__main__":
    unittest.main()
