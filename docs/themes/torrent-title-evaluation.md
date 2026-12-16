# Friendly Title Evaluation

The [title theme](torrent-title-display.md) uses the iPhone's on-device Foundation Models framework for optional friendly names. Floodlight can check device eligibility, model readiness and locale support before offering a suggestion. On iOS 27, the system picks the model variant. A simulator can test the interface with a substitute generator. Core ML or MLX models would add licensing, download and storage work. [System model availability](https://developer.apple.com/documentation/foundationmodels/detecting-available-apple-foundation-models) · [Guided generation](https://developer.apple.com/documentation/foundationmodels/generating-swift-data-structures-with-guided-generation)

## Method

Freeze 40 synthetic names, including 34 noisy and six already readable, across eight locales. Mark name, date, episode, edition, version and other identity tokens before the run. Compare a standalone basename, simple rules-only cleanup and fresh guided generation for each name. Count readable results that are shorter, preserve marked identity, and remove at least one redundant tag. Record refusals as quality misses. Count any completed model response for warm latency, including a structured decline, and count attempted inference failures and timeouts as misses. The offline iPhone harness checks for an unavailable network path and records runtime availability, model variant, output, and timing.

A basename alone cleaned up 1 of 34 noisy cases. Rules-only cleanup met the rubric on 27 of 34. The model must therefore produce at least 28 usable results without any displayed identity change or invented fact, and at least 90% of warm requests must complete within three seconds.

## Mac exploration

On macOS 27.2.1 with AFM 3 Core, the first candidate changed two marked details, dropping the artifact type `Source` and splitting the name `Little-Park`. A later candidate accepted a label requested by an instruction appended to a filename. The final candidate preserves obvious identity tokens, checks that proposed words occur in source order, and excludes explicit command annotations from the evidence for a title. It produced 29 usable results out of 34 noisy cases with no marked identity changes or invented facts. It completed 37 of 40 warm cases within three seconds, with a median of 1.02 seconds. Treat these as exploratory results because earlier candidates also ran against this corpus on the Mac.

Of 40 warm cases, 39 attempted inference. One locale (`ar-SA`) was unsupported. Ten returned proposals were declined by validation. Among completed requests the maximum was 6.47 seconds. The first request took 0.95 seconds in this run. The run did not check offline behavior.

## iPhone

Title Benchmark 5 completed on the iPhone 18 Pro Max running iOS 27.3 (24C69) with AFM 3 Core Advanced. The harness reported an unsatisfied network path at the start and end. It returned 39 of 40 warm responses within three seconds. The first request took 1.54 seconds and the warm median was 0.36 seconds. The Arabic case was unsupported.

The candidate **failed the quality gate**. It produced 13 usable titles out of 34 noisy names, compared with 27 for rules-only cleanup. Validation rejected 25 outputs, including 11 with changed identity tokens and eight with added or reordered words. One of the 14 displayed proposals still lost a meaningful title word. For `[Galena] Tidal.Office.S01E02.1080p.HEVC.10bit.mkv`, it proposed `Galena Tidal S01E02` and dropped `Office`. The difference from the Mac result makes the device trial necessary.

## Model selection after cleanup

A second candidate constructs titles by removing recognized release tags and changing filename separators. The model can select a candidate or leave the original. The connected iPhone trial produced 33 usable titles out of 34 noisy inputs and preserved the title and identity in every accepted result. It returned 39 of 40 warm responses within three seconds, with a median of 0.24 seconds.

Using the same parser without a model produced 34 usable titles. The model chose the shortest candidate in all 33 accepted cases. Cleanup also worked for the Arabic case, where the model reported the locale unsupported. A separate Mac check on nine new names found no quality advantage from model selection. The parser accounts for the gain over the original rules baseline.

## Cleanup followed by a model rewrite

In the connected iPhone trial, deterministic cleanup produced 34 usable titles from 34 noisy inputs. The model rewrote 18 inputs. Validation accepted 11 revisions and rejected seven for changing content, including five that rewrote exact episode identifiers. Ten accepted revisions improved formatting by review, mainly by placing years in parentheses. The other changed bracket style without improving readability. Accepted revisions preserved marked identity and introduced no new facts.

Using cleanup whenever the model produced an identical result, failed validation, or was unavailable kept the result at 34 of 34 usable titles. The model added no usable cases. It returned 39 of 40 warm responses within three seconds, with a median of 0.32 seconds. The scoring uses the original frozen rules baseline because the hybrid harness also changed its own diagnostic copy of that cleanup.

The two-line original-name layout is available in [Floodlight v0.9.0](https://github.com/jasontfox/floodlight/releases/tag/v0.9.0).

## Apple Private Cloud Compute

Apple provides a cloud Foundation Model on iOS 27 or later for Apple Intelligence-capable devices. Eligible App Store Small Business Program members below Apple's two-million first-time-download threshold can use it without a cloud API charge once Apple grants the managed entitlement. Users have a daily request quota. iCloud+ can increase their allowance. The four local provisioning profiles checked had no PCC entitlement, so this evaluation made no cloud requests. [Developer eligibility](https://developer.apple.com/private-cloud-compute/) · [Quota and API behavior](https://developer.apple.com/documentation/foundationmodels/adding-server-side-intelligence-with-private-cloud-compute)

PCC sends the prompt off the phone. Apple documents encrypted requests to verified servers and processing without retaining request data after serving it. Cloud models are out of scope for Floodlight. [PCC security and privacy design](https://security.apple.com/documentation/private-cloud-compute/)
