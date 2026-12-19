"""Check whether this workflow attempt targets the current protected release."""

import argparse
from http.client import HTTPException
import json
import os
from pathlib import Path
import re
import subprocess
import sys
from urllib.request import HTTPRedirectHandler, ProxyHandler, Request, build_opener


REPOSITORY = "jasontfox/floodlight"
REPOSITORY_ID = 1497293456
OWNER_ID = 4161622
WORKFLOW_ID = 458498765
WORKFLOW_PATH = ".github/workflows/internal-testflight.yml"
PROJECT_PATH = "Floodlight.xcodeproj/project.pbxproj"
APP_BUNDLE = "io.github.jasontfox.floodlight"
SHA_PATTERN = r"[0-9a-f]{40}"
VERSION_PATTERN = r"(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}"


class Rejection(ValueError):
    """A failure with a message safe to print in the workflow log."""


def require(condition, message):
    if not condition:
        raise Rejection(message)


def exact_id(value, expected):
    return type(value) is int and value == expected


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


class GitHub:
    def __init__(self, token):
        self.token = token
        self.opener = build_opener(ProxyHandler({}), NoRedirect())

    def get(self, path):
        request = Request(
            f"https://api.github.com/repos/{REPOSITORY}/{path}",
            headers={
                "Accept": "application/vnd.github+json",
                "Authorization": f"Bearer {self.token}",
                "X-GitHub-Api-Version": "2026-03-10",
            },
            method="GET",
        )
        with self.opener.open(request, timeout=15) as response:
            require(response.status == 200, "GitHub did not return the requested data")
            return json.load(response)


def git(repo, *arguments):
    return subprocess.check_output(
        ["git", "--no-replace-objects", "-C", str(repo), *arguments],
        stderr=subprocess.DEVNULL,
        text=True,
        timeout=15,
    )


def committed_file(repo, commit, path):
    entry = git(repo, "ls-tree", commit, "--", path)
    match = re.fullmatch(rf"100(?:644|755) blob ({SHA_PATTERN})\t{re.escape(path)}\n", entry)
    require(match is not None, f"expected a regular committed file at {path}")
    return match[1]


def require_app_version(project, version):
    # These are the Debug and Release XCBuildConfiguration objects for the
    # app's bundle. Validate both and leave resolved settings to xcodebuild.
    app_configurations = []
    for label, content in re.findall(
        r"(?ms)^\t\t[0-9A-F]{24} /\* (Debug|Release) \*/ = \{\n(.*?)^\t\t\};$",
        project,
    ):
        bundles = re.findall(r"(?m)^\s*PRODUCT_BUNDLE_IDENTIFIER\s*=\s*([^;]+);", content)
        if APP_BUNDLE in bundles:
            names = re.findall(r"(?m)^\s*name\s*=\s*([^;]+);", content)
            versions = re.findall(r"(?m)^\s*MARKETING_VERSION\s*=\s*([^;]+);", content)
            require(
                names == [label] and bundles == [APP_BUNDLE] and versions == [version],
                "app build configuration disagrees with the requested marketing version",
            )
            app_configurations.append(label)
    require(
        sorted(app_configurations) == ["Debug", "Release"],
        "expected one Debug and one Release build configuration for the app",
    )


