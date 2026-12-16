# Friendly Torrent Titles

Use the [evaluated cleanup and on-device rewrite](../../themes/torrent-title-evaluation.md) in the [Torrent Title Display theme](../../themes/torrent-title-display.md). The user chose to keep the model rewrite for formatting after deterministic cleanup.

## Suggest, preview, and save

Keep the original Deluge name in the full-name sheet. For a live torrent, **Suggest title** cleans filename separators and recognized release tags, keeping title words, years, episode labels, editions, and versions. If Apple’s on-device model is ready, try one rewrite of the cleaned text. Accept a single-line rewrite only when splitting on whitespace and display brackets yields the same ordered tokens, with identity punctuation and case preserved. Require balanced parentheses and brackets. Preview the cleaned title if the model declines, changes content, or is unavailable. When neither step can improve the name, keep the original and show that no suggestion was found.

Show the preview in the sheet and save it only on **Use title**. While working, keep the original, **Copy name**, and **Done** available. Show any saved friendly title in the sheet. **Use original name** clears it locally. The queue and Details reuse approved titles with the two-line cap. **Full name** stays visible when a friendly title is applied. Sorting, copy, destructive prompts, and Deluge updates use the original server data. Removed torrents keep the original name readable.

## Local storage and connection changes

Keep a versioned file in Application Support, exclude it from backup, and write changes atomically. Key saved titles by the canonical server endpoint digest, torrent ID, and exact original name digest. Read them from memory during rendering. A store read failure uses the Deluge title. A write failure preserves the prior display and shows an error. Forgetting a server clears its saved titles.

Capture the connection revision, ID, and original name when starting a suggestion. Cancel or discard work when the sheet closes, the server changes, or the app observes a rename or removal. Before applying a preview, read the same torrent’s ID and name from Deluge and match both to the captured values. If the read fails, show the error and preserve the preview. Each retry of Use title runs a fresh verification before any local write. A confirmed rename or removal discards the preview. The model receives only bounded, quoted cleaned text from the name. Rendering, refresh and app launch do not invoke it.

## Alternatives and checks

Free-form generation removed meaningful title words on the test iPhone. The hybrid keeps the parser’s safe output available for approval and lets the model improve presentation. Automatic generation would add work to the queue and remove the preview decision. A local file supports simple lookup and reuse without requiring a database.

Exercise both title routes, refusal and availability, preview and approval, rename and removal while generating or saving, server switching, forget, storage failure, and app relaunch without inference. Test the native UI on the simulator with a substitute generator and verify the real path on the paired iPhone.
