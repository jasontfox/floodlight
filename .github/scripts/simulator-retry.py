"""Authorize a single retry of the observed XCTest runner preparation crash."""

import importlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys

verifier = importlib.import_module("verify-simulator-evidence")
RESULTS_HEADER = "Test session results, code coverage, and logs:"
CRASH = re.compile(
    r"FloodlightUITests-Runner \([0-9]+\) encountered an error "
    r"\(The test runner crashed while preparing to run tests: FloodlightUITests-Runner "
    r"at -\[XCTWaiter\(StallHandling\) handleStalledWait:\]\)"
)
OTHER_FAILURE = re.compile(
    r"(?:^\*\* .*FAILED \*\*$|^.*\berror:|^Test (?:Case|Suite) .*\bfailed\b|"
    r"^Executed .* with [1-9][0-9]* failures?\b|\bencountered an error\b|"
    r"\b(?:crashed|crash detected|uncaught exception|segmentation fault|abort trap|fatal error)\b|"
    r"\b(?:terminated|killed) (?:by|with) signal\b|"
    r"^.*(?:Test (?:Case|Suite) .*FloodlightUITests.*started|Timed out waiting))",
    re.IGNORECASE,
)


def failure_matches(log, status, result_path, unit_count):
    if status != 65 or unit_count <= 0:
        return False
    lines = [line.strip() for line in log.splitlines() if line.strip()]
    if lines.count("Testing failed:") != 1:
        return False
    start = lines.index("Testing failed:")
    block = lines[start + 1:]
    # Xcode can flush this stdout marker after the stderr failure block.
    if block[-1:] == ["Testing started"]:
        block = block[:-1]
    if block[:2] == [RESULTS_HEADER, result_path]:
        block = block[2:]
    if len(block) != 2 or not CRASH.fullmatch(block[0]) or block[1] != "** TEST FAILED **":
        return False
    preceding = lines[:start]
    if any(OTHER_FAILURE.search(line) for line in preceding):
        return False
    summaries = [
        summary
        for suite, summary in zip(preceding, preceding[1:])
        if re.fullmatch(r"Test Suite 'FloodlightTests\.xctest' passed at .+\.", suite)
    ]
    return len(summaries) == 1 and re.fullmatch(
        rf"Executed {unit_count} tests, with 0 failures \(0 unexpected\) in "
        r"[0-9]+(?:\.[0-9]+)? \([0-9]+(?:\.[0-9]+)?\) seconds",
        summaries[0],
    ) is not None


def history(api, head):
    path = f"actions/workflows/{verifier.WORKFLOW_ID}/runs?event=pull_request&head_sha={head}"
    records = {}
    count = None
    # Filtered Actions queries cap their results at 1,000.
    for page in range(1, 11):
        result = api(f"{path}&per_page=100&page={page}")
        if count is None:
            count = result["total_count"]
            verifier.require(type(count) is int and 0 < count <= 1000, "Invalid run history count")
        runs = result["workflow_runs"]
        verifier.require(
            result["total_count"] == count and isinstance(runs, list)
            and len(runs) == min(100, count - len(records)),
            "Incomplete run history",
        )
        for run in runs:
            run_id = run["id"]
            verifier.require(
                verifier.positive_int(run_id) and run_id not in records
                and run["head_sha"] == head and run["event"] == "pull_request"
                and run["workflow_id"] == verifier.WORKFLOW_ID,
                "Inconsistent run history",
            )
            records[run_id] = run
        if len(records) == count:
            return records
    raise verifier.Rejection("Incomplete run history")


def require_eligible(api, run_id, candidate, tree, event_ref, payload):
    repo = verifier.REPOSITORY_ID
    owner = verifier.OWNER_ID
    pull = payload["pull_request"]
    number = payload["number"]
    head, base = pull["head"], pull["base"]
    verifier.require(
        verifier.positive_int(number) and verifier.positive_int(run_id)
        and verifier.git_id(candidate) and verifier.git_id(tree)
        and verifier.git_id(head["sha"]) and verifier.git_id(base["sha"])
        and event_ref == f"refs/pull/{number}/merge"
        and payload["repository"]["id"] == repo and payload["sender"]["id"] == owner,
        "Unexpected pull request event",
    )

    def matches_pull(record):
        return (
            record["number"] == number and record["state"] == "open" and record["user"]["id"] == owner
            and record["head"]["repo"]["id"] == repo and record["head"]["sha"] == head["sha"]
            and record["head"]["ref"] == head["ref"]
            and record["base"]["repo"]["id"] == repo and record["base"]["ref"] == "main"
            and record["base"]["sha"] == base["sha"]
        )

    verifier.require(matches_pull(pull), "Unexpected pull request identity")
    runs = history(api, head["sha"])
    verifier.require(set(runs) == {run_id}, "Current head lacks a unique original run")
    for run in (runs[run_id], api(f"actions/runs/{run_id}")):
        verifier.require(
            run["id"] == run_id and run["run_attempt"] == 1 and run["status"] == "in_progress"
            and run["event"] == "pull_request"
            and run["workflow_id"] == verifier.WORKFLOW_ID and run["path"] == verifier.WORKFLOW_PATH
            and run["repository"]["id"] == repo and run["head_repository"]["id"] == repo
            and run["actor"]["id"] == owner and run["triggering_actor"]["id"] == owner
            and run["head_sha"] == head["sha"] and run["head_branch"] == head["ref"],
            "Unexpected current run identity",
        )
        associations = run["pull_requests"]
        verifier.require(
            isinstance(associations, list)
            and (not associations or [entry["number"] for entry in associations] == [number]),
            "Ambiguous current run association",
        )
    verifier.require(
        matches_pull(verifier.require_owner_pr(api, run)) and matches_pull(api(f"pulls/{number}")),
        "Pull request changed",
    )
    merge = verifier.current_pr_merge(api, number, base["sha"], head["sha"])
    verifier.require(
        merge is not None and merge["sha"] == candidate and merge["tree"]["sha"] == tree,
        "Checkout no longer matches the current merge",
    )


def main():
    env = os.environ
    if (
        env.get("SIMULATOR_RETRY_DISABLED") == "true"
        or env.get("GITHUB_EVENT_NAME") != "pull_request"
        or env.get("GITHUB_RUN_ATTEMPT") != "1"
        or env.get("GITHUB_REPOSITORY") != verifier.REPOSITORY
        or not env.get("GH_TOKEN")
    ):
        return 1
    try:
        log, status, result_path, commit, tree = sys.argv[1:]
        unit_count = sum(
            line.startswith("FloodlightTests/")
            for line in Path(".github/testflight-simulator-cases.txt").read_text().splitlines()
        )
        if not failure_matches(Path(log).read_text(errors="replace"), int(status), result_path, unit_count):
            return 1
        require_eligible(
            verifier.GitHub().api, int(env["GITHUB_RUN_ID"]), commit, tree, env["GITHUB_REF"],
            json.loads(Path(env["GITHUB_EVENT_PATH"]).read_text()),
        )
    except verifier.Rejection as error:
        print(f"Simulator retry skipped: {error}", file=sys.stderr)
        return 1
    except (OSError, subprocess.SubprocessError, ValueError, TypeError, KeyError, AttributeError):
        print("Simulator retry skipped: unavailable or malformed eligibility data", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
