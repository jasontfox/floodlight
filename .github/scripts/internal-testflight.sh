#!/bin/bash
set -euo pipefail
umask 077

work_dir="${RUNNER_TEMP:?}/ios-testflight"
keychain="$work_dir/signing.keychain-db"
profile_dirs=(
    "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
    "$HOME/Library/MobileDevice/Provisioning Profiles"
)
archive="$work_dir/App.xcarchive"
bundle_id="${TESTFLIGHT_BUNDLE_ID:?}"
team_id="${TESTFLIGHT_TEAM_ID:?}"

fail() {
    echo "::error::$*" >&2
    exit 1
}

show_signing_errors() {
    python3 - "$work_dir" "$1" <<'PY'
import re
import sys
from pathlib import Path

work = Path(sys.argv[1])
certificate = (work / "certificate-name").read_text()
profile = (work / "profile-name").read_text()
errors = re.compile(
    r"\berror:|^security:|"
    r": (?:errSec\w+|code object is not signed|invalid signature|"
    r"a sealed resource|resource envelope|CSSMERR_)",
    re.IGNORECASE,
)
shown = set()
for line in (work / f"{sys.argv[2]}.log").read_text(errors="replace").splitlines():
    if not errors.search(line):
        continue
    for name, replacement in [(certificate, "[certificate]"), (profile, "[profile]")]:
        if name:
            line = re.sub(re.escape(name), replacement, line, flags=re.IGNORECASE)
    line = "".join(character for character in line if character.isprintable())[:500]
    if line not in shown:
        print(f"  {line}")
        shown.add(line)
        if len(shown) == 5:
            break
PY
}

run_private() {
    local stage="$1"
    shift
    local status codes=""
    "$@" >"$work_dir/$stage.log" 2>&1 && return 0
    status=$?
    case "$stage" in
        archive|verify-signature|extract-certificate|verify-profile)
            show_signing_errors "$stage" >&2 2>/dev/null || true
            ;;
        upload)
            codes="$(grep -Eo 'ITMS-[0-9]{5}' "$work_dir/$stage.log" | sort -u | paste -sd, - || true)"
            ;;
    esac
    fail "$stage failed (exit $status)${codes:+ with App Store Connect codes $codes}."
}

