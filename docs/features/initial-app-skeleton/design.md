# App skeleton and visual setup

This is the first release in Initial App Build. Floodlight opens without a server and gives the next increments a native SwiftUI shell. Use the [approved visual reference](../../../DESIGN.md).

## Project

Add an iPhone SwiftUI app and a shared `Floodlight` scheme with an XCTest UI test target. Use Swift 6, iOS 26.0, and bundle identifier `io.github.jasontfox.floodlight`. Use the installed Xcode and its iOS 26.5 simulator to verify the minimum major version. Simulator builds need no development team. Supply the development team at build time for a signed device install. Start releases at `0.1.0` with build number `1`.

## First launch

Open on Torrents. Show “Connect to Deluge” with a short explanation and an **Open Server** button that selects the Server tab. Keep Torrents, Server, and Settings available from the tab bar. Server shows “No server configured” and explains that this build has no connection setup. Settings offers **System**, **Light**, and **Dark** with the choice persisted locally and System as the default. Server and Settings scroll with larger text. Torrent rows, transfer totals, connection forms, and spacing preferences arrive with the features that use them.

## Appearance

Keep the Floodlight wordmark and Shore Beam badge in a shared header. Add “No server” with text and a status mark. Match the header to the body in both appearances and use the lightened badge with an inset edge in dark mode. Package the approved square icon as the app icon and the Shore Beam artwork as a vector image. Use adaptive system typography, labeled tabs, and at least 44 pt hit areas. Use lime for the setup button and semantic appearance colors from the reference.

## Release checks

Build and test the shared scheme on a clean Mac checkout. Verify fresh launch, the Torrents-to-Server shortcut, all three tabs, both appearances, appearance persistence, and larger text. Check the bundled app icon and header mark visually. Publish the tested release through the Gitflow workflow. Build from the tagged commit and attempt a signed install on the confirmed iPhone, then query the installed version and build.
