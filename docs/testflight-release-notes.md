# Release notes for internal TestFlight

Use one committed `release-notes/<marketing-version>.md` file for a version’s GitHub release and its TestFlight **What to Test** text. Write a short list of shipped changes on the release branch and use that file when publishing the GitHub release. A protected `develop` build reads notes from its own checkout and the archive’s verified version. Development builds without a file for their version can upload normally.

## Delivery

Keep the current signing and upload job. Expose the validated archive version and build number as job outputs, along with whether the matching notes file exists. After Apple accepts an eligible upload, run a separate notes job from the same protected `develop` commit and `testflight` environment. Limit its credentials to the App Store Connect API key, ID, and issuer. Use `en-US` for the initial localization.

Find the app by bundle ID, then the exact iOS marketing version and build number. Allow a bounded wait for Apple to expose the build. Create or update just that build’s localization and verify the stored text. Exit with a separate job failure if the notes can’t be verified. Retry that job independently of upload. A notes retry must leave the signed upload undisturbed. Continue to allow the configured internal group to distribute builds automatically. Report the internal testing state and whether the build has an internal group, so a processed build with a remaining action is visible in the run.

Use the existing Developer API key for the first delivery and check its actual permission on this endpoint. If Apple denies the write, retain the accepted build and report the missing authorization. Request a credential with the smallest role and app scope that can perform the update when required.

Reading GitHub release notes directly would wait on release publication and leave pre-release runs with a timing dependency. A versioned file works before publication and gives each build a revision-specific copy. Use Node’s built-in HTTP and signing capabilities on the GitHub runner for the metadata update.

## Implementation and checks

- Modify `.github/scripts/internal-testflight.sh` to emit the verified version, build number and notes availability after signing checks. Modify `.github/workflows/internal-testflight.yml` to pass the outputs to a dependent **Publish TestFlight notes** job. Apply the same protected ref and canonical repository guards and keep the scoped environment. Only the metadata job reads the versioned text and sends it to Apple.
- Add `.github/scripts/testflight-notes.mjs`. Use the documented App Store Connect filters for bundle ID, build number, pre-release version and iOS. Wait up to eight minutes for a unique valid build, then look up its `en-US` beta build localization and create or update it. Verify the saved result. Check the build beta details and internal group association. Treat a write rejection as separate from upload and report any remaining availability action. Construct an ES256 App Store Connect token in memory using Node’s P1363 signature encoding. Send credentials only to Apple’s API. Emit phases and HTTP status or safe error codes, and keep keys, tokens and private response bodies out of logs.
- Modify `.github/scripts/testflight-rerun.py` to accept the additional known job in attempt history. Keep the existing requirement that a rerun of the binary upload can proceed only if every earlier attempt skipped that upload. Verify a metadata-only retry leaves the successful binary upload untouched.
- Add `.github/tests/testflight-notes.test.mjs` with mock responses for exact build lookup, delayed processing, localization creation/replacement, and an access failure. Test token construction with a generated throwaway key. Verify workflow YAML and shell syntax, and exercise the existing Python rerun guard against upload-skipped and upload-attempted history containing the new job.
- Add the version’s release-notes file when preparing the release branch. Use it as the GitHub release body, then verify the notes on the exact accepted TestFlight build after the release merges into `develop`. Record any remaining Apple processing or tester checks.

[Apple build lookup](https://developer.apple.com/documentation/appstoreconnectapi/get-v1-builds) · [Per-build localization API](https://developer.apple.com/documentation/appstoreconnectapi/beta-build-localizations) · [GitHub retry behavior](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/re-run-workflows-and-jobs)
