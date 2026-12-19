"""Verify attempt-specific GitHub simulator evidence using read-only API requests."""

import argparse
from datetime import datetime
from hashlib import sha256
from http.client import HTTPException
from io import BytesIO
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
from urllib.error import HTTPError
from urllib.parse import urlsplit
from urllib.request import HTTPRedirectHandler, ProxyHandler, Request, build_opener
from zipfile import BadZipFile, ZIP_DEFLATED, ZIP_STORED, ZipFile
import zlib

from simulator_evidence import validate_manifest


REPOSITORY = "jasontfox/floodlight"
REPOSITORY_ID = 1497293456
OWNER_ID = 4161622
WORKFLOW_ID = 458498765
WORKFLOW_PATH = ".github/workflows/internal-testflight.yml"
POLICY_PATHS = (
    WORKFLOW_PATH,
    ".github/testflight.json",
    ".github/scripts/testflight-simulator.py",
    ".github/scripts/simulator_evidence.py",
    ".github/testflight-simulator-cases.txt",
    "Floodlight.xcodeproj/xcshareddata/xcschemes/Floodlight.xcscheme",
)
POLICY_DIRECTORIES = (".github/workflows", ".github/scripts", ".github/tests")
REQUIRED_STEPS = (
    "Test on iOS simulator",
    "Record simulator evidence",
    "Upload simulator evidence",
)
ROOT_DOCUMENTS = frozenset({"README.md", "DESIGN.md", "CONTRIBUTING.md", "concepts_brief.md"})
DOCUMENTATION_STEP_PREFIX = "Accept documentation-only merge "
TREE_TYPES = {
    ("blob", "100644"), ("blob", "100755"), ("blob", "120000"),
    ("tree", "040000"), ("commit", "160000"),
}
ARTIFACT_LIMIT = 64 * 1024
MANIFEST_NAME = "simulator-evidence.json"
GITHUB_API = "https://api.github.com"
RUN_URL = "https://github.com/" + REPOSITORY + "/actions/runs/"


class Rejection(ValueError):
    """An evidence failure whose message is safe to print."""


def require(condition, message):
    if not condition:
        raise Rejection(message)


def git_id(value):
    return isinstance(value, str) and re.fullmatch(r"[0-9a-f]{40}", value)


def positive_int(value):
    return type(value) is int and value > 0


def succeeded(record):
    return record["status"] == "completed" and record["conclusion"] == "success"


def timestamp(value):
    require(
        isinstance(value, str) and re.fullmatch(r"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z", value),
        "GitHub returned an invalid timestamp",
    )
    return datetime.fromisoformat(value.replace("Z", "+00:00"))


def no_duplicates(pairs):
    obj = dict(pairs)
    require(len(obj) == len(pairs), "manifest contains duplicate JSON keys")
    return obj


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def storage_location(location):
    require(
        isinstance(location, str)
        and "\\" not in location
        and not any(ord(char) <= 32 or ord(char) >= 127 for char in location),
        "GitHub returned an invalid artifact redirect",
    )
    url = urlsplit(location)
    host = url.hostname or ""
    allowed_host = host == "results-receiver.actions.githubusercontent.com" or (
        re.fullmatch(r"[a-z0-9]+\.blob\.core\.windows\.net", host) is not None
    )
    require(
        url.scheme == "https" and allowed_host and url.port in (None, 443)
        and url.username is None and url.password is None and not url.fragment,
        "GitHub returned an unapproved artifact redirect",
    )
    return location


class GitHub:
    def api(self, path):
        return json.loads(subprocess.check_output(
            ["gh", "api", "--hostname", "github.com", "--method", "GET",
             "-H", "X-GitHub-Api-Version: 2026-03-10", f"repos/{REPOSITORY}/{path}"],
            stderr=subprocess.DEVNULL,
            timeout=45,
        ))

    def download(self, artifact_id):
        # Make the second request explicitly, without any GitHub credentials.
        opener = build_opener(ProxyHandler({}), NoRedirect())
        request = Request(
            f"{GITHUB_API}/repos/{REPOSITORY}/actions/artifacts/{artifact_id}/zip",
            headers={"Authorization": f"Bearer {os.environ['GH_TOKEN']}",
                     "X-GitHub-Api-Version": "2026-03-10"},
        )
        try:
            with opener.open(request, timeout=30):
                raise Rejection("GitHub artifact endpoint did not redirect")
        except HTTPError as error:
            with error:
                require(error.code == 302, "GitHub refused the artifact download")
                locations = error.headers.get_all("Location", [])
                require(len(locations) == 1, "GitHub returned an ambiguous artifact redirect")
                location = storage_location(locations[0])
        with opener.open(Request(location), timeout=30) as response:
            require(response.status == 200, "artifact storage did not return an archive")
            archive = response.read(ARTIFACT_LIMIT + 1)
        require(0 < len(archive) <= ARTIFACT_LIMIT, "artifact download exceeds its size limit")
        return archive


