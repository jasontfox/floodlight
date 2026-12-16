# Torrent Title Layout Implementation

Ship the [reviewed design](design.md) as 0.9.0 build 10. Run the inspector and queue tasks in separate worktrees from this plan, then combine them for verification.

| Work | Files |
| --- | --- |
| Inspector | `Floodlight/Inspector/TorrentInspectorView.swift`, `TorrentInspectorSectionView.swift` in the same directory, and new `TorrentNameSheet.swift` there |
| Queue | `Floodlight/Queue/TorrentQueueRow.swift` |
| Release | `Floodlight.xcodeproj/project.pbxproj` |

## Inspector

Use the existing title font, `Text(verbatim: model.name)`, two lines, trailing truncation, and vertical ideal size. Compare the actual and unlimited title heights using the same text style and the inspector's content width (the existing bounds minus 32 pt of horizontal padding). Observe sizes with `onGeometryChange` on hidden, accessibility-hidden SwiftUI text at that explicit width. Keep the probes and height state outside the tabbed and scrolling variants so switching layouts cannot reset the result. Show disclosure when the unlimited height exceeds the capped height by more than half a point. The removed inspector always shows disclosure and needs no measurement.

In the inspector, use one sheet presentation state. Provide a leading **Full name** button below the heading and an **Original name** button at the top of expanded Metadata, including before its network reads finish. Pass the action through `TorrentInspectorMoreView`. Use the current `model.name` for the presentation and copy. Close the sheet when the inspector disappears, becomes invisible, or leaves its connection scope. A removal while the sheet is open keeps the last known name readable. Keep existing headings, controls and tab selection. Identify the heading, Full name button, Original name button, sheet name, Copy name, and Done individually for verification.

Use a `NavigationStack` sheet titled **Original name**. Set the name as unrestricted selectable text in a vertical `ScrollView` and give it the available width. Keep **Copy name** in a bottom safe-area inset with a 44 pt minimum tap target. Copy via `UIPasteboard.general.string`. Put **Done** in the dismissal toolbar. Use the existing palette and normal Dynamic Type scaling.

## Queue

Limit the existing row title to two lines and tail truncation, retaining vertical ideal size. Leave the existing accessibility, navigation, transfer button, sorting, and server data flow intact.

## Verification and release

Run the shared scheme on a clean job-created simulator through SSH to the Mac. Exercise the queue and both inspector layouts with short and long names, explicit newlines, non-Latin names, and an unbroken filename. Use the isolated Deluge container for live reads and controlled fixtures for names and layout states that the server cannot produce. Check that a short active heading lacks Full name, a clipped heading has it, and Metadata shows Original name in both cases. Check the removed state, the exact string copied, Dynamic Type, appearance, and independent queue navigation and transfer controls. Verify both sheet actions remain reachable with accessibility text. Report evidence for any manual check that needs the physical device. Clean up only job-created fixtures and sessions.

Set 0.9.0 and build 10 for app Debug and Release. After verification, merge the feature to `develop` by PR, cut `release/0.9.0`, merge into `main` by PR merge commit, annotate that commit with `v0.9.0`, and publish the GitHub release. Build from the verified tag and try the paired iPhone install. Verify the installed version and build without launching. Reconcile `main` into `develop` by PR and verify branch ancestry before removing shipped feature branches. Keep the release branch and tag.
