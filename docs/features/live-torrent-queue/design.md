# Live torrent queue

Release 0.3.0 shows a live read-only queue on the Torrents tab. Use the saved connection and typed snapshots from the [Deluge client](../deluge-connectivity/design.md) and match the [visual reference](../../../DESIGN.md).

## Queue

Start on **All**. Add **Downloading**, **Seeding**, and **Paused** filters for the matching Deluge states. Keep every state in All, including unknown states. Sort by name with the torrent ID as a stable tie-breaker. Show the total torrent count and Deluge’s aggregate download and upload rates in the navy summary. Keep aggregate rates and the total count independent of the selected filter. Each row shows the name, state, progress, available per-torrent rates, and ETA when supplied. Use the Shore Beam header, adaptive palette, readable rate labels, and system text that wraps at accessibility sizes. Add, row details, and queue actions are scheduled in later themes. [Deluge torrent states](https://github.com/deluge-torrent/deluge/blob/deluge-2.2.0/deluge/core/torrent.py)

## Refresh and recovery

Read immediately when Torrents becomes visible and the app is active, then wait three seconds between completion and the next request. Use a cancellable SwiftUI task keyed to visibility, active scene, and the saved endpoint. Allow one request at a time. A canceled read leaves the queue and shared connection status unchanged, including when only visibility changes. Ignore results from a previous endpoint. Resume promptly when the user comes back. Use the existing client to reconnect a lost Web session or daemon connection. Retry transient failures automatically on the same three-second schedule. For changed certificate trust, rejected credentials, Local Network denial, or invalid daemon setup, pause requests and offer **Open Server**. Returning from Server or foregrounding the app retries. [SwiftUI task lifecycle](https://developer.apple.com/documentation/swiftui/view/task%28id%3Aname%3Apriority%3Afile%3Aline%3A_%3A%29)

Show setup with a shortcut to Server when no connection is saved. Show a loading status before the first result, a distinct empty server or empty filter message after success, and an actionable error if the first read fails. When refresh fails after success, retain the last snapshot and label it **Last updated** with the last successful read time and the current error. Indicate when automatic retries continue. A subsequent read replaces the rows and clears the stale status. Forgetting or changing the endpoint clears the snapshot. Keep queue state in memory.

## Release checks

On a fresh iPhone simulator, save the isolated Deluge 2.2.0 fixture in Server. Compare all rows, progress, rates, and filters to known private local test torrents. Assert alphabetical ordering with a stable tie-break for duplicate names, test each filter and an unknown state in All, and verify the same total count and rates across filters. Test empty cases. Interrupt and restore the fixture and confirm automatic recovery while Torrents stays visible. Verify polling stops when leaving Torrents or backgrounding the app, and check both appearances at standard and larger text sizes. Publish version 0.3.0 build 3 and attempt the tagged iPhone install.