prepare() {
    : "${TESTFLIGHT_CERTIFICATE_BASE64:?Missing distribution certificate}"
    : "${TESTFLIGHT_CERTIFICATE_PASSWORD:?Missing certificate password}"
    : "${TESTFLIGHT_PROFILE_BASE64:?Missing App Store provisioning profile}"

    mkdir "$work_dir"
    printf '%s' "$TESTFLIGHT_CERTIFICATE_BASE64" | base64 -D > "$work_dir/signing.p12"
    printf '%s' "$TESTFLIGHT_PROFILE_BASE64" | base64 -D > "$work_dir/profile.mobileprovision"

    local password
    password="$(openssl rand -hex 32)"
    run_private keychain-create security create-keychain -p "$password" "$keychain"
    run_private keychain-unlock security unlock-keychain -p "$password" "$keychain"
    run_private keychain-settings security set-keychain-settings -lut 3600 "$keychain"
    run_private keychain-import security import "$work_dir/signing.p12" -k "$keychain" -f pkcs12 \
        -P "$TESTFLIGHT_CERTIFICATE_PASSWORD" -T /usr/bin/codesign -T /usr/bin/security
    rm "$work_dir/signing.p12"
    run_private keychain-partition security set-key-partition-list -S apple-tool:,apple: -s -k "$password" "$keychain"
    run_private keychain-search security list-keychains -d user -s "$keychain"
    run_private profile-decode security cms -D -i "$work_dir/profile.mobileprovision" -o "$work_dir/profile.plist"
    run_private identity security find-identity -v -p codesigning "$keychain"

    python3 - "$work_dir" "$bundle_id" "$team_id" <<'PY'
import hashlib
import plistlib
import re
import sys
from datetime import datetime, timezone
from pathlib import Path
from uuid import UUID

work, bundle, team = Path(sys.argv[1]), *sys.argv[2:]
profile = plistlib.loads((work / "profile.plist").read_bytes())
entitlements = profile["Entitlements"]
if (
    profile["TeamIdentifier"] != [team]
    or entitlements["application-identifier"] != f"{team}.{bundle}"
    or entitlements["com.apple.developer.team-identifier"] != team
    or entitlements.get("get-task-allow", False)
    or not entitlements.get("beta-reports-active", False)
    or "ProvisionedDevices" in profile
    or profile.get("ProvisionsAllDevices", False)
    or profile["ExpirationDate"] <= datetime.now(timezone.utc).replace(tzinfo=None)
):
    sys.exit("Expected a current App Store distribution profile for the configured app and Apple team.")

identities = dict(re.findall(
    rf'(?m)^\s*\d+\) ([0-9A-F]{{40}}) "(Apple Distribution: [^"\n]+ \({team}\))"$',
    (work / "identity.log").read_text(),
))
profile_certificates = {
    hashlib.sha1(certificate).hexdigest().upper() for certificate in profile["DeveloperCertificates"]
}
matching = set(identities) & profile_certificates
if len(matching) != 1:
    sys.exit("Expected one valid Apple Distribution identity for the team that matches the profile.")

uuid = profile.get("UUID")
if not isinstance(uuid, str):
    sys.exit("Expected a valid provisioning profile UUID.")
try:
    uuid = str(UUID(uuid)).upper()
except ValueError:
    sys.exit("Expected a valid provisioning profile UUID.")
name = profile.get("Name")
if not isinstance(name, str) or not name.strip() or not name.isprintable():
    sys.exit("Expected a valid provisioning profile name.")

(work / "profile-uuid").write_text(uuid)
(work / "profile-name").write_text(name)
fingerprint = matching.pop()
(work / "certificate-sha1").write_text(fingerprint)
(work / "certificate-name").write_text(identities[fingerprint])
PY

    local profile_dir profile_path profile_uuid previous_profile_path=""
    profile_uuid="$(cat "$work_dir/profile-uuid")"
    for profile_dir in "${profile_dirs[@]}"; do
        mkdir -p "$profile_dir"
        profile_path="$(cd "$profile_dir" && pwd -P)/$profile_uuid.mobileprovision"
        [[ "$profile_path" != "$previous_profile_path" ]] || continue
        if [[ -e "$profile_path" || -L "$profile_path" ]]; then
            fail "A provisioning profile with the expected UUID is already installed."
        fi
        printf '%s\n' "$profile_path" >> "$work_dir/installed-profiles"
        cp "$work_dir/profile.mobileprovision" "$profile_path"
        previous_profile_path="$profile_path"
    done
}

