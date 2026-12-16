# Extensionless Release Names

`The.Agency.2024.S02.1080p.AMZN.WEB-DL.DDP5.1.H.264-NTb` should suggest **The Agency 2024 S02** or **The Agency (2024) S02**. Keep the exact Deluge name available in Details and Metadata.

## Cleanup and model

Treat a terminal technical tag with an attached release group as metadata when the name has a known media extension or an extensionless suffix contains at least two consecutive recognized technical tags, with the group attached to the last tag. The same evidence applies within a bracketed tag group. Clean up that suffix before the model runs. Preserve the supplied name, year and season. Use the example above in the model instructions so it can format the year while preserving the season. Exact-token validation applies to the cleaned text. The cleaned title remains available for approval when model formatting is unavailable, unchanged or invalid.

## Alternatives and safeguards

Prompt-only deletion would let the model remove item words, and would leave tags on devices without the model. Removing any terminal hyphenated word would also remove legitimate title text. The technical-tag context keeps the change bounded. An isolated `H264-NTb` without media context remains available as title text, as does that text in a non-media filename. Keep the existing input limits and exact original-name copy. Saved titles can be re-suggested and approved using the current flow.

## Checks

Cover the exact reported name, a bracketed extensionless chain such as `The.Agency.2024.S02[AMZN H.264-NTb]`, where AMZN and H.264 supply the two-tag context, an isolated codec-shaped name, a non-media filename, and tag near-matches. Verify cleanup without the model, year styling with season retained, and rejection of a proposal that drops the season or restores the release tags.
