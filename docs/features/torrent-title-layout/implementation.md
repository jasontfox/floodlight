# Torrent Title Layout Implementation

Ship the [reviewed design](design.md) as 0.9.0 build 10. Create `feature/torrent-title-inspector` and `feature/torrent-title-queue` worktrees at the reviewed plan tip on `feature/torrent-title-theme`. The queue worker also updates the project version. Merge both worker tips into `feature/torrent-title-theme`, push that combined commit, and run the release tests there.

| Work | Files |
| --- | --- |
| Inspector | `Floodlight/Inspector/TorrentInspectorView.swift`, `TorrentInspectorSectionView.swift` in the same directory, and new `TorrentNameSheet.swift` there |
| Queue and release settings | `Floodlight/Queue/TorrentQueueRow.swift`, `Floodlight.xcodeproj/project.pbxproj` |
| Live UI verification | A temporary copy of `FloodlightUITests/FloodlightUITests.swift` on the Mac with job-only fixtures and launch arguments |

## Inspector

Use the existing title font, `Text(verbatim: model.name)`, two lines, trailing truncation, and vertical ideal size. Compare the actual and unlimited title heights using the same text style and the inspector's content width (the existing bounds minus 32 pt of horizontal padding). Attach an overlay to the active inspector's geometry container so the probes do not contribute to its layout. Use the same SwiftUI title text and font as the heading, inheriting its Dynamic Type environment. Give both probes the resolved width, vertical ideal size, and identical modifiers except the line limit. Mark the overlay hidden, accessibility-hidden, and noninteractive. Observe each height with `onGeometryChange` and compare only after both have reported valid sizes. The probes remeasure on width and Dynamic Type changes. Keep their height state outside the tabbed and scrolling variants so switching layouts cannot reset the result. Show disclosure when the unlimited height exceeds the capped height by more than half a point. The removed inspector always shows disclosure and needs no measurement.

In the inspector, use one sheet presentation state. Provide a leading **Full name** button below the heading and an **Original name** button at the top of expanded Metadata, including before its network reads finish. Pass the action through `TorrentInspectorMoreView`. Bind the sheet to a Boolean in the inspector. Pass the current `model.name` to the sheet for display and copy. Clear it when `isVisible` or `transfers.matchesCurrentScope(scope)` becomes false, or the Torrents back button invokes `didClose`. If navigation removes the destination, its sheet and state leave with it. Do not clear the state from a generic view disappearance callback. Leave the binding alone on removal and read errors, when the model still supplies its last known name. Keep existing headings, controls and tab selection. Identify the heading, Full name button, Original name button, sheet name, Copy name, and Done individually for verification.

Use a `NavigationStack` sheet titled **Original name**. Set the name as unrestricted selectable text in a vertical `ScrollView` and give it the available width. Keep **Copy name** in a bottom safe-area inset with a 44 pt minimum tap target. Copy via `UIPasteboard.general.string`. Put **Done** in the dismissal toolbar. Use the existing palette and normal Dynamic Type scaling.

## Queue

Limit the existing row title to two lines and tail truncation, retaining vertical ideal size. Leave the existing accessibility, navigation, transfer button, sorting, and server data flow intact.

## Verification and release

Run `xcodebuild test -scheme Floodlight -destination 'platform=iOS Simulator,id=<job-simulator>' -parallel-testing-enabled NO` over SSH to the Mac using `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`. Create and boot the simulator with `sim=$(xcrun simctl create 'Floodlight titles' com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro-Max com.apple.CoreSimulator.SimRuntime.iOS-27-2)` and pass that ID as the destination. Run the repository suite first. Copy the integrated checkout into a job-created Mac directory and add `testTorrentTitleLayout` to its `FloodlightUITests/FloodlightUITests.swift`. Run the same scheme and destination with `-only-testing:FloodlightUITests/FloodlightUITests/testTorrentTitleLayout` from that directory. Keep that copy out of Git. Check the dedicated Deluge container with an authenticated queue read and detail read, using credentials only at runtime.

For repeatable UI cases, run a local fixture HTTP server in this same Mac directory. At `/json` echo the request ID and a null error. Return true for login and connection, one daemon for `web.get_hosts`, the names under `web.update_ui`'s `torrents` map with state Paused and progress 40, and matching hash, name, state and progress for detail reads. Delay the magnet reply three seconds when checking Metadata. For removal, an external fixture flag makes the selected status return an empty map, and `core.get_session_state` omits its ID. Use deterministic names `Short`, `Two\nLines`, `Three\nExact\nLines`, and 160 repetitions of `界` followed by `.mkv`. Compare short/two/three-line cases at standard Large and Accessibility Extra Extra Extra Large, using the matching long-name layout family for each comparison.

- Assert that selecting short and long rows opens the corresponding heading, and both have independent queue transfer actions. Verify queue and inspector height against the corresponding two-line fixture at each size.
- Assert **Full name** is absent for short active names and present with a 44 pt target for clipped names. Compare the sheet text to the fixture exactly and confirm Copy name copies the full value. Open the sheet through Metadata for both names before the metadata response finishes.
- Repeat heading and sheet checks with a long word, explicit newlines, and non-Latin text, including the scrolling inspector at accessibility size. Verify **Copy name** and **Done** stay reachable and inspect light and dark screenshots. Cover the removed view with an external removal or controlled missing-torrent response and verify Full name still opens. Check accessibility identifiers and report any VoiceOver interaction requiring a physical device.

Record the test results, live Deluge version, and any manual-device gaps. Clean up only job-created fixtures and sessions.

Set 0.9.0 and build 10 for app Debug and Release. After verification, merge the feature to `develop` by PR, cut `release/0.9.0`, merge into `main` by PR merge commit, annotate that commit with `v0.9.0`, and publish the GitHub release. Build from the verified tag and try the paired iPhone install. Verify the installed version and build without launching. Reconcile `main` into `develop` by PR and verify branch ancestry before removing shipped feature branches. Keep the release branch and tag.