verify_app() {
    local app="$1" expected_version="$2" expected_build="$3" profile_uuid="$4" fingerprint="$5"
    local plist="$app/Info.plist"
    [[ "$(plutil -extract CFBundleIdentifier raw "$plist")" == "$bundle_id" ]] ||
        fail "Unexpected app bundle identifier."
    [[ "$(plutil -extract CFBundleShortVersionString raw "$plist")" == "$expected_version" ]] ||
        fail "Unexpected app marketing version."
    [[ "$(plutil -extract CFBundleVersion raw "$plist")" == "$expected_build" ]] ||
        fail "Unexpected app build number."
    if [[ "$TESTFLIGHT_ENCRYPTION" != manual ]]; then
        [[ "$(plutil -extract ITSAppUsesNonExemptEncryption raw "$plist")" == "$TESTFLIGHT_ENCRYPTION" ]] ||
            fail "Missing or unexpected app export compliance declaration."
    fi

    run_private verify-signature codesign --verify --deep --strict "$app"
    run_private extract-certificate codesign -d --extract-certificates="$work_dir/codesign-" "$app"
    [[ "$(shasum -a 1 "$work_dir/codesign-0" | awk '{print toupper($1)}')" == "$fingerprint" ]] ||
        fail "The app was signed with an unexpected certificate."
    run_private verify-profile security cms -D -i "$app/embedded.mobileprovision" -o "$work_dir/embedded.plist"
    python3 - "$work_dir" "$profile_uuid" "$fingerprint" "$bundle_id" "$team_id" <<'PY'
import hashlib
import plistlib
import sys
from pathlib import Path
from uuid import UUID
from xml.parsers.expat import ExpatError

work, expected_uuid, fingerprint, bundle, team = Path(sys.argv[1]), *sys.argv[2:]
try:
    embedded = plistlib.loads((work / "embedded.plist").read_bytes())
except (OSError, ValueError, TypeError, OverflowError, ExpatError):
    sys.exit("::error::Could not read the embedded provisioning profile plist.")

embedded_uuid = embedded.get("UUID") if isinstance(embedded, dict) else None
if not isinstance(embedded_uuid, str):
    sys.exit("::error::The embedded provisioning profile has a missing or invalid UUID.")
try:
    embedded_uuid = UUID(embedded_uuid)
except ValueError:
    sys.exit("::error::The embedded provisioning profile has a missing or invalid UUID.")
try:
    expected_uuid = UUID(expected_uuid)
except ValueError:
    sys.exit("::error::The expected provisioning profile has an invalid UUID.")

if embedded_uuid != expected_uuid:
    entitlements = embedded.get("Entitlements")
    certificates = embedded.get("DeveloperCertificates")
    matches = {
        "profile name": embedded.get("Name") == (work / "profile-name").read_text(),
        "team": embedded.get("TeamIdentifier") == [team],
        "app identifier": isinstance(entitlements, dict)
        and entitlements.get("application-identifier") == f"{team}.{bundle}",
        "signing certificate association": isinstance(certificates, list)
        and any(
            isinstance(certificate, bytes) and hashlib.sha1(certificate).hexdigest().upper() == fingerprint
            for certificate in certificates
        ),
    }
    details = ", ".join(f"{field} {'matches' if match else 'differs'}" for field, match in matches.items())
    sys.exit(f"::error::The app contains an unexpected provisioning profile UUID ({details}).")
PY
}

build_archive() {
    local profile_uuid profile_name fingerprint certificate_name build version
    profile_uuid="$(cat "$work_dir/profile-uuid")"
    profile_name="$(cat "$work_dir/profile-name")"
    fingerprint="$(cat "$work_dir/certificate-sha1")"
    certificate_name="$(cat "$work_dir/certificate-name")"
    build="$(python3 - "$TESTFLIGHT_BUILD_OFFSET" "$GITHUB_RUN_NUMBER" <<'PYTHON'
import sys

print(int(sys.argv[1]) + int(sys.argv[2]))
PYTHON
    )"
    local project=("$TESTFLIGHT_XCODE_FLAG" "$TESTFLIGHT_XCODE_CONTAINER" -scheme "$TESTFLIGHT_SCHEME"
        -configuration "$TESTFLIGHT_CONFIGURATION" -destination 'generic/platform=iOS')

    xcodebuild "${project[@]}" -showBuildSettings -json > "$work_dir/build-settings.json" \
        2> "$work_dir/build-settings.log" || fail "Could not read Xcode build settings."
    version="$(python3 - "$work_dir/build-settings.json" "$TESTFLIGHT_TARGET" <<'PYTHON'
import json
import sys

with open(sys.argv[1]) as settings:
    target = next((entry for entry in json.load(settings) if entry["target"] == sys.argv[2]), None)
    if target is None:
        sys.exit("The configured app target is absent from the scheme build settings.")
    print(target["buildSettings"]["MARKETING_VERSION"])
