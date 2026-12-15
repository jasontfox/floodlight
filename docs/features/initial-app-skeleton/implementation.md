# App skeleton implementation

Use the [feature design](design.md) as the acceptance criteria. Run the two tracks below in parallel on separate branches from the reviewed feature commit.

| Track | Owned paths | Deliverable |
| --- | --- | --- |
| Project and tests | `Floodlight.xcodeproj/`, `FloodlightUITests/`, `.gitignore` | Swift 6 iPhone app and UI test targets, shared scheme, version and bundle settings. Use Xcode’s folder-synchronized groups for the two source directories. |
| App | `Floodlight/` | SwiftUI tabs, first-launch card, persisted appearance picker, shared header and palette, and asset catalog using the approved source artwork. Include light and dark previews. |

The UI exposes test identifiers `torrents-title`, `server-title`, `settings-title`, `server-status-shortcut`, and `appearance-picker`. Tab items are labeled Torrents, Server, and Settings. The test target covers the initial Torrents state, the Server shortcut, all tab routes, and appearance selection surviving relaunch. Reset appearance deterministically in the test and leave unrelated preferences alone.

After each track pushes its commits, merge the tracks into the feature branch. From a clean clone of the pushed commit on the Mac, create a temporary iPhone 17 Pro simulator using iOS 26.5 and set `DEVELOPER_DIR` to the installed Xcode. Use `xcodebuild -project Floodlight.xcodeproj -scheme Floodlight -destination "platform=iOS Simulator,id=<simulator UDID>" -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO test`. Repeat the navigation check at an accessibility text size. Inspect light and dark simulator screenshots for the header, setup copy, tab bar, and icon. Delete the temporary simulator and clean checkout after collecting evidence. Update the README with the working Xcode commands.

After verification, merge the feature through a PR into `develop`, then merge `release/0.1.0` through a PR into `main` and tag the resulting merge commit `v0.1.0`. Publish a GitHub source release. Build that exact tag in Release configuration with the confirmed team and install it on the confirmed iPhone. Query its installed bundle identifier, version, and build without launching it. Merge `main` back into `develop` through a PR, verify both branches, and retire the merged feature branches locally and remotely.
