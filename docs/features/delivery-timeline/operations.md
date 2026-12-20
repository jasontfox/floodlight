# Record and report delivery timing

Run `python3 scripts/delivery_timeline.py /path/to/pr-77.json` from the repository. Keep one coordinator snapshot per PR. Record `implementation_started` and `branch` at the first implementation handoff and keep those values across revisions. Update `current` whenever the observed PR head, base or synthetic tree changes. Preserve earlier revisions, attempt outcomes and readbacks. Use UTC timestamps ending in Z and full lowercase Git object IDs. Omit unavailable observations.

The report works offline. Before acting, check fresh GitHub state, including the independently verified simulator status and any required owner acknowledgement. Use the [protected release procedure](../ci-main-trunk/operations.md) for merge, release and dispatch. Target a merge within one minute of readiness.

## Collect the observations

- Read `created_at`, `head.sha`, `base.sha`, `merged_at` and `merge_commit_sha` from `gh api repos/{owner}/{repo}/pulls/77`. Before merge, obtain the synthetic tree from the verified test merge commit using `git rev-parse "$test_commit^{tree}"` and match it to the hosted evidence. After merge, resolve the landed commit tree the same way and verify it matches the candidate. Record the authoritative current triple and each revision's observation time.
- Assign positive numeric IDs to the required local checks for this PR. Record each latest result against the tested candidate with its start and finish, including checks run before the PR opened. Record `reviewed` when the required reviews for that candidate are complete. Obtain `protected_green` from the current candidate's verified GitHub Actions protected simulator check completion.
- Query `gh api repos/{owner}/{repo}/actions/runs/801/attempts/1` and paginate `gh api --paginate repos/{owner}/{repo}/actions/runs/801/attempts/1/jobs`. Record each run and attempt separately, including failed ones. Use the attempt's creation or retry request as `queued`. Use the earliest observed job start as `started` and the attempt completion as `finished`. The API run start field can precede creation. Omit a milestone when its source is unavailable or inconsistent. Under `jobs`, use each job's numeric ID and available creation, start and finish times. Enter the actual Mac jobs again under `mac_jobs` to account for runner time separately. Associate PR work with its tested candidate triple.
- Read the UTC `Delivery timeline:` lines from the simulator workflow step summary or log. Copy only the fixed event keys shown below and their UTC values. Historical trial data may include `simulator_boot_started` for the first observation of the selected device in Booting state. In the protected workflow, `simulator_ready` records when the passive inventory poll first sees the selected device in Booted state. `install_started` and `install_finished` record the earliest complete Xcode-reported `Installing built products` section in the result bundle action log when available. `runner_started` records the first target runner announcement or target suite start. `build_finished` records the last explicit build marker observed before runner startup. Take evidence, dry gate, signing, archive and upload boundaries from the corresponding GitHub step start and completion times.
- Record explicit release authority in `authorized`. Enter the exact landed commit and tree. Set `tag_verified` after verifying the annotated tag and its peeled remote commit, and take `published` from the GitHub release `published_at`. Record each exact dry and live dispatch as soon as it succeeds. Set `dry_run_passed` after verifying the successful dry gate and skipped upload and notes jobs. The build number becomes available from the live archive, and `upload_accepted` comes from confirmed Apple acceptance.
- Append readbacks from the What to Test job using the observation time, Apple version and build, beta state, saved notes verification and internal group verification. Keep metadata-only attempts after an accepted upload. Keep raw workflow output, credentials, endpoints and fixture details out of the snapshot and any shared report. Use a shareable branch identifier.

## Worked example

This synthetic PR passed hosted CI at 14:14 UTC. The last local check finished two minutes later. The candidate merged one minute after readiness. The first complete readback came 25 minutes after opening and 26 minutes after implementation began.