PYTHON
    )"
    if [[ "${TESTFLIGHT_EXPECTED_VERSION+x}" == x && "$version" != "$TESTFLIGHT_EXPECTED_VERSION" ]]; then
        fail "The resolved app marketing version does not match the requested TestFlight version."
    fi
    run_private archive xcodebuild "${project[@]}" -archivePath "$archive" \
        -derivedDataPath "$work_dir/DerivedData" archive \
        "CURRENT_PROJECT_VERSION=$build" "DEVELOPMENT_TEAM=$team_id" CODE_SIGN_STYLE=Manual \
        "CODE_SIGN_IDENTITY=$certificate_name" "PROVISIONING_PROFILE_SPECIFIER=$profile_name"
    local apps=("$archive"/Products/Applications/*.app)
    [[ "${#apps[@]}" == 1 && -d "${apps[0]}" ]] ||
        fail "The archive must contain one iOS application under Products/Applications."
    verify_app "${apps[0]}" "$version" "$build" "$profile_uuid" "$fingerprint"

    python3 - "$work_dir" "$bundle_id" "$team_id" "$profile_name" "$fingerprint" <<'PY'
import plistlib
import sys
from pathlib import Path

work, bundle, team, profile, certificate = Path(sys.argv[1]), *sys.argv[2:]
with (work / "upload.plist").open("wb") as options:
    plistlib.dump({
        "destination": "upload",
        "method": "app-store-connect",
        "signingStyle": "manual",
        "signingCertificate": certificate,
        "teamID": team,
        "provisioningProfiles": {bundle: profile},
        "manageAppVersionAndBuildNumber": False,
        "testFlightInternalTestingOnly": True,
    }, options)
PY

    echo "Verified $bundle_id $version ($build) for internal TestFlight."
    [[ "$version" =~ ^[0-9]+(\.[0-9]+){0,2}$ && "$build" =~ ^[0-9]+$ ]] ||
        fail "Expected a numeric marketing version and build number."
    local has_notes=false
    if [[ -f "release-notes/$version.md" ]]; then
        has_notes=true
    fi
    printf 'marketing_version=%s\nbuild_number=%s\nhas_notes=%s\n' \
        "$version" "$build" "$has_notes" >> "${GITHUB_OUTPUT:?}"
}

upload() {
    : "${APP_STORE_CONNECT_KEY_BASE64:?Missing App Store Connect API key}"
    : "${APP_STORE_CONNECT_KEY_ID:?Missing App Store Connect key ID}"
    : "${APP_STORE_CONNECT_ISSUER_ID:?Missing App Store Connect issuer ID}"
    [[ "$APP_STORE_CONNECT_KEY_ID" =~ ^[A-Z0-9]+$ ]] || fail "Invalid App Store Connect key ID."
    api_key="$work_dir/AuthKey_${APP_STORE_CONNECT_KEY_ID}.p8"
    trap 'rm -f -- "$api_key"' EXIT
    printf '%s' "$APP_STORE_CONNECT_KEY_BASE64" | base64 -D > "$api_key"

    run_private upload xcodebuild -exportArchive -archivePath "$archive" \
        -exportOptionsPlist "$work_dir/upload.plist" -exportPath "$work_dir/upload" \
        -allowProvisioningUpdates -authenticationKeyPath "$api_key" \
        -authenticationKeyID "$APP_STORE_CONNECT_KEY_ID" -authenticationKeyIssuerID "$APP_STORE_CONNECT_ISSUER_ID"
    echo "Uploaded $bundle_id to App Store Connect for internal TestFlight processing."
}

cleanup() {
    if [[ -f "$work_dir/installed-profiles" ]]; then
        local profile_path
        while IFS= read -r profile_path; do
            rm -f -- "$profile_path"
        done < "$work_dir/installed-profiles"
    fi
    if [[ -f "$keychain" ]]; then
        security delete-keychain "$keychain" >/dev/null 2>&1 || true
    fi
    rm -rf -- "$work_dir"
}

case "${1:-}" in
    prepare) prepare ;;
    archive) build_archive ;;
    upload) upload ;;
    cleanup) cleanup ;;
    *) fail "Expected prepare, archive, upload, or cleanup." ;;
esac
