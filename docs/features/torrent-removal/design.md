# Remove a Torrent

Add **Remove Torrent** to the selected torrent’s Details screen in both [inspector layouts](../torrent-inspector/design.md). This is the third increment of [Operational Torrent Management](../../themes/operational-torrent-management.md).

## Confirmation and placement

Place Remove Torrent alongside transfer controls below the summary. Use a 44-point minimum target and stack the controls as text grows. The queue keeps its transfer controls and row navigation.

Show a native confirmation that names the torrent and offers **Remove Torrent, Keep Data**, **Remove Torrent and Delete Data**, and **Cancel**. Explain that the Delete Data choice permanently deletes the torrent’s downloaded files on the Deluge server. Only an explicit removal choice submits a command. Cancel and dismissal send no request. Capture the torrent ID and active saved-connection revision when confirmation opens. Close the confirmation on a profile change and reject a stale choice. Prevent other actions while removal is in progress.

## Request and recovery

Reuse the saved authenticated client, connection gate and shared action owner from [pause and resume](../torrent-transfer-controls/design.md). Under the gate, read the selected ID’s `hash` and require an exact identity match before sending one `core.remove_torrent` call with `[id, remove_data]`. Send `false` for Keep Data and `true` for Delete Data. Deluge returns a Boolean for removing the session entry and hands file deletion to libtorrent when requested. [Core method](https://github.com/deluge-torrent/deluge/blob/deluge-2.2.0/deluge/core/core.py#L564-L579) · [Torrent manager](https://github.com/deluge-torrent/deluge/blob/deluge-2.2.0/deluge/core/torrentmanager.py#L703-L770)

A confirmed `true` result triggers a fresh compact, unfiltered queue snapshot. Trust this read for current membership even if another client re-added the same torrent. If present, update Details with the returned row, show that Deluge still lists the torrent, and allow a new confirmation. If absent, return to the queue with that snapshot and preserve the active queue filter. A false result or a definite refusal shows a brief reason. A lost reply, ambiguous daemon error, or malformed response leaves **Removal unconfirmed**. An unsent command or failed follow-up also offers **Refresh**. Keep another removal unavailable until a successful same-profile, unfiltered read examines the selected ID. [Deluge Web update](https://github.com/deluge-torrent/deluge/blob/deluge-2.2.0/deluge/ui/web/json_api.py#L489-L565)

Refresh only reads. If the selected ID is present, keep Details open and require a new confirmation for another attempt. If absent, update the queue and leave Details when that torrent is still selected. For a confirmed Delete Data command, show **Torrent removed. Deluge was asked to delete its files.** For an unconfirmed Delete Data command, show **Torrent is no longer in Deluge. File deletion is unconfirmed.** Membership establishes whether Deluge still lists the torrent. Disk deletion runs asynchronously. A failed or stale read preserves the last confirmed state and feedback.

## Alternatives and limits

- A quick queue action saves a tap and risks removing the wrong row. Details shows the full name, identity, status, and storage information in context.
- A default delete action would hide the consequences of removal. Present both choices with explicit labels and a separate Cancel.
- A blind retry after a lost reply can run against a changed session. Use a read from the original saved connection before any new confirmation.
- A single ID and one command per confirmation bound the operation. Reuse existing HTTPS trust checks and compact queue reads. Discard late results after a connection change. Deluge owns all server-side file operations.

## Verification

Use distinct disposable torrents and payload files for Keep Data and Delete Data on the isolated Deluge 2.2.0 server. Verify Cancel sends no RPC, each choice sends the correct Boolean for the exact ID, both leave the queue, Keep Data preserves bytes, and Delete Data removes only the selected payload. Inject rejection, a dropped reply with the ID both present and absent, and a true reply followed by a re-added ID. Verify one command, no replay, failed or stale refresh remains pending, successful refresh resolves membership, and unconfirmed deletion remains visible on return to the queue. Verify keyboard and VoiceOver labels and accessibility text sizes in the simulator.
