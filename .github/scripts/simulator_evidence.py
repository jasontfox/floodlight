"""Record and validate sanitized simulator test evidence."""

import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import platform
import re
import stat
import subprocess
import sys


REPOSITORY = "jasontfox/floodlight"
MAX_MANIFEST_BYTES = 64 * 1024
RUNTIME_BUILD = "24B8117"
TEST_PREFIX = "test://com.apple.xcode/Floodlight/"
BASE_FIELDS = {
    "schema", "kind", "repository", "commit", "tree", "suite", "cases",
    "xcode_build", "ios_sdk", "simulator_sdk", "device_type", "ios_version",
    "runtime_build", "architecture", "elapsed_ms", "result_sha256",
}
HOSTED_FIELDS = {"run_id", "run_attempt"}
OBJECT_ID = r"[0-9a-f]{40}"
BUILD = r"[0-9]{1,3}[A-Z][0-9]{1,8}[a-z]?"
VERSION = r"[0-9]{1,3}(?:\.[0-9]{1,3}){1,2}"
DEVICE_TYPE = r"com\.apple\.CoreSimulator\.SimDeviceType\.[A-Za-z0-9-]{1,64}"
CASE_ID = r"Floodlight(?:UI)?Tests/[A-Za-z0-9_/-]+"
SCALAR_PATTERNS = {
    "commit": OBJECT_ID,
    "tree": OBJECT_ID,
    "xcode_build": BUILD,
    "ios_sdk": VERSION,
    "simulator_sdk": VERSION,
    "device_type": DEVICE_TYPE,
    "ios_version": VERSION,
    "runtime_build": BUILD,
    "architecture": r"(?:arm64|x86_64)",
    "result_sha256": r"[0-9a-f]{64}",
}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def matches(value, pattern):
    return isinstance(value, str) and re.fullmatch(pattern, value) is not None


def unique_object(pairs):
    obj = {}
    for key, value in pairs:
        require(key not in obj, "Duplicate JSON key")
        obj[key] = value
    return obj


def decode_json(data):
    return json.loads(data.decode("utf-8"), object_pairs_hook=unique_object)


def expected_cases(repo_root, suite):
    cases = (Path(repo_root) / ".github/testflight-simulator-cases.txt").read_text(
        encoding="utf-8"
    ).splitlines()
    require(
        bool(cases) and cases == sorted(set(cases)) and
        all(matches(case, CASE_ID) for case in cases),
        "Invalid simulator case inventory",
    )
    if suite == "ui":
        cases = [case for case in cases if case.startswith("FloodlightUITests/")]
        require(bool(cases), "Empty UI case inventory")
    return cases


def hosted_policy(repo_root):
    policy = decode_json((Path(repo_root) / ".github/testflight.json").read_bytes())
    return {
        "xcode_build": policy["xcode_build"],
        "ios_sdk": policy["ios_sdk"],
        "simulator_sdk": policy["ios_sdk"],
        "device_type": policy["simulator_type"],
        "ios_version": policy["simulator_ios"],
        "runtime_build": RUNTIME_BUILD,
        "architecture": "arm64",
    }


def validate_manifest(obj, repo_root):
    """Return a manifest after checking its schema, case inventory and hosted pins."""
    require(isinstance(obj, dict), "Expected a JSON object")
    kind = obj.get("kind")
    require(kind in ("hosted", "owner-mac"), "Invalid evidence kind")
    fields = BASE_FIELDS | HOSTED_FIELDS if kind == "hosted" else BASE_FIELDS
    require(obj.keys() == fields, "Invalid manifest fields")
    require(type(obj["schema"]) is int and obj["schema"] == 1, "Invalid schema version")
    require(obj["repository"] == REPOSITORY, "Invalid manifest repository")
    suite = obj["suite"]
    require(suite in ("full", "ui"), "Invalid test suite")
    require(kind != "hosted" or suite == "full", "Hosted evidence requires the full suite")
    require(
        type(obj["elapsed_ms"]) is int and obj["elapsed_ms"] >= 0,
        "Invalid elapsed time",
    )
    for key, pattern in SCALAR_PATTERNS.items():
        require(matches(obj[key], pattern), f"Invalid manifest field {key}")
    require(obj["cases"] == expected_cases(repo_root, suite), "Unexpected test case inventory")
    if kind == "hosted":
        for key in HOSTED_FIELDS:
            require(type(obj[key]) is int and obj[key] > 0, f"Invalid manifest field {key}")
        for key, value in hosted_policy(repo_root).items():
            require(obj[key] == value, f"Hosted simulator policy mismatch for {key}")
    return obj