def manifest_from_archive(archive, repo_root):
    with ZipFile(BytesIO(archive)) as zipped:
        entries = zipped.infolist()
        require(len(entries) == 1, "artifact must contain exactly one file")
        entry = entries[0]
        file_type = stat.S_IFMT(entry.external_attr >> 16)
        require(
            entry.orig_filename == MANIFEST_NAME and entry.filename == MANIFEST_NAME
            and file_type in (0, stat.S_IFREG) and not entry.flag_bits & 1
            and entry.compress_type in (ZIP_STORED, ZIP_DEFLATED)
            and 0 < entry.file_size <= ARTIFACT_LIMIT
            and 0 < entry.compress_size <= ARTIFACT_LIMIT,
            "artifact contains an invalid manifest entry",
        )
        with zipped.open(entry) as source:
            raw = source.read(ARTIFACT_LIMIT + 1)
        require(len(raw) == entry.file_size, "artifact manifest size is inconsistent")
    return validate_manifest(json.loads(raw.decode("utf-8"), object_pairs_hook=no_duplicates), repo_root)


def verified_run(api, run_id):
    path = f"actions/runs/{run_id}"
    current = api(path)
    attempt = current["run_attempt"]
    require(positive_int(attempt), "GitHub returned an invalid run attempt")
    selected = api(f"{path}/attempts/{attempt}")
    for run in (current, selected):
        require(
            run["id"] == run_id and run["run_attempt"] == attempt
            and run["workflow_id"] == WORKFLOW_ID and run["path"] == WORKFLOW_PATH
            and run["repository"]["id"] == REPOSITORY_ID
            and run["head_repository"]["id"] == REPOSITORY_ID
            and run["actor"]["id"] == OWNER_ID and run["triggering_actor"]["id"] == OWNER_ID,
            "source run does not have the required workflow, repository or actor",
        )
        require(succeeded(run), "source attempt did not finish successfully")
    for key in ("head_sha", "head_branch", "event"):
        require(current[key] == selected[key], "source attempt metadata changed")
    require(git_id(selected["head_sha"]), "GitHub returned an invalid source commit")
    return selected


def attempt_jobs(api, run):
    run_id = run["id"]
    attempt = run["run_attempt"]
    result = api(f"actions/runs/{run_id}/attempts/{attempt}/jobs?per_page=100")
    jobs = result["jobs"]
    require(
        isinstance(jobs, list) and len(jobs) == result["total_count"],
        "GitHub returned incomplete attempt jobs",
    )
    return jobs


def attempt_job(jobs, run, name):
    matches = [job for job in jobs if job["name"] == name]
    require(len(matches) == 1, f"source attempt lacks a unique {name} job")
    job = matches[0]
    require(
        positive_int(job["id"]) and job["run_id"] == run["id"] and job["run_attempt"] == run["run_attempt"]
        and job["head_sha"] == run["head_sha"] and job["status"] == "completed",
        "source job does not match the completed attempt",
    )
    return job


def simulator_job(api, run):
    job = attempt_job(attempt_jobs(api, run), run, "iOS simulator tests")
    require(succeeded(job), "source attempt did not run successful simulator tests")
    require(isinstance(job["steps"], list), "GitHub returned invalid simulator steps")
    for name in REQUIRED_STEPS:
        steps = [step for step in job["steps"] if step["name"] == name]
        require(len(steps) == 1 and succeeded(steps[0]), "a required simulator step did not succeed")
    return job


def attempt_artifact(api, run, job):
    run_id = run["id"]
    attempt = run["run_attempt"]
    result = api(f"actions/runs/{run_id}/artifacts?per_page=100")
    artifacts = result["artifacts"]
    require(
        isinstance(artifacts, list) and len(artifacts) == result["total_count"],
        "GitHub returned incomplete source artifacts",
    )
    matches = [item for item in artifacts if item["name"] == f"simulator-evidence-{attempt}"]
    require(len(matches) == 1, "source attempt lacks a unique simulator artifact")
    artifact = matches[0]
    origin = artifact["workflow_run"]
    require(
        positive_int(artifact["id"]) and artifact["expired"] is False
        and origin["id"] == run_id and origin["head_sha"] == run["head_sha"]
        and origin["head_branch"] == run["head_branch"]
        and origin["repository_id"] == REPOSITORY_ID and origin["head_repository_id"] == REPOSITORY_ID
        and positive_int(artifact["size_in_bytes"]) and artifact["size_in_bytes"] <= ARTIFACT_LIMIT
        and isinstance(artifact["digest"], str)
        and re.fullmatch(r"sha256:[0-9a-f]{64}", artifact["digest"]),
        "source artifact does not have valid immutable metadata",
    )
    require(
        timestamp(job["started_at"]) <= timestamp(artifact["created_at"]) <= timestamp(job["completed_at"]),
        "source artifact was created outside the simulator job",
    )
    return artifact


