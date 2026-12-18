# Measure and reduce simulator test overhead

First increment of the [CI and TestFlight theme](../../themes/ci-and-testflight-delivery.md). The baseline is the deployed 0.12.0 tree at `7264a8a`. Compare the shared Floodlight scheme on a private iPhone 17e simulator running iOS 27.2 on the Mac. The Mac currently has Xcode 27.3 (27C47). The GitHub acceptance run uses the pinned arm64 Xcode 27.2 (27B52), SDK 27.2, and the existing iOS 26.0 deployment target.

## Test evidence

Compare serial baseline and candidate with coverage enabled using the same Mac, runtime, configuration, ad hoc signing, and fresh simulator state. Record initial build/setup time, test session timing, test IDs, outcomes, and production-target line and function coverage. Require preservation of existing executed production lines and functions, and review existing behavior assertions independently. Publish aggregate and per-file regression evidence without personal paths or fixture data. A small performance difference in a single warm run does not establish a repeatable improvement. Report scheduling and queue time separately.

| Existing native test | Required behavior and proposed ownership |
| --- | --- |
| `testTorrentsOpensServerAndAllTabsAreReachable` | Keep tab, server shortcut, hit-region, and About assertions native. |
| `testHTTPConfirmationCanBeCancelled` | Keep both confirmation choices, cancellation text, retained URL, absence of Forget, and editor dismissal. Candidate for absorbing the Add/Cancel test. |
| `testEmptyServerCanOpenAndCancelAdd` | Keep the initial header and hidden editor, 44-point Add control, displayed name and URL fields, and cancellation returning to Add. Move the full assertions to the HTTP flow if combining, including immediate Cancel before any edit and opening again for HTTP. Measure the saved launch against the extra navigation. |
| `testSavedServerOpensReadOnlyAndCancelRestoresCommittedDraft` | Keep read-only card, host and identity, accessible status, Edit size, and saved values after cancelling edits native. |
| `testSaveNameUpdatesServerCardAndSharedHeader` | Keep display-name entry, committed card and header changes, and cross-tab propagation. |
| `testServerTransitionsReturnToTopAtMaximumDynamicType` | Keep native viewport and hitability checks through Retry, Edit, and Cancel at maximum Dynamic Type. |
| `testRetryReadsSavedProfile` and `testRetryWithMissingProfileOpensEmptyState` | Keep distinct native destination assertions. Factor shared baseline assertions only if useful. Existing model tests complement both outcomes. |
| `testAppearanceSelectionSurvivesRelaunch` | Keep control labels, selection, hit size, and a real relaunch checking persistence. |

First measure cold full-suite execution, then separate build-for-testing from warm test execution to quantify overhead. Compare an isolated two-worker test run if feasible. Keep GitHub execution unchanged unless a comparable check proves faster execution with the same evidence and reliability. Any combined test must retain the old interactions and assertions without materially worsening feedback. If the experiment shows no repeatable improvement, retain the cases and record the baseline for the exact-tree evidence work. Use temporary regressions in scratch to spot-check important preserved behaviors.

## Export compliance

The account owner confirmed Floodlight uses only exempt encryption and Apple required no documentation. Set `ITSAppUsesNonExemptEncryption` to a Boolean false in the source app plist. Update the non-secret kit config and workflow expectation. The existing archive validator requires the expected value in the signed app's Info.plist. Verify the packaged Release app plist and confirm App Store Connect skips manual compliance on the next delivered build. [Apple plist guidance](https://developer.apple.com/documentation/bundleresources/information-property-list/itsappusesnonexemptencryption)

## Boundaries

Use only private job simulators and the standard isolated fixture patterns. Preserve the active protected `develop` TestFlight environment, scoped credentials, and retry guard. The second increment owns evidence reuse and local evidence publishing. Use the existing PR and release process for this first case, with an intentional single internal delivery of the increment.
