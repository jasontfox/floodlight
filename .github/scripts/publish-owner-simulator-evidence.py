"""Validate owner Mac evidence and attach an advisory commit status."""

import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys

from simulator_evidence import read_manifest

REPOSITORY = "jasontfox/floodlight"
MAX_MANIFEST_BYTES = 65536
MAX_EVENT_BYTES = 512 * 1024
STATUS_CONTEXT = "Floodlight simulator / owner Mac evidence"
REPO_ROOT = Path(__file__).resolve().parents[2]


class EvidenceError(Exception):
    pass


def github_api(method, endpoint, payload=None):
    command = ["gh", "api", "--hostname", "github.com", "--method", method, endpoint]
    if payload is not None:
        command.extend(["--input", "-"])
    try:
        result = subprocess.run(
            command,
            input=None if payload is None else json.dumps(payload),
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            timeout=30,
            check=True,
        )
        return json.loads(result.stdout)
    except (OSError, subprocess.SubprocessError, ValueError) as error:
        raise EvidenceError("GitHub evidence API request failed.") from error


def extract_manifest(event_path, report_path):
    with event_path.open("rb") as event_file:
        content = event_file.read(MAX_EVENT_BYTES + 1)
    if len(content) > MAX_EVENT_BYTES:
        raise EvidenceError("The dispatch event exceeds the size limit.")
    event = json.loads(content)
    inputs = event.get("inputs") if isinstance(event, dict) else None
    manifest = inputs.get("manifest") if isinstance(inputs, dict) else None
    if not isinstance(manifest, str):
        raise EvidenceError("The dispatch must supply a simulator evidence manifest.")
    data = manifest.encode("utf-8")
    if not 0 < len(data) <= MAX_MANIFEST_BYTES:
        raise EvidenceError("The simulator evidence manifest exceeds the size limit or is empty.")

    with report_path.open("xb") as report_file:
        report_file.write(data)


def verify_report(report_path):
    report = read_manifest(report_path, REPO_ROOT)
    if report["kind"] != "owner-mac":
        raise EvidenceError("Publication requires owner Mac simulator evidence.")
    commit = report["commit"]
    git_object = github_api("GET", f"repos/{REPOSITORY}/git/commits/{commit}")
    tree = git_object.get("tree") if isinstance(git_object, dict) else None
    if (not isinstance(tree, dict) or git_object.get("sha") != commit
            or tree.get("sha") != report["tree"]):
        raise EvidenceError("The report does not match the exact GitHub commit and tree.")
    return report


def publish(report, run_id):
    if not isinstance(run_id, str) or not re.fullmatch(r"[1-9][0-9]{0,19}", run_id):
        raise EvidenceError("Missing or invalid GitHub Actions run ID.")
    github_api("POST", f"repos/{REPOSITORY}/statuses/{report['commit']}", {
        "context": STATUS_CONTEXT,
        "description": f"Owner Mac {report['suite']} suite passed (advisory)",
        "state": "success",
        "target_url": f"https://github.com/{REPOSITORY}/actions/runs/{run_id}",
    })


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--report", type=Path, required=True)
    action = parser.add_mutually_exclusive_group(required=True)
    action.add_argument("--prepare-from-event", type=Path)
    action.add_argument("--publish", action="store_true")
    args = parser.parse_args()

    os.umask(0o077)
    try:
        if args.prepare_from_event is not None:
            extract_manifest(args.prepare_from_event, args.report)
        report = verify_report(args.report)
        if args.publish:
            publish(report, os.environ.get("GITHUB_RUN_ID"))
            print(f"Published advisory {report['suite']} suite evidence for {report['commit']}.")
        else:
            sanitized = json.dumps(report, separators=(",", ":"), sort_keys=True)
            args.report.write_text(sanitized + "\n", encoding="utf-8")
    except EvidenceError as error:
        sys.exit(str(error))
    except (OSError, RecursionError, ValueError):
        sys.exit("The owner simulator evidence report is invalid or inaccessible.")


if __name__ == "__main__":
    main()