def get_commit(api, sha):
    commit = api(f"git/commits/{sha}")
    require(commit["sha"] == sha and git_id(commit["tree"]["sha"]), "GitHub returned inconsistent Git data")
    return commit


def owner_prs(api, run):
    # Completed runs may omit their PR association, including after merge or
    # head branch deletion. GitHub can still identify PRs associated with HEAD.
    head_sha = run["head_sha"]
    pulls = api(f"commits/{head_sha}/pulls?per_page=100")
    require(isinstance(pulls, list) and len(pulls) < 100, "GitHub returned ambiguous source PR data")
    matches = [
        pull for pull in pulls
        if pull["head"]["sha"] == head_sha and pull["head"]["ref"] == run["head_branch"]
        and (pull["head"]["repo"] or {}).get("id") == REPOSITORY_ID
        and pull["base"]["repo"]["id"] == REPOSITORY_ID and pull["user"]["id"] == OWNER_ID
        and pull["base"]["ref"] == "main"
    ]
    # A head can be reused in multiple PRs. Prefer explicit run associations.
    associations = run["pull_requests"]
    require(isinstance(associations, list), "GitHub returned invalid run PR associations")
    if associations:
        numbers = {pull["number"] for pull in associations}
        matches = [pull for pull in matches if pull["number"] in numbers]
    return matches


def require_owner_pr(api, run):
    matches = owner_prs(api, run)
    require(len(matches) == 1, "source run lacks a unique same-repository owner PR to main")
    return matches[0]


def protected_main(api):
    branch = api("branches/main")
    require(branch["name"] == "main" and branch["protected"] is True, "main is not protected")
    return branch


def current_pr_merge(api, number, base, head):
    if base == head or protected_main(api)["commit"]["sha"] != base:
        return None
    ref = f"pull/{number}/merge"
    record = api(f"git/ref/{ref}")
    target = record["object"]
    merge = target["sha"]
    require(
        record["ref"] == f"refs/{ref}" and target["type"] == "commit" and git_id(merge),
        "GitHub returned an invalid pull request merge ref",
    )
    commit = get_commit(api, merge)
    if merge in (base, head) or [parent["sha"] for parent in commit["parents"]] != [base, head]:
        return None
    return commit


def tested_tree(api, run, manifest):
    head = run["head_sha"]
    event = run["event"]
    sha = manifest["commit"]
    require(git_id(sha), "manifest names an invalid tested commit")
    tested = get_commit(api, sha)
    if event == "pull_request":
        require_owner_pr(api, run)
        parents = tested["parents"]
        require(
            sha != head and isinstance(parents, list) and len(parents) == 2
            and git_id(parents[0]["sha"]) and parents[0]["sha"] != head
            and parents[1]["sha"] == head,
            "tested PR revision is not a merge into the source run head",
        )
    else:
        require(
            event == "workflow_dispatch" and run["head_branch"] == "main" and sha == head,
            "source is not an eligible main dispatch",
        )
        protected_main(api)
    tree = tested["tree"]["sha"]
    require(tree == manifest["tree"], "manifest does not match the GitHub tested tree")
    return tree


def recursive_tree(api, tree):
    record = api(f"git/trees/{tree}?recursive=1")
    require(
        record["sha"] == tree and record["truncated"] is False and isinstance(record["tree"], list),
        "GitHub returned an incomplete Git tree",
    )
    return record["tree"]


def documentation_entries(api, tree):
    entries = {}
    for entry in recursive_tree(api, tree):
        path = entry["path"]
        kind = (entry["type"], entry["mode"])
        digest = entry["sha"]
        require(
            isinstance(path, str) and all(part not in ("", ".", "..") for part in path.split("/"))
            and path not in entries and kind in TREE_TYPES and git_id(digest),
            "GitHub returned an invalid Git tree entry",
        )
        # Directory hashes change with their descendants. Compare directory paths and types,
        # and include blob hashes to detect content changes.
        entries[path] = (*kind, None if kind == ("tree", "040000") else digest)
    return entries