def read_manifest(path, repo_root):
    """Read and validate one bounded UTF-8 manifest."""
    try:
        with Path(path).open("rb") as source:
            data = source.read(MAX_MANIFEST_BYTES + 1)
        require(len(data) <= MAX_MANIFEST_BYTES, "Simulator manifest exceeds 64 KiB")
        return validate_manifest(decode_json(data), repo_root)
    except (OSError, UnicodeError, RecursionError) as error:
        raise ValueError("Unable to read simulator manifest") from error


def result_digest(bundle):
    """Hash regular files with deterministic path and file-length framing."""
    bundle = Path(bundle)
    require(stat.S_ISDIR(bundle.lstat().st_mode), "Expected a result bundle directory")
    files = []
    directories = [bundle]
    while directories:
        for entry in directories.pop().iterdir():
            mode = entry.lstat().st_mode
            if stat.S_ISDIR(mode):
                directories.append(entry)
            else:
                require(stat.S_ISREG(mode), "Result bundle contains a non-regular entry")
                name = entry.relative_to(bundle).as_posix().encode("utf-8")
                files.append((name, entry))
    digest = hashlib.sha256()
    for name, path in sorted(files):
        with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW), "rb") as source:
            status = os.fstat(source.fileno())
            require(stat.S_ISREG(status.st_mode), "Result bundle contains a non-regular entry")
            size = status.st_size
            digest.update(len(name).to_bytes(4, "big"))
            digest.update(name)
            digest.update(size.to_bytes(8, "big"))
            read_size = 0
            for chunk in iter(lambda: source.read(1024 * 1024), b""):
                digest.update(chunk)
                read_size += len(chunk)
            require(read_size == size, "Result bundle changed while hashing")
    return digest.hexdigest()


def test_cases(results):
    cases = []
    nodes = list(results["testNodes"])
    while nodes:
        node = nodes.pop()
        children = node.get("children", [])
        require(isinstance(children, list), "Invalid XCTest result tree")
        if node["nodeType"] == "Test Case":
            require(not children and node["result"] == "Passed", "Non-passing XCTest case")
            url = node["nodeIdentifierURL"]
            require(
                isinstance(url, str) and url.startswith(TEST_PREFIX),
                "Unexpected XCTest case identifier",
            )
            cases.append(url.removeprefix(TEST_PREFIX))
        nodes.extend(children)
    return sorted(cases)


def simulator_details(inventory, simulator_id):
    # Find the selected device among available runtimes, rather than relying on the host default.
    found = []
    for runtime in inventory["runtimes"]:
        if runtime["isAvailable"] is not True or not runtime["identifier"].startswith(
            "com.apple.CoreSimulator.SimRuntime.iOS-"
        ):
            continue
        for device in inventory["devices"].get(runtime["identifier"], []):
            if device["udid"] == simulator_id and device["isAvailable"] is True:
                found.append((device, runtime))
    require(len(found) == 1, "Selected iOS simulator is unavailable or ambiguous")
    device, runtime = found[0]
    return device["deviceTypeIdentifier"], runtime["version"], runtime["buildversion"]


def xctest_metadata(summary, results, ios_version, runtime_build, count):
    require(
        summary["result"] == "Passed" and summary["totalTestCount"] == count,
        "Unexpected XCTest summary",
    )
    configs = summary["devicesAndConfigurations"]
    require(len(configs) == 1, "Expected one XCTest device and configuration")
    for entry in (summary, configs[0]):
        for key, value in (
            ("expectedFailures", 0), ("failedTests", 0), ("passedTests", count),
            ("skippedTests", 0),
        ):
            require(type(entry[key]) is int and entry[key] == value, "Unexpected XCTest totals")
    require(summary["testFailures"] == [], "XCTest summary lists failures")
    device = configs[0]["device"]
    require(
        len(results["devices"]) == 1 and results["devices"][0] == device and
        device["platform"] == "iOS Simulator" and device["osVersion"] == ios_version and
        device["osBuildNumber"] == runtime_build,
        "XCTest results do not match the selected iOS runtime",
    )
    start = summary["startTime"]
    finish = summary["finishTime"]
    require(
        all(type(value) in (int, float) and math.isfinite(value) for value in (start, finish))
        and 0 < start <= finish,
        "Invalid XCTest timestamps",
    )
    return device["architecture"], round((finish - start) * 1000)


def command_output(*command, cwd=None):
    result = subprocess.run(command, cwd=cwd, capture_output=True, check=False)
    require(result.returncode == 0, f"{command[0]} failed with exit status {result.returncode}")
    return result.stdout


