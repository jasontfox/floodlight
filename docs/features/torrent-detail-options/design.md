# Torrent Details navigation and Options cards

Increment 1 of the [approved theme](../../themes/torrent-detail-options.md) brings settings within one tap of the summary. It ships as 0.13.0. Editing follows in later releases. No server writes, new requests for option values, changes to the summary, or changes to storage actions.

## Navigation and reads

Keep Overview initially selected. Both the fitting tab strip and continuous disclosure layout use Overview, Files, Peers, Options, More. Retain selection across size changes, existing scroll behavior and stable section identifiers. More lists Metadata, Storage, Trackers, Pieces, Additional Fields, with one child expanded at a time. Trackers replaces the old Options disclosure in place. Keep the existing tracker content, tier ordering, current indicator, failure, retry, and empty states.

Request the tracker list on opening that disclosure, returning to More with Trackers expanded and explicitly refreshing that selection. Keep existing request serialization, connection and removal guards. Do not fetch tracker lists on an ordinary Overview load or by opening More with no selection. Options reads the existing Overview snapshot and uses its loading, error and retry state. Opening Options needs no separate read. Manual refresh there reloads Overview once. Keep the existing refresh behavior of all other sections.

## Read-only presentation

Follow the [approved mock-up](options.png) for group order, section captions, rounded surfaces and dividers. In this increment render every value as plain selectable text without chevrons, switches, sheets or save bar. Use existing localized labels, units, alias resolution, missing-value handling and formatting. Show independent ratio fields even when inactive. Use these groups in order, preserving each of the twelve option fields exactly once.

| Group | Fields in display order |
| --- | --- |
| Speed limits | Download speed limit, Upload speed limit |
| Connections | Connection limit, Upload slot limit |
| Download behavior | Sequential download, Prioritize first and last pieces |
| Queue | Auto-managed |
| Seeding | Stop at ratio, Stop ratio threshold, Remove at ratio, Super seeding, Seed mode |

Use existing palette and system type. Expose captions as accessibility headings, keep each label associated with its value, and allow wrapping or stacked values with large type. Preserve access to all content in either appearance, including narrow layouts. No editable affordance until that field can be saved.

## Acceptance

Simulator checks cover both layouts, order and reachability, switching away and back, tracker read triggers, retry, empty and populated responses, and Overview refresh with Options selected. Check all twelve fields, missing and unlimited values, light and dark appearances, and accessibility type. Verify existing transfer, storage, metadata and additional-field flows remain intact. Ship through the [protected release process](../ci-main-trunk/operations.md) and verify internal TestFlight availability before increment 2.
