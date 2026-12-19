"""Select fresh hosted simulator tests or reuse a verified exact-tree result."""

import argparse
from http.client import HTTPException
import importlib.util
import json
import os
from pathlib import Path
import re
import subprocess
import sys
from zipfile import BadZipFile
import zlib


ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "verify_simulator_evidence", Path(__file__).with_name("verify-simulator-evidence.py")
)
verifier = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(verifier)

HISTORY_LIMIT = 20
SIMULATOR_JOB = "iOS simulator tests"
LOOKUP_ERRORS = (
    OSError, subprocess.SubprocessError, ValueError, TypeError, KeyError, AttributeError,
    OverflowError, BadZipFile, RuntimeError, HTTPException, zlib.error,
)


def run_id(value):
    verifier.require(re.fullmatch(r"[1-9][0-9]{0,19}", value), "invalid workflow run ID")
    return int(value)


def eligible(run):
    event = run["event"]
    return (
        run["workflow_id"] == verifier.WORKFLOW_ID and run["path"] == verifier.WORKFLOW_PATH
        and run["repository"]["id"] == verifier.REPOSITORY_ID
        and (run["head_repository"] or {}).get("id") == verifier.REPOSITORY_ID
        and run["actor"]["id"] == verifier.OWNER_ID and run["triggering_actor"]["id"] == verifier.OWNER_ID
        and (event == "pull_request" or (
            event == "workflow_dispatch" and run["head_branch"] == "main"
        ))
    )


def documentation_exemption(api, current_id, attempt, candidate, policy_commit, event_ref, payload):
    pull = payload["pull_request"]
    number = payload["number"]
    base = pull["base"]
    head = pull["head"]
    verifier.require(
        verifier.positive_int(number) and pull["number"] == number
        and event_ref == f"refs/pull/{number}/merge"
        and payload["repository"]["id"] == verifier.REPOSITORY_ID and pull["state"] == "open"
        and base["repo"]["id"] == verifier.REPOSITORY_ID and base["ref"] == "main"
        and base["sha"] == policy_commit and verifier.git_id(head["sha"])
        and verifier.positive_int(head["repo"]["id"]),
        "Pull request event does not match the protected base or merge ref",
    )
    path = f"actions/runs/{current_id}"
    for run in (api(path), api(f"{path}/attempts/{attempt}")):
        verifier.require(
            run["id"] == current_id and run["run_attempt"] == attempt
            and run["event"] == "pull_request"
            and run["workflow_id"] == verifier.WORKFLOW_ID and run["path"] == verifier.WORKFLOW_PATH
            and run["repository"]["id"] == verifier.REPOSITORY_ID
            and run["head_repository"]["id"] == head["repo"]["id"]
            and run["head_sha"] == head["sha"] and run["head_branch"] == head["ref"],
            "Current attempt does not match the pull request event",
        )
    commit = verifier.current_pr_merge(api, number, policy_commit, head["sha"])
    verifier.require(
        commit is not None and commit["sha"] == candidate,
        "Current pull request merge does not match the workflow event",
    )
    base_commit = verifier.get_commit(api, policy_commit)
    return verifier.documentation_only(api, base_commit["tree"]["sha"], commit["tree"]["sha"])


def current_tree(api, current_id, candidate):
    current = api(f"actions/runs/{current_id}")
    verifier.require(current["id"] == current_id and eligible(current), "ineligible current run")
    head = current["head_sha"]
    verifier.require(verifier.git_id(head), "invalid current run head commit")
    commit = verifier.get_commit(api, candidate)
    main = verifier.protected_main(api)
    if current["event"] == "pull_request":
        verifier.require_owner_pr(api, current)
        parents = commit["parents"]
        verifier.require(
            candidate != head and isinstance(parents, list) and len(parents) == 2
            and verifier.git_id(parents[0]["sha"]) and parents[0]["sha"] != head
            and parents[0]["sha"] == main["commit"]["sha"]
            and parents[1]["sha"] == head,
            "candidate is not a merge into the current PR head",
        )
    else:
        verifier.require(candidate == head == main["commit"]["sha"], "candidate does not match the current main tip")
    return commit["tree"]["sha"]


def recent_runs(api):
    response = api(
        f"actions/workflows/{verifier.WORKFLOW_ID}/runs?status=completed&per_page={HISTORY_LIMIT}"
    )
    runs = response["workflow_runs"]
    verifier.require(isinstance(runs, list) and len(runs) <= HISTORY_LIMIT, "invalid recent run history")
    numbers = set()
    ids = set()
    for run in runs:
        number = run["run_number"]
        identifier = run["id"]
        verifier.require(
            verifier.positive_int(number) and number not in numbers
            and verifier.positive_int(identifier) and identifier not in ids
            and run["status"] == "completed",
            "inconsistent recent run history",
        )
        numbers.add(number)
        ids.add(identifier)
    return sorted(runs, key=lambda run: run["run_number"], reverse=True)


def matching_head(api, run, tree):
    if not eligible(run):
        return False
    head = run["head_sha"]
    verifier.require(verifier.git_id(head), "invalid source run head commit")
    return verifier.get_commit(api, head)["tree"]["sha"] == tree and (
        run["event"] != "pull_request" or len(verifier.owner_prs(api, run)) == 1
    )