def checkout_metadata(repo_root, kind, env):
    top = command_output("git", "rev-parse", "--show-toplevel", cwd=repo_root)
    require(Path(os.fsdecode(top.rstrip(b"\n"))).resolve() == repo_root, "Unexpected repository root")
    require(
        not command_output(
            "git", "status", "--porcelain", "--untracked-files=all",
            "--ignore-submodules=none", cwd=repo_root,
        ),
        "Evidence requires a clean checkout",
    )
    commit, tree = command_output(
        "git", "rev-parse", "HEAD", "HEAD^{tree}", cwd=repo_root
    ).decode("ascii").splitlines()
    details = {"commit": commit, "tree": tree}
    if kind == "hosted":
        require(
            env.get("GITHUB_ACTIONS") == "true" and env.get("GITHUB_REPOSITORY") == REPOSITORY and
            env.get("GITHUB_SHA") == commit and env.get("GITHUB_WORKSPACE") and
            Path(env["GITHUB_WORKSPACE"]).resolve() == repo_root,
            "Hosted checkout does not match GitHub runner metadata",
        )
        for key in HOSTED_FIELDS:
            value = env.get(f"GITHUB_{key.upper()}")
            require(matches(value, r"[1-9][0-9]{0,19}"), f"Invalid GitHub {key}")
            details[key] = int(value)
    else:
        require(
            command_output("git", "rev-parse", "--abbrev-ref", "HEAD", cwd=repo_root) == b"HEAD\n",
            "Owner evidence requires a detached checkout",
        )
    return details


def record(kind, suite, bundle, simulator_id, repo_root):
    checkout = checkout_metadata(repo_root, kind, os.environ)
    inventory = decode_json(command_output("xcrun", "simctl", "list", "--json"))
    device_type, ios_version, runtime_build = simulator_details(inventory, simulator_id)
    require(ios_version == "27.2", "Expected an iOS 27.2 simulator")
    if kind == "hosted":
        require(platform.machine() == "arm64", "Hosted evidence requires an arm64 runner")
    summary, results = [
        decode_json(command_output(
            "xcrun", "xcresulttool", "get", "test-results", name, "--path", str(bundle)
        ))
        for name in ("summary", "tests")
    ]
    cases = test_cases(results)
    require(cases == expected_cases(repo_root, suite), "Unexpected XCTest case inventory")
    architecture, elapsed_ms = xctest_metadata(
        summary, results, ios_version, runtime_build, len(cases)
    )
    xcode_builds = [
        line.removeprefix("Build version ")
        for line in command_output("xcodebuild", "-version").decode("utf-8").splitlines()
        if line.startswith("Build version ")
    ]
    require(len(xcode_builds) == 1, "Unable to determine Xcode build version")
    manifest = {
        "schema": 1,
        "kind": kind,
        "repository": REPOSITORY,
        "suite": suite,
        "cases": cases,
        "xcode_build": xcode_builds[0],
        "ios_sdk": command_output("xcrun", "--sdk", "iphoneos", "--show-sdk-version").decode().strip(),
        "simulator_sdk": command_output(
            "xcrun", "--sdk", "iphonesimulator", "--show-sdk-version"
        ).decode().strip(),
        "device_type": device_type,
        "ios_version": ios_version,
        "runtime_build": runtime_build,
        "architecture": architecture,
        "elapsed_ms": elapsed_ms,
        "result_sha256": result_digest(bundle),
        **checkout,
    }
    return validate_manifest(manifest, repo_root)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    recorder = commands.add_parser("record")
    recorder.add_argument("--kind", choices=("hosted", "owner-mac"), required=True)
    recorder.add_argument("--suite", choices=("full", "ui"), required=True)
    recorder.add_argument("--result", type=Path, required=True)
    recorder.add_argument("--simulator-id", required=True)
    recorder.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    try:
        manifest = record(
            args.kind, args.suite, args.result, args.simulator_id, Path(__file__).resolve().parents[2]
        )
        payload = (json.dumps(manifest, indent=2, sort_keys=True) + "\n").encode("utf-8")
        require(len(payload) <= MAX_MANIFEST_BYTES, "Simulator manifest exceeds 64 KiB")
        with args.output.open("xb") as output:
            output.write(payload)
    except (OSError, TypeError, KeyError, AttributeError, OverflowError, RecursionError):
        parser.exit(1, "Unable to record simulator evidence from runner and XCTest metadata\n")
    except (json.JSONDecodeError, UnicodeError):
        parser.exit(1, "Unable to decode simulator evidence input JSON\n")
    except ValueError as error:
        parser.exit(1, f"Unable to record simulator evidence: {error}\n")


if __name__ == "__main__":
    main()
