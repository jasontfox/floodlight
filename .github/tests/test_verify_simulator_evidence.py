from copy import deepcopy
from email.message import Message
from hashlib import sha256
import importlib.util
from io import BytesIO
import json
from pathlib import Path
import stat
import sys
import unittest
from unittest.mock import MagicMock, patch
from urllib.error import HTTPError
from zipfile import ZIP_DEFLATED, ZipFile, ZipInfo


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / ".github/scripts"))
SPEC = importlib.util.spec_from_file_location(
    "verify_simulator_evidence", ROOT / ".github/scripts/verify-simulator-evidence.py"
)
VERIFIER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(VERIFIER)

RUN = 42
ATTEMPT = 2
HEAD = "a" * 40
BASE = "b" * 40
MERGE = "c" * 40
CANDIDATE = "d" * 40
POLICY = "e" * 40
TREE = "f" * 40
POLICY_TREE = "1" * 40
JOB = 10
ARTIFACT = 11


def zip_archive(raw, name=VERIFIER.MANIFEST_NAME, *, symlink=False, extra=False):
    archive = BytesIO()
    with ZipFile(archive, mode="w") as zipped:
        entry = ZipInfo(name)
        entry.compress_type = ZIP_DEFLATED
        if symlink:
            entry.create_system = 3
            entry.external_attr = (stat.S_IFLNK | 0o777) << 16
        zipped.writestr(entry, raw)
        if extra:
            zipped.writestr("extra.txt", "additional file")
    return archive.getvalue()


class Fixture:
    def __init__(self, event="pull_request"):
        self.path = f"actions/runs/{RUN}"
        self.attempt_path = f"{self.path}/attempts/{ATTEMPT}"
        self.artifact_path = f"{self.path}/artifacts?per_page=100"
        self.jobs_path = f"{self.attempt_path}/jobs?per_page=100"
        self.pr_path = f"commits/{HEAD}/pulls?per_page=100"
        self.run = {
            "id": RUN,
            "run_attempt": ATTEMPT,
            "workflow_id": VERIFIER.WORKFLOW_ID,
            "path": VERIFIER.WORKFLOW_PATH,
            "repository": {"id": VERIFIER.REPOSITORY_ID},
            "head_repository": {"id": VERIFIER.REPOSITORY_ID},
            "actor": {"id": VERIFIER.OWNER_ID},
            "triggering_actor": {"id": VERIFIER.OWNER_ID},
            "status": "completed",
            "conclusion": "success",
            "event": event,
            "head_sha": HEAD,
            "head_branch": "release/0.12.2" if event == "pull_request" else "main",
            "pull_requests": [],
        }
        self.job = {
            "id": JOB,
            "run_id": RUN,
            "run_attempt": ATTEMPT,
            "head_sha": HEAD,
            "name": "iOS simulator tests",
            "status": "completed",
            "conclusion": "success",
            "started_at": "2026-12-19T12:00:00Z",
            "completed_at": "2026-12-19T12:15:00Z",
            "steps": [
                {"name": name, "status": "completed", "conclusion": "success"}
                for name in VERIFIER.REQUIRED_STEPS
            ],
        }
        self.artifact = {
            "id": ARTIFACT,
            "name": f"simulator-evidence-{ATTEMPT}",
            "expired": False,
            "created_at": "2026-12-19T12:14:00Z",
            "workflow_run": {
                "id": RUN, "head_sha": HEAD, "head_branch": self.run["head_branch"],
                "repository_id": VERIFIER.REPOSITORY_ID, "head_repository_id": VERIFIER.REPOSITORY_ID,
            },
        }
        self.manifest = {
            "schema": 1,
            "kind": "hosted",
            "repository": VERIFIER.REPOSITORY,
            "commit": MERGE if event == "pull_request" else HEAD,
            "tree": TREE,
            "suite": "full",
            "cases": (ROOT / ".github/testflight-simulator-cases.txt").read_text().splitlines(),
            "xcode_build": "27B52",
            "ios_sdk": "27.2",
            "simulator_sdk": "27.2",
            "device_type": "com.apple.CoreSimulator.SimDeviceType.iPhone-17e",
            "ios_version": "27.2",
            "runtime_build": "24B8117",
            "architecture": "arm64",
            "elapsed_ms": 500,
            "result_sha256": "0" * 64,
            "run_id": RUN,
            "run_attempt": ATTEMPT,
        }
        pr = {
            "number": 57,
            "head": {"sha": HEAD, "ref": self.run["head_branch"], "repo": {"id": VERIFIER.REPOSITORY_ID}},
            "base": {"sha": BASE, "ref": "main", "repo": {"id": VERIFIER.REPOSITORY_ID}},
            "user": {"id": VERIFIER.OWNER_ID},
        }
        policies = [
            {"path": path, "type": "blob", "mode": "100644", "sha": "2" * 40}
            for path in VERIFIER.POLICY_PATHS
        ]
        self.responses = {
            self.path: self.run,
            self.attempt_path: deepcopy(self.run),
            self.jobs_path: {"total_count": 1, "jobs": [self.job]},
            self.artifact_path: {"total_count": 1, "artifacts": [self.artifact]},
            self.pr_path: [pr],
            "branches/main": {"name": "main", "protected": True, "commit": {"sha": BASE}},
            f"git/commits/{HEAD}": {"sha": HEAD, "tree": {"sha": TREE}},
            f"git/commits/{MERGE}": {
                "sha": MERGE, "tree": {"sha": TREE}, "parents": [{"sha": BASE}, {"sha": HEAD}],
            },
            f"git/commits/{CANDIDATE}": {"sha": CANDIDATE, "tree": {"sha": TREE}},
            f"git/commits/{POLICY}": {"sha": POLICY, "tree": {"sha": POLICY_TREE}},
            f"git/trees/{TREE}?recursive=1": {"sha": TREE, "truncated": False, "tree": policies},
            f"git/trees/{POLICY_TREE}?recursive=1": {
                "sha": POLICY_TREE, "truncated": False, "tree": deepcopy(policies),
            },
        }
        self.archive = None

    def api(self, path):
        return deepcopy(self.responses[path])

    def download(self, artifact_id):
        if artifact_id != ARTIFACT:
            raise AssertionError("unexpected artifact ID")
        return self.archive

    def set_archive(self, archive):
        self.archive = archive
        self.artifact.update(size_in_bytes=len(archive), digest="sha256:" + sha256(archive).hexdigest())

    def verify(self):
        if self.archive is None:
            self.set_archive(zip_archive(json.dumps(self.manifest).encode()))
        return VERIFIER.verify(self, RUN, CANDIDATE, POLICY, ROOT)


