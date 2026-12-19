from base64 import b64encode
from contextlib import redirect_stdout
from copy import deepcopy
from hashlib import sha1
import importlib.util
from io import StringIO
import json
import unittest
from unittest.mock import Mock, patch

from test_verify_simulator_evidence import (
    ATTEMPT, BASE, HEAD, MERGE, POLICY_TREE, ROOT, RUN, TREE, Fixture, zip_archive,
)


SPEC = importlib.util.spec_from_file_location(
    "publish_protected_simulator_status", ROOT / ".github/scripts/publish-protected-simulator-status.py"
)
PUBLISHER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(PUBLISHER)

PUBLISHER_ID = 5789
LATEST = (
    f"actions/workflows/{PUBLISHER.verifier.WORKFLOW_ID}/runs"
    f"?event=pull_request&head_sha={HEAD}&branch=release%2F0.12.2&per_page=100"
)
HISTORY = f"actions/workflows/{PUBLISHER.verifier.WORKFLOW_ID}/runs?status=completed&per_page=20"


class Candidate(Fixture):
    def __init__(self):
        super().__init__()
        self.publish = Mock()
        self.pull = self.responses[self.pr_path][0]
        self.pull.update(
            state="open", body=None, created_at="2026-12-19T11:00:00Z",
        )
        self.merge_ref = {"ref": f"refs/pull/{self.pull['number']}/merge", "object": {"type": "commit", "sha": MERGE}}
        self.gate = {
            **self.job, "name": "Simulator gate", "id": self.job["id"] + 1, "steps": [],
        }
        self.run.update(run_number=5, created_at="2026-12-19T11:01:00Z")
        self.responses.update({
            self.attempt_path: {**self.run, "created_at": "2026-12-19T11:59:00Z"},
            self.jobs_path: {"total_count": 2, "jobs": [self.job, self.gate]},
            f"pulls/{self.pull['number']}": self.pull,
            f"git/ref/pull/{self.pull['number']}/merge": self.merge_ref,
            f"git/commits/{BASE}": {"sha": BASE, "tree": {"sha": POLICY_TREE}},
            LATEST: {"total_count": 1, "workflow_runs": [self.run]},
        })
        self.event = deepcopy(self.run)

    def review(self):
        self.pull["body"] = f"CI policy reviewed: {HEAD}"

    def update_blob(self, path, data):
        digest = sha1(f"blob {len(data)}\0".encode() + data).hexdigest()
        policy = self.responses[f"git/trees/{TREE}?recursive=1"]["tree"]
        entry = next(entry for entry in policy if entry["path"] == path)
        entry["sha"] = digest
        blob = {
            "sha": digest, "size": len(data), "encoding": "base64",
            "content": b64encode(data).decode(),
        }
        self.responses[f"git/blobs/{digest}"] = blob
        return blob

    def run_publisher(self):
        self.set_archive(zip_archive(json.dumps(self.manifest).encode()))
        with redirect_stdout(StringIO()):
            return PUBLISHER.publish(self, self.event, BASE, PUBLISHER_ID)

    def provide_documentation(self):
        self.job["conclusion"] = "skipped"
        marker = {
            "name": PUBLISHER.verifier.DOCUMENTATION_STEP_PREFIX + MERGE,
            "status": "completed",
            "conclusion": "success",
        }
        self.gate["steps"].append(marker)
        self.responses[f"git/trees/{TREE}?recursive=1"]["tree"].extend([
            {"path": "docs", "sha": BASE, "type": "tree", "mode": "040000"},
            {"path": "docs/guide.md", "sha": HEAD, "type": "blob", "mode": "100644"},
        ])
        self.download = Mock(side_effect=AssertionError("documentation-only PR requested a simulator artifact"))
        return marker

    def provide_reuse(self):
        source = Fixture()
        source_id = RUN - 1
        source.run.update(id=source_id, run_number=4)
        source.responses[source.attempt_path].update(source.run)
        source.job["run_id"] = source_id
        source.manifest["run_id"] = source_id
        source.artifact["workflow_run"]["id"] = source_id
        self.manifest = source.manifest
        prefix = f"actions/runs/{source_id}"
        self.responses.update({
            prefix: source.run,
            f"{prefix}/attempts/{ATTEMPT}": source.responses[source.attempt_path],
            f"{prefix}/attempts/{ATTEMPT}/jobs?per_page=100": source.responses[source.jobs_path],
            f"{prefix}/artifacts?per_page=100": source.responses[source.artifact_path],
            HISTORY: {"workflow_runs": [self.run, source.run]},
        })
        self.artifact = source.artifact
        self.job["conclusion"] = "skipped"
        return source


