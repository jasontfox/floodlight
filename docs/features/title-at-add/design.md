# Titles When Adding Torrents

Use the selected [Compare both names treatment](option-c.png). Match the main view’s cool background and bordered sections. Keep lime for Add Torrent and use visible secondary buttons for title actions.

## Add Torrent

Show Source, Display title, and Download location in separate sections. Put **File** and **URL** side by side with document and link icons when space permits. Automatically preview a converted name from the torrent file’s embedded name or a magnet’s optional display name. Show the converted and original choices together, with **Use converted** selected by default. Put the converted name in an editable field and keep **Use original** available. Show progress while preparing the preview. Add Torrent stays available while conversion runs whenever the current source and folder are valid. Cancel or discard a preview and its edits when the source changes or the sheet closes. [Torrent metainfo](https://www.bittorrent.org/beps/bep_0003.html) · [Magnet metadata](https://www.bittorrent.org/beps/bep_0009.html)

For an HTTP(S) URL, unnamed magnet, or file without a readable name, show the title choice and say the name will appear after Deluge reads the metadata. Let Deluge fetch links through the existing Add flow. The model receives the name alone. Retain the original if there is no useful suggestion.

After Deluge confirms a new torrent, save the selected friendly title locally using the confirmed torrent ID and exact server name. Save an edited title as entered, trimming surrounding whitespace. When the title is unedited, reuse the preview if the names match or convert the confirmed name if they differ or no preview was ready. When metadata is pending, wait for Deluge to report a positive file count and a name through the current connection’s queue refreshes. Let that first ready name replace a provisional display name before applying rename protection. Keep pending title work in memory for that active connection. **Use original** and a blank edited title clear a previously saved display title for that exact torrent and name if present. Keep Deluge’s original name and add options intact. A title save failure reports separate feedback after the torrent is added.

## Full Name

Use one bordered card at every stage. Start with the original name and **Suggest title**. When a suggestion is ready, place it above the original with a divider and show **Use suggested title**. After saving, show **Copy name** and **Use original name** together when space permits and stack them at larger text sizes. Keep Done in the toolbar and give both names room to wrap and scroll.

## Alternatives and safeguards

Co-locating the names makes the converted and original choices easy to compare. The navy and separate-card alternatives emphasize presentation over comparison. Waiting until after every add would take away the pre-add choice for files and named magnets. Fetching URLs up front would add network work and duplicate Deluge’s handling.

Attach a title only after a confirmed add. Cancel pending work on connection changes, observed removal or rename. Ignore placeholder names while metadata is pending. Keep a manually approved title if it was saved while automatic conversion was underway. Duplicate and unconfirmed adds create no title work. Test file, magnet and URL paths, both name choices, unavailable conversion, delayed metadata, scope changes, and the saved and unsaved Full Name states.
