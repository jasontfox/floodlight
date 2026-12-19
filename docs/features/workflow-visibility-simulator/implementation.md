# Implement the simulator run summary

## Parallel changes

| Owner | Files | Deliverable |
| --- | --- | --- |
| Workflow worker | Modify `.github/workflows/internal-testflight.yml` | Add public simulator metadata and render the summary in the existing gate. |
| Test worker | Modify `.github/tests/test_testflight_pilot_workflow.py` | Execute the real workflow step scripts under Bash and verify both the gate and report. |
| Release worker | Modify `Floodlight.xcodeproj/project.pbxproj` and create `release-notes/0.12.6.md` | Prepare patch version 0.12.6 and matching What to Test. Preserve both minimum iOS versions. |

Keep the existing job names, credentials, runner choices, job permissions, release and signing conditions, and evidence eligibility. No new dependency or runner is needed. Workers branch from the final reviewed plan commit. The workflow worker uses `feature/visibility-summary-worker` in `/workspace/source/floodlight-visibility-summary-worker`, the test worker uses `feature/visibility-summary-tests` in `/workspace/source/floodlight-visibility-summary-tests`, and the release worker uses `feature/visibility-summary-release` in `/workspace/source/floodlight-visibility-summary-release`. Each runs `git diff --check`, commits, pushes and verifies its remote SHA. The coordinator merges the verified workflow, test and release heads in that order into `feature/workflow-visibility-simulator` with `git merge --no-edit`, pushes and verifies the integration SHA, then runs combined tests. Only the integration branch opens a PR to `main`.

## Workflow and test contract

In `Test on iOS simulator`, capture `git rev-parse 'HEAD^{tree}'` as `checkout_tree` on the existing simulator step before `xcodebuild test`. Expose `checkout_tree`, evidence recorder `outcome`, and artifact uploader `outcome` from the test job. Give the existing uploader a step ID and keep its condition and `continue-on-error` behavior. A successful upload means evidence was published for future verification.

Keep the coverage decision and `authorized` output in `Require simulator coverage`. Move reporting into a following step named `Write simulator decision summary`, with `if: ${{ !cancelled() }}` and `continue-on-error: true`. Read `steps.verify.outcome`; do not infer a successful gate from the selected path. Use one bounded Markdown table headed `## Simulator decision` and send the identical safe text to the step log and `$GITHUB_STEP_SUMMARY`. This allows verification from the authenticated job log as well as the run page.

| Environment inputs for the reporting step | Verified source |
| --- | --- |
| `EVENT_NAME`, `RUN_REF`, `PR_BASE`, `REF_PROTECTED`, `CANDIDATE_SHA` | `github.event_name`, `github.ref`, `github.base_ref`, `github.ref_protected`, `github.sha`. |
| `EVIDENCE_RESULT`, `DECISION`, `TEST_RESULT`, `COVERAGE_RESULT` | Evidence job result and selection output, test job result, and coverage step outcome. |
| `FRESH_TREE`, `ARTIFACT_RECORD_RESULT`, `ARTIFACT_UPLOAD_RESULT` | Simulator checkout tree and original evidence step outcomes. |
| `REUSED_TREE`, `SOURCE_RUN`, `SOURCE_ATTEMPT` | Existing verified evidence outputs. |

Keep row labels stable as `Event`, `Run ref`, `PR base`, `Run ref protected`, `Candidate commit`, `Evidence selection`, `Selection reason`, `Evidence job`, `Simulator job`, `Checkout tree`, `Reused tested tree`, `Reused source`, `Artifact recording`, `Artifact upload`, `Coverage gate`, and `Coverage reason`. The writer does not set any workflow output.

- Render `pull_request` and `workflow_dispatch` literally, `fresh` and `reuse` literally, boolean strings `true` and `false` literally, and GitHub status values `success`, `failure`, `skipped`, and `cancelled` literally. Apply status validation separately to evidence, simulator, coverage, and the two artifact rows. Use `Unset` for empty and `Unexpected` for a nonempty invalid value.
- Accept the literal `refs/heads/main`, `refs/pull/[1-9][0-9]{0,19}/merge`, and literal PR base `main`. Accept lowercase 40-hex commit/tree IDs and positive decimal run/attempt IDs with at most 20 digits. Use anchored full matches without whitespace. No PR title, dynamic Markdown, raw tool error, user-controlled URL, or secret enters the report.
- Use the fixed selection reasons `No prior hosted result was reused.`, `Hosted evidence matched this tree.`, and `See Select simulator evidence for the reason.` for fresh, reuse, and other selection respectively. Show a reused source link only for `reuse` with a valid tree and both valid IDs. Use text `Run <run>, attempt <attempt>` with the canonical `https://github.com/jasontfox/floodlight/actions/runs/<run>/attempts/<attempt>` URL. An incomplete reuse source is `Unset`. A malformed nonempty component is `Unexpected`. Only show checkout tree and recorder/uploader values for fresh and reused tree/source values for reuse. Other paths show `Unset` in their place.
- Coverage reason is `Coverage requirements met.` on actual coverage success. On coverage failure, use `Evidence selection did not succeed.` when the evidence job failed, `Simulator tests did not succeed.` when a fresh simulator job failed, and `The simulator result did not meet the coverage gate.` otherwise. For an unset, skipped, cancelled, or unexpected coverage outcome state `Coverage was not confirmed.`. The only gate authority is the existing coverage step.

The test worker can write workflow-step fixtures in parallel from this interface. Add cases for `fresh` success, `reuse` with valid source, invalid and missing source inputs, evidence failure, simulator failure, recorder failure, uploader failure, skipped jobs, and input values with Markdown delimiters or newlines. Assert successful and failed coverage behavior remains identical, including its authorization output and error exit. Keep the existing assertions for workflow permissions, runner choices, and release conditions. Confirm the writer is best effort, runs after ordinary failure, and exposes a separate actual coverage outcome.

## Verification and delivery

Run `python3 -B -m unittest discover -s .github/tests`, `node --test .github/tests/testflight-notes.test.mjs`, `python3 -B -m unittest discover -s tests` from `/workspace/source/configure-gha-testflight`, and `git diff --check origin/main...HEAD`. Run actionlint 1.7.11 with the existing narrow exclusions `-ignore 'label "xcode-27" is unknown' -ignore 'unexpected key "queue" for "concurrency" section'`. Obtain a fresh integrated review before opening the PR.

Open the PR with the canonical owner account `jasontfox` (user ID `4161622`) from a same-repository head. Request the owner’s acknowledgement of the final reviewed head. Before merge, verify the PR author, head repository, and that its body has exactly one `CI policy reviewed: <40-character lowercase head SHA>` line for its current head. Review again on a changed head. Verify GitHub's fresh simulator job passes all 128 cases, its artifact and the summary match the actual tested merge tree, the protected status passes, and upload and notes skip. If the publisher finished before the acknowledgement, rerun only the protected publisher against the same completed candidate attempt and current head.

Merge through protected `main`, then verify the landed tree and push an annotated `v0.12.6` at that exact commit. Use an explicit `main` dry run with the verified PR evidence to confirm reuse and absence of signing. Verify the run’s summary and evidence link from the authenticated logs and the Summary page when accessible. Before enabling the live version dispatch, confirm the exact protected tag, signing environment, and source evidence. Verify the signed version and build, App Store Connect acceptance, saved What to Test, and internal availability. Publish the GitHub source release and retire merged temporary branches only after verifying their changes are preserved. Record the observed run evidence before beginning release-decision visibility.