class VerifyEvidenceTests(unittest.TestCase):
    def test_reuses_identical_git_tree_for_distinct_commits(self):
        for event in ("pull_request", "workflow_dispatch"):
            with self.subTest(event=event):
                self.assertEqual(Fixture(event).verify(), (TREE, ATTEMPT, JOB))

    def test_documentation_only_compares_old_and_new_entries(self):
        for kind, mode, expected in (
            ("blob", "100644", True),
            ("blob", "100755", False),
            ("blob", "120000", False),
            ("commit", "160000", False),
        ):
            with self.subTest(kind=kind, mode=mode):
                fixture = Fixture()
                fixture.responses[f"git/trees/{POLICY_TREE}?recursive=1"]["tree"].extend([
                    {"path": "docs", "type": "tree", "mode": "040000", "sha": BASE},
                    {"path": "docs/guide.md", "type": kind, "mode": mode, "sha": BASE},
                ])
                fixture.responses[f"git/trees/{TREE}?recursive=1"]["tree"].extend([
                    {"path": "docs", "type": "tree", "mode": "040000", "sha": HEAD},
                    {"path": "docs/guide.md", "type": "blob", "mode": "100644", "sha": HEAD},
                ])
                self.assertEqual(VERIFIER.documentation_only(fixture.api, POLICY_TREE, TREE), expected)

    def test_rejects_different_or_misreported_tree(self):
        fixture = Fixture()
        fixture.responses[f"git/commits/{CANDIDATE}"]["tree"]["sha"] = BASE
        with self.assertRaisesRegex(VERIFIER.Rejection, "trees differ"):
            fixture.verify()
        fixture = Fixture()
        fixture.manifest["tree"] = BASE
        with self.assertRaisesRegex(VERIFIER.Rejection, "tested tree"):
            fixture.verify()

    def test_rejects_unprotected_main(self):
        fixture = Fixture("workflow_dispatch")
        fixture.responses["branches/main"]["protected"] = False
        with self.assertRaisesRegex(VERIFIER.Rejection, "not protected"):
            fixture.verify()

    def test_rejects_push_run_and_other_base_branches(self):
        with self.assertRaisesRegex(VERIFIER.Rejection, "main dispatch"):
            Fixture("push").verify()
        for branch in ("develop", "release/0.12.2"):
            fixture = Fixture()
            fixture.responses[fixture.pr_path][0]["base"]["ref"] = branch
            with self.assertRaisesRegex(VERIFIER.Rejection, "owner PR to main"):
                fixture.verify()

    def test_rejects_pr_with_wrong_merge_parent_order_or_head(self):
        fixture = Fixture()
        fixture.responses[f"git/commits/{MERGE}"]["parents"].reverse()
        with self.assertRaisesRegex(VERIFIER.Rejection, "merge"):
            fixture.verify()

    def test_rejects_fork_pr_and_wrong_association(self):
        fixture = Fixture()
        fixture.responses[fixture.pr_path][0]["head"]["repo"]["id"] = 5
        with self.assertRaisesRegex(VERIFIER.Rejection, "owner PR"):
            fixture.verify()
        fixture = Fixture()
        fixture.responses[fixture.attempt_path]["pull_requests"] = [{"number": 99}]
        with self.assertRaisesRegex(VERIFIER.Rejection, "owner PR"):
            fixture.verify()

    def test_rejects_wrong_policy_blob(self):
        fixture = Fixture()
        fixture.responses[f"git/trees/{TREE}?recursive=1"]["tree"][-1]["sha"] = BASE
        with self.assertRaisesRegex(VERIFIER.Rejection, "policy differs"):
            fixture.verify()

    def test_rejects_wrong_toolchain_or_test_ids(self):
        fixture = Fixture()
        fixture.manifest["runtime_build"] = "24B8118"
        with self.assertRaises(ValueError):
            fixture.verify()
        fixture = Fixture()
        fixture.manifest["cases"][0] = "FloodlightTests/WrongCase"
        with self.assertRaises(ValueError):
            fixture.verify()

    def test_rejects_owner_mac_evidence(self):
        fixture = Fixture()
        fixture.manifest["kind"] = "owner-mac"
        del fixture.manifest["run_id"], fixture.manifest["run_attempt"]
        with self.assertRaisesRegex(VERIFIER.Rejection, "hosted simulator attempt"):
            fixture.verify()

    def test_rejects_cancelled_skipped_or_failed_attempt_job_and_steps(self):
        for conclusion in ("cancelled", "skipped", "failure"):
            with self.subTest(conclusion=conclusion):
                fixture = Fixture()
                fixture.responses[fixture.attempt_path]["conclusion"] = conclusion
                with self.assertRaisesRegex(VERIFIER.Rejection, "attempt did not finish"):
                    fixture.verify()
                fixture = Fixture()
                fixture.job["conclusion"] = conclusion
                with self.assertRaisesRegex(VERIFIER.Rejection, "successful simulator"):
                    fixture.verify()
                fixture = Fixture()
                fixture.job["steps"][-1]["conclusion"] = conclusion
                with self.assertRaisesRegex(VERIFIER.Rejection, "step did not succeed"):
                    fixture.verify()

    def test_rejects_wrong_actor_or_workflow(self):
        for field, value in (
            ("actor", {"id": 111}),
            ("triggering_actor", {"id": 111}),
            ("head_repository", {"id": 111}),
            ("workflow_id", 111),
        ):
            with self.subTest(field=field):
                fixture = Fixture()
                fixture.responses[fixture.attempt_path][field] = value
                with self.assertRaisesRegex(VERIFIER.Rejection, "workflow, repository or actor"):
                    fixture.verify()

    def test_rejects_partial_rerun_reusing_older_job_or_artifact(self):
        fixture = Fixture()
        fixture.job["run_attempt"] = ATTEMPT - 1
        with self.assertRaisesRegex(VERIFIER.Rejection, "job does not match"):
            fixture.verify()
        fixture = Fixture()
        fixture.artifact["name"] = f"simulator-evidence-{ATTEMPT - 1}"
        with self.assertRaisesRegex(VERIFIER.Rejection, "unique simulator artifact"):
            fixture.verify()
        fixture = Fixture()
        fixture.manifest["run_attempt"] = ATTEMPT - 1
        with self.assertRaisesRegex(VERIFIER.Rejection, "hosted simulator attempt"):
            fixture.verify()

    def test_rejects_run_rerun_during_verification(self):
        fixture = Fixture()
        original_api = fixture.api
        current_reads = 0

        def changing_api(path):
            nonlocal current_reads
            result = original_api(path)
            if path == fixture.path:
                current_reads += 1
                if current_reads > 1:
                    result["status"] = "in_progress"
            return result

        fixture.api = changing_api
        with self.assertRaisesRegex(VERIFIER.Rejection, "attempt did not finish"):
            fixture.verify()

    def test_rejects_stale_expired_ambiguous_and_tampered_artifacts(self):
        fixture = Fixture()
        fixture.artifact["created_at"] = "2026-12-19T11:59:59Z"
        with self.assertRaisesRegex(VERIFIER.Rejection, "outside"):
            fixture.verify()
        fixture = Fixture()
        fixture.artifact["expired"] = True
        with self.assertRaisesRegex(VERIFIER.Rejection, "immutable metadata"):
            fixture.verify()
        fixture = Fixture()
        fixture.responses[fixture.artifact_path] = {
            "artifacts": [fixture.artifact, fixture.artifact], "total_count": 2,
        }
        with self.assertRaisesRegex(VERIFIER.Rejection, "unique simulator artifact"):
            fixture.verify()
        fixture = Fixture()
        fixture.set_archive(zip_archive(json.dumps(fixture.manifest).encode()))
        fixture.artifact["digest"] = "sha256:" + "0" * 64
        with self.assertRaisesRegex(VERIFIER.Rejection, "size and digest"):
            fixture.verify()

    def test_rejects_invalid_archive_entries_and_expanded_size(self):
        raw = b"{}"
        for archive in (
            zip_archive(raw, "../simulator-evidence.json"),
            zip_archive(raw, symlink=True),
            zip_archive(raw, extra=True),
            zip_archive(b" " * (VERIFIER.ARTIFACT_LIMIT + 1)),
            zip_archive(b'{"kind":"owner-mac","kind":"hosted"}'),
        ):
            with self.subTest(archive=archive[:20]):
                with self.assertRaises(VERIFIER.Rejection):
                    VERIFIER.manifest_from_archive(archive, ROOT)


