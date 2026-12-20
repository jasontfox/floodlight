# Simulator recovery operations

## Investigate a failed or recovered run

Open the PR’s Internal TestFlight run and inspect **iOS simulator tests**. A recovery runs inside the original test step. Check each invocation’s start, result and elapsed time. Keep the first failure in the timeline, even if the next invocation succeeds. The second invocation uses a new simulator and result bundle. The hosted manifest must verify the entire inventory against the tested tree. The normal [protected publisher and release procedure](../ci-main-trunk/operations.md) still apply.

Only the [PR 76 startup crash](design.md) qualifies. A launch timeout inside an executing test, including [PR 78](https://github.com/jasontfox/floodlight/actions/runs/50588780700/attempts/2), requires diagnosis. Check the failed case, compare logs and run a focused local scenario when useful. A missing status, failed evidence record or invalid acknowledgement needs its own investigation. Do not retry an accepted upload. Recheck only the notes job on that build.

## Disable one behavior

In repository Settings, open Secrets and variables, Actions, Variables. Set the relevant repository variable to `true` before starting more runs.

| Variable | Effect |
| --- | --- |
| `SIMULATOR_RETRY_DISABLED` | Keep the first simulator result without starting a second invocation. |
| `SIMULATOR_CANCEL_DISABLED` | Leave superseded PR runs alone. |

Inspect already queued and running jobs separately. Preserve the first failure and affected run IDs. Use a protected revert for a durable rollback. Verify the correction with offline fixtures before removing a switch. Neither switch changes signing or the explicit release dispatch.

## Measure impact

Use the [delivery timeline](../delivery-timeline/operations.md) and retain workflow run and attempt identifiers. Count a second invocation as a retry within one Mac job, without adding another copy of that job. Measure from the first failure to the next invocation and to final protected success. Report delay recovered only against a comparable manual recovery. The historical [first run](https://github.com/jasontfox/floodlight/actions/runs/50574070276/attempts/1) completed 120 seconds before the [second attempt](https://github.com/jasontfox/floodlight/actions/runs/50574070276/attempts/2) was created. Use that gap only as a historical reference.

For cancellations, retain both run links, the cancellation time and actual Mac start and finish. Report an avoided-minutes estimate only when a matching full run exists. Subtract actual elapsed Mac time from the comparison duration and label the estimate. A queued cancellation consumes no Mac time. Do not add these minutes to end-to-end savings.

### Follow-up sample

Start with the first eligible app PR opened after 0.17.3 rollout. Retain pending and abandoned PRs separately, including slow deliveries and all attempts. For each of six consecutive delivered app changes record implementation start, opening, first complete Apple readback, retries, failures, Mac seconds, workload and evidence links. Exclude historical branches, documentation and CI-only work. Compare the mean, median and range against the [baseline](../../themes/feature-delivery-performance.md), including implementation-to-delivery times. Report failure and retry counts and investigate the longest remaining interval if the mean misses 24 minutes. Publish actual results after the sixth eligible delivery.
