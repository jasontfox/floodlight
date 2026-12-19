# Deliver with verified simulator evidence

The pilot separates ordinary CI from the explicit signed delivery. Pull requests and `develop` pushes check the exact Git tree. They reuse a recent full hosted simulator result when it verifies, or run the full scheme if a match is unavailable. They have no upload intent.

After the normal release PR, merge into protected `main`, publish the annotated version tag and committed release notes, and reconcile the exact release tree onto protected `develop`. Run the dispatch as the GitHub owner. Use the release PR's hosted run ID as the prior evidence for the pilot.

```sh
gh workflow run internal-testflight.yml --ref develop \
  -f commit="$delivery_commit" -f version="$release_version" \
  -f source_run="$release_pr_run"
```

The Select simulator evidence job verifies the owner dispatch, active branch and tagged source, then reports the source run, attempt, and exact tree. Simulator gate succeeds only after fresh passing tests or deliberately skipped tests with verified prior evidence. Before signing, CI repeats the release identity checks from a new protected policy checkout. The archive verifies the app's actual version, build number, signing, profile, and export declaration. The metadata job verifies What to Test after Apple accepts the binary.

If a supplied source run is invalid, the dispatch fails before signing. Submitting without a source run allows bounded lookup or fresh tests. An ordinary workflow rerun cannot create delivery intent. If an actual upload attempt may have reached Apple, check that exact version and build before trying a replacement. Re-run only the notes job when Apple accepted the binary and the metadata needs another attempt.

For a rollout problem, keep `TESTFLIGHT_UPLOAD_ENABLED` false while diagnosing. Use a new exact authorized dispatch with fresh tests if correct proof is unavailable. Keep protected `develop` and the existing environment policy until the planned main cutover.
