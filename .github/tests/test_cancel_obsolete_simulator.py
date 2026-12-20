import copy
import importlib.util
from pathlib import Path
import sys
import unittest


SCRIPTS = Path(__file__).resolve().parents[1] / "scripts"
sys.path.insert(0, str(SCRIPTS))
SPEC = importlib.util.spec_from_file_location(
    "cancel_obsolete_simulator", SCRIPTS / "cancel-obsolete-simulator.py",
)
cancel = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(cancel)

HEAD = "a" * 40
OLD = "b" * 40
BASE = "c" * 40
MERGE = "d" * 40
REPO = {"id": cancel.verifier.REPOSITORY_ID}
OWNER = {"id": cancel.verifier.OWNER_ID}
HISTORY = "actions/workflows/458498765/runs?event=pull_request&branch=feature%2Fx&per_page=100&page=1"


def run(identifier, sha):
    return {
        "id": identifier, "run_number": identifier, "run_attempt": 1, "event": "pull_request",
        "head_sha": sha, "head_branch": "feature/x", "created_at": "2026-12-20T01:00:00Z",
        "status": "in_progress", "conclusion": None, "pull_requests": [{"number": 79}],
        "workflow_id": cancel.verifier.WORKFLOW_ID, "path": cancel.verifier.WORKFLOW_PATH,
        "repository": REPO, "head_repository": REPO, "actor": OWNER, "triggering_actor": OWNER,
    }


class Fixture:
    def __init__(self):
        self.old, self.current = run(1, OLD), run(2, HEAD)
        self.pull = {
            "number": 79, "state": "open", "user": OWNER, "created_at": "2026-12-19T01:00:00Z",
            "head": {"sha": HEAD, "repo": REPO, "ref": "feature/x"},
            "base": {"sha": BASE, "repo": REPO, "ref": "main"}, "commits": 2,
        }
        self.event = {"action": "requested", "repository": REPO, "workflow_run": copy.deepcopy(self.current)}
        self.responses = {
            "actions/runs/1": self.old, "actions/runs/2": self.current,
            HISTORY: {"workflow_runs": [self.old, self.current], "total_count": 2},
            "pulls/79": self.pull,
            "branches/main": {"name": "main", "protected": True, "commit": {"sha": BASE}},
            "git/ref/pull/79/merge": {"ref": "refs/pull/79/merge", "object": {"type": "commit", "sha": MERGE}},
            f"git/commits/{MERGE}": {
                "sha": MERGE, "tree": {"sha": "1" * 40}, "parents": [{"sha": BASE}, {"sha": HEAD}],
            },
            f"commits/{OLD}/pulls?per_page=100": [self.pull],
            "pulls/79/commits?per_page=100&page=1": [{"sha": OLD}, {"sha": HEAD}],
        }
        self.posts = []
        self.reads = {}
        self.on_read = lambda path, count: None
        self.accept = True

    def api(self, path):
        self.reads[path] = self.reads.get(path, 0) + 1
        self.on_read(path, self.reads[path])
        return copy.deepcopy(self.responses[path])

    def cancel(self, identifier):
        self.posts.append(identifier)
        return self.accept

    def execute(self):
        return cancel.cancel_obsolete(self, self.event)


class CancellationTest(unittest.TestCase):
    def test_displaced_run_only_and_duplicate_event(self):
        fixture = Fixture()
        self.assertEqual(fixture.execute(), [1])
        fixture.old.update(status="completed", conclusion="cancelled")
        self.assertEqual(fixture.execute(), [])
        self.assertEqual(fixture.posts, [1])

    def test_conflict_when_job_finishes_is_benign(self):
        fixture = Fixture()
        fixture.accept = False
        self.assertEqual(fixture.execute(), [])
        self.assertEqual(fixture.posts, [1])

    def test_latest_same_head_survives_stale_event(self):
        fixture = Fixture()
        fixture.responses[HISTORY] = {"workflow_runs": [fixture.old, fixture.current, run(3, HEAD)], "total_count": 3}
        self.assertEqual(fixture.execute(), [])
        self.assertEqual(fixture.posts, [])

    def test_current_pr_and_target_are_reread_before_post(self):
        for path, count, key, value in (
            ("pulls/79", 3, "state", "closed"),
            ("branches/main", 2, "commit", {"sha": "e" * 40}),
            ("actions/runs/1", 2, "status", "completed"),
            ("actions/runs/2", 3, "run_attempt", 2),
        ):
            with self.subTest(path=path):
                fixture = Fixture()

                def mutate(read_path, read_count):
                    if (read_path, read_count) == (path, count):
                        fixture.responses[path][key] = value

                fixture.on_read = mutate
                self.assertEqual(fixture.execute(), [])
                self.assertEqual(fixture.posts, [])

    def test_missing_association_needs_both_unique_pr_and_complete_membership(self):
        for associations, commits, expected in (
            (1, [OLD, HEAD], [1]),
            (2, [OLD, HEAD], []),
            (1, [HEAD], []),
            (1, [HEAD, BASE], []),
        ):
            with self.subTest(associations=associations, commits=commits):
                fixture = Fixture()
                fixture.old["pull_requests"] = []
                fixture.responses[f"commits/{OLD}/pulls?per_page=100"] *= associations
                fixture.responses["pulls/79/commits?per_page=100&page=1"] = [{"sha": sha} for sha in commits]
                self.assertEqual(fixture.execute(), expected)
                self.assertEqual(fixture.posts, expected)

    def test_dispatch_unavailable_history_ambiguous_associations_and_stale_event(self):
        mutations = (
            lambda fixture: fixture.event["workflow_run"].update(event="workflow_dispatch"),
            lambda fixture: fixture.responses.pop(HISTORY),
            lambda fixture: fixture.responses[HISTORY].update(total_count=3),
            lambda fixture: fixture.old.update(pull_requests=[{"number": 79}, {"number": 80}]),
            lambda fixture: fixture.current.update(run_attempt=2),
        )
        for mutate in mutations:
            with self.subTest(mutate=mutate):
                fixture = Fixture()
                mutate(fixture)
                self.assertEqual(fixture.execute(), [])
                self.assertEqual(fixture.posts, [])


if __name__ == "__main__":
    unittest.main()
