# Friendly Title Cleanup and Actions

Make the suggested title read like a catalog entry. For example, `Harbor.Lights.2024.1080p.AMZN.WEB-DL.DDP5.1.H264-Example.mkv` should preview as **Harbor Lights 2024** or **Harbor Lights (2024)**.

## Title cleanup

Remove recognized file extensions and release metadata before asking the on-device model to format the title. Include source services such as AMZN, WEB-DL and WEBRip, resolutions, video codecs, and audio formats and channel counts such as DDP5.1. Strip chained technical suffixes, including bracketed metadata and a release group attached to a recognized technical tag. Leave ambiguous text intact when the filename offers no clear metadata boundary.

Keep a supplied year, episode identifier, version, and meaningful edition when present. Ask the model for a concise title in the original language and allow it to style an existing year. Apply the existing exact-token checks to the cleaned text. Use that text directly when the model is unavailable or declines. Show the exact server name through **Full name** or **More → Metadata → Original name**, where source details remain copyable. Existing approved titles are updated only by approving a new suggestion.

## Actions

Give **Use title** a filled button and **Use original name** a secondary bordered button. Place the actions side by side when both are available and fit. At narrower widths or larger text sizes, stack them so labels stay readable. Keep the existing conditions for showing each action. Use the same button treatment for **Suggest title** and **Copy name**, with **Done** as the navigation dismissal. Keep **Full name** and the Metadata disclosure as text links.

## Checks

Cover mixed-case and chained tags, audio channel counts, codec-plus-group endings, file extensions, and metadata-looking words that belong in the title. Run the preview with model access unavailable as well as with a model response. Check the action row with and without a saved title and at the largest text size. Approve and clear a title and verify the original can still be copied verbatim.

## Alternatives and safeguards

Expanding the deterministic cleanup makes the result usable when the model is unavailable. Asking the model to remove words would give it control over the item’s identity. Showing the whole filename as the preview leaves format details in the queue. The adaptive button row keeps the two choices together at ordinary sizes and gives long localized labels and accessibility text room to wrap.

Work backward through the suffix after removing the file extension. A tag must match a complete entry or a bracketed group of recognized tags. A hyphenated release group needs an adjacent recognized technical tag and media context. Stop when text could belong to the title. Apply the existing input and preview bounds and keep the untouched Deluge name copyable. Check that a title such as `AMZN.Stories.2024` keeps its opening word.
