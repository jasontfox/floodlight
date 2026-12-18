# Measure and reduce simulator test overhead

First increment of the [CI and TestFlight theme](../../themes/ci-and-testflight-delivery.md). The baseline is the deployed 0.12.0 tree at `7264a8a`. Compare the shared Floodlight scheme on a private iPhone 17e simulator running iOS 27.2 on the Mac. The Mac currently has Xcode 27.3 (27C47). The GitHub acceptance run uses the pinned arm64 Xcode 27.2 (27B52), SDK 27.2, and the existing iOS 26.0 deployment target.

## Test evidence

Compare serial baseline and candidate with coverage enabled using the same Mac, runtime, configuration, ad hoc signing, and fresh simulator state. Record initial build/setup time, test session timing, test IDs, outcomes, and production-target line and function coverage. Require preservation of existing executed production lines and functions, and review existing behavior assertions independently. Publish aggregate and per-file regression evidence without personal paths or fixture data. A small performance difference in a single warm run does not establish a repeatable improvement. Report scheduling and queue time separately.

| Existing native test | Required behavior and proposed ownership |
| --- | --- |
| `testTorrentsOpensServerAndAllTabsAreReachable` | Keep tab, server shortcut, hit-region, and About assertions native. |
| `testHTTPConfirmationCanBeCancelled` | Check both choices are visible and select Cancel. Keep the hidden confirmation, retained typed URL, absent Forget, Add Server title, cancellation text, and editor dismissal returning to Add with hidden URL. |
| `testEmptyServerCanOpenAndCancelAdd` | Keep the Server title, hidden URL, 44-point Add target, Add Server title, visible name and URL fields, absent Forget, and immediate Cancel returning to Add and hiding URL. A combined test runs these assertions, then reopens Add and runs the HTTP scenario. |
| `testSavedServerOpensReadOnlyAndCancelRestoresCommittedDraft` | Keep read-only card, host and identity, accessible status, Edit size, and saved values after cancelling edits native. |
| `testSaveNameUpdatesServerCardAndSharedHeader` | Keep display-name entry, committed card and header changes, and cross-tab propagation. |
| `testServerTransitionsReturnToTopAtMaximumDynamicType` | Keep native viewport and hitability checks through Retry, Edit, and Cancel at maximum Dynamic Type. |
| `testRetryReadsSavedProfile` and `testRetryWithMissingProfileOpensEmptyState` | Keep distinct native destination assertions. Factor shared baseline assertions only if useful. Existing model tests complement both outcomes. |
| `testAppearanceSelectionSurvivesRelaunch` | Keep control labels, selection, hit size, and a real relaunch checking persistence. |

First measure cold full-suite execution, then separate build-for-testing from warm test execution to quantify overhead. Compare an isolated two-worker test run if feasible. Use three matched comparisons for any performance change selected for CI, including a cold comparison. Also compare equivalent hosted runs on the pinned image and separate queue time before claiming a GitHub improvement. Any combined test must retain the old interactions and assertions. Use temporary regressions in scratch to spot-check important preserved behaviors.

## Alternatives and risks

- Keep both editor tests if combining them saves little time or makes an early failure hide a separate assertion. Keeping them costs one launch but lets the failure in either scenario surface independently.
- Keep hosted serial execution unless parallel workers reliably shorten comparisons. Parallel workers consume additional simulator memory and can change fixture behavior. Build-for-testing can make repeated local runs cheaper, but splitting a one-shot hosted run adds overhead if the products cannot be reused.
- Keep production coverage and test behavior comparisons on matched machines, configurations, and source revisions. Record telemetry differences and cold versus warm simulator state. If the comparison is inconclusive, retain the existing cases and hosted invocation and publish the baseline for the next increment.

## Export compliance

The account owner confirmed Floodlight uses only exempt encryption and Apple required no documentation. Set `ITSAppUsesNonExemptEncryption` to a Boolean false in the source app plist. Update the non-secret kit config and workflow expectation. The existing archive validator requires the expected value in the signed app's Info.plist. Verify the packaged Release app plist and confirm App Store Connect skips manual compliance on the next delivered build. [Apple plist guidance](https://developer.apple.com/documentation/bundleresources/information-property-list/itsappusesnonexemptencryption)

## Boundaries

Use only private job simulators and the standard isolated fixture patterns. Preserve the active protected `develop` TestFlight environment, scoped credentials, and retry guard. The second increment owns evidence reuse and local evidence publishing. Use the existing PR and release process for this first case, with an intentional single internal delivery of the increment.
