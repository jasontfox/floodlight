# Protected main and TestFlight operations

## Integrate a change

Open one short-lived branch PR in `jasontfox/floodlight` against protected `main`. The read-only Internal TestFlight workflow tests the synthetic PR merge tree. Its Simulator gate accepts verified full hosted evidence for the exact tree, requires a fresh run, or verifies a documentation-only exemption on Linux. The protected publisher independently checks the run and current PR and writes `Floodlight / protected simulator` to the exact head. Require that status from the GitHub Actions app, require the branch to be up to date, and merge with a merge commit. Auto-merge can wait for the required status.

A PR qualifies for the Linux-only exemption when the current synthetic merge changes only regular, non-executable files under `docs/` or the root documents `README.md`, `DESIGN.md`, `CONTRIBUTING.md`, and `concepts_brief.md`. The protected publisher repeats the comparison against the current protected base and checks that the exact attempt skipped the simulator before publishing success. Changes to release notes, app files, or CI still require simulator evidence. Release dispatches always require simulator evidence.

For changes to CI workflows, scripts, tests, TestFlight configuration or case inventory, the shared scheme, or the Mac simulator script, the canonical repository owner (GitHub user ID `4161622`) must open the PR from the same repository and put exactly one line in its description matching this format.

```text
CI policy reviewed: <40-character lowercase head SHA>
```

Use the current full PR head and require a fresh passing hosted run for the revised policy. Update the line if the head changes.

## Read workflow decisions

From the PR’s **Checks** tab, open an **Internal TestFlight** check, follow its workflow run link, and select **Summary**. The **Floodlight / protected simulator** status links to the separate protected publisher run.

- **Simulator decision** shows the documentation-only exemption or the fresh or reused coverage behind the gate. A run with fresh simulator tests carries the `simulator-evidence-<attempt>` artifact. Record its run ID, attempt, and tested tree. For the read-only checker and advisory owner-run SSH tests, see [simulator evidence operations](../ci-simulator-evidence/operations.md).
- **TestFlight decision** shows why signing was eligible, skipped, rejected, or blocked at the simulator gate. PR runs skip signing and notes because TestFlight delivery requires an explicit workflow dispatch.
- **TestFlight archive and upload** shows signing, archive verification, the verified version and build when available, the App Store Connect upload, and whether the upload job permits the notes job to proceed to its own checks.
- **What to Test outcome** shows the verified version and build and the result of publishing the notes.

A skipped or canceled release job, an environment denial, or an infrastructure failure can leave its section absent. Check the run’s job status and the gate’s **TestFlight decision** for context. To inspect a job-level condition when logs are available, open the job, choose **Download log archive**, and read **Evaluating**, **Expanded**, and **Result** in `JOB-NAME/system.txt`. Skipped jobs may have no condition log. For step-level expressions, enable step debug logging for a rerun. [GitHub job condition logs](https://docs.github.com/en/actions/how-tos/monitor-workflows/view-job-condition-logs)

## Prepare and dispatch a release

Commit the app marketing version and matching `release-notes/X.Y.Z.md` What to Test in the PR. After merging, fetch `origin/main` and confirm its tip is the verified merge commit and its tree matches the hosted evidence. From the canonical repository, set `delivery_commit` to that full SHA, `release_version` to the marketing version without the `v`, and `release_pr_run` to the matching hosted evidence run ID. Create and push the annotated tag and verify its peeled remote commit before publishing the GitHub release from the tag.

```sh
git tag -a "v$release_version" "$delivery_commit" -m "Floodlight $release_version"
git push origin "refs/tags/v$release_version"
git ls-remote origin "refs/tags/v$release_version^{}"
gh release create "v$release_version" --verify-tag --title "Floodlight $release_version" \
  --notes-file "release-notes/$release_version.md"
```

Dispatch as the canonical repository owner. The workflow requires protected `main`, the exact current commit, matching tag, project version and notes, and verified simulator coverage. The boolean `dry_run` defaults to true and stops after the Linux Simulator gate. Verify the release intent and successful gate, with both signing and What to Test jobs skipped.

```sh
gh workflow run internal-testflight.yml --repo jasontfox/floodlight --ref main \
  -f commit="$delivery_commit" -f version="$release_version" \
  -f source_run="$release_pr_run" -f dry_run=true
```

For live delivery, ensure the `testflight` environment allows the exact `main` branch and `TESTFLIGHT_UPLOAD_ENABLED` is true. Reconfirm the tagged commit is still the protected tip. Dispatch separately with explicit live intent.

```sh
gh workflow run internal-testflight.yml --repo jasontfox/floodlight --ref main \
  -f commit="$delivery_commit" -f version="$release_version" \
  -f source_run="$release_pr_run" -f dry_run=false
```

Omit `source_run` to allow bounded lookup or fresh simulator tests. An invalid supplied run stops delivery. Verify the archived version, build, signing and export declaration, then confirm Apple acceptance, saved What to Test, and internal TestFlight state. Record the exact CI run, version, build, and any outstanding processing or tester access. Deliver physical iPhone builds exclusively through internal TestFlight and record tester confirmation when available.

## Cut over and recover

1. For the bootstrap PR, use the embedded gate and manually verify a fresh full hosted simulator result against the PR merge tree. Verify that signing and notes were skipped. Merge the reviewed head, check the landed tree against the manifest, then tag the exact `main` tip.
2. Keep the environment on `develop` for the dry run. Verify intent, evidence reuse, and both skipped environment jobs. On a disposable owner PR, verify the protected status on the exact current head and confirm its GitHub Actions app attribution. Close the trial PR, enable the strict required status and auto-merge before the next substantive PR, and protect version tags from update and deletion. Stop the cutover if the publisher trial fails.
3. Set `TESTFLIGHT_UPLOAD_ENABLED` to false. Move the exact environment branch policy to `main`, verify branch protection and the environment policy, then re-enable uploads and dispatch with `dry_run=false`. Record elapsed simulator and gate times, total macOS jobs, and the exact delivery run after verification.
4. If the cutover fails, pause uploads and check whether Apple accepted the exact version and build before retrying. If Apple accepted the binary and only metadata failed, rerun only the notes job. Restore the prior environment policy and workflow through a protected revert where needed. Use a new exact authorized dispatch when a replacement upload is required.

Keep `develop` inactive as rollback history. Before deleting a merged feature or release branch locally and remotely, fetch current refs and confirm its tip is an ancestor of protected `main` or the matching durable release tag. Verify both the local and remote tips and preserve branches or worktrees with pending work.