def simulator_conclusion(api, listed):
    identifier = listed["id"]
    attempt = listed["run_attempt"]
    verifier.require(verifier.positive_int(attempt), "invalid source run attempt")
    path = f"actions/runs/{identifier}"
    latest = api(path)
    keys = ("id", "run_number", "run_attempt", "head_sha", "head_branch", "event", "status", "conclusion")
    verifier.require(
        eligible(latest) and all(latest[key] == listed[key] for key in keys),
        "source run changed during selection",
    )
    job = verifier.attempt_job(verifier.attempt_jobs(api, latest), latest, SIMULATOR_JOB)
    conclusion = job["conclusion"]
    verifier.require(
        conclusion in ("success", "skipped"),
        f"same-tree simulator job did not succeed in {verifier.RUN_URL}{identifier}/attempts/{attempt}",
    )
    return conclusion


def select(client, current_id, candidate, policy_commit, source_id, root):
    api = client.api
    tree = current_tree(api, current_id, candidate)
    explicit = None
    if source_id is not None:
        verifier.require(source_id != current_id, "a run cannot verify its own result")
        explicit = api(f"actions/runs/{source_id}")
        verifier.require(
            explicit["id"] == source_id and verifier.succeeded(explicit)
            and verifier.positive_int(explicit["run_number"])
            and matching_head(api, explicit, tree),
            "explicit source is ineligible or its head tree differs from the candidate",
        )
    for run in recent_runs(api):
        identifier = run["id"]
        if explicit is not None and run["run_number"] <= explicit["run_number"]:
            break
        if identifier == current_id or not matching_head(api, run, tree):
            continue
        conclusion = simulator_conclusion(api, run)
        if explicit is None and conclusion == "success" and verifier.succeeded(run):
            return verified_selection(client, run, candidate, tree, policy_commit, root)
    if explicit is not None:
        return verified_selection(client, explicit, candidate, tree, policy_commit, root)
    raise verifier.Rejection("no eligible recent hosted simulator result")


def verified_selection(client, run, candidate, tree, policy_commit, root):
    identifier = run["id"]
    tested_tree, attempt, _ = verifier.verify(client, identifier, candidate, policy_commit, root)
    verifier.require(
        tested_tree == tree and attempt == run["run_attempt"],
        "verified result differs from the selected run attempt or candidate tree",
    )
    return identifier, attempt, tested_tree


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--candidate", required=True)
    parser.add_argument("--policy-commit", required=True)
    parser.add_argument("--current-run", required=True)
    parser.add_argument("--source-run", default="")
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args(argv)
    explicit = bool(args.source_run)

    try:
        current_id = run_id(args.current_run)
        source_id = run_id(args.source_run) if explicit else None
        verifier.require(
            verifier.git_id(args.candidate) and verifier.git_id(args.policy_commit), "invalid commit ID"
        )
        if os.environ.get("GITHUB_ACTIONS") == "true":
            verifier.require(
                args.candidate == os.environ.get("GITHUB_SHA")
                and args.current_run == os.environ.get("GITHUB_RUN_ID"),
                "candidate or current run does not match the GitHub Actions event",
            )
        head = subprocess.check_output(
            ["git", "rev-parse", "HEAD"], cwd=ROOT, stderr=subprocess.DEVNULL, timeout=15, text=True
        ).strip()
        verifier.require(head == args.policy_commit, "policy commit does not match the finder checkout")
        client = verifier.GitHub()
        exempt = False
        if (
            not explicit and os.environ.get("GITHUB_ACTIONS") == "true"
            and os.environ.get("GITHUB_EVENT_NAME") == "pull_request"
        ):
            try:
                with Path(os.environ["GITHUB_EVENT_PATH"]).open(encoding="utf-8") as event_file:
                    payload = json.load(event_file)
                exempt = documentation_exemption(
                    client.api, current_id, run_id(os.environ["GITHUB_RUN_ATTEMPT"]),
                    args.candidate, args.policy_commit, os.environ["GITHUB_REF"], payload,
                )
            except LOOKUP_ERRORS:
                print("Could not verify the documentation-only exemption. Checking simulator evidence.")
        if not exempt:
            selected = select(client, current_id, args.candidate, args.policy_commit, source_id, ROOT)
    except LOOKUP_ERRORS as error:
        reason = str(error) if isinstance(error, verifier.Rejection) else "unavailable or malformed GitHub evidence"
        if explicit:
            print(f"Rejected explicit simulator evidence. {reason}", file=sys.stderr)
            return 1
        print(f"Run fresh simulator tests. {reason}")
        output = "decision=fresh\n"
    else:
        if exempt:
            print("Only documentation changed in the current PR merge. Simulator tests are exempt.")
            output = "decision=documentation-only\n"
        else:
            identifier, attempt, tree = selected
            print(f"Reuse hosted simulator evidence from {verifier.RUN_URL}{identifier}/attempts/{attempt} for {tree}.")
            output = f"source_run={identifier}\nsource_attempt={attempt}\ntested_tree={tree}\ndecision=reuse\n"

    try:
        with args.output.open("a", encoding="utf-8") as handle:
            handle.write(output)
    except OSError:
        print("Could not write the simulator evidence decision.", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
