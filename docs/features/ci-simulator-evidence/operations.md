# Run and verify simulator evidence

The [evidence design](design.md) separates the simulator job, read-only GitHub verification, and owner-run reporting. The signed delivery workflow still runs its normal simulator suite during this increment.

## Hosted tests

The simulator job publishes `simulator-evidence-<attempt>` from a successful full suite. Open the source run to see the artifact and exact checkout. When comparing a PR with a later merge, use the candidate merge commit's full SHA. The lookup compares the actual source and candidate trees and validates the complete test inventory, source attempt, and protected workflow policy.

From an authenticated coordinating machine, request a read-only result once the workflow is on protected `main`.

```sh
gh workflow run check-simulator-evidence.yml --ref main \
  -f source_run=<source-run-id> -f candidate_commit=<candidate-commit-sha>
```

Use the source simulator run's successful attempt. A retry of only signing or notes can leave its latest attempt without a fresh matching simulator artifact. Missing, expired, or rejected evidence is a reason to run the suite again. The shadow workflow reports that decision without changing delivery.

## Owner-run Mac tests

Use a dedicated standard macOS account with its own SSH key. Keep publishing credentials on the coordinating machine and Apple distribution secrets in GitHub. The app tests use a fresh simulator and ad hoc signing. The runner checks the exact publicly pushed commit. The report identifies the SDK and runtime the Mac actually used. Private working files and the result bundle stay on the Mac, and the temporary simulator is removed.

```sh
umask 077
scripts/test-simulator-on-mac.sh <test-ssh-alias> <published-commit-sha> ui > manifest.json
```

Use `full` to run both targets. Use `ui` to run the nine UI cases by themselves. On success, report only the JSON as evidence. Publish from the coordinating machine using the authenticated owner account.

```sh
python3 -c 'import json, sys; print(json.dumps({"manifest": sys.stdin.read()}))' \
  < manifest.json | gh workflow run publish-owner-simulator-evidence.yml --ref main --json
```

The owner workflow validates the commit, tree, and report, then attaches its run link to that commit as advisory evidence. The status is visible from the PR if it points to the submitted commit. Mac claims and hosted full-suite passes have separate roles. Keep the report and associated private result digest for any investigations.
