#!/usr/bin/env python3
"""Summarize typed coordinator observations without retaining workflow logs."""

import argparse
import csv
from datetime import datetime, timezone
import json
import re
from zoneinfo import ZoneInfo


def pattern(expression):
    def validate(value):
        if not isinstance(value, str) or not re.fullmatch(expression, value):
            raise ValueError
        return value

    return validate


def positive(value):
    if type(value) is not int or value < 1:
        raise ValueError
    return value


def boolean(value):
    if type(value) is not bool:
        raise ValueError
    return value


def timestamp(value):
    pattern(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]{1,6})?Z")(value)
    return instant(value).isoformat().replace("+00:00", "Z")


def instant(value):
    return datetime.fromisoformat(value.replace("Z", "+00:00"))


def record(required=None, **optional):
    required = required or {}

    def validate(value):
        if not isinstance(value, dict) or not required.keys() <= value.keys():
            raise ValueError
        result = {key: check(value[key]) for key, check in required.items()}
        for key, check in optional.items():
            if value.get(key) is not None:
                result[key] = check(value[key])
        return result

    return validate


def sequence(validate):
    def parse(value):
        if not isinstance(value, list):
            raise ValueError
        return [validate(item) for item in value]

    return parse


sha = pattern(r"[0-9a-f]{40}")
version = pattern(r"(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)")
result = pattern(r"pending|success|failure|cancelled")
candidate = dict.fromkeys(("head", "base", "tree"), sha)
interval = dict(started=timestamp, finished=timestamp)
local_check = record({"check": positive}, result=result, **interval)
hosted_job = record({"job": positive}, queued=timestamp, **interval)
events = record(**dict.fromkeys((
    "simulator_selection_started", "simulator_selection_finished", "build_started",
    "build_finished", "simulator_boot_started", "simulator_ready", "install_started",
    "install_finished", "runner_started", "ui_tests_started",
    "ui_tests_finished", "unit_tests_started", "unit_tests_finished", "evidence_started", "evidence_finished", "protected_green",
    "dry_run_started", "dry_run_finished", "signing_started", "signing_finished",
    "archive_started", "archive_finished", "upload_started", "upload_finished",
), timestamp))
attempt = record({"run": positive, "attempt": positive}, **candidate, **interval,
                 result=result, queued=timestamp, jobs=sequence(hosted_job), mac_jobs=sequence(hosted_job), events=events)
readback = record(
    {"at": timestamp}, version=version, build=positive, notes=boolean,
    internal_group=boolean, state=pattern(r"IN_BETA_TESTING|READY_FOR_BETA_TESTING|"
                                         r"PROCESSING|FAILED|EXPIRED|MISSING"),
)
revision = record(candidate, observed=timestamp, local=sequence(local_check),
                  reviewed=timestamp, protected_green=timestamp)
release = record(
    authorized=boolean, commit=sha, tree=sha, tag=pattern(r"v[0-9]+\.[0-9]+\.[0-9]+"),
    version=version, build=positive, tag_verified=timestamp, published=timestamp,
    dry_run_dispatched=timestamp, dry_run_passed=timestamp, live_dispatched=timestamp,
    upload_accepted=timestamp, readbacks=sequence(readback),
)
snapshot = record(
    {"pr": positive, "branch": pattern(r"(?:feature|hotfix)/[a-zA-Z0-9][a-zA-Z0-9._/-]{0,119}"),
     "opened": timestamp, "state": pattern(r"open|merged|abandoned")},
    implementation_started=timestamp, current=record(candidate),
    revisions=sequence(revision), required_local=sequence(positive),
    attempts=sequence(attempt), merge=record(candidate, commit=sha, at=timestamp),
    release=release,
)


def seconds(start, end):
    if start is None or end is None:
        return None
    elapsed = (instant(end) - instant(start)).total_seconds()
    if elapsed < 0:
        raise ValueError
    return elapsed


