# Friendly Title Evaluation

The [title theme](torrent-title-display.md) uses the iPhone's on-device Foundation Models framework for optional friendly names. Floodlight can check device eligibility, model readiness and locale support before offering a suggestion. On iOS 27, the system picks the model variant. A simulator can test the interface with a substitute generator. Core ML or MLX models would add licensing, download and storage work. [System model availability](https://developer.apple.com/documentation/foundationmodels/detecting-available-apple-foundation-models) · [Guided generation](https://developer.apple.com/documentation/foundationmodels/generating-swift-data-structures-with-guided-generation)

## Method

Freeze 40 synthetic names, including 34 noisy and six already readable, across eight locales. Mark name, date, episode, edition, version and other identity tokens before the run. Compare a standalone basename, simple rules-only cleanup and fresh guided generation for each name. Count readable results that are shorter, preserve marked identity, and remove at least one redundant tag. Record refusals as quality misses. Count any completed model response for warm latency, including a structured decline, and count attempted inference failures and timeouts as misses. The offline iPhone harness checks for an unavailable network path and records runtime availability, model variant, output, and timing.

A basename alone cleaned up 1 of 34 noisy cases. Rules-only cleanup met the rubric on 27 of 34. The model must therefore produce at least 28 usable results without any displayed identity change or invented fact, and at least 90% of warm requests must complete within three seconds.

## Mac exploration

On macOS 27.2.1 with AFM 3 Core, the first candidate changed two marked details, dropping the artifact type `Source` and splitting the name `Little-Park`. A later candidate accepted a label requested by an instruction appended to a filename. The final candidate preserves obvious identity tokens, checks that proposed words occur in source order, and excludes explicit command annotations from the evidence for a title. It produced 29 usable results out of 34 noisy cases with no marked identity changes or invented facts. It completed 37 of 40 warm cases within three seconds, with a median of 1.02 seconds. Treat these as exploratory results because earlier candidates also ran against this corpus on the Mac.

Of 40 warm cases, 39 attempted inference. One locale (`ar-SA`) was unsupported. Ten returned proposals were declined by validation. Among completed requests the maximum was 6.47 seconds. The first request took 0.95 seconds in this run. The run did not check offline behavior.

## iPhone

Title Benchmark 5 is installed on the paired iPhone 18 Pro Max running iOS 27.3. Its synthetic inputs match the Mac trial. The offline run and scoring are pending. Record the device model variant, results and network checks before enabling suggestions in Floodlight. [Floodlight v0.9.0 layout release](https://github.com/jasontfox/floodlight/releases/tag/v0.9.0)