class ProtectedStatusTests(unittest.TestCase):
    def assert_status(self, candidate, expected, description=None):
        self.assertEqual(candidate.run_publisher(), expected)
        candidate.publish.assert_called_once()
        head, state, actual, publisher = candidate.publish.call_args.args
        self.assertEqual((head, state, publisher), (HEAD, expected, PUBLISHER_ID))
        if description:
            self.assertIn(description, actual)

    def test_fresh_proof_publishes_exact_head(self):
        self.assert_status(Candidate(), "success")

    def test_wrong_merge_ref_type_or_sha_cannot_publish(self):
        for edit in (
            lambda ref: ref.update(ref="refs/pull/999/merge"),
            lambda ref: ref["object"].update(type="tag"),
            lambda ref: ref["object"].update(sha="invalid"),
        ):
            with self.subTest(edit=edit):
                candidate = Candidate()
                edit(candidate.merge_ref)
                with self.assertRaisesRegex(PUBLISHER.verifier.Rejection, "invalid pull request merge ref"):
                    candidate.run_publisher()
                candidate.publish.assert_not_called()

    def test_status_post_is_bound_to_head_context_and_publisher_run(self):
        with patch.object(PUBLISHER.subprocess, "run") as post:
            PUBLISHER.GitHub().publish(HEAD, "success", "Verified hosted simulator coverage", PUBLISHER_ID)
        command = post.call_args.args[0]
        self.assertIn("POST", command)
        self.assertIn(f"repos/jasontfox/floodlight/statuses/{HEAD}", command)
        self.assertIn("context=Floodlight / protected simulator", command)
        self.assertIn(f"target_url={PUBLISHER.verifier.RUN_URL}{PUBLISHER_ID}", command)

    def test_skipped_simulator_requires_real_reusable_evidence(self):
        candidate = Candidate()
        candidate.provide_reuse()
        self.assert_status(candidate, "success")
        candidate = Candidate()
        source = candidate.provide_reuse()
        source.job["conclusion"] = "failure"
        self.assert_status(candidate, "failure", "same-tree simulator job did not succeed")

    def test_documentation_only_publishes_without_simulator_evidence(self):
        candidate = Candidate()
        candidate.provide_documentation()
        self.assert_status(candidate, "success", "Verified documentation-only change")
        candidate.download.assert_not_called()

    def test_documentation_marker_must_confirm_same_merge_and_success(self):
        for changes in (
            {"name": PUBLISHER.verifier.DOCUMENTATION_STEP_PREFIX + BASE},
            {"conclusion": "skipped"},
        ):
            with self.subTest(changes=changes):
                candidate = Candidate()
                candidate.provide_documentation().update(changes)
                self.assert_status(candidate, "failure")

    def test_publisher_checks_claimed_documentation_against_current_base(self):
        for path in ("Floodlight/Link.swift", "release-notes/0.12.2.md", "docs-old/guide.md", "AGENTS.md"):
            with self.subTest(path=path):
                candidate = Candidate()
                candidate.provide_documentation()
                candidate.responses[f"git/trees/{POLICY_TREE}?recursive=1"]["tree"].append({
                    "path": path, "sha": HEAD, "type": "blob", "mode": "100644",
                })
                self.assert_status(candidate, "failure", "changes more than documentation")
        candidate = Candidate()
        candidate.provide_documentation()
        candidate.responses[f"git/trees/{TREE}?recursive=1"]["tree"].append({
            "path": ".github/scripts/new.py", "sha": HEAD, "type": "blob", "mode": "100644",
        })
        self.assert_status(candidate, "failure", "acknowledgement is missing or stale")
        candidate.publish.reset_mock()
        candidate.review()
        self.assert_status(candidate, "failure", "requires fresh simulator")

    def test_rerun_of_reused_evidence_invalidates_success(self):
        candidate = Candidate()
        source = candidate.provide_reuse()
        api = candidate.api
        reads = 0

        def change_source(path):
            nonlocal reads
            if path == f"actions/runs/{RUN - 1}":
                reads += 1
                if reads == 4:
                    return {**source.run, "run_attempt": ATTEMPT + 1}
            return api(path)

        candidate.api = Mock(side_effect=change_source)
        self.assert_status(candidate, "failure")
        self.assertEqual(reads, 4)

    def test_unrelated_and_stale_sources_do_not_write(self):
        for changes in (
            {"workflow_id": 1}, {"event": "workflow_dispatch"}, {"run_attempt": ATTEMPT - 1},
            {"head_sha": "4" * 40},
        ):
            with self.subTest(changes=changes):
                candidate = Candidate()
                candidate.event.update(changes)
                self.assertIsNone(candidate.run_publisher())
                candidate.publish.assert_not_called()
        for key, replacement in (
            ("actor", {"id": 7}), ("head_repository", {"id": 7}), ("path", ".github/workflows/other.yml"),
        ):
            with self.subTest(key=key):
                candidate = Candidate()
                candidate.run[key] = replacement
                self.assertIsNone(candidate.run_publisher())
                candidate.publish.assert_not_called()

    def test_older_completed_run_cannot_override_newer_source(self):
        candidate = Candidate()
        newer = {**candidate.run, "id": RUN + 1, "run_number": 6, "status": "queued", "conclusion": None}
        candidate.responses[LATEST] = {"total_count": 2, "workflow_runs": [candidate.run, newer]}
        self.assertIsNone(candidate.run_publisher())
        candidate.publish.assert_not_called()

    def test_ignores_wrong_pr_current_base_head_and_merge_parents(self):
        for edit in (
            lambda c: c.pull["base"].update(ref="develop"),
            lambda c: c.pull["base"].update(sha=HEAD),
            lambda c: c.pull["head"].update(sha=BASE),
            lambda c: c.pull.update(state="closed"),
            lambda c: c.pull.update(created_at="2026-12-19T12:00:00Z"),
            lambda c: c.pull["user"].update(id=3),
            lambda c: c.responses["branches/main"]["commit"].update(sha=HEAD),
            lambda c: c.responses[f"git/commits/{MERGE}"]["parents"].reverse(),
        ):
            with self.subTest(edit=edit):
                candidate = Candidate()
                edit(candidate)
                self.assertIsNone(candidate.run_publisher())
                candidate.publish.assert_not_called()

    def test_live_head_base_or_attempt_can_change_during_download(self):
        for edit in (
            lambda c: c.pull["head"].update(sha=BASE),
            lambda c: c.responses["branches/main"]["commit"].update(sha=HEAD),
            lambda c: c.run.update(run_attempt=ATTEMPT + 1),
        ):
            with self.subTest(edit=edit):
                candidate = Candidate()
                download = candidate.download

                def mutate(artifact_id):
                    archive = download(artifact_id)
                    edit(candidate)
                    return archive

                candidate.download = mutate
                self.assertIsNone(candidate.run_publisher())
                candidate.publish.assert_not_called()

    def test_rejects_failed_cancelled_or_missing_attempt_coverage(self):
        for edit, description in (
            (lambda c: c.run.update(conclusion="cancelled"), "metadata disagrees"),
            (lambda c: c.gate.update(conclusion="failure"), "Simulator gate did not succeed"),
            (lambda c: c.gate.update(name="Other gate"), "unique Simulator gate"),
            (lambda c: c.job.update(run_attempt=1), "job does not match"),
            (lambda c: c.job.update(conclusion="failure"), "simulator tests failed"),
            (lambda c: c.responses[c.artifact_path].update(artifacts=[], total_count=0), "unique simulator artifact"),
        ):
            with self.subTest(edit=edit):
                candidate = Candidate()
                edit(candidate)
                self.assert_status(candidate, "failure", description)

    def test_rejects_digest_wrong_artifact_run_and_wrong_tested_commit(self):
        candidate = Candidate()
        candidate.download = lambda _: b"wrong artifact"
        self.assert_status(candidate, "failure", "size and digest")
        candidate = Candidate()
        candidate.artifact["workflow_run"]["id"] += 1
        self.assert_status(candidate, "failure", "immutable metadata")
        candidate = Candidate()
        candidate.manifest["commit"] = HEAD
        self.assert_status(candidate, "failure", "current PR merge")

    def test_policy_addition_deletion_and_mode_changes_require_acknowledgement(self):
        for edit in (
            lambda entries: entries.append({"path": ".github/tests/new.py", "sha": HEAD, "type": "blob", "mode": "100644"}),
            lambda entries: entries.pop(0),
            lambda entries: entries[0].update(mode="100755"),
        ):
            with self.subTest(edit=edit):
                candidate = Candidate()
                edit(candidate.responses[f"git/trees/{TREE}?recursive=1"]["tree"])
                self.assert_status(candidate, "failure", "acknowledgement is missing or stale")

    def test_resource_bounded_candidate_policy_data_and_new_case_inventory(self):
        candidate = Candidate()
        candidate.review()
        candidate.manifest["cases"] = ["FloodlightTests/NewCase"]
        candidate.update_blob(PUBLISHER.DATA_PATHS[0], b"FloodlightTests/NewCase\n")
        candidate.update_blob(PUBLISHER.DATA_PATHS[1], (ROOT / PUBLISHER.DATA_PATHS[1]).read_bytes())
        self.assert_status(candidate, "success")
        for edit, description in (
            (lambda blob: blob.update(size=65_537), "policy blob metadata"),
            (lambda blob: blob.update(content="d3Jvbmc="), "blob checksum disagrees"),
        ):
            with self.subTest(edit=edit):
                candidate = Candidate()
                candidate.review()
                blob = candidate.update_blob(PUBLISHER.DATA_PATHS[0], b"FloodlightTests/NewCase\n")
                edit(blob)
                self.assert_status(candidate, "failure", description)

    def test_acknowledged_policy_rejects_skipped_simulator(self):
        candidate = Candidate()
        candidate.review()
        candidate.provide_reuse()
        candidate.responses[f"git/trees/{TREE}?recursive=1"]["tree"][0].update(mode="100755")
        self.assert_status(candidate, "failure", "requires fresh simulator")

    def test_acknowledgement_requires_single_exact_current_lowercase_head(self):
        valid = f"CI policy reviewed: {HEAD}"
        self.assertTrue(PUBLISHER.acknowledged(f"Text\r\n{valid}\r\n", HEAD))
        for body in (None, valid.replace(HEAD, BASE), valid.upper(), f" {valid}", f"{valid} ",
                     f"{valid}\n{valid}", f"{valid}\nCI policy reviewed: malformed"):
            self.assertFalse(PUBLISHER.acknowledged(body, HEAD))


if __name__ == "__main__":
    unittest.main()
