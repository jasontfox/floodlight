#!/usr/bin/env bash
set -euo pipefail

if [[ $# -lt 2 || $# -gt 3 ]]; then
    echo "Usage: $0 <standard-ssh-alias> <published-sha> [full|ui]" >&2
    exit 2
fi

ssh_alias=$1
commit=$2
suite=${3-full}
if [[ ! "$ssh_alias" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ||
      ! "$commit" =~ ^[0-9a-f]{40}$ ||
      ( "$suite" != full && "$suite" != ui ) ]]; then
    echo "Expected an SSH alias, a full lowercase commit SHA, and an optional full or ui suite." >&2
    exit 2
fi

repo_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
if [[ ! -f "$repo_root/.github/scripts/simulator_evidence.py" ]]; then
    echo "Run this CLI from a Floodlight checkout containing the evidence reader." >&2
    exit 1
fi

umask 077
manifest=$(mktemp "${TMPDIR:-/tmp}/floodlight-evidence.XXXXXXXX")
trap 'rm -f -- "$manifest"' EXIT

ssh -T -o BatchMode=yes -o ForwardAgent=no -o ClearAllForwardings=yes \
    -o StrictHostKeyChecking=yes -o ControlMaster=no -o ControlPath=none \
    -o PermitLocalCommand=no -- "$ssh_alias" \
    'exec /usr/bin/env -i HOME="$HOME" PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C /bin/bash -s --' \
    "$commit" "$suite" <<'MAC' | head -c 65537 > "$manifest"
set -euo pipefail
umask 077

commit=$1
suite=$2
user_id=$(id -u)
groups=$(id -Gn)
if [[ "$user_id" == 0 || " $groups " == *" admin "* ]]; then
    echo "Use a dedicated standard macOS account for simulator evidence." >&2
    exit 1
fi

evidence_dir=$(mktemp -d "$HOME/floodlight-simulator.XXXXXXXX")
printf 'Private Mac evidence directory: %s\n' "$evidence_dir" >&2
workspace=''
simulator_id=''
exec 3>&1 4>&2
exec > "$evidence_dir/run.log" 2>&1

cleanup() {
    status=$?
    trap - EXIT
    if [[ -n "$simulator_id" ]]; then
        xcrun simctl shutdown "$simulator_id" || true
        xcrun simctl delete "$simulator_id" || status=1
    fi
    if [[ -n "$workspace" ]]; then
        rm -rf -- "$workspace" || status=1
    fi
    if [[ "$status" != 0 ]]; then
        echo "Mac simulator evidence failed. Inspect the private run.log on the Mac." >&4
    fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
if [[ ! -x "$DEVELOPER_DIR/usr/bin/xcodebuild" ]]; then
    echo "Xcode is required at /Applications/Xcode.app on the Mac." >&4
    exit 1
fi

workspace=$(mktemp -d "${TMPDIR:-/tmp}/floodlight-simulator-work.XXXXXXXX")
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_TERMINAL_PROMPT=0
export GIT_ASKPASS=/usr/bin/false
echo "Checking out the published Floodlight revision on the Mac." >&4
git -c credential.helper= -c core.hooksPath=/dev/null clone --no-checkout \
    https://github.com/jasontfox/floodlight.git "$workspace/source"
cd "$workspace/source"
test "$(git rev-parse --verify "$commit^{commit}")" = "$commit"
test -n "$(git for-each-ref --contains "$commit" --count=1 refs/remotes/origin/ refs/tags/)"
git -c core.hooksPath=/dev/null checkout --detach "$commit"
checkout_status=$(git status --porcelain)
test -z "$checkout_status"
test -f .github/scripts/simulator_evidence.py

simulator_id=$(xcrun simctl create "Floodlight Evidence ${workspace##*.}" \
    com.apple.CoreSimulator.SimDeviceType.iPhone-17e \
    com.apple.CoreSimulator.SimRuntime.iOS-27-2)
test -n "$simulator_id"
test_options=()
if [[ "$suite" == ui ]]; then
    test_options=(-only-testing:FloodlightUITests)
fi
echo "Running the $suite suite on a private iOS 27.2 simulator." >&4
xcodebuild test -project Floodlight.xcodeproj -scheme Floodlight \
    -destination "platform=iOS Simulator,id=$simulator_id" \
    -derivedDataPath "$workspace/DerivedData" -resultBundlePath "$evidence_dir/simulator.xcresult" \
    -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- \
    ${test_options[@]+"${test_options[@]}"}

checkout_status=$(git status --porcelain)
test -z "$checkout_status"
python3 -B .github/scripts/simulator_evidence.py record --kind owner-mac --suite "$suite" \
    --result "$evidence_dir/simulator.xcresult" --simulator-id "$simulator_id" \
    --output "$evidence_dir/simulator-evidence.json"
cat "$evidence_dir/simulator-evidence.json" >&3
MAC

python3 -B - "$repo_root" "$manifest" "$commit" "$suite" <<'PY'
import json
from pathlib import Path
import stat
import sys

root, manifest, commit, suite = sys.argv[1:]
root, manifest = Path(root), Path(manifest)
sys.path.insert(0, str(root / ".github/scripts"))

from simulator_evidence import read_manifest

try:
    info = manifest.lstat()
    if (not stat.S_ISREG(info.st_mode) or stat.S_IMODE(info.st_mode) != 0o600
            or not 0 < info.st_size <= 65536):
        raise ValueError("Invalid report file")
    report = read_manifest(manifest, root)
    if report["kind"] != "owner-mac" or report["commit"] != commit or report["suite"] != suite:
        raise ValueError("Invalid report identity")
except (OSError, ValueError):
    sys.exit("The Mac returned an invalid simulator evidence report.")

print(json.dumps(report, separators=(",", ":"), sort_keys=True))
PY
