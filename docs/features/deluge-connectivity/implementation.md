# Shared Deluge connectivity implementation

The [feature design](design.md) governs the behavior. Branch all three tracks from the reviewed implementation commit and merge them into the feature branch after each track pushes.

| Track | Owned paths | Work |
| --- | --- | --- |
| Deluge client | `Floodlight/Deluge/` | Endpoint parsing, ephemeral URLSession and trust delegate, Network permission diagnostic, JSON-RPC, daemon and snapshot types. |
| Server screen | `Floodlight/ConnectionStore.swift`, `Floodlight/ServerView.swift`, app shell and entry point | Keychain record, edit/test/forget flow, HTTP confirmation and copyable certificate prompt, header and Torrents setup status. |
| Tests and packaging | `FloodlightTests/`, `FloodlightUITests/`, `Floodlight.xcodeproj/`, `Config/`, `README.md` | Shared scheme includes unit and UI targets. Add the local-network plist keys and set app version 0.2.0 build 2. Prepare and verify the disposable fixture independently. |

## Shared interfaces

- `DelugeEndpoint` is a Codable, Equatable, Sendable value created with `init(_ address: String) throws`. It exposes `baseURL`, `rpcURL`, `host`, `port` as an Int, and `isHTTPS`. Remove trailing slashes and redundant default ports. Compare canonical endpoints when reusing saved credentials.
- `DelugeClient` is an actor with `init(endpoint:approvedFingerprint:configuration:)` using an optional SHA-256 hex string and default ephemeral configuration. It offers `connect(password:)`, `snapshot()`, and `close()`. Block redirects and keep cookie storage ephemeral. Use bounded requests. For a new or changed eligible self-signed certificate, throw `DelugeError.certificateApproval(fingerprint: String)`; reset the session on approval, with the fingerprint enforced on every handshake. Use `.certificateRejected` for other TLS failures. Keep separate errors for invalid endpoint, local network denied, unreachable, invalid password, session expired, daemon setup, daemon unavailable, and unexpected response. The screen supplies display copy.
- `TorrentSnapshot` contains `torrents: [TorrentStatus]` and optional `downloadRate`/`uploadRate` in bytes per second. `TorrentStatus` contains `id`, `name`, `state` strings, `progress: Double`, and optional integer `downloadRate`, `uploadRate`, and `eta`. Treat unknown state strings as data. Reserve a disconnected result for `connected: false`; an empty torrent map is valid only when connected.
- A main-actor `ConnectionStore` exposes the saved endpoint and an async `snapshot()` for the next increment. On first use after relaunch, it reopens the saved connection, while an expired session or daemon disconnect from an open session is surfaced to its caller. Save or forget the complete Keychain record before replacing in-memory state. Reuse the stored password only for the identical saved endpoint and leave the password field blank on load. Block concurrent edits while Save & Test is running. Preserve draft input after errors.

## Verification and release

On the Mac, build the integrated shared scheme on a fresh iPhone simulator. Test URL normalization, JSON request/response handling, daemon cardinality, empty versus disconnected snapshots, and error mapping with a mock transport or URL protocol. Use the simulator to exercise Server form, HTTP confirmation, certificate decline and acceptance, saved state across restart and forget. Keep navigation and appearance tests from 0.1.0, updating the setup shortcut label to **Set Up Server**.

Use only the test Deluge Docker container and a disposable LAN HTTPS listener proxying its Web port. From the app client, prove snapshots on HTTP and HTTPS. Use two ephemeral certificates to check saved trust and rotation, and verify that declined or mismatched certificates do not reach the backend with credentials. Check wrong password, then expire only the test client Web session and separately detach and restore the test daemon. Keep fixture addresses, credentials, cookies, and TLS keys out of commits and logs. Clean up the listener, certificates, and temporary simulators. On the paired iPhone, check allowance and denial by LAN hostname and IP where interaction is available. Record pending device checks with the actual blocker.

Merge the tested feature through a PR into `develop`. Cut `release/0.2.0` from updated `develop` and merge it by PR into `main` with a merge commit. Publish `v0.2.0` as an annotated tag and source release from that commit. Build from the tag, attempt install, verify installed version/build, reconcile `main` into `develop`, and verify ancestry before retiring the shipped feature branches.
