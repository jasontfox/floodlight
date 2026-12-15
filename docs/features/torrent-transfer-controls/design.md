# Torrent Transfer Controls

Add per-torrent pause and resume in the queue and inspector. This is the second increment of [Operational Torrent Management](../../themes/operational-torrent-management.md). Keep the approved [adaptive inspector](../torrent-inspector/design.md) and existing queue filters.

## Controls

- Give each queue row a separate trailing action button with a 44-point target so opening Details and controlling a transfer are separate taps. Put the same action below the inspector transfer summary in both layouts. Label both for VoiceOver with the action and torrent name. Keep the action reachable with accessibility text sizes.
- Offer **Resume** for Paused and **Pause** for Downloading, Seeding, and Queued. Show only the reported state for Checking, Moving, Error, and unrecognized states. Deluge can leave a resumed torrent queued or paused under its scheduling or ratio settings. **Pause** stops transfers while retaining the torrent and data. [Deluge state mapping](https://github.com/deluge-torrent/deluge/blob/deluge-2.2.0/deluge/core/torrent.py#L644-L675) · [Deluge transfer behavior](https://github.com/deluge-torrent/deluge/blob/deluge-2.2.0/deluge/core/torrent.py#L1200-L1261)
- Share action state and feedback between the queue and Details, keyed by torrent ID and saved connection revision. Keep the last confirmed transfer state visible during the request. Show progress on the selected torrent and ignore duplicate taps. An action can finish after opening or leaving Details. Discard its result when the saved connection changes.

## Deluge request and follow-up

Send one JSON-RPC call to `core.pause_torrent` or `core.resume_torrent` with the selected torrent ID as a single string argument. Reuse the authenticated client and connection gate. Wait up to 13 seconds for a busy gate, covering the existing read timeout. Once acquired, check the saved connection revision and read `hash` and `state` for the selected ID before dispatch. Submit only when the state still offers the chosen action. When busy throughout or the preflight fails, report that the action was unsent. Require a new user tap for any later command. A `null` result acknowledges the call. Resulting state comes from follow-up reads. [Deluge core exports](https://github.com/deluge-torrent/deluge/blob/deluge-2.2.0/deluge/core/core.py#L655-L720)

After submission, refresh the unfiltered compact queue snapshot and use the returned row for the queue and open inspector. Refresh the inspector’s overview for the remaining metrics. On an acknowledged command, allow one additional bounded read if the first still reports the previous state. Display the last result Deluge reported, including Queued or unchanged. If the ID is absent from a successful unfiltered read, remove the row and let the inspector show that the torrent went away. Keep background queue polling paused inside Details. The action’s explicit follow-up read is allowed there.

For a rejected call, retain the last state, show a brief reason when available, and require a fresh read before enabling another action for that ID. Treat a timeout, lost connection, or unreadable reply after dispatch as **Outcome unconfirmed**. Keep the state and offer **Refresh** until the same connection returns a successful read. After refresh, show Deluge’s current state and make the appropriate action available again. When refresh fails, leave the feedback visible on both surfaces. Failed or stale reads cannot re-enable the command.

## Alternatives

- A swipe action saves space and hides an everyday queue control. A visible button gives the row and its action distinct accessibility targets.
- An optimistic update responds quickly and can show a transfer as active while Deluge still reports Queued or Paused. Showing progress until Deluge responds preserves filter accuracy.
- Separate queue and Details command owners could submit twice during navigation. Both surfaces share one action state.

## Limits and safeguards

The connection gate serializes requests. Each action adds one keyed preflight and at most two compact snapshots, regardless of queue size. The action uses the saved endpoint, existing authentication and certificate checks, and one validated torrent ID. Another Deluge client can change the same torrent between reads. Report the latest confirmed state and leave any new command to the user.

## Verification

Use an isolated Deluge 2.2.0 Docker instance with an incomplete download and a seed. Exercise pause and resume from the queue and Details on both torrents. Check the RPC method and selected ID, detail state, and that the other torrent is unchanged. Verify a torrent leaves or enters the Paused filter only when Deluge reports the corresponding change. Inject a rejection and a lost reply, then verify retained state, one command, and a refresh before retry. Verify shared pending state during navigation, identity after a connection change, and controls at accessibility text sizes.