def documentation_only(api, base_tree, merge_tree):
    if base_tree == merge_tree:
        return False
    base = documentation_entries(api, base_tree)
    merge = documentation_entries(api, merge_tree)
    changed = {path for path in base.keys() | merge.keys() if base.get(path) != merge.get(path)}
    regular = ("blob", "100644")
    directory = ("tree", "040000")
    document_changed = False
    for path in changed:
        for entry in (base.get(path), merge.get(path)):
            if entry is None:
                continue
            if entry[:2] == regular and (path in ROOT_DOCUMENTS or path.startswith("docs/")):
                document_changed = True
                continue
            if entry[:2] == directory and (path == "docs" or path.startswith("docs/")):
                continue
            return False
    return document_changed


def policy_blobs(api, tree):
    policies = {}
    for entry in recursive_tree(api, tree):
        path = entry["path"]
        if path in POLICY_PATHS or path == "scripts/test-simulator-on-mac.sh" or any(
            path == directory or path.startswith(directory + "/") for directory in POLICY_DIRECTORIES
        ):
            require(
                path not in policies and git_id(entry["sha"])
                and (entry["type"], entry["mode"]) in TREE_TYPES,
                "GitHub returned an invalid policy entry",
            )
            policies[path] = (entry["type"], entry["mode"], entry["sha"])
    return policies


def verify(client, run_id, candidate, policy_commit, repo_root, report=lambda _: None, *, exact_commit=False):
    require(positive_int(run_id) and git_id(candidate) and git_id(policy_commit), "invalid verifier inputs")
    api = client.api
    run = verified_run(api, run_id)
    attempt = run["run_attempt"]
    report(f"Source attempt {RUN_URL}{run_id}/attempts/{attempt}")
    job = simulator_job(api, run)
    report(f"Simulator job {RUN_URL}{run_id}/job/{job['id']}")
    artifact = attempt_artifact(api, run, job)
    archive = client.download(artifact["id"])
    require(
        len(archive) == artifact["size_in_bytes"] and len(archive) <= ARTIFACT_LIMIT
        and "sha256:" + sha256(archive).hexdigest() == artifact["digest"],
        "downloaded artifact does not match the GitHub size and digest",
    )
    manifest = manifest_from_archive(archive, repo_root)
    require(
        manifest["kind"] == "hosted" and manifest["suite"] == "full"
        and manifest["repository"] == REPOSITORY and manifest["run_id"] == run_id
        and manifest["run_attempt"] == attempt,
        "manifest does not describe this hosted simulator attempt",
    )
    require(not exact_commit or manifest["commit"] == candidate, "manifest does not name the current PR merge")
    tree = tested_tree(api, run, manifest)
    report(f"Tested Git tree {tree}")
    candidate_tree = get_commit(api, candidate)["tree"]["sha"]
    require(tree == candidate_tree, "candidate and tested Git trees differ")
    policy_tree = get_commit(api, policy_commit)["tree"]["sha"]
    tested_policy = policy_blobs(api, tree)
    require(all(
        path in tested_policy and tested_policy[path][:2] in (("blob", "100644"), ("blob", "100755"))
        for path in POLICY_PATHS
    ), "a required test policy file is missing or invalid")
    require(tested_policy == policy_blobs(api, policy_tree), "tested policy differs from the protected test policy")
    final_run = verified_run(api, run_id)
    require(
        all(final_run[key] == run[key] for key in ("run_attempt", "head_sha", "head_branch", "event")),
        "a newer source attempt replaced the verified attempt",
    )
    return tree, attempt, job["id"]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--run", required=True)
    parser.add_argument("--candidate", required=True)
    parser.add_argument("--policy-commit", required=True)
    args = parser.parse_args()
    if not re.fullmatch(r"[1-9][0-9]{0,19}", args.run):
        print("Rejected simulator evidence due to an invalid source run ID", file=sys.stderr)
        return 1
    run_id = int(args.run)
    source = f"{RUN_URL}{run_id}"
    try:
        root = Path(__file__).resolve().parents[2]
        local_head = subprocess.check_output(
            ["git", "rev-parse", "HEAD"], cwd=root, stderr=subprocess.DEVNULL, timeout=15, text=True,
        ).strip()
        require(local_head == args.policy_commit, "policy commit does not match the verifier checkout")
        verify(GitHub(), run_id, args.candidate, args.policy_commit, root, report=print)
    except Rejection as error:
        print(f"Rejected simulator evidence for {source}: {error}", file=sys.stderr)
        return 1
    except (OSError, subprocess.SubprocessError, ValueError, TypeError, KeyError, AttributeError,
            OverflowError, BadZipFile, RuntimeError, HTTPException, zlib.error):
        # Exception strings from HTTP, JSON and ZIP handling may contain
        # untrusted text, signed URLs, or terminal control codes.
        print(f"Rejected simulator evidence for {source}: unavailable or malformed evidence", file=sys.stderr)
        return 1
    print("Accepted hosted simulator evidence")
    return 0


if __name__ == "__main__":
    sys.exit(main())
