# Torrent Detail Options

Deliver one feature increment that makes per-torrent Options editable. The inspector currently has a top-level Trackers tab and a read-only Options section under More. Change the order to **Overview · Files · Peers · Options · More** in both the tab bar and the expanded accessibility layout. Move Trackers into More with its existing details, loading, and refresh behavior. [Current inspector](../../Floodlight/Inspector/TorrentInspectorView.swift) · [More sections](../../Floodlight/Inspector/TorrentInspectorSectionView.swift)

## Proposed design

Review the [Options mockup](../features/torrent-detail-options/options.png) before implementation. Record Jason’s approval or requested revisions on the feature branch. Use the approved design in light and dark mode and preserve readable labels and reachable controls at accessibility text sizes.

| Card | Controls |
| --- | --- |
| Speed limits | Download and upload speed limit rows with values in KiB/s. |
| Connections | Connection limit and upload slot limit rows. |
| Download behavior | Sequential download and Prioritize first and last pieces switches. |
| Queue | Auto-managed switch. |
| Seeding | Stop at ratio switch. When enabled, edit the decimal threshold and choose Pause or Remove from the **At ratio** menu. Include a Super seeding switch and show Seed mode as status. |

Tap a limit value to open a sheet with **Unlimited** and **Custom**. Custom accepts decimal speeds in KiB/s and whole numbers for connection and slot counts. The target ratio opens a decimal field without an Unlimited choice. **Done** stages the value. Stage switches and the ratio action in the same draft. Confirm before staging a change that enables removal at the threshold, including turning on **Stop at ratio** with Remove already selected. Explain the verified effect on the torrent and its data in the confirmation. When the form is dirty, show sticky **Discard** and **Save Changes** actions. Discard restores the last confirmed values. Keep the draft when switching inspector sections, and confirm before leaving the inspector with unsaved edits.

## Implementation scope

- Verify the per-torrent read keys, write method, accepted values, units, unlimited sentinels, and dependencies against Deluge and the disposable Deluge 2.2.0 test instance. Record the mapping in the feature design. Expose an editor only when the setting is verified writable and its current value is valid. Show reported read-only or unavailable states for the remaining settings. [Existing option fields](../../Floodlight/Inspector/TorrentInspectorContent.swift) · [Inspector field inventory](../features/torrent-inspector/design.md)
- Reuse the authenticated connection and command gate. Scope the draft to the selected torrent and connection revision. On Save Changes, re-read the edited fields and any dependent values on that scope. If Deluge changed one of those values since editing began, show the conflict with the current server value and let the user review before saving again. Send only changed, supported settings for that torrent. Prevent duplicate submissions while saving.
- Read back the settings before confirming success. If Deluge rejects an edit, applies part of it, or disconnects after submission, keep the last confirmed values visible and preserve the unresolved draft. Reconcile confirmed fields on refresh and require that refresh before offering another save after an uncertain outcome. If configuring removal causes the torrent to disappear during verification, use the same-server membership check and report the torrent’s availability separately from whether the edited settings could be verified.

## Verification and delivery

1. Commit and push the feature design and preview on the feature branch. After visual approval, resolve fresh Goldfish design review findings. Write the implementation and test plan, then resolve its independent Goldfish review findings before implementing.
2. Verify the tab order, Trackers expansion and refresh, option controls, validation, staging and discard, removal confirmation, and navigation with a draft in iOS simulator tests. Cover large Dynamic Type and both appearances. Use disposable torrents to verify supported writes and readback, target isolation, unsupported settings, conflicts, rejection, partial success, and recovery after a lost response.
3. Include the release version and What to Test in the feature PR. Require **Floodlight / protected simulator** from the GitHub Actions app on the up-to-date head before merging. Tag the verified `main` merge commit with an annotated version tag, publish the GitHub release, then run the GitHub Actions delivery dry run and dispatch live delivery for that exact commit. Verify the archive version and build number, App Store Connect acceptance, saved What to Test, and internal TestFlight availability. Deliver the build for iPhone validation through TestFlight and record tester confirmation when available. [Release operations](../features/ci-main-trunk/operations.md)
