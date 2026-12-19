"""Publish the protected simulator status for a verified owner PR attempt."""

from base64 import b64decode
from hashlib import sha1
import importlib.util
import json
import os
from pathlib import Path
import re
import subprocess
import sys
from tempfile import TemporaryDirectory
from urllib.parse import urlencode


SPEC = importlib.util.spec_from_file_location(
    "find_simulator_evidence", Path(__file__).with_name("find-simulator-evidence.py")
)
finder = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(finder)
verifier = finder.verifier
require = verifier.require
ROOT = Path(__file__).resolve().parents[2]
CONTEXT = "Floodlight / protected simulator"
DATA_PATHS = (".github/testflight-simulator-cases.txt", ".github/testflight.json")
RUN_KEYS = ("id", "run_attempt", "run_number", "event", "head_sha", "head_branch",
            "status", "conclusion")


class GitHub(verifier.GitHub):
    def publish(self, head, state, description, publisher_id):
        subprocess.run(
            ["gh", "api", "--hostname", "github.com", "--method", "POST",
             "-H", "X-GitHub-Api-Version: 2026-03-10",
             f"repos/{verifier.REPOSITORY}/statuses/{head}",
             "--raw-field", f"context={CONTEXT}", "--raw-field", f"state={state}",
             "--raw-field", f"description={description}",
             "--raw-field", f"target_url={verifier.RUN_URL}{publisher_id}"],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True, timeout=45,
        )


def current_run(api, event):
    identifier = event["id"]
    attempt = event["run_attempt"]
    require(
        verifier.positive_int(identifier) and verifier.positive_int(attempt)
        and verifier.git_id(event["head_sha"]),
        "Invalid source event metadata",
    )
    path = f"actions/runs/{identifier}"
    run = api(path)
    if (
        not finder.eligible(run) or run["event"] != "pull_request"
        or run["id"] != identifier or run["head_sha"] != event["head_sha"]
        or run["run_attempt"] != attempt or run["status"] != "completed"
    ):
        return None
    return run


def attempt_matches(api, run):
    path = f"actions/runs/{run['id']}/attempts/{run['run_attempt']}"
    selected = api(path)
    require(
        finder.eligible(selected) and all(selected[key] == run[key] for key in RUN_KEYS)
        and verifier.timestamp(selected["created_at"]) >= verifier.timestamp(run["created_at"]),
        "Exact source attempt metadata disagrees with the completed run",
    )


def owner_candidate(pull, run):
    return (
        pull["state"] == "open" and pull["head"]["sha"] == run["head_sha"]
        and pull["head"]["ref"] == run["head_branch"]
        and (pull["head"]["repo"] or {}).get("id") == verifier.REPOSITORY_ID
        and pull["base"]["ref"] == "main" and pull["base"]["repo"]["id"] == verifier.REPOSITORY_ID
        and pull["user"]["id"] == verifier.OWNER_ID
    )


def current_candidate(api, run, policy_commit):
    matches = [pull for pull in verifier.owner_prs(api, run) if pull["state"] == "open"]
    if len(matches) != 1:
        return None
    number = matches[0]["number"]
    require(verifier.positive_int(number), "Invalid pull request number")
    pull = api(f"pulls/{number}")
    if (
        pull["number"] != number or not owner_candidate(pull, run)
        or verifier.timestamp(run["created_at"]) < verifier.timestamp(pull["created_at"])
    ):
        return None
    main = verifier.protected_main(api)
    if main["commit"]["sha"] != policy_commit or pull["base"]["sha"] != policy_commit:
        return None
    ref = f"pull/{number}/merge"
    record = api(f"git/ref/{ref}")
    target = record["object"]
    merge = target["sha"]
    require(
        record["ref"] == f"refs/{ref}" and target["type"] == "commit" and verifier.git_id(merge),
        "GitHub returned an invalid pull request merge ref",
    )
    commit = verifier.get_commit(api, merge)
    if merge == run["head_sha"] or [parent["sha"] for parent in commit["parents"]] != [policy_commit, run["head_sha"]]:
        return None
    return pull, commit


def latest_candidate_run(api, run):
    query = urlencode({"event": "pull_request", "head_sha": run["head_sha"],
                       "branch": run["head_branch"], "per_page": 100})
    response = api(f"actions/workflows/{verifier.WORKFLOW_ID}/runs?{query}")
    runs = response["workflow_runs"]
    require(
        isinstance(runs, list) and 0 < len(runs) <= 100 and len(runs) == response["total_count"],
        "Incomplete candidate run history",
    )
    matches = []
    for listed in runs:
        require(verifier.positive_int(listed["run_number"]), "Invalid candidate run number")
        if finder.eligible(listed) and listed["event"] == "pull_request":
            require(
                listed["head_sha"] == run["head_sha"] and listed["head_branch"] == run["head_branch"],
                "Candidate run history contains a different head",
            )
            matches.append(listed)
    if not matches:
        return False
    latest = max(matches, key=lambda listed: listed["run_number"])
    return all(latest[key] == run[key] for key in RUN_KEYS)


def acknowledged(body, head):
    lines = [
        line for line in (body or "").replace("\r\n", "\n").split("\n")
        if re.match(r"^\s*ci policy reviewed\b", line, re.IGNORECASE)
    ]
    return lines == [f"CI policy reviewed: {head}"]