class ArtifactDownloadTests(unittest.TestCase):
    def test_rejects_unapproved_redirect_locations(self):
        for url in (
            "http://bucket.blob.core.windows.net/file",
            "https://bucket.blob.core.windows.net.evil.test/file",
            "https://bucket.blob.core.windows.net@evil.test/file",
            "https://evil.test@bucket.blob.core.windows.net/file",
            "https://bucket.blob.core.windows.net:8443/file",
            "https://bucket.blob.core.windows.net/file#fragment",
            "https://bucket.blob.core.windows.net/\\evil.test",
            "https://bucket.blob.core.windows.net/file\n",
            "//bucket.blob.core.windows.net/file",
        ):
            with self.subTest(url=url):
                with self.assertRaises(VERIFIER.Rejection):
                    VERIFIER.storage_location(url)

    def test_sends_token_only_to_fixed_api(self):
        url = "https://bucket.blob.core.windows.net/file?sig=signed"
        headers = Message()
        headers["Location"] = url
        response = MagicMock()
        response.__enter__.return_value = response
        response.status = 200
        response.read.return_value = b"archive"
        redirect = HTTPError(VERIFIER.GITHUB_API, 302, "redirect", headers, BytesIO())
        with (
            patch.dict(VERIFIER.os.environ, {"GH_TOKEN": "token"}),
            patch.object(VERIFIER, "build_opener") as build,
        ):
            opener = build.return_value
            opener.open.side_effect = [redirect, response]
            self.assertEqual(VERIFIER.GitHub().download(ARTIFACT), b"archive")
        api, storage = [call.args[0] for call in opener.open.call_args_list]
        self.assertEqual(api.full_url, f"{VERIFIER.GITHUB_API}/repos/{VERIFIER.REPOSITORY}/actions/artifacts/{ARTIFACT}/zip")
        self.assertEqual(api.get_header("Authorization"), "Bearer token")
        self.assertEqual(storage.full_url, url)
        self.assertIsNone(storage.get_header("Authorization"))
        self.assertIsInstance(build.call_args.args[1], VERIFIER.NoRedirect)
        response.read.assert_called_once_with(VERIFIER.ARTIFACT_LIMIT + 1)
