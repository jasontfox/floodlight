# Live torrent queue implementation

Use the [feature design](design.md). Branch the tracks from the same reviewed commit and merge them after each track pushes.

| Track | Owned paths | Work |
| --- | --- | --- |
| Queue state | `Floodlight/Queue/TorrentQueueModel.swift`, `Floodlight/ConnectionStore.swift` | Snapshot state and filtering, retry classification, single-flight reads, cancellation without false connection failures. |
| Queue UI | Other files under `Floodlight/Queue/`, `Floodlight/AppShell.swift`, `Floodlight/BrandStyle.swift` | Torrents tab, summary, adaptive filter controls, accessible rows, setup/empty/stale/error feedback and navigation to Server. |
| Tests and release settings | `FloodlightTests/`, `FloodlightUITests/`, project and README | Focused unit tests, signed UI tests and isolated live fixture. Set marketing version 0.3.0 and build 3. |

## Interfaces and lifecycle

- `TorrentFilter` has `.all`, `.downloading`, `.seeding`, and `.paused` in display order and string raw values for the labels. The main-actor observable `TorrentQueueModel` exposes `filter`, read-only `snapshot`, `visibleTorrents`, `lastUpdated: Date?`, `problem: QueueProblem?` and `isRefreshing`. `QueueProblem` exposes `message: String` and `requiresServer: Bool`. Sort names case-insensitively with numeric-aware comparison and a stable ID tie-break. Match Deluge states by name.
- `setEndpoint(_ endpoint: DelugeEndpoint?)` clears the snapshot only on endpoint change. `refresh(load: () async throws -> TorrentSnapshot)` serializes reads, preserves the last success on failure, discards canceled/obsolete results, and treats a busy connection store as a skipped tick. Update ConnectionStore to preserve status and the prior result when any snapshot operation is canceled, even for the same endpoint.
- The Torrents view accepts the existing store, an `isVisible` flag and an Open Server action. Use one `.task(id:)` keyed to saved endpoint, tab selection and `scenePhase`. Start immediately when eligible, call `refresh` serially, sleep three seconds between attempts, and finish on cancellation or a setup problem. Resume on tab return or foreground, or let users open Server. Remove the outer generic scroll view for Torrents if the queue provides its own.
- Keep rates and count visible across filter choices and mark last-good values during a transient failure. Show no missing rate as zero. Use adaptive labels, 44 pt filter and navigation targets, and enough space for long names and large text. Keep the current `torrents-title` and `server-status-shortcut` test identifiers.

## Verification and release

Use a clean signed simulator checkout. Run the shared suite and repeat the queue checks at accessibility-large. Add model tests with duplicate names, unknown state, nonzero rate/ETA data, loading and empty cases, stale/recovery, endpoint switches, and cancellation. Use only the isolated Deluge 2.2.0 container. Create trackerless private torrents that Deluge reports as Downloading, Seeding, and Paused. Use a temporary HTTP proxy with a failure toggle and request counts, or equivalent controlled interruption, to verify automatic recovery and that polling ceases while the app is backgrounded or Server is selected. Compare live rows and rates to raw test values. Verify light and dark screenshots and compact and large-text layouts. Clean up the proxy, test torrents, and simulator while keeping the test Deluge service available.

Merge the verified feature through a PR into `develop`. Cut and push `release/0.3.0` from updated `develop`. Merge the release PR into `main` with a merge commit and publish the annotated `v0.3.0` tag and source release from that commit. Build the tagged Release, attempt installation on the confirmed iPhone, and query the installed version and build without launching. Merge `main` back into `develop` by PR, verify both remote refs and ancestry, and retire the shipped feature branches.
