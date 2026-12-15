# Floodlight Design Reference

Use this reference for new feature designs and SwiftUI screens. The approved treatment pairs quiet, cool surfaces with compact lists, a navy transfer summary, and lime primary actions.

![Approved Floodlight design showing the Shore Beam app icon and the torrent list in light and dark appearances](docs/floodlight-visual-reference.png)

## Brand and header

- Use [Shore Beam](assets/branding/shore-beam.svg) for the in-app mark. The lime drop and right-facing beam sit above a blue tower joined to the shoreline. Keep that connection visible at small sizes.
- Use the [1024 × 1024 app icon](assets/branding/app-icon.png) for the default iOS icon. The full square has an opaque navy background and the same Shore Beam artwork.
- Put the mark and **Floodlight** at the leading edge of the header. Put the active server name and a connection indicator at the trailing edge. The reference uses a 24 pt badge with 7 pt corners, a 19 pt mark, and an 8 pt gap to the wordmark.
- Match the header to the body background in each appearance. In dark mode, use the lighter navy badge and its 1 pt inset edge to define the mark.

## Color

| Use | Light | Dark |
| --- | --- | --- |
| Body and header | `#F7F8FA` | `#141921` |
| Cards, rows, and bottom tabs | `#FFFFFF` | `#1C232E` |
| Primary text | `#152333` | `#EEF3FA` |
| Secondary text | `#576779` | `#AEBACD` |
| Borders and dividers | `#DDE4EC` | `#323D4D` |
| Selected filters, secondary controls, and empty progress tracks | `#E9EFF5` | `#2A3646` |
| Transfer summary | `#162940` | `#222F43` |
| Transfer figures / labels | `#FFFFFF` / `#BACAE0` | `#F6F8FC` / `#BDCCE0` |
| Logo badge | `#162940` | `#314860` with `#5C748F` inset edge |
| Primary action fill / text | `#DCEA9B` / `#21190E` | `#DCEA9B` / `#21190E` |
| Active downloads, progress, and selected tab | `#235677` | `#9AD2F0` |
| Seeding and connected | `#257054` | `#89D8AD` |
| Paused | `#85580E` | `#FFCF8C` |

The mark uses lime `#DCEA9B` and water blue `#8BC9EB` in both appearances. Pair status colors with text or an accessible label. Use lime for the main action in a view, such as **Add** or **Test connection**.

## Type and spacing

Use iOS system type with Dynamic Type. At the default size, the reference uses a 28 pt bold screen title, 21 pt bold transfer figures, 14 pt semibold torrent names, and 12–13 pt secondary text. Use tabular figures for rates and percentages so changing values stay aligned.

Keep about 16–17 pt at the sides and use thin row dividers. Compact and Roomy queue spacing use about 10 pt and 14 pt of vertical row padding. Use a thin, approximately 4 pt progress track. Keep interactive targets at least 44 pt high. Allow long torrent names, larger text, and filters to wrap, and respect the system safe areas.

## Navigation and screens

- **Torrents** opens to the queue. Place **Add** beside the title, with a count and the two-column download/upload summary above the filters. Show **All**, **Downloading**, **Seeding**, and **Paused**. Rows lead with the torrent name and state, with progress and relevant speed, ETA, or completion details close by. Open a row for details, files, and trackers.
- **Server** holds Deluge connections, protocol and address, connection testing, and certificate trust. Label HTTP as unencrypted. In the self-signed certificate prompt, show the server and a copyable fingerprint with **Trust certificate** and **Cancel**.
- **Settings** uses a gear tab and holds app preferences. Offer **System**, **Light**, and **Dark** appearances, and **Compact** or **Roomy** queue spacing.

Use native controls where they fit. Review new screens in both appearances, with larger text and representative loading, empty, and error states.
