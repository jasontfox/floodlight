# Add Torrents

Add a single **Add Torrent** action to the Torrents queue, including an empty queue. Enable it for a saved server. Use a native sheet with two choices: **Choose .torrent File** from Files or **URL or magnet link**. Show the selected filename or the editable link, and submit only when the user taps **Add Torrent**. Show **Download Location** as the only add option. Deluge supplies its normal queueing and pause behavior. Preserve the existing queue and inspector layout. [Floodlight design](../../../DESIGN.md)

## Inputs and Deluge

- Import one case-insensitive `.torrent` filename from Files with a scoped read of up to 8 MiB. Stop accessing the file once its bytes are read. Report empty, oversized, or inaccessible files and allow another selection. Deluge validates the metainfo. Send the basename and base64 bytes to `core.add_torrent_file` with the chosen location options. [Deluge file method](https://github.com/deluge-torrent/deluge/blob/deluge-2.2.0/deluge/core/core.py#L454-L479)
- Accept absolute HTTP(S) URLs with a host and no embedded user credentials. Preserve the URL and its query after trimming surrounding whitespace. Send it to `core.add_torrent_url` so Deluge fetches the file on its own network. Say beside the input that Deluge fetches the file and may log the full URL. Accept `magnet:?` links with a Deluge-compatible BitTorrent info hash and send them to `core.add_torrent_magnet`. Use the same location options for both. Limit links to 8 KiB. Keep file bytes and URL contents out of app logs and persistence. [Deluge URL and magnet methods](https://github.com/deluge-torrent/deluge/blob/deluge-2.2.0/deluge/core/core.py#L512-L562) · [Magnet parsing](https://github.com/deluge-torrent/deluge/blob/deluge-2.2.0/deluge/common.py#L801-L864)

## Download location

Start with **Server Default** and display Deluge’s current location when available via `core.get_config_value("download_location")`. Let the user enter an absolute server directory or pick a suggested subfolder through **Browse Folders**. Ask Deluge for children of the current path via `core.get_completion_paths` with a trailing separator and hidden folders off. Tap a suggestion to set the location and browse again to go deeper. Path editing can move up or choose a different root. Use the same path-style validation as Move Download Location so an override stays absolute on that server. A failed default lookup leaves Server Default usable and offers a retry for custom locations. An unsupported or failed browse leaves the path field usable. Pass only `download_location` for a custom path and empty options for Server Default. [Deluge config and folder methods](https://github.com/deluge-torrent/deluge/blob/deluge-2.2.0/deluge/core/core.py) · [Folder results](https://github.com/deluge-torrent/deluge/blob/deluge-2.2.0/deluge/path_chooser_common.py)

## Result and recovery

Use the authenticated client and its existing serialized command gate. Capture the saved endpoint and profile revision when the sheet opens. Dismiss the sheet on a profile change and discard stale results. Cancel or dismiss before submission without a server mutation. While the request is in progress, show progress and prevent repeated submission or dismissal. Retry only a busy gate before dispatch.

A valid returned torrent ID confirms the add. Refresh the unfiltered queue and close the sheet. If a successful snapshot shows the result and its state is hidden by the current filter, select **All**. If that read fails or the row is not yet present, show **Torrent added. Refreshing the queue** and resume normal polling without repeating the add. A Deluge duplicate or known rejection shows concise feedback and retains the input. Give unknown post-dispatch failures **Add outcome unconfirmed** and offer a read-only **Check Queue**. After a successful same-profile read, show the queue in **All** with feedback to check whether the torrent appeared. Leave the outcome unconfirmed when no returned ID can identify the torrent. Require a new explicit Add submission.

## Alternatives and limits

Direct core methods reuse Floodlight’s authenticated JSON-RPC path and let Deluge return the added ID. Deluge Web’s staged upload and add flow needs temporary files and extra requests. Fetching links on iOS uses the phone’s network and complicates sources reachable from the server. Deluge can report a duplicate after applying tracker information to the existing torrent, so repeated requests stay under user control. [Deluge duplicate behavior](https://github.com/deluge-torrent/deluge/blob/deluge-2.2.0/deluge/core/torrentmanager.py#L447-L455)

## Verification

Exercise Files selection, URL paste, and magnet paste in the simulator against the isolated Deluge server with uniquely identifiable disposable torrents. Verify exact decoded bytes and arguments, default and chosen server locations, folder lookup recovery, queue appearance, cancellation, duplicate and invalid input, failed refresh after confirmation, and a lost reply with one dispatch. Cover accessibility text sizes and keep neighboring torrents unchanged.
