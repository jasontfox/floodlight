# Move Downloads and Force Recheck

Add **Move Download Location** and **Force Recheck** under **More → Storage** in Torrent Details. The actions use the same section in both [inspector layouts](../torrent-inspector/design.md). This is the final increment of [Operational Torrent Management](../../themes/operational-torrent-management.md).

## Controls

- Show the current server download location beside the Move action. Open a small native sheet with the torrent name, current location, and an absolute destination path field. Confirm the selected torrent and destination before sending. Use a concise warning to choose a folder without conflicting files. Deluge can keep an existing destination file and remove the source copy. [Deluge storage implementation](https://github.com/deluge-torrent/deluge/blob/deluge-2.2.0/deluge/core/torrent.py#L1278-L1311) · [libtorrent move flags](https://libtorrent.org/reference-Torrent_Handle.html#move-storage)
- Confirm Force Recheck with the torrent name and explain that Deluge verifies existing pieces and may interrupt transfers. Cancel and dismissal leave the server untouched. Both actions use visible, labeled 44-point targets that wrap at larger text sizes. Show status and a read-only **Refresh** beside the actions.
- Capture the selected ID and saved connection at confirmation. Clear open confirmation and action feedback when the connection changes. Offer new commands when metadata and selected identity are available and Deluge reports a known state outside Checking and Moving. Move additionally requires the current location and a different absolute destination.

## Deluge requests

Reuse the command gate, authenticated session, and shared action owner. Preflight the exact ID with a keyed status read. Capture the reported download path and transfer state. Recheck scope and eligibility under the gate just before sending one call. Use `core.move_storage([[id], destination])` or `core.force_recheck([[id]])` in JSON-RPC parameter notation. Both methods acknowledge with `null`. The daemon handles server paths and asynchronous work. [Deluge core operations](https://github.com/deluge-torrent/deluge/blob/deluge-2.2.0/deluge/core/core.py#L678-L683) · [Recheck export](https://github.com/deluge-torrent/deluge/blob/deluge-2.2.0/deluge/core/core.py#L874-L878)

Require the destination to match the server’s currently reported absolute path style. A POSIX location accepts absolute POSIX destinations. A Windows drive or UNC location accepts absolute drive or UNC destinations. If the reported path does not identify a style, leave Move unavailable. Recheck the style against the preflight status so paths cannot be interpreted as relative on the daemon. Disallow empty paths, control characters, and dot segments. Send the valid entered path unchanged. Account for repeated and trailing separators of the same path style when checking the result. Preserve the displayed server path.

## Confirmation from Deluge

Read only the selected torrent’s keyed status while waiting, with an immediate read followed by one-second intervals and a 12-second deadline. Keep the last confirmed values if a read fails. Reuse the existing connection and discard every stale result. Keep both queue and detail actions from issuing another mutation during active follow-up. Send additional commands only from a new explicit confirmation.

- **Move:** Show Moving when Deluge reports it. Confirm the new location when Deluge reports the destination and has left Moving. Keep the last reported location while waiting. Show Deluge’s error when it reports a new move failure. Some preflight failures on the server are logged without setting a distinct failure state, so an unchanged path remains unconfirmed. [Move completion and failure](https://github.com/deluge-torrent/deluge/blob/deluge-2.2.0/deluge/core/torrentmanager.py#L1403-L1439)
- **Recheck:** Show Checking when reported, with Deluge’s progress when available. A subsequent Paused, Queued, Downloading, or Seeding state after Checking confirms completion. A new error after Checking reports failure. Treat other states as unresolved. Display the reported transfer state and progress, which may show missing or corrupt pieces. If Checking passes between reads, keep **Recheck outcome unconfirmed**. A `null` acknowledgement or an unchanged state supplies no completion evidence. [Recheck implementation](https://github.com/deluge-torrent/deluge/blob/deluge-2.2.0/deluge/core/torrent.py#L1410-L1425) · [Checking completion](https://github.com/deluge-torrent/deluge/blob/deluge-2.2.0/deluge/core/torrentmanager.py#L1328-L1340)

A rejected or unsent command shows a reason. A missing reply, transport interruption during follow-up, or expired observation window leaves the result visibly unconfirmed. Refresh reads from the original saved connection. Keep any unresolved result visible after a successful read that cannot settle it. A new confirmation is available after a fresh read shows the torrent is idle for these operations. A missing torrent uses the existing removed state after session membership is verified. Queue polling resumes when its screen returns.

## Alternatives and limits

A server file browser adds permission and filesystem handling to a path choice. Use the entered path and Deluge’s permissions. Acknowledgement alone could report success while a move failed or recheck never started. Use observed states instead. Event subscriptions could capture shorter transitions, but add session lifecycle management for an uncommon gap. Bounded reads preserve responsiveness and display uncertainty where evidence is missing.

## Verification

Use disposable files on the isolated Deluge 2.2.0 server. Verify exact IDs and destination arguments, working and invalid or unwritable paths, real file movement, and untouched neighboring data. Recheck an intact and a modified payload, compare reported and raw state, and exercise fast transitions with recorded responses. Inject post-submission disconnect and refresh failure. Verify accurate status, scope change, single dispatch, no controls in the queue, and both Details layouts at accessibility sizes.
