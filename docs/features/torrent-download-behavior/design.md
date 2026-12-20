# Download behavior and queue switches

Increment 3 of the [Options theme](../../themes/torrent-detail-options.md) ships as 0.15.0. Follow the [approved cards](../torrent-detail-options/options.png). Extend the [existing scoped draft](../torrent-limits/design.md) to three switches. Keep Seeding read-only.

| Card and row | Canonical Boolean read and write key | Interpretation |
| --- | --- | --- |
| Download behavior · Sequential download | `sequential_download` | Request pieces in order. |
| Download behavior · Prioritize first and last pieces | `prioritize_first_last_pieces` | Deluge adjusts edge piece priorities for selected files. Require a positive integer num_pieces. |
| Queue · Auto-managed | `auto_managed` | Show the configured queue preference. Changing it does not issue Pause or Resume. |

On isolated Deluge 2.2.0 both download flags worked together. A mixed core.set_torrent_options call preserved the other torrent, manual pause, omitted settings and file priorities. Deluge accepts the aliases prioritize_first_last and is_auto_managed without applying their writes. Preserve existing alias display when a canonical Boolean is missing or invalid, but make that row read-only. Do not coerce numbers, text, or missing values to false. No new requests on opening Options.

A switch shows the latest confirmed or staged value. Flipping it stages the Boolean, flipping back removes that edit. Mark Unsaved, expose native switch state and meaningful VoiceOver labels, and use targets at least 44 points tall with wrapping labels and stacked layouts at accessibility sizes. Use the same conflict controls and sticky actions as limits, including after switching sections or changing layout. Use On and Off in comparisons. Generalize shared feedback and departure prompts to cover all options. Keep numeric validation and limit sheets unchanged.

Reuse the same endpoint, revision, torrent hash and command gate. Read the canonical edited keys and hash before dispatch. Also request num_pieces when editing first/last priority because Deluge ignores that setter without metadata. Require positive pieces on opening the switch and at preflight. When missing, invalid or zero, keep the value visible with a metadata explanation and no switch. If metadata disappears during editing, block the entire save without a write, retain edits and require a valid refresh or discard. Recovery must recheck the dependency. Apply the metadata check only to first/last priority. Leave all other supported rows editable when no dependent edit is pending. Reserve the draft-wide capability message for an unavailable setter. Reevaluate the single row after every successful Overview refresh. Do not write num_pieces.

Submit one mixed patch with only changed canonical keys to the selected ID. Encode true and false as JSON Booleans. Preserve per-field readback, partial recovery, explicit rejection and no replay after lost replies. A conflict on one key blocks the entire patch until reviewed. Keep the previous navigation and scope rules.

Verify the table and malformed/alias states, metadata loss and recovery, mixed requests, false values, conflicts, partial and uncertain results with deterministic tests. On simulators check both layouts, appearances, accessibility sizes, toggle-back, navigation and a mixed limit save. Repeat the disposable isolation check and follow the [release procedure](../ci-main-trunk/operations.md).
