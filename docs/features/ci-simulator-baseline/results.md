# Simulator baseline and comparison

The reference is the deployed 0.12.0 tree `3bc005787463ee1fd2ab12cba635afd33af29ef0` at `7264a8a`. Local measurements used the shared Floodlight Test action in Debug, Xcode 27.3 (27C47), iOS Simulator SDK 27.3, and a private arm64 iPhone 17e on iOS 27.2 (24B8117). Coverage and ad hoc simulator signing were enabled. The hosted tests use arm64 Xcode 27.2 (27B52) and SDK 27.2.

## Local cold serial baseline

| Measure | Result |
| --- | ---: |
| Full xcodebuild invocation | 264.947 s |
| Build phase reported by Xcode | 18.148 s |
| Test operations, including simulator preparation and reporting | 242.015 s |
| Native UI suite | 136.313 s |
| Unit suite | 29.170 s |
| Tests | 119 unit + 9 UI, zero failures or skips |
| Floodlight app target line records executed | 5,080 of 11,676 (43.5%) |
| Floodlight app function records executed | 659 of 1,357 (48.6%) |
| Unique executable source lines hit in the xccov archive | 3,491 of 6,918 (50.5%) |

The report line counts can attribute code to more than one record. The xccov archive counts each source line once per file. Match identical source revisions by path and line for coverage comparisons. Match covered functions by path, line, and name. Preserve the behavior assertions in the [test mapping](design.md) in addition to preserving these measured hits.

Two unit tests account for about 25 of the 29 seconds. They exercise the actual 12-second unconfirmed recheck deadline and 13-second busy retry deadline. Retain these cases. Testing the same timing transitions with a controlled clock would require changes to production timing dependencies.

## Split build and test

Preboot, a fresh `build-for-testing`, and `test-without-building` took 36.160, 55.759, and 176.674 seconds respectively. All 128 tests passed. The 268.593-second total was 3.646 seconds slower than the original cold serial invocation. The 176.674-second test phase indicates the possible cost of a developer rerun with compatible build products and a warm simulator. It provides no measured saving for a single job that still has to boot and compile.

## Two parallel workers

A fresh two-worker run took 320.303 seconds, 55.356 seconds longer than cold serial. Xcode put all nine UI tests on one clone and the unit suite on the other. The UI path dominated the result. All 128 test IDs and all executed production line and function records matched the cold serial run. Keep the hosted invocation serial based on this screening result.

## Editor test consolidation

The focused screen passed for both variants. The original two method durations added up to 38.364 seconds, and the combined method took 25.295 seconds. The full cold comparison told a different story. The baseline passed all 128 tests and spent 161.264 seconds executing tests. The candidate passed all 127 tests, with only the planned test-ID replacement, but spent 163.996 seconds executing tests. It retained all 3,491 previously executed source lines and all 659 covered function records. The candidate failed the first paired execution-time criterion, so retain both independent editor tests. The cold invocation wall times were 245.970 and 238.870 seconds respectively, which also fell short of a ten-second reduction.

## Hosted reference

| 0.12.0 event | Simulator job after runner assignment |
| --- | ---: |
| [Feature integration PR](https://github.com/jasontfox/floodlight/actions/runs/50368968049) | 12m 46s |
| [Integration push](https://github.com/jasontfox/floodlight/actions/runs/50371513905/attempts/1) | 11m 12s |
| [Release PR](https://github.com/jasontfox/floodlight/actions/runs/50371726281) | 10m 09s |
| [Reconciliation PR](https://github.com/jasontfox/floodlight/actions/runs/50375656054) | 11m 51s |
| [Final TestFlight push, successful attempt](https://github.com/jasontfox/floodlight/actions/runs/50375738400/attempts/2) | 12m 31s |

These five jobs consumed 58m 29s after runner assignment for two distinct source trees. That excludes all queue time, including the first unsuccessful attempt to acquire the delivery runner. The release PR itself spent approximately 11 additional minutes waiting in queue. Evidence reuse addresses the repeated jobs and their separate queue waits.

## Export declaration

The Mac Release simulator build succeeded and its processed plist contained `ITSAppUsesNonExemptEncryption` set to Boolean false. All 12 kit and eight Floodlight notes tests passed. The release upload will exercise the existing signed-archive declaration check and confirm Apple's processing status.
