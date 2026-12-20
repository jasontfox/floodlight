# Keep Xcode-managed startup

We rejected early boot. It missed the two-minute goal, added 50.8 seconds on average across the five pairs with comparable queues and had three cleanup verification timeouts. The retained timing changes do not request boot. No startup saving is claimed.

[Trial data](trials.csv) includes links, UTC timestamps and durations in seconds. Every job started from Shutdown on a separate xcode-27 runner and produced a full validated manifest for the same 173 cases, toolchain and runtime. Only the temporary trial workflow changed across trial commits. All six candidate boot requests returned zero. Runner teardown succeeded in every job. In pairs 1, 5 and 6 the early-boot arm timed out listing devices after requesting shutdown. The final device state in those jobs is unknown.

| Pair | Xcode to proof | Early boot to proof | Early minus Xcode | Observation |
| --- | ---: | ---: | ---: | --- |
| 1 | 781 | 964 | +183 | Cleanup timeout |
| 2 | 1433 | 682 | −751 | Xcode queued 682 seconds longer |
| 3 | 677 | 762 | +85 | Both clean |
| 4 | 922 | 617 | −305 | Both clean |
| 5 | 719 | 791 | +72 | Cleanup timeout |
| 6 | 607 | 826 | +219 | Cleanup timeout |

Readiness here measures run creation to the later of proof upload and local validation. Local checks finished 18 seconds into the first run, before any proof, and remained applicable across matrix-only changes. The trial omits the protected publisher and delivery. Cleanup failures remain failures even when proof is available.

The three clean pairs (2, 3 and 4) favored early boot by 323.7 seconds including queues and 95.7 seconds from runner start. Pair 2 accounts for the queue imbalance. Including every attempt, mean active time to proof increased from 740.0 to 770.8 seconds. Total measured Mac use was 153.5 minutes. GitHub returned no Mac billing entries, so actual billed minutes are unknown.

Boot requests ran alongside xcodebuild. The build start marker is approximate and cannot establish concurrent compilation. Installation is the earliest Xcode installation section. The gap from its end to runner startup includes other work. Empty measurements are unknown. Intervals may overlap.

The owner Mac verified that passive observation left a private simulator shut down, then detected readiness after an explicit boot. A bad device ID left the selected device unchanged. The temporary simulator was deleted. We omitted the duplicate local full suite for this CI-only change. Keep unique local feature, fixture, accessibility and diagnostic checks. No simulator or Keychain reuse was introduced.

The temporary workflow was removed before the PR. If timing interferes with CI, revert the timing helper, its workflow calls and associated tests through a protected PR. See the [release timeline](https://github.com/jasontfox/floodlight/releases/tag/v0.17.2) for the subsequent protected delivery.
