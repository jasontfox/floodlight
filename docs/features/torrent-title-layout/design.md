# Torrent Title Layout

First increment of the [Torrent Title Display theme](../../themes/torrent-title-display.md). Keep long names from pushing transfer controls and sections down the inspector.

## Queue and Details

Show up to two rendered lines with a trailing ellipsis. Keep the existing fonts and Dynamic Type behavior. The title remains a heading in Details, and the queue keeps its row navigation and separate transfer action. Apply the same title to the tabbed and scrolling inspector, including when the torrent is no longer available. Measure fit at the width and text size used by the actual heading. Reserve the full heading width by putting any disclosure below the title.

When the inspector heading is clipped, show **Full name** below it. Keep the action at least 44 pt high. At any title length, an **Original name** action in **More → Metadata** also opens the sheet. Queue rows open Details as usual.

## Full name sheet

Show the exact name Deluge supplied in selectable text. Keep the name vertically scrollable, with **Copy name** and **Done** reachable even at accessibility text sizes. Copy the original string verbatim. Derive the title and sheet from the inspector's current server name, with the last known name still available in the removed-torrent view. Close the sheet if the inspector closes or its connection changes.

## Acceptance

Check short names, wrapped and unbroken names, names with explicit newlines, and non-Latin or emoji names. Check both inspector layouts, narrow widths, light and dark appearances, and large text. Verify that disclosure appears when the heading clips, the short-name route remains available in Metadata, and the complete original can be read and copied with VoiceOver. The queue continues to open the correct torrent and its transfer control remains independently usable.