def indexed(records, *keys):
    index = {}
    for item in records:
        identity = tuple(item[key] for key in keys)
        if identity in index:
            raise ValueError
        index[identity] = item
    return index


def identity(item):
    return tuple(item.get(key) for key in candidate)


def readiness(data, revisions):
    current = data.get("current")
    observed = revisions.get(identity(current)) if current else None
    if not observed:
        return ["stale_candidate"], None, None, None

    blockers = []
    if data["state"] == "abandoned":
        blockers.append("abandoned")
    checks = indexed(observed.get("local", []), "check")
    passes = []
    if not data.get("required_local"):
        blockers.append("local_pending")
    for required in data.get("required_local", []):
        check = checks.get((required,), {})
        if check.get("result") in {"failure", "cancelled"}:
            blockers.append("local_failed")
        elif check.get("result") == "success" and seconds(check.get("started"), check.get("finished")) is not None:
            passes.append(check["finished"])
        else:
            blockers.append("local_pending")

    review, green = observed.get("reviewed"), observed.get("protected_green")
    local_wait = None
    if green and not {"local_failed", "local_pending"}.intersection(blockers):
        local_wait = max(0, (instant(max(passes, key=instant)) - instant(green)).total_seconds()) if passes else 0
    if not review:
        blockers.append("review_pending")
    if not green:
        blockers.append("protected_pending")
    ready = max([review, green, *passes], key=instant) if not blockers else None
    merge = data.get("merge") or {}
    delay = seconds(ready, merge.get("at")) if identity(merge) == identity(current) else None
    return list(dict.fromkeys(blockers)), ready, local_wait, delay


def attempt_totals(attempts):
    intervals = []
    mac = []
    for row in indexed(attempts, "run", "attempt").values():
        queued, started, finished = (row.get(key) for key in ("queued", "started", "finished"))
        seconds(queued, started)
        seconds(started, finished)
        start = queued or started
        if seconds(start, finished) is not None:
            intervals.append((instant(start), instant(finished)))
        for job in indexed(row.get("jobs", []), "job").values():
            seconds(job.get("queued"), job.get("started"))
            seconds(job.get("started"), job.get("finished"))
        for job in indexed(row.get("mac_jobs", []), "job").values():
            seconds(job.get("queued"), job.get("started"))
            elapsed = seconds(job.get("started"), job.get("finished"))
            if elapsed is not None:
                mac.append(elapsed)

    total = 0
    previous_end = None
    for start, end in sorted(intervals):
        if previous_end is None or start >= previous_end:
            total += (end - start).total_seconds()
        elif end > previous_end:
            total += (end - previous_end).total_seconds()
        previous_end = max(previous_end, end) if previous_end is not None else end
    return total if intervals else None, sum(mac) if mac else None


def delivery(data, ready):
    merge = data.get("merge", {})
    release = data.get("release", {})
    current = data.get("current", {})
    blockers = []
    if data["state"] != "merged" or not merge.get("at") or not current or identity(current) != identity(merge):
        blockers.append("merge_unverified")
    if not merge.get("commit") or merge.get("commit") != release.get("commit") or merge.get("tree") != release.get("tree"):
        blockers.append("landed_tree_unverified")
    version = release.get("version")
    if not version or release.get("tag") != f"v{version}" or not release.get("tag_verified"):
        blockers.append("tag_unverified")
    if release.get("upload_accepted") and not release.get("build"):
        blockers.append("build_missing")
    if not release.get("published"):
        blockers.append("release_unpublished")

    order = [merge.get("at"), *(release.get(key) for key in (
        "tag_verified", "published", "dry_run_dispatched", "dry_run_passed",
        "live_dispatched", "upload_accepted",
    ))]
    observed = [time for time in order if time]
    for earlier, later in zip(observed, observed[1:]):
        seconds(earlier, later)
    if (release.get("live_dispatched") or release.get("upload_accepted")) and not release.get("dry_run_passed"):
        blockers.append("dry_run_pending")
    accepted = release.get("upload_accepted")
    verified = None
    if not blockers and accepted:
        matching = [
            row["at"] for row in release.get("readbacks", [])
            if row.get("version") == version and row.get("build") == release["build"]
            and row.get("state") == "IN_BETA_TESTING" and row.get("notes") and row.get("internal_group")
            and instant(row["at"]) >= instant(accepted)
        ]
        verified = min(matching, key=instant, default=None)

    action = None
    if not ready:
        blockers.append("readiness_unverified")
    if release.get("authorized") is not True:
        blockers.append("authority_missing")
    if not blockers and not verified:
        if accepted:
            action = "notes_only"
        elif release.get("live_dispatched"):
            blockers.append("live_readback_pending")
        elif release.get("dry_run_passed"):
            action = "live"
        else:
            blockers.append("dry_run_pending")
            if not release.get("dry_run_dispatched"):
                action = "dry_run"
    status = "abandoned" if data["state"] == "abandoned" else "verified" if verified else "pending"
    return list(dict.fromkeys(blockers)), action, verified, status


