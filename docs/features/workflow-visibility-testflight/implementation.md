# Implement TestFlight decision visibility

## Ownership and integration

| Worker | Branch and worktree | Files |
| --- | --- | --- |
| Workflow | `feature/visibility-testflight-yaml` at `/workspace/source/floodlight-visibility-testflight-yaml` | Modify `.github/workflows/internal-testflight.yml`. |
| Tests | `feature/visibility-testflight-tests` at `/workspace/source/floodlight-visibility-testflight-tests` | Modify `.github/tests/test_testflight_pilot_workflow.py`. |
| Release and reader guide | `feature/visibility-testflight-release` at `/workspace/source/floodlight-visibility-testflight-release` | Modify `Floodlight.xcodeproj/project.pbxproj` and `docs/features/ci-main-trunk/operations.md`. Create `release-notes/0.12.7.md`. |

Branch each worker from the final reviewed plan. Each commits, pushes and verifies its SHA. The coordinator merges the verified workflow, test and release heads in that order into `feature/workflow-visibility-testflight` using `git merge --no-edit` and pushes the final integration head. Only that branch opens a PR. The release worker changes both app marketing configurations to 0.12.7, preserves iOS 26.0, and documents the PR’s Internal TestFlight check-to-Summary path, the separate protected status, the archive/notes sections, and original conditional log fallback. The notes ask for an app launch and queue check via internal TestFlight.

## Workflow contract

Keep job names, workflows, runners, permissions, and every live release guard unchanged. Add `intent_result` and `proof_result` outputs from evidence steps `intent` and `proof` using `outcome`. All three reporters use `if: ${{ !cancelled() }}`, `continue-on-error: true` and identical sanitized Markdown written to the authenticated log and `$GITHUB_STEP_SUMMARY`. They set no job outputs and receive no signing material or credential variables. GitHub outcome enums are `success`, `failure`, `skipped`, `cancelled`. Typed booleans are `true` and `false`. Render missing as `Unset` and invalid nonempty as `Unexpected`. All displayed marketing versions use the intent verifier’s ASCII numeric major.minor.patch format with no leading zero except the single zero and at most 64 characters. Positive build numbers use `[1-9][0-9]{0,19}`. Do not print raw inputs or context objects.

### Gate reporter

Append `Write TestFlight decision summary` after the existing simulator reporter. Heading `## TestFlight decision`. Read requested version only for `workflow_dispatch`, from the `inputs.version` field of the local `GITHUB_EVENT_PATH` JSON. Do not pass version or requested commit via step environment. Missing version yields `Unset` and malformed content yields `Unexpected`. The reporter is still available if evidence previously failed. It maps the following safe inputs to rows and uses the observed values to describe eligibility.

| Input | Source and row |
| --- | --- |
| `DELIVERY_EVENT` | `github.event_name`, accept `pull_request` or `workflow_dispatch`, row `Delivery event`. |
| `DELIVERY_REPOSITORY` | `github.repository == 'jasontfox/floodlight'`, row `Canonical repository`. |
| `DELIVERY_REF` | `github.ref == 'refs/heads/main'`, row `Exact release ref`. |
| `DELIVERY_PROTECTED` | `github.ref_protected`, row `Ref protected`. |
| `DELIVERY_OWNER` | `github.actor_id == '4161622'`, row `Owner actor`. |
| `DELIVERY_TRIGGER` | `github.triggering_actor == 'jasontfox'`, row `Owner triggering actor`. |
| `DELIVERY_DRY_RUN` | `toJSON(inputs.dry_run)`, row `Dry run`. For PRs display `Unset`. |
| `DELIVERY_UPLOAD_ENABLED` | Normalize `vars.TESTFLIGHT_UPLOAD_ENABLED` via Actions expressions to `true` when its comparison with `'true'` passes, `false` for explicit false, `Unset` for absent, `Unexpected` otherwise. Row `Upload switch`. |
| `INTENT_RESULT`, `PROOF_RESULT` | `needs.evidence.outputs.intent_result` and `proof_result`, rows `Release intent` and `Evidence selection`. |
| `GATE_RESULT`, `GATE_AUTHORIZED` | `steps.verify.outcome` and `steps.verify.outputs.authorized`, rows `Simulator gate` and `Gate authorization`. |

Always show `Requested version`, `Signing decision`, `Signing reason`, and `What to Test scheduling`. Use this priority for the decision and reason.

1. PR: `Skipped` and `Pull request runs do not deliver to TestFlight.`
2. Event outside the declared events: `Rejected` and `Expected an explicit workflow dispatch.`
3. Canonical repository, exact release ref, protected ref, or either owner check false or unknown: `Rejected` and `The request did not match the protected repository, ref, and owner requirements.`
4. Intent outcome other than success: `Rejected` and `Release intent did not verify.`
5. Proof outcome other than success: `Rejected` and `Simulator evidence selection did not succeed.`
6. Coverage outcome other than success or authorization output other than true: `Blocked` and `Simulator coverage or gate authorization did not pass.`
7. Dry run true: `Skipped` and `Dry run requested.` A non-boolean or absent dispatch value is `Blocked` with `The dry-run value could not be verified.`
8. Upload switch other than true: `Skipped` and `Uploads are disabled by the repository switch.`
9. Otherwise: `Eligible at gate` and `The release inputs and simulator gate passed.`

