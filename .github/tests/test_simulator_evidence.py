import copy
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / ".github/scripts"))

import simulator_evidence as evidence


class ManifestTests(unittest.TestCase):
    def setUp(self):
        self.manifest = {
            "schema": 1,
            "kind": "hosted",
            "repository": evidence.REPOSITORY,
            "commit": "a" * 40,
            "tree": "b" * 40,
            "suite": "full",
            "cases": evidence.expected_cases(ROOT, "full"),
            "elapsed_ms": 1,
            "result_sha256": "c" * 64,
            "run_id": 10,
            "run_attempt": 2,
            **evidence.hosted_policy(ROOT),
        }

    def test_hosted_and_advisory_owner_manifests(self):
        self.assertIs(evidence.validate_manifest(self.manifest, ROOT), self.manifest)
        owner = {
            key: value for key, value in self.manifest.items() if key not in evidence.HOSTED_FIELDS
        }
        owner.update(
            kind="owner-mac",
            suite="ui",
            cases=evidence.expected_cases(ROOT, "ui"),
            xcode_build="27C47",
            simulator_sdk="27.3",
        )
        self.assertEqual(len(owner["cases"]), 9)
        self.assertIs(evidence.validate_manifest(owner, ROOT), owner)

    def test_rejects_bad_schema_policy_and_case_inventory(self):
        cases = self.manifest["cases"]
        for changes in (
            {"schema": True}, {"elapsed_ms": -1}, {"run_id": True}, {"run_attempt": 0},
            {"result_sha256": "A" * 64}, {"tree": "b" * 39}, {"ios_sdk": "27.3"},
            {"simulator_sdk": "27.3"}, {"runtime_build": "24B8118"}, {"xcode_build": "27C47"},
            {"ios_version": "27.3"}, {"device_type": "com.apple.CoreSimulator.SimDeviceType.iPhone-17"},
            {"architecture": "x86_64"}, {"kind": "owner-mac"},
            {"suite": "ui", "cases": evidence.expected_cases(ROOT, "ui")},
            {"cases": cases[:-1]}, {"cases": cases + cases[-1:]},
            {"cases": sorted(cases[1:] + ["FloodlightTests/Suite/testDifferent"])},
            {"cases": list(reversed(cases))}, {"extra": True},
        ):
            with self.subTest(fields=list(changes)), self.assertRaises(ValueError):
                evidence.validate_manifest(self.manifest | changes, ROOT)

    def test_reader_rejects_duplicate_keys_invalid_encoding_and_oversize(self):
        with tempfile.TemporaryDirectory() as directory:
            manifest = Path(directory) / "manifest.json"
            data = json.dumps(self.manifest).encode("utf-8")
            manifest.write_bytes(data)
            self.assertEqual(evidence.read_manifest(manifest, ROOT), self.manifest)
            for content in (
                b'{"schema": 1, ' + data[1:],
                b'\xef\xbb\xbf' + data,
                data + b" " * evidence.MAX_MANIFEST_BYTES,
            ):
                with self.subTest(size=len(content)), self.assertRaises(ValueError):
                    manifest.write_bytes(content)
                    evidence.read_manifest(manifest, ROOT)


class XCTestTests(unittest.TestCase):
    def setUp(self):
        device = {
            "architecture": "arm64",
            "modelName": "iPhone 17e",
            "osBuildNumber": "24B8117",
            "osVersion": "27.2",
            "platform": "iOS Simulator",
        }
        totals = dict(expectedFailures=0, failedTests=0, passedTests=1, skippedTests=0)
        self.summary = {
            **totals,
            "devicesAndConfigurations": [{"device": device, **totals}],
            "finishTime": 103.44,
            "result": "Passed",
            "startTime": 100.0,
            "testFailures": [],
            "totalTestCount": 1,
        }
        self.case_id = "FloodlightTests/Suite/testCase"
        self.result_node = {
            "nodeType": "Test Case",
            "nodeIdentifierURL": evidence.TEST_PREFIX + self.case_id,
            "result": "Passed",
        }
        self.results = {
            "devices": [copy.copy(device)],
            "testNodes": [{"nodeType": "Test Plan", "children": [self.result_node]}],
        }

    def test_summary_and_tree_are_consistent(self):
        self.assertEqual(evidence.test_cases(self.results), [self.case_id])
        self.assertEqual(
            evidence.xctest_metadata(self.summary, self.results, "27.2", "24B8117", 1),
            ("arm64", 3440),
        )
        with self.assertRaises(ValueError):
            evidence.xctest_metadata(self.summary, self.results, "27.2", "24B8118", 1)

    def test_rejects_unsuccessful_results_and_wrong_urls(self):
        for outcome in ("Failed", "Skipped", "Expected Failure"):
            with self.subTest(outcome=outcome), self.assertRaises(ValueError):
                self.result_node["result"] = outcome
                evidence.test_cases(self.results)
        self.result_node.update(result="Passed", nodeIdentifierURL="test://elsewhere/" + self.case_id)
        with self.assertRaises(ValueError):
            evidence.test_cases(self.results)

    def test_rejects_missing_tests_and_additional_devices(self):
        for changes in (
            {"totalTestCount": 2}, {"skippedTests": 1}, {"failedTests": 1},
            {"elapsed_ms": 1, "finishTime": 99}, {"expectedFailures": True},
            {"devicesAndConfigurations": self.summary["devicesAndConfigurations"] * 2},
        ):
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                evidence.xctest_metadata(
                    self.summary | changes, self.results, "27.2", "24B8117", 1
                )

    def test_selected_simulator_must_be_available_on_one_ios_runtime(self):
        device_type = "com.apple.CoreSimulator.SimDeviceType.iPhone-17e"
        runtime_id = "com.apple.CoreSimulator.SimRuntime.iOS-27-2"
        runtime = {
            "identifier": runtime_id, "isAvailable": True, "version": "27.2",
            "buildversion": "24B8117",
        }
        simulator = {"udid": "uuid", "deviceTypeIdentifier": device_type, "isAvailable": True}
        inventory = {"runtimes": [runtime], "devices": {runtime_id: [simulator]}}
        self.assertEqual(evidence.simulator_details(inventory, "uuid"), (device_type, "27.2", "24B8117"))
        with self.assertRaises(ValueError):
            evidence.simulator_details(inventory, "unknown")
        with self.assertRaises(ValueError):
            evidence.simulator_details(inventory | {"runtimes": [runtime] * 2}, "uuid")


