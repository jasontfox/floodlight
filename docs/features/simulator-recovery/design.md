# Bound simulator recovery to open PRs

[Increment 3](../../themes/feature-delivery-performance.md) follows verified [0.17.2 delivery](https://github.com/jasontfox/floodlight/releases/tag/v0.17.2). Keep the existing owner, exact-tree, attempt, status, signing and release rules. Neither automation can authorize delivery.

## One more test invocation

Retry inside the original read-only PR simulator step. This preserves the owner identity and single workflow attempt required by the evidence verifier. A candidate gets at most one extra full invocation. Only the first workflow attempt of the unique original run for a current owner PR head qualifies. Recheck open PR, current head, main base, synthetic merge and complete run history immediately before retry. Duplicate or ambiguous history, manual reruns, newer work and unavailable API data prevent a retry.

Recognize only the observed PR 76 UI test runner crash while preparing tests in XCTWaiter before the UI suite starts. Require the exact failure signature as the sole test failure and clean unit completion. Reject any other or mixed failure, including compile, assertion, app crash, PR 78 launch timeouts, policy and evidence failures. Preserve the failed result separately on the runner and link both invocations in the job log and summary with times and outcomes. Use a fresh disposable simulator of the pinned type/runtime for the second invocation. Require the unchanged full case inventory and record evidence only from a successful final invocation. No retry loops or raw artifacts.

Use [job 156052474438](https://github.com/jasontfox/floodlight/actions/runs/50574070276/job/156052474438) as the positive fixture. Require exit 65 and this entire failure block after trimming whitespace and blank lines, varying only the decimal process ID. The interleaved literal `Test session results, code coverage, and logs:` and the exact expanded `$RUNNER_TEMP/floodlight-simulator.xcresult` path may be removed as a pair before matching. Exercise the fixture and single-line mutations before enabling recovery.

```text
Testing failed:
FloodlightUITests-Runner (16678) encountered an error (The test runner crashed while preparing to run tests: FloodlightUITests-Runner at -[XCTWaiter(StallHandling) handleStalledWait:])
** TEST FAILED **
```

## Cancel obsolete work

A separate trusted workflow on protected main reacts to Internal TestFlight PR runs on workflow_run requested and in_progress. Use the event run ID to read fresh API records. When associations are absent, require independent PR membership evidence from the API. It executes only protected code with Actions write, contents read and PR read. Confirm a newer run belongs to the current open same-repository owner PR against current main. Cancel only older active runs of that exact workflow tied to the same PR and branch with a displaced head. Re-fetch identities, ordering, open state and current merge immediately before each cancellation. Skip ambiguous associations, incomplete history, closed PRs, base changes, stale events and all dispatches. Never cancel by concurrency group alone. Existing protected publisher checks remain independent and exclude stale successes.

Enable the two behaviors independently after fixture verification, with immediate independent repository variable kill switches. Exercise concurrent pushes, duplicate events, stale publication, moving bases, closed PRs and release isolation. Report actual recovery delay and Mac time avoided separately. Without a real event and comparable baseline, leave savings unknown. Roll back via the switches and a protected revert.
