# Workflow decision visibility

**Complete in Floodlight 0.12.7 (1046).**

Make it possible to open a Floodlight GitHub Actions run and see what it decided, what values drove those decisions, and why a job ran or skipped. Cover ordinary PRs, evidence reuse, fresh tests, rejected release requests, and successful TestFlight delivery.

## What GitHub shows today

- For a job that produced an archive, open the job and choose **Download log archive**, then open the job’s `JOB-NAME/system.txt` in the ZIP file. Read **Evaluating**, **Expanded**, and **Result** for the job’s `if` expression. Step logs list explicitly passed environment fields. Step debug logging during a PR rerun can show the expanded step conditions. [Job condition logs](https://docs.github.com/en/actions/how-tos/monitor-workflows/view-job-condition-logs) · [Step debug logging](https://docs.github.com/en/actions/how-tos/monitor-workflows/enable-debug-logging)
- In PR #59, `iOS simulator tests/system.txt` showed `needs.evidence.outputs.decision` expanding to `fresh`. The **Require simulator coverage** step logged `EVIDENCE_RESULT=success`, `DECISION=fresh`, `TEST_RESULT=success`, and an empty `AUTHORIZED`. GitHub showed upload and notes as skipped. Those jobs had no `system.txt` in the downloaded archive. [PR #59 run](https://github.com/jasontfox/floodlight/actions/runs/50427284499)

## Proposed run summary

Extend the existing Linux gate’s **Summary** to show the decision at the point it is made. Use a short table with the inputs that determined the outcome and a one-line reason. Report unset values as **Unset**. Start the summary from the evidence step as well when preflight can reject a request before the simulator runs. [GitHub job summaries](https://docs.github.com/en/actions/reference/workflows-and-actions/workflow-commands#adding-a-job-summary)

| Decision | Show |
| --- | --- |
| Source | Event, ref, PR base when present, tested commit and tree, and protected-ref result where applicable. |
| Simulator | Fresh or reused, the reason, evidence run and attempt if reused, actual simulator result, and gate result. |
| Signing | Eligible, rejected, or skipped. State the reason, such as a PR event, the upload switch off, an unmatched release commit, invalid proof, or a failed test. |
| TestFlight | Requested version when present, verified archive version and build when produced, upload outcome and notes outcome when available. |

Have signing and notes append their actual outcomes if their jobs run. Keep the decision and its reason visible when a downstream job is skipped. Use the same validated outputs for the condition and the summary, so a change to the gate cannot silently leave the explanation behind. Report only a typed allowlist of public metadata and booleans. Keep tokens, authentication headers, signing material, raw workflow contexts, and private logs out of the summary.

## Iteration order

1. Add the PR and simulator decision summary to the current Linux gate without another runner. Verify a fresh PR, a reused result, and a failed or missing report all have a clear explanation.
2. Add the release preflight and archive/notes outcomes. Verify ordinary PRs explain the skipped upload and a rejected dispatch explains the reason before signing could start.
3. Test the reader path from a PR to the run’s Summary. Keep the condition logs documented as the fallback for inspecting evaluations down to individual steps.

## Release evidence

- The simulator summary shipped in Floodlight 0.12.6 (1042). The fresh PR and reused dry run both emitted the expected report, and the signed release reused the same hosted evidence. [PR #66](https://github.com/jasontfox/floodlight/pull/66) · [Fresh report](https://github.com/jasontfox/floodlight/actions/runs/50447062685/job/155660330987) · [Reused report](https://github.com/jasontfox/floodlight/actions/runs/50448516418/job/155661213557) · [TestFlight release](https://github.com/jasontfox/floodlight/releases/tag/v0.12.6)
- Floodlight 0.12.7 added the TestFlight decision, archive, upload, and What to Test summaries. The release verified the PR check link, the dry-run and release rejection reports, and internal TestFlight delivery. The report text was verified in job logs and rendered through GitHub’s Markdown API. Direct inspection of the signed-in Summary page remains unverified. [Release verification](https://github.com/jasontfox/floodlight/releases/tag/v0.12.7) · [Reader guide](../features/ci-main-trunk/operations.md#read-workflow-decisions)
