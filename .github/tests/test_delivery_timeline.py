import csv
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
REPORT = ROOT / "scripts/delivery_timeline.py"
BASELINE = ROOT / "docs/themes/feature-delivery-performance-baseline.csv"
CANDIDATE = {"head": "a" * 40, "base": "b" * 40, "tree": "c" * 40}
PRIOR = {**CANDIDATE, "head": "d" * 40, "tree": "e" * 40}
LANDED = "f" * 40


def at(minute):
    return f"2026-12-19T01:{minute:02d}:00Z"


def snapshot():
    return {
        "pr": 77,
        "branch": "feature/delivery-timeline",
        "state": "open",
        "opened": at(1),
        "implementation_started": at(0),
        "current": CANDIDATE.copy(),
        "required_local": [1],
        "revisions": [
            {**PRIOR, "observed": at(1)},
            {
                **CANDIDATE,
                "observed": at(5),
                "local": [
                    {"check": 1, "started": at(6), "finished": at(16), "result": "success"}
                ],
                "reviewed": at(12),
                "protected_green": at(14),
            },
        ],
        "attempts": [
            {
                **PRIOR,
                "run": 10,
                "attempt": 1,
                "result": "failure",
                "queued": at(2),
                "started": at(3),
                "finished": at(8),
                "mac_jobs": [{"job": 21, "started": at(3), "finished": at(8)}],
            },
            {
                **CANDIDATE,
                "run": 11,
                "attempt": 1,
                "result": "success",
                "queued": at(6),
                "started": at(7),
                "finished": at(14),
                "mac_jobs": [
                    {"job": 22, "started": at(7), "finished": at(14)},
                    {"job": 23, "started": at(9), "finished": at(13)},
                ],
            },
        ],
    }


def delivery_snapshot():
    data = snapshot()
    data["state"] = "merged"
    data["merge"] = {**CANDIDATE, "commit": LANDED, "at": at(17)}
    data["release"] = {
        "authorized": True,
        "commit": LANDED,
        "tree": CANDIDATE["tree"],
        "tag": "v0.17.1",
        "version": "0.17.1",
        "build": 1042,
        "tag_verified": at(18),
        "published": at(19),
    }
    return data


def readback(minute, **changes):
    return {
        "at": at(minute),
        "version": "0.17.1",
        "build": 1042,
        "notes": True,
        "internal_group": True,
        "state": "IN_BETA_TESTING",
        **changes,
    }


