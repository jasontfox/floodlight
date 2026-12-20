# Torrent Detail Options

**Complete. All four increments reached internal TestFlight.**

## Delivered increments

The final [0.16.0 release](https://github.com/jasontfox/floodlight/releases/tag/v0.16.0) includes all four increments. The [hosted simulator run](https://github.com/jasontfox/floodlight/actions/runs/50566090123) and the Mac simulator both passed 165 tests. Six additional simulator scenarios covered the seeding controls, cancellation, conflicts, recovery and disappearance. On isolated Deluge 2.2.0, automatic removal preserved the downloaded bytes and left the neighboring torrent unchanged. Jason confirmed successful iPhone testing of 0.16.0 (1063).

1. [x] **Reorganize Torrent Details.** Use **Overview · Files · Peers · Options · More** in both the [tab bar and expanded layout](../../Floodlight/Inspector/TorrentInspectorView.swift). Move Trackers into [More](../../Floodlight/Inspector/TorrentInspectorSectionView.swift). Group all existing Options values into the five approved cards, initially read-only. Verify every value remains accessible and Trackers still loads and refreshes on expansion. Delivered in 0.13.0 (1051), with [internal TestFlight availability verified](https://github.com/jasontfox/floodlight/actions/runs/50556099195/job/155997120249) (`IN_BETA_TESTING`).
2. [x] **[Edit speed and connection limits](../features/torrent-limits/design.md).** Introduce the shared draft, numeric sheet, and save bar. Verify Unlimited and Custom round-trip for each supported limit, invalid input stays local, and Discard leaves Deluge unchanged. Test conflicts and interrupted saves before reusing the draft for switches. Delivered in [0.14.0 (1056)](https://github.com/jasontfox/floodlight/actions/runs/50560548679), verified in internal TestFlight.
3. [x] **[Edit download behavior and queue settings](../features/torrent-download-behavior/design.md).** Add the two download switches and Auto-managed to the same draft. Verify a mixed switch and limit edit survives tab changes, saves only the changed fields, and never affects another torrent. Delivered in [0.15.0 (1060)](https://github.com/jasontfox/floodlight/actions/runs/50564542714), verified in internal TestFlight.
4. [x] **[Edit seeding behavior](../features/torrent-seeding/design.md).** Add the ratio controls and Super seeding. Keep Seed mode informational. Verify the threshold and action depend on Stop at ratio, enabling automatic removal requires confirmation, and cancelling preserves the prior draft. Test removal and readback on disposable torrents. Delivered in [0.16.0 (1063)](https://github.com/jasontfox/floodlight/actions/runs/50567580222/job/156033520043). Apple confirmed the saved What to Test notes, internal group association and `IN_BETA_TESTING` state.

## Approved design

Jason approved the [Options mock-up](../features/torrent-detail-options/options.png) on December 19, 2026. Use the approved design in light and dark mode and preserve readable labels and reachable controls at accessibility text sizes.

| Card | Controls |
| --- | --- |
| Speed limits | Download and upload speed limit rows with values in KiB/s. |
| Connections | In Custom mode, type a connection or upload slot limit or use the [approved − and + buttons](../features/torrent-limits/count-controls.png) to change the value by one. Disable each button at its corresponding bound. |
| Download behavior | Sequential download and Prioritize first and last pieces switches. |
| Queue | Auto-managed switch. |
| Seeding | Stop at ratio switch. When enabled, edit the decimal threshold and choose Pause or Remove from the **At ratio** menu. Include a Super seeding switch and show Seed mode as status. |

Tap a limit value to open a sheet with **Unlimited** and **Custom**. Custom accepts decimal speeds in KiB/s and whole numbers for connection and slot counts. The target ratio opens a decimal field without an Unlimited choice. **Done** stages the value. Stage switches and the ratio action in the same draft. Confirm before staging a change that enables removal at the threshold, including turning on **Stop at ratio** with Remove already selected. Explain the verified effect on the torrent and its data in the confirmation. When the form is dirty, show sticky **Discard** and **Save Changes** actions. Discard restores the last confirmed values. Keep the draft when switching inspector sections, and confirm before leaving the inspector with unsaved edits.

## Implementation scope

- Verify the per-torrent read keys, write method, accepted values, units, unlimited sentinels, and dependencies against Deluge and the disposable Deluge 2.2.0 test instance. Record the mapping in the feature design. Expose an editor only when the setting is verified writable and its current value is valid. Show reported read-only or unavailable states for the remaining settings. [Existing option fields](../../Floodlight/Inspector/TorrentInspectorContent.swift) · [Inspector field inventory](../features/torrent-inspector/design.md)
- Reuse the authenticated connection and command gate. Scope the draft to the selected torrent and connection revision. On Save Changes, re-read the edited fields and any dependent values on that scope. If Deluge changed one of those values since editing began, show the conflict with the current server value and let the user review before saving again. Send only changed, supported settings for that torrent. Prevent duplicate submissions while saving.
- Read back the settings before confirming success. If Deluge rejects an edit, applies part of it, or disconnects after submission, keep the last confirmed values visible and preserve the unresolved draft. Reconcile confirmed fields on refresh and require that refresh before offering another save after an uncertain outcome. If configuring removal causes the torrent to disappear during verification, use the same-server membership check and report the torrent’s availability separately from whether the edited settings could be verified.

## Verification and delivery for each increment

1. Document the increment’s feature design using the approved preview and resolve fresh Goldfish design review findings. Write the implementation and test plan, then resolve its independent Goldfish review findings before implementing.
2. For the controls delivered so far, verify the tab order, Trackers expansion and refresh, option controls, validation, staging and discard, removal confirmation, and navigation with a draft in iOS simulator tests. Cover large Dynamic Type and both appearances. Use disposable torrents to verify supported writes and readback, target isolation, unsupported settings, conflicts, rejection, partial success, and recovery after a lost response.
3. Include the release version and What to Test in the feature PR. Require **Floodlight / protected simulator** from the GitHub Actions app on the up-to-date head before merging. Tag the verified `main` merge commit with an annotated version tag, publish the GitHub release, then run the GitHub Actions delivery dry run and dispatch live delivery for that exact commit. Verify the archive version and build number, App Store Connect acceptance, saved What to Test, and internal TestFlight availability. Deliver the build for iPhone validation through TestFlight and record tester confirmation when available. [Release operations](../features/ci-main-trunk/operations.md)
