# Torrent Transfer Controls Implementation

Implement the [reviewed design](design.md) for v0.5.0, build 6. Start from this reviewed commit in three worktrees. Merge the work into `feature/torrent-transfer-controls` and test the exact integrated commit before release.

| Work | Owned files | Handoff |
| --- | --- | --- |
| Deluge command | `Floodlight/Deluge/` and `ConnectionStore.swift` | Add the typed transfer command and submission outcomes through the existing saved connection. |
| Shared state and screens | `Floodlight/AppShell.swift`, `Floodlight/Transfer/`, `Floodlight/Queue/`, `Floodlight/Inspector/` | Add one command owner shared across queue and Details, display progress and outcomes, and refresh from Deluge. |
| Verification | `FloodlightTests/`, `FloodlightUITests/`, and Xcode project version settings | Build fixtures and test seams in parallel. Run the integrated simulator suite and live Deluge checks. |

## Submission

Expose `ConnectionStore.submitTransfer(_ command: TorrentTransferCommand, id: String, endpoint: URL, profileRevision: Int) async throws -> TorrentTransferOutcome`. `TorrentTransferCommand` has `.pause` and `.resume`, with `available(for: String) -> Self?` using the state table in the design. `TorrentTransferOutcome` has `.acknowledged`, `.unsent(String)`, `.rejected(String)`, and `.unconfirmed`. A busy store throws `StoreError.busy` before any I/O. A mismatched profile throws cancellation without submitting. With the gate held, reuse or open the saved authenticated client, read the exact ID’s `hash` and `state`, and check eligibility and cancellation immediately before submitting one command. Treat preflight or authentication failure as unsent. Use a matching JSON-RPC envelope with a null result for acknowledgement. A matching explicit Web error supplies a rejection reason when it proves the command was refused. Ambiguous daemon failures and transport or parsing failures after dispatch leave its outcome unconfirmed. Return brief user-facing messages and use existing session invalidation when a follow-up needs a new connection.

## Shared state and controls

Keep a queue model and one observable transfer command owner at the Torrents navigation root. Give the owner injected submit and snapshot closures for deterministic tests. While it is actively submitting or refreshing, suspend automatic queue polling to hand off the shared gate. A busy gate can be retried for up to 13 seconds before any command is sent. Scope all updates to the same saved revision. Once sent, the action owner outlives navigation and checks the last reported state on both surfaces.

After acknowledgement, fetch a compact `ConnectionStore.snapshot()` and apply it to the shared queue model. If the selected row still reports its initial state, make one more read after a short delay. Apply the latest successful observation and refresh the open inspector’s overview. Pass the row’s confirmed transfer state to the inspector while details catch up, and handle an absent ID using the successful unfiltered snapshot. Show unchanged or queued exactly as observed. An unsuccessful read leaves the last confirmed rows and action feedback visible, with an explicit Refresh in both surfaces. After rejection, lost reply or an unsent result, a fresh read is required to enable another command. The Refresh affordance only reads. Carry operation state across navigations, clear it on saved-profile change, and discard late completion. Keep supported action buttons separate from queue row navigation and place Details controls below both summaries. Use 44-point targets and localized accessibility labels including the torrent name.

## Verification and release

Use simulated RPC responses to assert exact method and parameters, preflight refusal and bounded busy handoff, one command on duplicate taps, explicit rejection, no reply, recovery, navigation, and profile changes. Test availability for every supported state and verify that an unchanged or queued result is displayed from the returned read. Test the approved inspector layouts at standard and accessibility sizes. Add an XCUI check of separate row navigation and action controls with test data or run it in the live simulator scenario.

On the isolated Deluge 2.2.0 server, create a disposable incomplete torrent and a seed with separate data. Exercise pause and resume from both surfaces and compare the resulting states with raw Deluge. Observe IDs and filters, and verify that switching surfaces during an action preserves status. Simulate rejection and a dropped reply, verify one command and no re-enable until refresh, and remove only job-created fixtures. Use direct SSH for the clean signed simulator build-for-testing on the Mac. If the test runner stalls over SSH, use the proven temporary desktop Rex session with a job-created iPhone 17 Pro running iOS 27.2, then verify cleanup.

After all checks pass, merge by PR to `develop`, then merge `release/0.5.0` to `main`. Annotate the merge commit `v0.5.0`, publish the GitHub release, and attempt the signed iPhone install from the exact tag. Verify version and build without launching. Merge `main` back into `develop` via PR and remove only verified shipped feature branches.
