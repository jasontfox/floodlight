# Torrent Details and Server visual options

The revised 1A summary is ready for review. The fixed top-trailing circle pencil and 3A Profile Card are approved. These options use the current palette, wordmark and typography with synthetic data. The [interactive preview](visual-options.html) switches appearance, width, text size and sample states. **Compose Torrent Details** pairs any summary and pencil so you can review them together with a long title. The browser layouts illustrate the design. SwiftUI line breaks and VoiceOver behavior are post-approval checks. [All options in dark mode with large text](mockups/dark-narrow-accessibility.png) · [Floodlight design reference](../../../DESIGN.md) · [Theme plan](../../themes/ux-improvements.md)

## 1. Torrent Details summary and actions

![Three navy transfer islands showing a compact action footer, vertical metrics, and actions near state.](mockups/summary.png)

| Option | Treatment | Tradeoff |
| --- | --- | --- |
| **1A Compact footer** | The downloaded amount and percentage share a single line. Three icon metrics align together on the right. Pause or Resume and Remove are matching buttons side by side at standard text. | At larger text sizes or narrow widths, the metrics move below the amount as a single row. The buttons stack full width at accessibility text sizes. |
| **1B Vertical figures** | A three-row metric group stays to the right of size. Pause or Resume gets a full-width button with Remove below it. | Clear reading order and easier wrapping in a taller island. |
| **1C Actions near the state** | Put Pause or Resume and Remove directly under the state, with size and the right-aligned figures below the progress bar. | Brings actions higher and separates the progress bar from its percentage. |

In each option, arrow-down, arrow-up, and clock symbols take the place of visible metric labels. Keep units and provide VoiceOver labels for the values. Show zero rates as zero, unavailable values as a dash with accessible text, and pending transfer controls in the same action area. Filter the routine **OK** message. Place actionable Deluge messages in the island and keep command errors and unconfirmed outcomes immediately below it. Use Deluge’s confirmed state for action availability, and keep the existing removal confirmation and refresh behavior.

## 2. Torrent Details title and pencil

![Three trailing pencil placements beside the same capped torrent title.](mockups/name.png)

| Option | Treatment | Tradeoff |
| --- | --- | --- |
| **2A Top-edge pencil** | Plain pencil anchored at the top trailing edge. | Stable target position. A short title leaves more whitespace before the button. |
| **2B Adjacent circle** | A cool filled circle hugs a short title and centers against a two-line title. | Stronger visual connection to the name. The button moves with the title. |
| **2C Last-line outline** | An outlined pencil sits beside the lower edge of the title. | Puts the disclosure near the ellipsis. The button moves down as a title wraps or grows. |

All three offer the pencil for short, long, and friendly titles and open the existing **Full Name** sheet. Keep the original name selectable and the local title workflow available under its existing eligibility rules. Keep **More → Metadata → Original name** as a second entry. Reserve a 44 × 44 pt target plus its gap before measuring the two-line title and apply a tail ellipsis at that width. At 390 pt and 320 pt, a full-width 8 pt gap leaves at most 306 pt and 236 pt per title line after 16 pt side insets. Preserve a descriptive VoiceOver label and expose the full title to VoiceOver.

### Revised 1A · Transfer summary

![Revised 1A and the approved circle pencil, shown at standard text and at 320 pt with accessibility text in light and dark appearances.](mockups/revised-1a.png)

The downloaded amount and completion percentage appear once as `6.40 GiB (65.3%)`. At accessibility text sizes, the amount stays on one line, with download, upload, and ETA in three right-aligned cells on the next row. A reading can wrap within its cell when space is tight. Pause or Resume and Remove share the same width, shape, filled style, and minimum 44 × 44 pt target. At standard text size, the buttons sit side by side when they fit. At accessibility text sizes, each fills its own row. Remove uses the destructive red palette. [Open the revised 1A preview](visual-options.html#review-1a)

## 3. Server pane and header

![Three read-only Server treatments with the same synthetic URL and friendly server name.](mockups/server.png)

| Option | Treatment | Tradeoff |
| --- | --- | --- |
| **3A Profile Card** | Name and status form one block. The endpoint and a full-width Edit button sit below. | More room for a long URL and a larger action at the cost of extra height. |
| **3B Settings Rows** | A light card uses labeled rows with Edit beside the name. | Familiar field scanning. The URL has less horizontal room for long hosts and paths. |
| **3C Navy Identity** | Use a navy block for the server name and endpoint. Put status and Edit in a separate footer. | Shares the Torrent Details visual language and puts Edit farther from the name. |

![The existing server form with an optional server name and a prominent red Forget Server action in edit mode.](mockups/server-edit.png)

Show **Add Server** in the empty state and a retry message when Keychain access fails. **Edit** reuses the existing endpoint and password form, adds an optional server name, and gives **Forget Server** a red treatment and trash icon. Keep the password field empty on entry. The read-only state shows the saved endpoint and status. The top bar shows the friendly name or the endpoint host with an accessible status indicator. Put visible connection problems in the Server pane and remove the visible **Connected** label from the top bar.

The proposed name-only edit saves locally, even offline, while retaining the saved endpoint, connection scope, certificate decision and current queue. A blank name falls back to the host, including for existing profiles. A failed name save keeps the previous display name and shows the failure in the form. Endpoint and password edits continue through **Save & Test**, including the HTTP and self-signed certificate confirmations. Cancel discards draft edits. The credential-retention hint applies while editing the same endpoint.

## Approval

**Pending** · Revised 1A Compact footer. Review it in the combined header before starting Torrent Details implementation.

**Approved** · Fixed top-trailing pencil using 2A’s position and 2B’s cool filled circle. 3A Profile Card as shown.
