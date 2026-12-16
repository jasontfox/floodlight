# Friendly Title Polish Implementation

Ship the [reviewed design](design.md) in v0.10.1 build 12. Branch both worktrees from the reviewed plan tip, push the independent changes and merge them into `feature/friendly-title-polish` before final verification.

| Branch | Files |
| --- | --- |
| `feature/title-format-cleanup` | `Floodlight/Titles/TorrentTitleSuggestion.swift`, `FloodlightTests/TorrentTitleSuggestionTests.swift` |
| `feature/title-action-buttons` | `Floodlight/Inspector/TorrentNameSheet.swift`, `Floodlight.xcodeproj/project.pbxproj` |

## Cleanup and prompt

Keep the existing bounded cleanup → local model → exact-token validation workflow. Reuse the current suffix scanner. Recognize a single compound filename extension before space normalization, adding common media and book types (`m4v mov webm m2ts mp3 m4a flac wav epub cbz`). Expand the suffix vocabulary with AMZN, NF, DSNP, ATVP, HMAX, HULU, 4K/UHD, 480/576/720/1080/1440/2160/4320 with p or i, 8/10/12bit, HDR10/HDR10+, DV, AV1, H.264/H.265 with an optional separator, and audio AAC, AC3, EAC3, DD, DD+, DDP, DTS, DTS-HD MA, TrueHD, FLAC, and Atmos. Match 2.0, 5.1, 7.1, and height channels such as 5.1.2 as part of an audio tag, including both joined and space-separated tokens. Keep a bare decimal version.

Remove whole recognized suffixes case-insensitively, including a bracketed run of only recognized tags. Allow an attached ASCII release group after a technical tag only when a video or audio extension supplies media context. Keep unknown standalone suffixes, partial tag matches, and ambiguous compounds without media context. Reuse the existing protection for bracketed or double-hyphen copy/repack tags. Keep the same preview size, byte, cancellation and no-logging rules. Update the fixed instruction to format an item title with its supplied year, when present, with no file, source, resolution, or codec labels. Show a clean title/year example. Model output still needs the same ordered tokens from the cleaned input. Keep episode, edition and software identifiers.

Extend the existing cleanup tests for the full sample, Dolby channel decimal and H.264, bracketed groups, case variation, other source/codecs and no-model fallback. Preserve `AMZN.Stories.2024`, `The.Fair.[H264-Group].pdf`, years, episodes, versions and meaningful editions. Check that a model proposal that restores a stripped tag is rejected and a year in parentheses is accepted.

## Sheet and verification

Use native bordered buttons, the filled style for Use title and secondary for Use original name, Suggest title, and Copy name. Keep Done in the toolbar. Use `ViewThatFits(in: .horizontal)` with an intrinsically sized horizontal row of the available approval actions, followed by a wrapping vertical fallback. Keep stable accessibility IDs and the enabled/disabled and visibility rules. At standard size keep the two actions together when both are present. Give all content actions at least 44 pt height, including Copy name. Use the sheet palette. The existing Details disclosure links stay as they are. Update both app configurations to 0.10.1 build 12.

Use a fresh job-created iPhone simulator on the Mac with Xcode 27.3 and `xcodebuild test -scheme Floodlight -destination "platform=iOS Simulator,id=$sim" -parallel-testing-enabled NO`. Run the tracked suite first, then run a temporary UI test in a copy of the exact tested source. Reuse the friendly-title fixture from v0.10.0. Check a cleaned preview, successful first and replacement approval, both buttons aligned horizontally at Large, both stacked and tappable at Accessibility XXXL when needed, clearing, and exact clipboard output. Keep test-only files out of Git. Verify isolated Deluge 2.2.0 reads and clean the job’s simulator and fixtures.

Merge the feature into develop by PR. Cut `release/0.10.1` and merge to main by PR merge commit. Annotate the tested release tree `v0.10.1`, publish on GitHub, and reconcile main into develop by PR. Build the signed app from the tag, attempt the Structure Hit install and verify its version and build without launching. Verify both protected branches contain the feature before deleting temporary feature branches locally and remotely.