def verify_intent(api, repo, env, policy_commit, commit, version):
    require(
        all(re.fullmatch(SHA_PATTERN, sha) for sha in (policy_commit, commit))
        and len(version) <= 64 and re.fullmatch(VERSION_PATTERN, version),
        "expected exact commit IDs and a numeric major.minor.patch version",
    )
    require(
        env.get("GITHUB_REPOSITORY") == REPOSITORY
        and env.get("GITHUB_REF") == "refs/heads/develop"
        and env.get("GITHUB_REF_PROTECTED") == "true"
        and env.get("GITHUB_EVENT_NAME") == "workflow_dispatch"
        and env.get("GITHUB_SHA") == commit
        and env.get("GITHUB_WORKFLOW_SHA") == commit,
        "expected an exact workflow dispatch on the protected deployment ref",
    )
    run_id, attempt = (env.get(key, "") for key in ("GITHUB_RUN_ID", "GITHUB_RUN_ATTEMPT"))
    require(
        all(re.fullmatch(r"[1-9][0-9]{0,19}", value) for value in (run_id, attempt)),
        "expected an exact workflow run and attempt",
    )
    require(git(repo, "rev-parse", "--verify", "HEAD").strip() == policy_commit,
            "policy checkout does not match the supplied main commit")

    run_path = f"actions/runs/{run_id}"
    for path in (run_path, f"{run_path}/attempts/{attempt}"):
        run = api(path)
        require(
            exact_id(run["id"], int(run_id)) and exact_id(run["run_attempt"], int(attempt))
            and exact_id(run["workflow_id"], WORKFLOW_ID) and run["path"] == WORKFLOW_PATH
            and run["head_sha"] == commit and run["head_branch"] == "develop"
            and run["event"] == "workflow_dispatch"
            and all(
                exact_id(run[key]["id"], REPOSITORY_ID) and run[key]["full_name"] == REPOSITORY
                for key in ("repository", "head_repository")
            )
            and exact_id(run["actor"]["id"], OWNER_ID)
            and exact_id(run["triggering_actor"]["id"], OWNER_ID),
            "GitHub run and attempt must match the owner, repository, workflow, event and commit",
        )

    tag_name = f"v{version}"
    tag_ref = api(f"git/ref/tags/{tag_name}")
    tag_sha = tag_ref["object"]["sha"]
    require(
        tag_ref["ref"] == f"refs/tags/{tag_name}" and tag_ref["object"]["type"] == "tag"
        and isinstance(tag_sha, str) and re.fullmatch(SHA_PATTERN, tag_sha),
        "expected the exact annotated release tag ref",
    )
    tag = api(f"git/tags/{tag_sha}")
    require(
        tag["sha"] == tag_sha and tag["tag"] == tag_name
        and tag["object"]["type"] == "commit" and tag["object"]["sha"] == policy_commit,
        "release tag does not point to the main policy commit",
    )

    policy_tree = git(repo, "rev-parse", f"{policy_commit}^{{tree}}").strip()
    for sha in dict.fromkeys((policy_commit, commit)):
        record = api(f"git/commits/{sha}")
        require(
            record["sha"] == sha and record["tree"]["sha"] == policy_tree,
            "dispatch and tagged main commits must have the same exact tree",
        )
    workflow = api(f"contents/{WORKFLOW_PATH}?ref={commit}")
    require(
        workflow["path"] == WORKFLOW_PATH and workflow["type"] == "file"
        and workflow["sha"] == committed_file(repo, policy_commit, WORKFLOW_PATH),
        "dispatch workflow blob does not match protected main",
    )
    committed_file(repo, policy_commit, f"release-notes/{version}.md")
    project = committed_file(repo, policy_commit, PROJECT_PATH)
    require_app_version(git(repo, "cat-file", "blob", project), version)

    # Read the mutable branch tips last to reduce the interval between the
    # verification and its use. The signing job repeats this entire check.
    for branch, sha in (("main", policy_commit), ("develop", commit)):
        tip = api(f"branches/{branch}")
        require(
            tip["name"] == branch and tip["protected"] is True and tip["commit"]["sha"] == sha,
            f"expected the current protected {branch} tip",
        )


class ArgumentParser(argparse.ArgumentParser):
    def error(self, message):
        raise Rejection("expected --policy-commit, --commit and --version")


def main():
    try:
        parser = ArgumentParser(description=__doc__)
        parser.add_argument("--policy-commit", required=True)
        parser.add_argument("--commit", required=True)
        parser.add_argument("--version", required=True)
        args = parser.parse_args()
        require(os.environ.get("GH_TOKEN"), "expected a read-only GitHub token")
        verify_intent(
            GitHub(os.environ["GH_TOKEN"]).get,
            Path(__file__).resolve().parents[2],
            os.environ,
            args.policy_commit,
            args.commit,
            args.version,
        )
    except Rejection as error:
        sys.exit(f"TestFlight intent blocked: {error}.")
    except (HTTPException, KeyError, OSError, subprocess.SubprocessError, TypeError, ValueError):
        sys.exit("TestFlight intent blocked: could not verify the GitHub run or committed release data.")
    print("Verified explicit TestFlight delivery intent for the protected release.")


if __name__ == "__main__":
    main()