def policy_data(api, policy, path):
    kind, mode, digest = policy[path]
    require(kind == "blob" and mode in ("100644", "100755"), "Candidate policy data is not a regular file")
    blob = api(f"git/blobs/{digest}")
    size = blob["size"]
    content = blob["content"]
    require(
        blob["sha"] == digest and blob["encoding"] == "base64" and verifier.positive_int(size)
        and size <= verifier.ARTIFACT_LIMIT and isinstance(content, str)
        and len(content) <= 2 * verifier.ARTIFACT_LIMIT,
        "Invalid candidate policy blob metadata",
    )
    data = b64decode(content.replace("\n", ""), validate=True)
    git_blob = f"blob {size}\0".encode("ascii") + data
    require(len(data) == size and sha1(git_blob).hexdigest() == digest, "Candidate policy blob checksum disagrees")
    return data


def coverage(client, run, pull, commit, policy_commit, root):
    api = client.api
    merge = commit["sha"]
    tree = commit["tree"]["sha"]
    require(verifier.succeeded(run), "Candidate attempt did not finish successfully")
    jobs = verifier.attempt_jobs(api, run)
    gate = verifier.attempt_job(jobs, run, "Simulator gate")
    require(verifier.succeeded(gate), "Candidate Simulator gate did not succeed")
    simulator = verifier.attempt_job(jobs, run, finder.SIMULATOR_JOB)
    policy = verifier.policy_blobs(api, tree)
    baseline = verifier.get_commit(api, policy_commit)["tree"]["sha"]
    changed = policy != verifier.policy_blobs(api, baseline)
    if changed:
        require(acknowledged(pull["body"], run["head_sha"]), "CI policy acknowledgement is missing or stale")
        require(verifier.succeeded(simulator), "A CI policy change requires fresh simulator tests")
        with TemporaryDirectory() as directory:
            data_root = Path(directory)
            (data_root / ".github").mkdir()
            for path in DATA_PATHS:
                (data_root / path).write_bytes(policy_data(api, policy, path))
            result = verifier.verify(client, run["id"], merge, merge, data_root, exact_commit=True)
    elif verifier.succeeded(simulator):
        result = verifier.verify(client, run["id"], merge, policy_commit, root, exact_commit=True)
    else:
        require(simulator["conclusion"] == "skipped", "Candidate simulator tests failed")
        source, attempt, tested_tree = finder.select(client, run["id"], merge, policy_commit, None, root)
        require(tested_tree == tree, "Reused proof does not match the candidate merge tree")
        return changed, (source, attempt)

    require(result == (tree, run["run_attempt"], simulator["id"]), "Fresh coverage disagrees with the candidate attempt")
    return changed, None


def publish(client, event, policy_commit, publisher_id, root=ROOT):
    if event["event"] != "pull_request" or event["workflow_id"] != verifier.WORKFLOW_ID:
        return
    api = client.api
    run = current_run(api, event)
    candidate = current_candidate(api, run, policy_commit) if run else None
    if candidate is None or not latest_candidate_run(api, run):
        return
    pull, commit = candidate
    description = "Verified hosted simulator coverage"
    state = "success"
    changed = False
    try:
        attempt_matches(api, run)
        changed, reused = coverage(client, run, pull, commit, policy_commit, root)
        if reused is not None:
            source, attempt = reused
            selected = verifier.verified_run(api, source)
            require(selected["run_attempt"] == attempt, "A newer attempt replaced the reused evidence")
    except finder.LOOKUP_ERRORS as error:
        state = "failure"
        description = str(error) if isinstance(error, verifier.Rejection) else "Unavailable or malformed simulator evidence"

    # PR and attempt metadata can change while evidence is downloaded and checked.
    fresh = current_candidate(api, run, policy_commit)
    if fresh is None or fresh[0]["number"] != pull["number"] or fresh[1] != commit:
        return
    if state == "success" and changed and not acknowledged(fresh[0]["body"], run["head_sha"]):
        state, description = "failure", "CI policy acknowledgement is missing or stale"
    if not latest_candidate_run(api, run):
        return
    latest = current_run(api, event)
    if latest is None or any(latest[key] != run[key] for key in RUN_KEYS):
        return
    try:
        client.publish(run["head_sha"], state, description, publisher_id)
    except (OSError, subprocess.SubprocessError) as error:
        raise verifier.Rejection("GitHub did not confirm the protected simulator status write") from error
    print(f"{CONTEXT}: {description}")
    return state


def main():
    try:
        env = os.environ
        require(
            env["GITHUB_EVENT_NAME"] == "workflow_run" and env["GITHUB_REF"] == "refs/heads/main"
            and env["GITHUB_REPOSITORY"] == verifier.REPOSITORY
            and env["GITHUB_REPOSITORY_ID"] == str(verifier.REPOSITORY_ID)
            and env["GITHUB_REPOSITORY_OWNER_ID"] == str(verifier.OWNER_ID)
            and env["GITHUB_REF_PROTECTED"] == "true",
            "Status publication requires the protected default branch workflow",
        )
        with Path(env["GITHUB_EVENT_PATH"]).open(encoding="utf-8") as handle:
            payload = json.load(handle)
        require(
            payload["action"] == "completed" and payload["repository"]["id"] == verifier.REPOSITORY_ID
            and payload["repository"]["default_branch"] == "main",
            "Invalid workflow completion event",
        )
        policy_commit = env["GITHUB_SHA"]
        local_head = subprocess.check_output(
            ["git", "rev-parse", "HEAD"], cwd=ROOT, stderr=subprocess.DEVNULL, timeout=15, text=True,
        ).strip()
        require(verifier.git_id(policy_commit) and local_head == policy_commit, "Protected checkout differs from event")
        state = publish(GitHub(), payload["workflow_run"], policy_commit, finder.run_id(env["GITHUB_RUN_ID"]))
        return int(state == "failure")
    except verifier.Rejection as error:
        print(str(error), file=sys.stderr)
        return 1
    except finder.LOOKUP_ERRORS:
        print("Could not verify the current source because required GitHub metadata was unavailable or malformed",
              file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