For eligible runs use `Follows a successful upload and the notes job guards.` in `What to Test scheduling`. Otherwise use `Skipped with signing.` The gate report is an observation, so later job scheduling still checks the current environment and guards.

### Upload and notes reporters

Give the existing release job steps `Verify TestFlight rerun eligibility`, `Prepare signing assets`, `Upload to App Store Connect`, and `Remove signing and build files` the IDs `rerun_guard`, `signing_assets`, `upload`, and `cleanup`. Keep `authorization` and `archive`. Append `Write TestFlight upload summary` after cleanup with heading `## TestFlight archive and upload`. Pass actual `steps.<id>.outcome` into the reporter as `RERUN_RESULT`, `AUTHORIZATION_RESULT`, `SIGNING_RESULT`, `ARCHIVE_RESULT`, `UPLOAD_RESULT`, and `CLEANUP_RESULT` respectively. Pass `job.status` as `UPLOAD_JOB_RESULT`, archive outputs as `ARCHIVE_VERSION`, `ARCHIVE_BUILD`, `ARCHIVE_HAS_NOTES`, and `steps.archive.outputs.marketing_version == inputs.version` as `NOTES_VERSION_MATCH`. Use rows `Rerun guard`, `Release recheck`, `Signing preparation`, `Archive verification`, `Verified version`, `Verified build`, `App Store Connect upload`, `Signing cleanup`, `Upload job status`, `Notes present`, and `What to Test scheduling`. Show verified version/build and notes presence only for successful archive verification. The latter scheduling row uses the first applicable fixed label below.

1. Upload job status other than success: `Blocked by the upload job status.`
2. Archive notes flag other than true: `Skipped because the archive has no verified notes.`
3. Version-match flag other than true: `Blocked because the archive version did not match the request.`
4. Otherwise: `Ready for the notes job guards.`

Give `Set and verify What to Test` ID `publish_notes`. Append `Write What to Test summary` with heading `## What to Test outcome`. Pass `needs.upload.outputs.marketing_version` and `build_number` as `NOTES_VERSION` and `NOTES_BUILD`, `steps.publish_notes.outcome` as `NOTES_RESULT`. Rows `Verified version`, `Verified build`, and `Notes publication` show the validated inputs and actual step outcome. Preserve Apple availability reporting in the existing notes step.

### Tests and reader checks

Keep tests for original exact workflow guards, runner permissions, and archive/rerun validation. Bind every normalized upload predicate and each corresponding gate reporter input, allowing only `!cancelled()` as the reporter execution condition rather than treating it as a display field. Bind notes-only upload result, notes presence and version equality to the upload reporter inputs. Verify the unchanged rerun condition and pre-signing recheck order plus new original step outcome wiring. Restrict the existing no-`inputs.dry_run` assertion to simulator/evidence/actual coverage authority. Test fresh PR, valid dry run, live eligible, each rejection and switch state, archive preparation and upload failures, cleanup failure after successful upload, no notes, mismatched version, failed notes and malformed inputs. Run the Bash reporter blocks with fixtures and assert job-log text equals `$GITHUB_STEP_SUMMARY`, no injected values escape, reporters independently run after ordinary upstream failure, and no credential references occur in them.

## Merge and release checks

Run `python3 -B -m unittest discover -s .github/tests`, `node --test .github/tests/testflight-notes.test.mjs`, the kit command `python3 -B -m unittest discover -s tests` from `/workspace/source/configure-gha-testflight`, `git diff --check origin/main...HEAD` and actionlint 1.7.11 with the current custom runner and queue exclusions. Obtain a fresh integrated review. Open the one PR from the canonical owner (`4161622`) and same repo (`1497293456`) against protected `main`. Request the exact-head acknowledgement and verify one matching `CI policy reviewed: <40-character lowercase head SHA>` line before merge. Require the passing 128-case fresh artifact, current protected status, and skipped upload and notes. Verify authentic ordinary PR summary and check link.

After exact-tree merge and tag, run a signed-upload-disabled valid dry dispatch reusing the PR source. Run a rejected dry dispatch with the exact new tag and different-tree source 50447062685. Verify distinct evidence rejection, gate failure, and skipped signing, notes, and simulator. Dispatch live only after those dry checks complete. Verify actual report Markdown from the authenticated gate, upload, and notes logs against job results and App Store Connect, then verify GitHub rendering via its Markdown API. Confirm the exact PR-check link and Summary landing route, and document any limitation on visually inspecting the signed-in UI. Publish the tagged source release and verify internal TestFlight processing, notes, and group association. Retire merged temporary branches and record the live reader checks in the PR or release record.
