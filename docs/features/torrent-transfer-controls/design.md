# Torrent Transfer Controls

Add per-torrent pause and resume in the queue and inspector. This is the second increment of [Operational Torrent Management](../../themes/operational-torrent-management.md). Keep the approved [adaptive inspector](../torrent-inspector/design.md) and existing queue filters.

## Controls

- Give each queue row a separate trailing action button with a 44-point target so opening Details and controlling a transfer are separate taps. Put the same action below the inspector transfer summary in both layouts. Label both for VoiceOver with the action and torrent name. Keep the action reachable with accessibility text sizes.
- Offer **Resume** for Paused and **Pause** for Downloading, Seeding, and Queued. Leave Checking, Moving, Error, and unrecognized states alone. Deluge can leave a resumed torrent queued or paused under its scheduling or ratio settings. Show the reported state and keep **Pause** as the stop-transfer action. [Deluge state mapping](https://github.com/deluge-torrent/deluge/blob/deluge-2.2.0/deluge/core/torrent.py#L687-L714) · [Deluge transfer behavior](https://github.com/deluge-torrent/deluge/blob/deluge-2.2.0/deluge/core/torrent.py#L1200-L1261)
- Share action state and feedback between the queue and Details, keyed by torrent ID and saved connection revision. Keep the last confirmed transfer state visible during the request. Show progress on the selected torrent and ignore duplicate taps. An action can finish after opening or leaving Details. Discard its result when the saved connection changes.

## Deluge request and follow-up

Send one JSON-RPC call to `core.pause_torrent` or `core.resume_torrent` with the selected torrent ID as a single string argument. Reuse the authenticated client and connection gate. If the gate is busy, wait briefly before sending, then report that the action was unsent if the gate stays occupied. Revalidate the connection and latest reported state before submission. Never replay a command after it may have been sent. A `null` result acknowledges the call. It does not describe the resulting state. [Deluge core exports](https://github.com/deluge-torrent/deluge/blob/deluge-2.2.0/deluge/core/core.py#L655-L720)

After submission, refresh the unfiltered compact queue snapshot and use the returned row for the queue and open inspector. Refresh the inspector’s overview for the remaining metrics. On an acknowledged command, allow one additional bounded read if the first still reports the previous state. Display the last result Deluge reported, including Queued or unchanged. If the ID is absent from a successful unfiltered read, remove the row and let the inspector show that the torrent went away. Keep background queue polling paused inside Details. The action’s explicit follow-up read is allowed there.

For a rejected call, retain the last state, show a brief reason when available, and require a fresh read before enabling another action for that ID. Treat a timeout, lost connection, or unreadable reply after dispatch as **Outcome unconfirmed**. Keep the state and offer **Refresh** until the same connection returns a successful read. After refresh, show Deluge’s current state and make the appropriate action available again. When refresh fails, leave the feedback visible on both surfaces. Failed or stale reads cannot re-enable the command.

## Verification

Use an isolated Deluge 2.2.0 Docker instance with an incomplete download and a seed. Exercise pause and resume from the queue and Details on both torrents. Check the RPC method and selected ID, queue filters, detail state, and that the other torrent is unchanged. Inject a rejection and a lost reply, then verify retained state, one command, and a refresh before retry. Verify shared pending state during navigation, identity after a connection change, and controls at accessibility text sizes.
