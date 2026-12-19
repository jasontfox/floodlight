from contextlib import redirect_stderr, redirect_stdout
from copy import deepcopy
import importlib.util
from io import StringIO
import json
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from test_verify_simulator_evidence import (
    ATTEMPT, BASE, CANDIDATE, HEAD, MERGE, POLICY, POLICY_TREE, ROOT, RUN, TREE, Fixture, zip_archive,
)


SPEC = importlib.util.spec_from_file_location(
    "find_simulator_evidence", ROOT / ".github/scripts/find-simulator-evidence.py"
)
FINDER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(FINDER)
HISTORY = f"actions/workflows/{FINDER.verifier.WORKFLOW_ID}/runs?status=completed&per_page=20"
CURRENT = 100
CURRENT_PATH = f"actions/runs/{CURRENT}"
OTHER_TREE = "9" * 40


class FinderTests(unittest.TestCase):
    def setUp(self):
        runner = patch.dict(os.environ, {"GITHUB_ACTIONS": "false"})
        runner.start()
        self.addCleanup(runner.stop)
        self.fixture = Fixture()
        self.fixture.run["run_number"] = 1
        self.fixture.set_archive(zip_archive(json.dumps(self.fixture.manifest).encode()))
        self.client = self.fixture
        self.records = self.fixture.responses
        self.records["branches/main"]["commit"]["sha"] = CANDIDATE
        self.records[f"git/commits/{HEAD}"] = {"sha": HEAD, "tree": {"sha": TREE}}
        self.records[CURRENT_PATH] = {
            **self.fixture.run, "id": CURRENT, "event": "workflow_dispatch", "head_branch": "main",
            "head_sha": CANDIDATE, "status": "in_progress", "conclusion": None,
        }
        self.records[HISTORY] = {"workflow_runs": [self.fixture.run]}

    def add_run(self, conclusion, *, matching=True, overall=None):
        identifier = RUN + 1
        run = deepcopy(self.fixture.run)
        run.update(id=identifier, run_number=2, conclusion=overall or conclusion)
        if not matching:
            run["head_sha"] = "7" * 40
            self.records[f"git/commits/{run['head_sha']}"] = {
                "sha": run["head_sha"], "tree": {"sha": OTHER_TREE},
            }
        if conclusion == "skipped":
            run["conclusion"] = overall or "success"
        self.records[HISTORY]["workflow_runs"].append(run)
        self.records[f"actions/runs/{identifier}"] = run
        jobs = deepcopy(self.records[self.fixture.jobs_path])
        jobs["jobs"][0].update(run_id=identifier, head_sha=run["head_sha"], conclusion=conclusion)
        self.records[f"actions/runs/{identifier}/attempts/{run['run_attempt']}/jobs?per_page=100"] = jobs
        return run

    def invoke(self, explicit="", *, candidate=CANDIDATE, policy=POLICY, checkout=POLICY):
        with TemporaryDirectory() as directory:
            output = Path(directory) / "output"
            output.write_text("existing=true\n")
            with (
                redirect_stdout(StringIO()), redirect_stderr(StringIO()),
                patch.object(FINDER.verifier, "GitHub", return_value=self.client),
                patch.object(FINDER.subprocess, "check_output", return_value=checkout + "\n"),
            ):
                status = FINDER.main([
                    "--candidate", candidate, "--policy-commit", policy, "--current-run", str(CURRENT),
                    "--source-run", str(explicit), "--output", str(output),
                ])
            return status, dict(line.split("=", 1) for line in output.read_text().splitlines())

    def assert_reuse(self, outcome):
        self.assertEqual(outcome, (0, {
            "existing": "true", "decision": "reuse", "source_run": str(RUN),
            "source_attempt": str(self.fixture.run["run_attempt"]), "tested_tree": TREE,
        }))

    def assert_fresh(self, outcome):
        self.assertEqual(outcome, (0, {"existing": "true", "decision": "fresh"}))

    def assert_explicit_rejected(self, outcome):
        self.assertEqual(outcome, (1, {"existing": "true"}))

    def test_automatic_and_explicit_use_actual_verifier(self):
        self.assert_reuse(self.invoke())
        self.assert_reuse(self.invoke(RUN))

    def test_current_pr_uses_synthetic_merge_tree(self):
        self.records[CURRENT_PATH].update(event="pull_request", head_sha=HEAD, head_branch=self.fixture.run["head_branch"])
        self.records[f"git/commits/{CANDIDATE}"]["parents"] = [{"sha": BASE}, {"sha": HEAD}]
        self.records["branches/main"]["commit"]["sha"] = BASE
        self.assert_reuse(self.invoke())
        self.assert_fresh(self.invoke(candidate=HEAD))

    def test_policy_change_and_other_sources_require_fresh_tests(self):
        self.records[f"git/trees/{TREE}?recursive=1"]["tree"].append({
            "path": ".github/tests/new_test.py", "type": "blob", "mode": "100644", "sha": HEAD,
        })
        self.assert_fresh(self.invoke())
        self.assert_explicit_rejected(self.invoke(RUN))
        for event, branch in (("push", "main"), ("workflow_dispatch", "develop")):
            with self.subTest(event=event, branch=branch):
                self.records[CURRENT_PATH].update(event=event, head_branch=branch)
                self.assert_fresh(self.invoke())

    def test_ineligible_current_candidate_and_local_policy_drift(self):
        self.assert_fresh(self.invoke(candidate=HEAD))
        self.assert_explicit_rejected(self.invoke(RUN, candidate=HEAD))
        self.assert_fresh(self.invoke(policy=HEAD))
        self.records[CURRENT_PATH]["workflow_id"] = 1
        self.assert_fresh(self.invoke())

    def test_github_actions_candidate_must_match_event_sha_and_run(self):
        with patch.dict(os.environ, {"GITHUB_ACTIONS": "true", "GITHUB_SHA": HEAD, "GITHUB_RUN_ID": str(CURRENT)}):
            self.assert_explicit_rejected(self.invoke(RUN))
        with patch.dict(os.environ, {"GITHUB_ACTIONS": "true", "GITHUB_SHA": CANDIDATE, "GITHUB_RUN_ID": "101"}):
            self.assert_fresh(self.invoke())
        with patch.dict(
            os.environ, {"GITHUB_ACTIONS": "true", "GITHUB_SHA": CANDIDATE, "GITHUB_RUN_ID": str(CURRENT)}
        ):
            self.assert_reuse(self.invoke())

    def test_documentation_skip_validates_exact_fork_pull_request_attempt(self):
        pull = self.records[self.fixture.pr_path][0]
        pull.update(state="open", user={"id": 42})
        pull["head"]["repo"]["id"] = 123
        number = pull["number"]
        ref = f"refs/pull/{number}/merge"
        self.records[CURRENT_PATH].update(
            event="pull_request", head_sha=HEAD, head_branch=pull["head"]["ref"],
            head_repository={"id": 123},
        )
        attempt_path = f"{CURRENT_PATH}/attempts/{ATTEMPT}"
        self.records[attempt_path] = deepcopy(self.records[CURRENT_PATH])
        merge_object = {"type": "commit", "sha": MERGE}
        self.records[f"git/ref/pull/{number}/merge"] = {"ref": ref, "object": merge_object}
        self.records["branches/main"]["commit"]["sha"] = BASE
        self.records[f"git/commits/{BASE}"] = {"sha": BASE, "tree": {"sha": POLICY_TREE}}
        merge_tree = self.records[f"git/trees/{TREE}?recursive=1"]
        readme = {"path": "README.md", "type": "blob", "mode": "100644", "sha": HEAD}
        merge_tree["tree"].append(readme)
        payload = {"number": number, "repository": self.fixture.run["repository"], "pull_request": pull}
        with TemporaryDirectory() as directory:
            event_file = Path(directory) / "event.json"
            event_file.write_text(json.dumps(payload))
            with patch.dict(os.environ, {
                "GITHUB_ACTIONS": "true", "GITHUB_SHA": MERGE, "GITHUB_RUN_ID": str(CURRENT),
                "GITHUB_EVENT_NAME": "pull_request", "GITHUB_RUN_ATTEMPT": str(ATTEMPT),
                "GITHUB_REF": ref, "GITHUB_EVENT_PATH": str(event_file),
            }):
                def invoke():
                    return self.invoke(candidate=MERGE, policy=BASE, checkout=BASE)

                self.assertEqual(invoke(), (0, {"existing": "true", "decision": "documentation-only"}))
                for record, key, bad_value in (
                    (merge_tree, "truncated", True),
                    (readme, "mode", "120000"),
                    (merge_object, "sha", CANDIDATE),
                    (self.records[attempt_path], "run_attempt", ATTEMPT + 1),
                ):
                    with self.subTest(key=key):
                        original = record[key]
                        record[key] = bad_value
                        self.assert_fresh(invoke())
                        record[key] = original
                with patch.dict(os.environ, {"GITHUB_EVENT_NAME": "workflow_dispatch"}):
                    self.assert_fresh(invoke())

    def test_current_run_and_other_workflow_are_excluded_before_jobs(self):
        run = self.add_run("failure")
        del self.records[f"actions/runs/{run['id']}"]
        run["id"] = CURRENT
        self.assert_reuse(self.invoke())
        run.update(id=RUN + 1, workflow_id=1)
        self.assert_reuse(self.invoke())

    def test_newer_skipped_test_and_unrelated_job_failure_do_not_invalidate(self):
        skipped = self.add_run("skipped")
        self.assert_reuse(self.invoke())
        self.assert_reuse(self.invoke(RUN))
        skipped["conclusion"] = "failure"
        path = f"actions/runs/{skipped['id']}/attempts/{skipped['run_attempt']}/jobs?per_page=100"
        self.records[path]["jobs"][0]["conclusion"] = "success"
        self.assert_reuse(self.invoke())
        self.assert_reuse(self.invoke(RUN))

    def test_newer_same_tree_test_failure_invalidates_older_result(self):
        self.add_run("failure")
        self.assert_fresh(self.invoke())
        self.assert_explicit_rejected(self.invoke(RUN))

    def test_newer_different_tree_and_fork_are_filtered_before_jobs(self):
        run = self.add_run("failure", matching=False)
        del self.records[f"actions/runs/{run['id']}"]
        self.assert_reuse(self.invoke())
        run["head_repository"] = {"id": 100}
        del self.records[f"git/commits/{run['head_sha']}"]
        self.assert_reuse(self.invoke())

    def test_source_tested_tree_mismatch_and_current_run_cannot_emit_reuse(self):
        tested_commit = self.fixture.manifest["commit"]
        self.records[f"git/commits/{tested_commit}"]["tree"]["sha"] = OTHER_TREE
        self.assert_fresh(self.invoke())
        self.assert_explicit_rejected(self.invoke(RUN))
        self.assert_explicit_rejected(self.invoke(CURRENT))

    def test_explicit_lookup_failure_and_bounds(self):
        self.assert_explicit_rejected(self.invoke("1\n"))
        self.assert_explicit_rejected(self.invoke(999))
        self.records[HISTORY]["workflow_runs"] *= 21
        self.assert_fresh(self.invoke())
        self.assert_explicit_rejected(self.invoke(RUN))

    def test_transport_error_does_not_leak_unsanitized_message(self):
        with (
            patch.object(self.client, "api", side_effect=subprocess.TimeoutExpired("secret", 45)),
            patch("builtins.print") as printer,
        ):
            self.assert_fresh(self.invoke())
            self.assert_explicit_rejected(self.invoke(RUN))
        self.assertNotIn("secret", str(printer.call_args_list))


if __name__ == "__main__":
    unittest.main()