def report(raw):
    data = snapshot(raw)
    seconds(data.get("implementation_started"), data["opened"])
    revisions = indexed(data.get("revisions", []), *candidate)
    for row in revisions.values():
        observed = row.get("observed")
        seconds(data["opened"], observed)
        for key in ("reviewed", "protected_green"):
            seconds(observed, row.get(key))
        for check in indexed(row.get("local", []), "check").values():
            seconds(check.get("started"), check.get("finished"))
            seconds(data.get("implementation_started"), check.get("started"))
    blockers, ready, wait, delay = readiness(data, revisions)
    wall, mac = attempt_totals(data.get("attempts", []))
    release_blockers, action, verified, status = delivery(data, ready)
    return dict(
        data, blockers=blockers, ready_at=ready, local_wait_seconds=wait,
        ready_delay_seconds=delay, recorded_wall_seconds=wall, mac_seconds=mac,
        release_blockers=release_blockers, next_delivery_action=action,
        verified_at=verified, delivery_state=status,
        implementation_to_testflight_seconds=seconds(data.get("implementation_started"), verified),
        pr_to_testflight_seconds=seconds(data["opened"], verified),
    )


def eastern(value):
    text, abbreviation = value.rsplit(" ", 1)
    wall_time = datetime.strptime(text, "%Y-%m-%d %H:%M:%S")
    eastern_zone = ZoneInfo("America/New_York")
    for fold in (0, 1):
        local = wall_time.replace(tzinfo=eastern_zone, fold=fold)
        utc = local.astimezone(timezone.utc)
        if local.tzname() == abbreviation and utc.astimezone(eastern_zone).replace(tzinfo=None) == wall_time:
            return utc.isoformat().replace("+00:00", "Z")
    raise ValueError


def baseline(source):
    rows = []
    for row in csv.DictReader(source):
        elapsed = seconds(eastern(row["Opened"]), eastern(row["Verified internal group"]))
        rows.append(dict(pr=positive(int(row["PR"])), pr_to_testflight_seconds=elapsed))
    if not rows:
        raise ValueError
    indexed(rows, "pr")
    return {"rows": rows}


def unique_keys(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError
        result[key] = value
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sources = parser.add_mutually_exclusive_group(required=True)
    sources.add_argument("snapshot", nargs="?")
    sources.add_argument("--baseline")
    args = parser.parse_args()
    try:
        with open(args.baseline or args.snapshot, encoding="utf-8", newline="") as source:
            summary = baseline(source) if args.baseline else report(json.load(source, object_pairs_hook=unique_keys))
    except (OSError, ValueError, KeyError, OverflowError, RecursionError, csv.Error):
        parser.exit(2, "Invalid or unreadable delivery timeline input.\n")
    print(json.dumps(summary, indent=2))


if __name__ == "__main__":
    main()
