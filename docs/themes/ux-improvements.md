# Torrent Details and Server UX

Make Torrent Details easier to scan and act on, and make the Server pane useful when the connection is already configured. Start with the [Floodlight design reference](../../DESIGN.md) and the current screens. Use the existing navy summary, cool surfaces, lime primary actions, and system typography as the starting point for every option.

## Design and approval

The [visual options](../features/torrent-details-server-ux/visual-options.md) cover all three tracks. The revised 1A summary is [ready for visual approval](../features/torrent-details-server-ux/visual-options.md#revised-1a--transfer-summary). The Torrent Details build depends on that approval.

- **Track 2 approved**. Use 2A’s fixed top-trailing position with 2B’s cool filled circle pencil.
- **Track 3 approved**. Use 3A Profile Card as shown.

Run tracks 1–3 in parallel. Each track produces **at least three distinct visual options** using the same sample data and screen widths so Jason can compare them. Show each option in light and dark mode and show its layout at a narrow width and an accessibility Dynamic Type size. Call out the tradeoff in each option. Use synthetic torrent and server data.

Review tracks 1 and 2 together in the full Torrent Details header before asking for a decision. Show how the title, summary, and actions fit when combined, especially with a long title. Jason can choose each treatment separately or ask for a combination. Record approval for the two Torrent Details treatments and the Server treatment before starting the corresponding build. Revise and return for approval when a requested combination changes the layout materially.

## 1. Torrent Details summary and actions

- Place download speed, upload speed, and ETA beside the downloaded amount and percentage, right-aligned as a group. Replace the visible Download, Upload, and ETA labels with icons. Keep the values, units, and VoiceOver labels. Explore different arrangements within the same hierarchy and show how the group reflows when width is limited. Use tabular figures and distinguish zero speed from an unavailable rate or ETA.
- Move the contextual **Pause** or **Resume** action and **Remove** into the navy summary island. Compare placements and visual emphasis, including how the destructive action is distinguished from transfer controls. Show downloading and paused states and how the controls look while a command is pending.
- Remove the routine **OK** line from the island. Specify where actionable failures and unconfirmed command outcomes stay visible. Keep the existing removal confirmation choices and the existing availability and pending rules.

## 2. Torrent Details title and pencil

- Replace the **Full name** link with a small pencil button trailing the title. Compare three treatments for its placement or container and show both short and long titles. Each option should state when the pencil is offered and where it leads in the existing Full Name sheet. If visibility is conditional, determine it before reserving space for the button so the layout stays stable.
- Keep the existing two-rendered-line title cap and tail ellipsis in both inspector layouts. Calculate title fit using the actual width left after reserving the pencil target and its gap. The glyph can be small within a target of at least 44 × 44 pt. Give the button a VoiceOver label that describes the name action.
- Cover an original name, a saved friendly title, and a long unbroken token. Preserve access to the verbatim name, editing the local display title, and copying the original through the existing sheet and Metadata entry point.

## 3. Server pane display and editing

- Compare three read-only treatments for a configured server. Show how each presents the server name, address, connection state, and **Edit** action. Keep password entry in the form. Show an unconfigured pane with a simple **Add Server** button and distinguish a genuine empty state from a saved connection the app cannot read.
- Show the existing form in edit mode, including the proposed friendly-name field. Give **Forget Server** a prominent palette-compatible red treatment and a trash icon. Keep its destructive role clear in both appearances. Preserve the connection test, HTTP warning, and certificate trust flows in the designs. Specify how a name-only edit behaves when the server is offline.
- Include the shared header in the comparison. Show the friendly server name, with the host as the fallback for unnamed connections. Remove the visible **Connected** text from the title bar. Keep connection state available through the indicator’s accessibility text and show connection problems in the Server pane.

## 4. Build the approved Torrent Details changes

Depends on approval of tracks 1 and 2. Implement the two treatments together so the title measurement and summary layout can be checked as one header. Reuse the current transfer and removal controls and the existing Full Name sheet. Verify both inspector layouts with long and short names, standard and accessibility text sizes, and light and dark appearances. Exercise pause, resume, and remove with cancel, pending, and error cases. Verify that the full original name is still viewable and copyable.

## 5. Build the approved Server changes

Depends on approval of track 3. Add the configured read-only state, **Add Server** entry point, and the approved editing and destructive controls. Save an optional friendly name with the connection and use it in the shared header. Existing saved connections must load with the host fallback. Treat the friendly name as display metadata and use the canonical endpoint to identify the server for the queue and saved torrent titles. Verify add, edit, cancel, relaunch, forget, and a name-only edit. Exercise connection test and trust states, and verify the header with a long name and larger text.

Use the repository’s [feature and branch workflow](../../CONTRIBUTING.md) for the two build increments once authorized. Coordinate any shared palette tokens before integration.