```json
{
  "pr": 77,
  "branch": "feature/example",
  "state": "merged",
  "implementation_started": "2026-12-19T14:00:00Z",
  "opened": "2026-12-19T14:01:00Z",
  "current": {
    "head": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
    "base": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
    "tree": "cccccccccccccccccccccccccccccccccccccccc"
  },
  "required_local": [1],
  "revisions": [{
    "head": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
    "base": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
    "tree": "cccccccccccccccccccccccccccccccccccccccc",
    "observed": "2026-12-19T14:01:00Z",
    "local": [{
      "check": 1,
      "started": "2026-12-19T14:02:00Z",
      "finished": "2026-12-19T14:16:00Z",
      "result": "success"
    }],
    "reviewed": "2026-12-19T14:13:00Z",
    "protected_green": "2026-12-19T14:14:00Z"
  }],
  "attempts": [{
    "run": 801,
    "attempt": 1,
    "head": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
    "base": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
    "tree": "cccccccccccccccccccccccccccccccccccccccc",
    "result": "success",
    "queued": "2026-12-19T14:02:00Z",
    "started": "2026-12-19T14:03:00Z",
    "finished": "2026-12-19T14:14:00Z",
    "jobs": [{
      "job": 1001,
      "queued": "2026-12-19T14:02:30Z",
      "started": "2026-12-19T14:03:00Z",
      "finished": "2026-12-19T14:13:00Z"
    }],
    "mac_jobs": [{
      "job": 1001,
      "started": "2026-12-19T14:03:00Z",
      "finished": "2026-12-19T14:13:00Z"
    }],
    "events": {
      "simulator_selection_started": "2026-12-19T14:03:05Z",
      "simulator_selection_finished": "2026-12-19T14:03:10Z",
      "build_started": "2026-12-19T14:03:11Z",
      "build_finished": "2026-12-19T14:06:00Z",
      "simulator_ready": "2026-12-19T14:06:10Z",
      "runner_started": "2026-12-19T14:07:00Z",
      "ui_tests_started": "2026-12-19T14:07:01Z",
      "ui_tests_finished": "2026-12-19T14:10:00Z",
      "unit_tests_started": "2026-12-19T14:10:05Z",
      "unit_tests_finished": "2026-12-19T14:12:00Z",
      "evidence_started": "2026-12-19T14:12:01Z",
      "evidence_finished": "2026-12-19T14:12:30Z",
      "protected_green": "2026-12-19T14:14:00Z"
    }
  }],
  "merge": {
    "head": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
    "base": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
    "tree": "cccccccccccccccccccccccccccccccccccccccc",
    "commit": "dddddddddddddddddddddddddddddddddddddddd",
    "at": "2026-12-19T14:17:00Z"
  },
  "release": {
    "authorized": true,
    "commit": "dddddddddddddddddddddddddddddddddddddddd",
    "tree": "cccccccccccccccccccccccccccccccccccccccc",
    "tag": "v0.17.1",
    "version": "0.17.1",
    "build": 1042,
    "tag_verified": "2026-12-19T14:18:00Z",
    "published": "2026-12-19T14:19:00Z",
    "dry_run_dispatched": "2026-12-19T14:19:15Z",
    "dry_run_passed": "2026-12-19T14:20:00Z",
    "live_dispatched": "2026-12-19T14:20:30Z",
    "upload_accepted": "2026-12-19T14:24:00Z",
    "readbacks": [{
      "at": "2026-12-19T14:26:00Z",
      "version": "0.17.1",
      "build": 1042,
      "notes": true,
      "internal_group": true,
      "state": "IN_BETA_TESTING"
    }]
  }
}
```

Record the dry and live workflows and job data for every retry as additional `attempts` entries. Release events can use `dry_run_started`, `dry_run_finished`, `signing_started`, `signing_finished`, `archive_started`, `archive_finished`, `upload_started` and `upload_finished`. Set PR `state` to `open`, `merged` or `abandoned` and use `pending`, `success`, `failure` or `cancelled` for local and workflow results.

`recorded_wall_seconds` is the union of completed attempt intervals, from queued time when available or start time otherwise. `mac_seconds` sums elapsed Mac job durations by run, attempt and job ID. Both metrics reflect recorded intervals. End-to-end TestFlight time is endpoint subtraction and includes gaps, retries and rechecks. The report selects the earliest complete matching Apple readback after acceptance. A recorded live dispatch with unresolved acceptance blocks another live suggestion. Confirm what Apple accepted and use notes-only recovery for the accepted build.

Run `python3 scripts/delivery_timeline.py --baseline docs/themes/feature-delivery-performance-baseline.csv` to recompute all six PR-to-TestFlight totals from the Eastern times in `Opened` and `Verified internal group`. The CI rollout release stays outside the app comparison. Retain its sanitized timing record with the release. Roll back timing instrumentation through a protected revert PR if it affects CI.
