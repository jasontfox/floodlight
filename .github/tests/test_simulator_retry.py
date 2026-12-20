import importlib
from pathlib import Path
import sys
import unittest


sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
retry = importlib.import_module("simulator-retry")
RESULT = "/Users/runner/work/_temp/floodlight-simulator.xcresult"
UNIT_PROOF = """2026-12-20 03:13:34.214371+0000 FloodlightUITests-Runner[16678:47780] [Default] Running tests...
Test Suite 'FloodlightTests.xctest' passed at 2026-12-20 03:17:55.768.
         Executed 164 tests, with 0 failures (0 unexpected) in 33.304 (35.620) seconds
"""
CRASH = (
    "FloodlightUITests-Runner (16678) encountered an error (The test runner crashed while "
    "preparing to run tests: FloodlightUITests-Runner at -[XCTWaiter(StallHandling) handleStalledWait:])"
)


class SimulatorRetryTests(unittest.TestCase):
    def test_exact_failure_and_unit_proof(self):
        for results in ("", f"{retry.RESULTS_HEADER}\n\t{RESULT}\n\n"):
            for trailing in ("", "\nTesting started\n"):
                log = f"{UNIT_PROOF}\nTesting failed:\n\n{results}\t{CRASH}\n** TEST FAILED **{trailing}"
                self.assertTrue(retry.failure_matches(log, 65, RESULT, 164))
                self.assertFalse(retry.failure_matches(log, 1, RESULT, 164))
                self.assertFalse(retry.failure_matches(log, 65, RESULT, 165))

    def test_rejects_mixed_or_changed_failure(self):
        for prefix in (
            "Test Case '-[FloodlightTests.Example testExample]' failed (0.001 seconds).\n",
            "Floodlight.swift:1:2: error: compile error\n",
            "Application Floodlight crashed\n",
            "Floodlight terminated with signal 9\n",
            "Executed 1 test, with 1 failure (0 unexpected) in 0.1 (0.1) seconds\n",
            "Test Suite 'FloodlightUITests.xctest' started at 2026-12-20 03:17:55.768.\n",
        ):
            log = f"{UNIT_PROOF}{prefix}Testing failed:\n{CRASH}\n** TEST FAILED **"
            with self.subTest(prefix=prefix):
                self.assertFalse(retry.failure_matches(log, 65, RESULT, 164))
        for block in (
            f"{retry.RESULTS_HEADER}\n{CRASH}",
            f"{RESULT}\n{CRASH}",
            f"{retry.RESULTS_HEADER}\n{RESULT}.wrong\n{CRASH}",
            CRASH.replace("16678", "167a"),
            CRASH.replace("preparing to run tests", "running tests"),
            f"{CRASH}\nAnother failure",
        ):
            with self.subTest(block=block):
                log = f"{UNIT_PROOF}Testing failed:\n{block}\n** TEST FAILED **"
                self.assertFalse(retry.failure_matches(log, 65, RESULT, 164))


if __name__ == "__main__":
    unittest.main()