class BundleDigestTests(unittest.TestCase):
    def test_digest_uses_utf8_paths_and_binary_framing(self):
        with tempfile.TemporaryDirectory() as directory:
            bundle = Path(directory)
            (bundle / "other").mkdir()
            (bundle / "empty").mkdir()
            (bundle / "other/é").write_bytes(b"abc")
            (bundle / "other/e\u0301").write_bytes(b"\x00")
            (bundle / "z").touch()
            framed = (
                b"\x00\x00\x00\x09other/e\xcc\x81\x00\x00\x00\x00\x00\x00\x00\x01\x00"
                b"\x00\x00\x00\x08other/\xc3\xa9\x00\x00\x00\x00\x00\x00\x00\x03abc"
                b"\x00\x00\x00\x01z\x00\x00\x00\x00\x00\x00\x00\x00"
            )
            self.assertEqual(evidence.result_digest(bundle), hashlib.sha256(framed).hexdigest())

    def test_rejects_symlinks_and_special_files(self):
        with tempfile.TemporaryDirectory() as directory:
            folder = Path(directory)
            bundle = folder / "bundle"
            bundle.mkdir()
            (folder / "symlink").symlink_to(bundle)
            with self.assertRaises(ValueError):
                evidence.result_digest(folder / "symlink")
            (bundle / "link").symlink_to(bundle)
            with self.assertRaises(ValueError):
                evidence.result_digest(bundle)
            (bundle / "link").unlink()
            os.mkfifo(bundle / "pipe")
            with self.assertRaises(ValueError):
                evidence.result_digest(bundle)


class CheckoutTests(unittest.TestCase):
    def test_hosted_metadata_matches_exact_clean_checkout(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory).resolve()
            def git(*args):
                return subprocess.check_output(["git", *args], cwd=root, stderr=subprocess.PIPE)

            git("init")
            (root / "source").touch()
            git("add", "source")
            git(
                "-c", "user.name=Evidence Test", "-c", "user.email=evidence@example.com",
                "commit", "-m", "Fixture",
            )
            commit = git("rev-parse", "HEAD").decode().strip()
            tree = git("rev-parse", "HEAD^{tree}").decode().strip()
            env = {
                "GITHUB_ACTIONS": "true", "GITHUB_REPOSITORY": evidence.REPOSITORY,
                "GITHUB_WORKSPACE": str(root), "GITHUB_SHA": commit,
                "GITHUB_RUN_ID": "10", "GITHUB_RUN_ATTEMPT": "2",
            }
            self.assertEqual(
                evidence.checkout_metadata(root, "hosted", env),
                {"commit": commit, "tree": tree, "run_id": 10, "run_attempt": 2},
            )
            with self.assertRaises(ValueError):
                evidence.checkout_metadata(root, "hosted", env | {"GITHUB_SHA": "0" * 40})
            with self.assertRaises(ValueError):
                evidence.checkout_metadata(root, "owner-mac", {})
            git("checkout", "--detach")
            self.assertEqual(evidence.checkout_metadata(root, "owner-mac", {}), {"commit": commit, "tree": tree})
            (root / "untracked").touch()
            with self.assertRaises(ValueError):
                evidence.checkout_metadata(root, "hosted", env)


if __name__ == "__main__":
    unittest.main()
