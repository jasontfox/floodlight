import json
import os
import sys
from urllib.parse import quote
from urllib.request import Request, urlopen


TEST_JOB = "iOS simulator tests"
EVIDENCE_JOB = "Select simulator evidence"
GATE_JOB = "Simulator gate"
UPLOAD_JOB = "Upload internal TestFlight build"
NOTES_JOB = "Publish TestFlight notes"
UPLOAD_STEP = "Upload to App Store Connect"
KNOWN_JOBS = {EVIDENCE_JOB, TEST_JOB, GATE_JOB, UPLOAD_JOB, NOTES_JOB}


def github_api(path):
    request = Request(
        f"{os.environ['GITHUB_API_URL']}/repos/{os.environ['GITHUB_REPOSITORY']}/{path}",
        headers={
            "Accept": "application/vnd.github+json",
            "Authorization": f"Bearer {os.environ['GH_TOKEN']}",
            "X-GitHub-Api-Version": "2026-03-10",
        },
    )
    with urlopen(request, timeout=15) as response:
        return json.load(response)


def check_attempt(run_id, head_sha, attempt):
    history = github_api(f"actions/runs/{run_id}/attempts/{attempt}/jobs?per_page=100")
    jobs = history["jobs"]
    if not isinstance(jobs, list) or not jobs or history["total_count"] != len(jobs):
        raise ValueError(f"attempt {attempt} returned incomplete job history")

    names = set()
    upload = None
    for job in jobs:
        name = job["name"]
        if (
            name not in KNOWN_JOBS
            or name in names
            or job["run_id"] != run_id
            or job["head_sha"] != head_sha
            or job["status"] != "completed"
            or not job["conclusion"]
        ):
            raise ValueError(f"attempt {attempt} returned unexpected job history")
        names.add(name)
        if name == UPLOAD_JOB:
            upload = job

    # A partial rerun can omit jobs. Only attempts containing the upload job
    # could have run the upload step.
    if upload is None:
        return

    steps = upload["steps"]
    if not isinstance(steps, list):
        raise ValueError(f"attempt {attempt} returned incomplete upload steps")
    upload_steps = [step for step in steps if step["name"] == UPLOAD_STEP]
    if upload["conclusion"] != "success":
        if not steps and (
            upload["conclusion"] == "skipped"
            or upload["runner_id"] in (None, 0)
        ):
            return
        if len(upload_steps) == 1 and (
            upload_steps[0]["status"] == "completed"
            and upload_steps[0]["conclusion"] == "skipped"
        ):
            return
    raise ValueError(f"attempt {attempt} may have reached {UPLOAD_STEP}")


def main():
    try:
        head_sha = os.environ["GITHUB_SHA"]
        run_id = int(os.environ["GITHUB_RUN_ID"])
        current_attempt = int(os.environ["GITHUB_RUN_ATTEMPT"])
        if current_attempt < 2:
            raise ValueError("expected a rerun")
        branch = os.environ["TESTFLIGHT_BRANCH"]
        tip = github_api(f"git/ref/heads/{quote(branch, safe='/')}")
        if tip["object"]["sha"] != head_sha:
            raise ValueError("the original commit is no longer the deployment branch tip")
        for attempt in range(1, current_attempt):
            check_attempt(run_id, head_sha, attempt)
    except (KeyError, OSError, TypeError, ValueError) as error:
        sys.exit(
            f"TestFlight rerun blocked: {error}. "
            "Check App Store Connect if a delivery may have started. Use a fresh run for a replacement."
        )
    print("Verified that no prior attempt reached the TestFlight upload step.")


if __name__ == "__main__":
    main()
