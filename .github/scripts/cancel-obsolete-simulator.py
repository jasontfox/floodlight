"""Cancel only verified displaced simulator runs of an open owner PR."""

import importlib.util
import json
import os
from pathlib import Path
import subprocess
from urllib.error import HTTPError
from urllib.parse import urlencode
from urllib.request import Request, build_opener

SPEC = importlib.util.spec_from_file_location(
    "protected_simulator", Path(__file__).with_name("publish-protected-simulator-status.py")
)
publisher = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(publisher)
finder = publisher.finder
verifier = publisher.verifier
require = verifier.require

ACTIVE = {"requested", "queued", "in_progress", "pending", "waiting"}
IDENTITY = ("id", "run_attempt", "run_number", "head_sha", "head_branch", "created_at")
LOOKUP_ERRORS = (*finder.LOOKUP_ERRORS, IndexError)


class GitHub(verifier.GitHub):
    def cancel(self, run_id):
        require(verifier.positive_int(run_id), "Invalid cancellation run ID")
        request = Request(
            f"{verifier.GITHUB_API}/repos/{verifier.REPOSITORY}/actions/runs/{run_id}/cancel",
            headers={"Authorization": f"Bearer {os.environ['GH_TOKEN']}",
                     "X-GitHub-Api-Version": "2026-03-10"},
            method="POST",
        )
        try:
            with build_opener(verifier.NoRedirect()).open(request, timeout=45) as response:
                return response.status == 202
        except HTTPError as error:
            if error.code == 409:
                return False
            raise


def active_run(run):
    return (
        all(verifier.positive_int(run[key]) for key in ("id", "run_number", "run_attempt"))
        and run["event"] == "pull_request" and finder.eligible(run)
        and run["status"] in ACTIVE and run["conclusion"] is None
        and verifier.git_id(run["head_sha"]) and isinstance(run["head_branch"], str)
        and run["head_branch"] not in ("", "main")
        and verifier.timestamp(run["created_at"]) is not None
    )


def same_run(left, right):
    return all(left[key] == right[key] for key in IDENTITY)


def history(api, branch):
    runs = []
    total = None
    for page in range(1, 11):
        query = urlencode({"event": "pull_request", "branch": branch, "per_page": 100, "page": page})
        result = api(f"actions/workflows/{verifier.WORKFLOW_ID}/runs?{query}")
        if total is None:
            total = result["total_count"]
            require(verifier.positive_int(total) and total < 1000, "Unavailable run history")
        batch = result["workflow_runs"]
        require(
            total == result["total_count"] and isinstance(batch, list)
            and len(batch) == min(100, total - len(runs)),
            "Incomplete run history",
        )
        runs.extend(batch)
        if len(runs) == total:
            break
    require(
        len({run["id"] for run in runs}) == total
        and len({run["run_number"] for run in runs}) == total
        and all(
            run["head_branch"] == branch and run["event"] == "pull_request"
            and run["workflow_id"] == verifier.WORKFLOW_ID and run["path"] == verifier.WORKFLOW_PATH
            and verifier.positive_int(run["run_number"]) and verifier.positive_int(run["id"])
            and verifier.git_id(run["head_sha"])
            for run in runs
        ),
        "Inconsistent run history",
    )
    return runs


def newest(runs, current):
    matching = [run for run in runs if run["head_sha"] == current["head_sha"]]
    return bool(matching) and same_run(max(matching, key=lambda run: run["run_number"]), current)


def association(api, run):
    pulls = run["pull_requests"]
    require(isinstance(pulls, list), "Invalid PR associations")
    explicit = bool(pulls)
    if not explicit:
        pulls = api(f"commits/{run['head_sha']}/pulls?per_page=100")
        require(isinstance(pulls, list) and len(pulls) < 100, "Incomplete commit associations")
    require(len(pulls) == 1, "Ambiguous PR association")
    pull = pulls[0]
    number = pull["number"]
    require(verifier.positive_int(number), "Invalid PR number")
    if "head" in pull or not explicit:
        require(
            pull["head"]["ref"] == run["head_branch"]
            and pull["head"]["repo"]["id"] == verifier.REPOSITORY_ID
            and (not explicit or pull["head"]["sha"] == run["head_sha"]),
            "Inconsistent PR head association",
        )
    if "base" in pull or not explicit:
        require(pull["base"]["ref"] == "main" and pull["base"]["repo"]["id"] == verifier.REPOSITORY_ID,
                "Inconsistent PR base association")
    if "user" in pull or not explicit:
        require(pull["user"]["id"] == verifier.OWNER_ID, "Inconsistent PR owner association")
    return number, explicit


