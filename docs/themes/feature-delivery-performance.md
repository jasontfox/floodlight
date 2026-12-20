# Feature Delivery Performance

**Rollout and evaluation.** [Timeline reporting](../features/delivery-timeline/operations.md) shipped in [0.17.1](https://github.com/jasontfox/floodlight/releases/tag/v0.17.1). [Six paired trials](../features/simulator-startup/results.md) led us to keep Xcode-managed startup in [0.17.2](https://github.com/jasontfox/floodlight/releases/tag/v0.17.2). [Recovery operations](../features/simulator-recovery/operations.md) cover the [0.17.3 rollout](https://github.com/jasontfox/floodlight/releases/tag/v0.17.3) and the subsequent six-release sample. Exclude these CI changes from the app comparison.

Reduce mean time from opening a feature PR to verified internal TestFlight availability from **31m 12s to under 24 minutes**. That saves more than seven minutes per release, about 23%. Reassess a 20-minute target after measuring the first three increments.

## What we measured

The [baseline CSV](feature-delivery-performance-baseline.csv) contains timestamps, durations in seconds and GitHub evidence links for app PRs #70–73, #75 and #76, covering versions 0.13.0 through 0.17.0. The median was 31m 43s and the range was 23m 07s to 37m 54s. This is a small sample from one delivery window. Treat the savings below as hypotheses.

| Activity | Mean elapsed | Cumulative |
| --- | ---: | ---: |
| PR opened to workflow on the final revision | 4m 55s | 4m 55s |
| Failed attempt and retry delay, averaged over all six PRs | 1m 59s | 6m 54s |
| Passing workflow through the protected status | 12m 09s | 19m 03s |
| Protected status to merge, including outstanding validation | 5m 19s | 24m 22s |
| Merge to verified internal TestFlight access | 6m 50s | 31m 12s |

For every app feature or fix shipped through protected main, start at PR creation and stop at the first Apple readback confirming the exact build, saved What to Test, `IN_BETA_TESTING` and internal group association. Include all revisions, failures, queues and notes rechecks. Count concurrent intervals once. Track total Mac runner minutes separately. Show pending and abandoned deliveries separately so missing results stay visible. Exclude documentation-only changes, CI-only experiments and historical release branches from the app comparison.

## Execution order

When asked to iterate, start with the first unchecked increment. Follow the repository’s feature iteration workflow for each increment, including independent design and plan reviews, testing, release and TestFlight verification. Use one PR per increment. Record evidence and rollback instructions before advancing. Collect the longer-term performance sample across subsequent ordinary app releases.

### 1. Instrument delivery and coordinate testing, merge and release

When GitHub turns green, what is still preventing a merge?

- Extend the [workflow summaries](workflow-decision-visibility.md) and coordinator records with a shared timeline. Join PR number, head SHA, merge tree, workflow run and attempt, release tag, version and build. Record implementation start, PR creation, each revision, local checks, hosted job queues, build, simulator readiness, suite boundaries, evidence publication, merge, dry run, signing, upload and Apple verification. Keep raw fixtures, credentials and private endpoints out of published data.
- Prepare focused scenarios alongside implementation. Run them as soon as the relevant code is testable. Overlap independent checks with hosted CI. Revalidate affected scenarios against the final source. Record when the last required local check finishes and separate that wait from time spent ready to merge.
- Once all applicable checks and reviews are complete, use the existing protected merge path for that exact head. Aim for **under one minute from readiness to merge**. Recheck if the base or head moves. For an authorized release, immediately verify the landed tree, tag it, publish the release and run the existing explicit dry and live dispatches in order.

- [x] Reconstruct all six baseline totals within one second using the recorded timestamps. Show an overlapping revision, a failed attempt and a notes-only recheck without double counting. Demonstrate that pending local work, a stale head or missing authorization prevents the corresponding action. Record implementation-to-TestFlight elapsed time alongside PR time to expose delays shifted before PR creation.

The [timeline tests](../../.github/tests/test_delivery_timeline.py) reconstruct 1,583, 2,179, 2,073, 1,386, 1,732 and 2,273 seconds in baseline order. The largest difference from the fractional source totals is 0.80 seconds. Synthetic cases exercise overlaps, blocked actions and recovery. See the [runbook](../features/delivery-timeline/operations.md) for timing limits and rollback.

**Opportunity.** Halving the revision interval and capping the entire post-check gap at one minute where achievable would save about 7m 01s on average, reaching 24m 11s. This optimistic model requires finishing outstanding validation earlier. The measured readiness time will show how much is recoverable.

### 2. Shorten simulator startup and remove duplicate work

**Depends on increment 1.** The passing workflow averaged 12m 09s. About 4m 28s elapsed between the last test bundle build marker and the start of UI tests. That interval includes installation and runner startup. Measure each part before choosing an optimization.

- Compare the current [hosted simulator setup](../../.github/scripts/testflight-simulator.py) with starting the selected simulator during compilation. Measure queue, boot, build, installation, XCTest startup and execution separately. Keep the same pinned toolchain, runtime, hardware class, test inventory, signing and evidence checks.
- Use the owner Mac for feature-specific scenarios, accessibility, live disposable fixtures and failure diagnosis. Pilot skipping a duplicate full local run when the hosted suite covers the same behavior and no additional local proof is required. Preserve unique local checks. Avoid competing simulator boots on a pressured Mac. Test local reuse only with verified fixture, Keychain and app-state isolation.
- Compare at least three paired runs per candidate on equivalent inputs. Record elapsed and billed minutes, failures and cleanup. Keep changes that improve the time until **all** checks are ready. Revert candidates that introduce flakiness, state leakage or lost coverage.

- [x] Demonstrate unchanged hosted coverage and valid evidence, successful cold starts and clean repeat runs. Target a two-minute reduction in the mean passing workflow. Report the actual end-to-end saving after accounting for overlapping local work. Keep the current setup available as a fallback.

### 3. Recover from runner failures and cancel superseded work

**Depends on increments 1 and 2.** Use the new timing and failure records to distinguish infrastructure failures from product regressions. [PR #76’s first attempt](https://github.com/jasontfox/floodlight/actions/runs/50574070276/attempts/1) failed during UI runner startup. Its [second attempt](https://github.com/jasontfox/floodlight/actions/runs/50574070276/attempts/2) passed the same revision.

- Allow at most one automatic retry per candidate for a positively identified infrastructure failure, such as a runner crash before its suite starts. Preserve the first failure and link both attempts. Surface assertion failures, compile errors, app crashes, ambiguous failures and policy failures immediately.
- Cancel obsolete PR work only after confirming a newer candidate exists for the same open PR. Ensure the newest revision still runs and only its verified evidence can satisfy the protected status. Keep trusted release dispatches serialized and outside PR cancellation and retry logic.
- Verify races involving simultaneous pushes, a moving base, late status publication, duplicate retry events and a closed PR. Exercise these with fixtures before enabling automation. Disable retries and cancellation independently if either misclassifies a run.

- [x] Prove one bounded retry for a startup failure, zero retries for a failing assertion, no stale success and no repeated signing or upload. Report recovered delay and avoided runner minutes separately. A cancelled job can reduce cost without changing delivery time.

[Offline integration tests](../../.github/tests/test_simulator_recovery_integration.py) replay the PR 76 crash and PR 78 launch timeout, verify separate attempts and successful evidence selection, and check stale events and release isolation. Real recovered delay and avoided Mac minutes are unmeasured until eligible events occur. Use the two-minute historical retry gap only as context.

## Safeguards and final evaluation

Preserve the [protected release procedure](../features/ci-main-trunk/operations.md) and [simulator evidence rules](../features/ci-simulator-evidence/operations.md). Require the owner acknowledgement for CI or test policy changes on the exact head, the up-to-date GitHub Actions protected status, a verified merge commit and an annotated tag. Keep signing isolated. An ordinary PR or retry cannot authorize delivery. If Apple accepted the binary, recover metadata by rerunning only the notes job.

Compare the next six consecutive eligible app deliveries after rollout with the baseline. Publish the mean, median, range, retries, abandoned or pending PRs, Mac minutes and implementation-to-delivery time. Include slow runs and explain changes in workload. A mean below 24m 57s clears the 20% threshold. Aim for **under 24m** with unchanged verification and no increase in failures. Compare observed end-to-end times directly because the three opportunities overlap. If the target is missed, identify the largest remaining measured delay before proposing more work.