class DeliveryTimelineTests(unittest.TestCase):
    def execute(self, data):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "snapshot.json"
            path.write_text(json.dumps(data), encoding="utf-8")
            return subprocess.run(
                [sys.executable, str(REPORT), str(path)], capture_output=True, text=True
            )

    def report(self, data):
        result = self.execute(data)
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads(result.stdout)

    def test_reconstructs_all_six_baseline_totals(self):
        result = subprocess.run(
            [sys.executable, str(REPORT), "--baseline", str(BASELINE)],
            check=True, capture_output=True, text=True,
        )
        with BASELINE.open(encoding="utf-8", newline="") as baseline:
            expected = {
                int(row["PR"]): float(row["PR to TestFlight (seconds)"])
                for row in csv.DictReader(baseline)
            }
        actual = {row["pr"]: row["pr_to_testflight_seconds"] for row in json.loads(result.stdout)["rows"]}
        self.assertEqual(set(actual), {70, 71, 72, 73, 75, 76})
        for pr, seconds in expected.items():
            with self.subTest(pr=pr):
                self.assertAlmostEqual(actual[pr], seconds, delta=1)

    def test_retains_failed_attempt_and_overlapping_revisions(self):
        data = delivery_snapshot()
        report = self.report(data)
        self.assertEqual(len(report["revisions"]), 2)
        self.assertEqual([attempt["result"] for attempt in report["attempts"]], ["failure", "success"])
        self.assertEqual(report["recorded_wall_seconds"], 12 * 60)
        self.assertEqual(report["mac_seconds"], (5 + 7 + 4) * 60)
        self.assertEqual(report["ready_at"], at(16))
        self.assertEqual(report["local_wait_seconds"], 2 * 60)
        self.assertEqual(report["ready_delay_seconds"], 60)

    def test_pending_and_failed_local_checks_block_readiness(self):
        for result, blocker in (("pending", "local_pending"), ("failure", "local_failed")):
            with self.subTest(result=result):
                data = snapshot()
                check = data["revisions"][-1]["local"][0]
                check["result"] = result
                if result == "pending":
                    del check["finished"]
                report = self.report(data)
                self.assertIn(blocker, report["blockers"])
                self.assertIsNone(report["ready_at"])
                self.assertIsNone(report["local_wait_seconds"])

    def test_requires_review_and_protected_green(self):
        for field, blocker in (
            ("reviewed", "review_pending"),
            ("protected_green", "protected_pending"),
        ):
            with self.subTest(field=field):
                data = snapshot()
                del data["revisions"][-1][field]
                report = self.report(data)
                self.assertIn(blocker, report["blockers"])
                self.assertIsNone(report["ready_at"])

    def test_new_head_or_base_invalidates_previous_readiness(self):
        for key in ("head", "base"):
            with self.subTest(key=key):
                data = snapshot()
                data["current"][key] = "0" * 40
                report = self.report(data)
                self.assertIn("stale_candidate", report["blockers"])
                self.assertIsNone(report["ready_at"])

    def test_abandoned_record_remains_visible(self):
        data = snapshot()
        data["state"] = "abandoned"
        report = self.report(data)
        self.assertEqual(report["state"], "abandoned")
        self.assertEqual(report["delivery_state"], "abandoned")
        self.assertIsNone(report["next_delivery_action"])
        self.assertIsNone(report["pr_to_testflight_seconds"])

    def test_requires_release_authority_landed_tree_and_verified_tag(self):
        for field, value, blocker in (
            ("authorized", False, "authority_missing"),
            ("tree", PRIOR["tree"], "landed_tree_unverified"),
            ("tag_verified", None, "tag_unverified"),
        ):
            with self.subTest(field=field):
                data = delivery_snapshot()
                data["release"][field] = value
                report = self.report(data)
                self.assertIn(blocker, report["release_blockers"])
                self.assertIsNone(report["next_delivery_action"])

    def test_dry_run_precedes_live_dispatch(self):
        data = delivery_snapshot()
        report = self.report(data)
        self.assertIn("dry_run_pending", report["release_blockers"])
        self.assertEqual(report["next_delivery_action"], "dry_run")
        data["release"]["dry_run_passed"] = at(20)
        self.assertEqual(self.report(data)["next_delivery_action"], "live")

    def test_dispatch_waits_for_readiness_even_after_merge(self):
        data = delivery_snapshot()
        data["revisions"][-1]["local"] = []
        data["release"]["dry_run_passed"] = at(20)
        report = self.report(data)
        self.assertIn("local_pending", report["blockers"])
        self.assertIn("readiness_unverified", report["release_blockers"])
        self.assertIsNone(report["next_delivery_action"])

    def test_live_dispatch_does_not_require_a_build_number_or_repeat_while_pending(self):
        data = delivery_snapshot()
        release = data["release"]
        del release["build"]
        self.assertEqual(self.report(data)["next_delivery_action"], "dry_run")
        release["dry_run_dispatched"] = at(20)
        self.assertIsNone(self.report(data)["next_delivery_action"])
        release["dry_run_passed"] = at(21)
        self.assertEqual(self.report(data)["next_delivery_action"], "live")
        release["live_dispatched"] = at(22)
        report = self.report(data)
        self.assertIn("live_readback_pending", report["release_blockers"])
        self.assertIsNone(report["next_delivery_action"])
        release["upload_accepted"] = at(23)
        report = self.report(data)
        self.assertIn("build_missing", report["release_blockers"])
        self.assertIsNone(report["next_delivery_action"])

    def test_job_queue_observations_are_retained_and_excluded_from_mac_time(self):
        data = snapshot()
        attempt = data["attempts"][-1]
        attempt["jobs"] = [{"job": 24, "queued": at(7), "started": at(8), "finished": at(14)}]
        attempt["mac_jobs"][0]["queued"] = at(6)
        report = self.report(data)
        self.assertEqual(report["attempts"][-1]["jobs"], attempt["jobs"])
        self.assertEqual(report["attempts"][-1]["mac_jobs"], attempt["mac_jobs"])
        self.assertEqual(report["recorded_wall_seconds"], 12 * 60)
        self.assertEqual(report["mac_seconds"], (5 + 7 + 4) * 60)
        attempt["jobs"][0]["queued"] = at(9)
        self.assertEqual(self.execute(data).returncode, 2)

    def test_accepted_upload_uses_notes_only_until_first_complete_readback(self):
        data = delivery_snapshot()
        release = data["release"]
        release["dry_run_passed"] = at(20)
        release["upload_accepted"] = at(21)
        release["readbacks"] = [
            readback(22, build=1041),
            readback(23, notes=False),
            readback(24, internal_group=False),
            readback(25, state="PROCESSING"),
        ]
        report = self.report(data)
        self.assertEqual(report["next_delivery_action"], "notes_only")
        self.assertIsNone(report["verified_at"])
        release["readbacks"].extend([readback(28), readback(26)])
        report = self.report(data)
        self.assertEqual(report["verified_at"], at(26))
        self.assertEqual(report["implementation_to_testflight_seconds"], 26 * 60)
        self.assertEqual(report["pr_to_testflight_seconds"], 25 * 60)
        self.assertIsNone(report["next_delivery_action"])

    def test_invalid_identifier_never_echoes_input(self):
        data = snapshot()
        data["current"]["head"] = "private-value\nhttps://example.invalid/private"
        result = self.execute(data)
        self.assertEqual(result.returncode, 2)
        self.assertEqual(result.stdout, "")
        self.assertNotIn("private", result.stderr)
        self.assertNotIn("example.invalid", result.stderr)


if __name__ == "__main__":
    unittest.main()
