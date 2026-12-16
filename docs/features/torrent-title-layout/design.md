# Torrent Title Layout

First increment of the [Torrent Title Display theme](../../themes/torrent-title-display.md). Keep long names from pushing transfer controls and sections down the inspector.

## Queue and Details

Show up to two rendered lines with a trailing ellipsis. Keep the existing fonts and Dynamic Type behavior. The title remains a heading in Details, and the queue keeps its row navigation and separate transfer action. Apply the same title to the tabbed and scrolling inspector, including when the torrent is no longer available. Measure fit at the width and text size used by the actual heading. Reserve the full heading width by putting any disclosure below the title.

When the inspector heading is clipped, show **Full name** below it. Keep the action at least 44 pt high. At any title length, an **Original name** action in **More → Metadata** also opens the sheet. Queue rows open Details as usual.

## Full name sheet

Show the exact name Deluge supplied in selectable text. Wrap long words and filenames at the available width and keep the name vertically scrollable, with **Copy name** and **Done** reachable even at accessibility text sizes. Copy the original string verbatim. Derive the title and sheet from the inspector's current server name, falling back to the last known name when a read fails or the torrent is removed. The removed-torrent view always offers Full name since it has no Metadata section. Close the sheet if the inspector closes or its connection changes.

## Acceptance

Check short names, wrapped and unbroken names, names with explicit newlines, and non-Latin or emoji names. Check both inspector layouts, narrow widths, light and dark appearances, and large text. Verify that disclosure appears when the heading clips, the short-name route remains available in Metadata, and the complete original can be read and copied with VoiceOver. The queue continues to open the correct torrent and its transfer control remains independently usable.

## Alternatives considered

Expanding inline would move the inspector controls back down the screen. Sideways scrolling makes the end of a title hard to discover. A character limit would cut a different amount of relevant text at different sizes. The two-line cap and sheet keep layout stable while making the full string reachable.

## Risks and mitigations

Typography and width changes can make a previously fitting name overflow. Use the layout's current measurement for disclosure and keep Original name available independently in Metadata. Use the known server name when a detail read fails and close the sheet when its connection changes to avoid showing a name from another server.