def includes_commit(api, pull, sha):
    total = pull["commits"]
    # GitHub limits this endpoint to the first 250 commits.
    require(verifier.positive_int(total) and total <= 250, "Unavailable PR commit history")
    commits = set()
    for page in range(1, (total + 99) // 100 + 1):
        batch = api(f"pulls/{pull['number']}/commits?per_page=100&page={page}")
        require(isinstance(batch, list) and len(batch) == min(100, total - len(commits)),
                "Incomplete PR commit history")
        shas = [commit["sha"] for commit in batch]
        require(all(verifier.git_id(item) for item in shas), "Invalid PR commit history")
        commits.update(shas)
    return len(commits) == total and {sha, pull["head"]["sha"]} <= commits


def current_pull(api, current, number):
    pull = api(f"pulls/{number}")
    require(
        pull["number"] == number and publisher.owner_candidate(pull, current)
        and verifier.timestamp(current["created_at"]) >= verifier.timestamp(pull["created_at"])
        and verifier.git_id(pull["base"]["sha"]),
        "Source is no longer the current owner PR",
    )
    return pull


def displaced(old, current):
    return (
        active_run(old) and old["head_branch"] == current["head_branch"]
        and old["head_sha"] != current["head_sha"]
        and old["run_number"] < current["run_number"]
        and verifier.timestamp(old["created_at"]) <= verifier.timestamp(current["created_at"])
    )


def cancel_obsolete(client, event):
    api = client.api
    canceled = []
    try:
        source = event["workflow_run"]
        require(
            event["action"] in ("requested", "in_progress")
            and event["repository"]["id"] == verifier.REPOSITORY_ID
            and active_run(source),
            "Ineligible source event",
        )
        current = api(f"actions/runs/{source['id']}")
        require(active_run(current) and same_run(current, source), "Stale source event")
        number, _ = association(api, current)
        pull = current_pull(api, current, number)
        base = pull["base"]["sha"]
        require(verifier.current_pr_merge(api, number, base, current["head_sha"]), "Stale PR merge")
        runs = history(api, current["head_branch"])
        require(newest(runs, current), "Source run was superseded")
    except LOOKUP_ERRORS:
        return canceled

    for listed in runs:
        try:
            if not displaced(listed, current):
                continue
            live_history = history(api, current["head_branch"])
            if not newest(live_history, current):
                break
            trigger = api(f"actions/runs/{current['id']}")
            if not active_run(trigger) or not same_run(trigger, current) or association(api, trigger)[0] != number:
                break
            candidate = api(f"actions/runs/{listed['id']}")
            if not same_run(candidate, listed) or not displaced(candidate, trigger):
                continue
            candidate_number, explicit = association(api, candidate)
            if candidate_number != number:
                continue
            pull = current_pull(api, trigger, number)
            if verifier.timestamp(candidate["created_at"]) < verifier.timestamp(pull["created_at"]):
                continue
            if not explicit and not includes_commit(api, pull, candidate["head_sha"]):
                continue
            if pull["base"]["sha"] != base or not verifier.current_pr_merge(api, number, base, trigger["head_sha"]):
                break
            # Refresh both run identities after the potentially paginated membership proof.
            final_trigger = api(f"actions/runs/{trigger['id']}")
            if (
                not active_run(final_trigger) or not same_run(final_trigger, trigger)
                or final_trigger["pull_requests"] != trigger["pull_requests"]
            ):
                break
            final_candidate = api(f"actions/runs/{candidate['id']}")
            if (
                not displaced(final_candidate, final_trigger) or not same_run(final_candidate, candidate)
                or final_candidate["pull_requests"] != candidate["pull_requests"]
            ):
                continue
            # Recheck PR state after membership and merge reads.
            final_pull = current_pull(api, trigger, number)
            if final_pull["base"]["sha"] != base or (not explicit and final_pull["commits"] != pull["commits"]):
                break
            if client.cancel(candidate["id"]):
                canceled.append(candidate["id"])
        except LOOKUP_ERRORS:
            # A run may finish, disappear or become ineligible after listing.
            continue
    return canceled


def main():
    env = os.environ
    if env.get("SIMULATOR_CANCEL_DISABLED", "").lower() == "true":
        return
    try:
        require(
            env["GITHUB_EVENT_NAME"] == "workflow_run" and env["GITHUB_REF"] == "refs/heads/main"
            and env["GITHUB_REPOSITORY"] == verifier.REPOSITORY
            and env["GITHUB_REPOSITORY_ID"] == str(verifier.REPOSITORY_ID)
            and env["GITHUB_REPOSITORY_OWNER_ID"] == str(verifier.OWNER_ID)
            and env["GITHUB_REF_PROTECTED"] == "true",
            "Cancellation requires the protected default branch workflow",
        )
        event = json.loads(Path(env["GITHUB_EVENT_PATH"]).read_text(), object_pairs_hook=verifier.no_duplicates)
        local_head = subprocess.check_output(
            ["git", "rev-parse", "HEAD"], cwd=publisher.ROOT, text=True, timeout=15,
        ).strip()
        require(
            verifier.git_id(local_head) and local_head == env["GITHUB_SHA"]
            and event["repository"]["default_branch"] == "main",
            "Invalid protected checkout or event",
        )
    except LOOKUP_ERRORS:
        raise SystemExit("Cancellation requires a verified protected checkout and event") from None
    for run_id in cancel_obsolete(GitHub(), event):
        print(f"Canceled displaced simulator run {run_id}")


if __name__ == "__main__":
    main()
