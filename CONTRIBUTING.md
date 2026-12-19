# Contributing

Keep Swift code and documentation short, direct, and useful. Prefer platform features and simple designs. Ask before adding a major dependency.

## Plan and review

Use the [design reference](DESIGN.md) when a feature adds or changes a screen.

1. Group related work into themes. Research each theme, draft its high-level design and feature sequence, then have it reviewed independently before finalizing it.
2. For each feature, write and review the design. Once the findings are resolved, write the implementation plan and have it reviewed independently before coding.
3. Give each reviewer the current document and relevant references without the prior discussion. Resolve findings and repeat reviews as needed before moving forward.

## Branches and releases

Keep changes small and open one PR from a short-lived branch into protected `main`. Summarize the change and test results and link the relevant design or issue. Merge with a merge commit after the required `Floodlight / protected simulator` status succeeds on the current head and the branch is up to date.

For changes to CI or test policy, the repository owner must add exactly one line in the PR description in the format `CI policy reviewed: <40-character lowercase head SHA>` and obtain a fresh hosted simulator pass. Update the acknowledgement after any head change.

For a release, include the marketing version and What to Test in the PR. Annotate the verified merge commit with the matching `vX.Y.Z` tag, publish the GitHub release, and dispatch internal TestFlight from protected `main` using the exact tagged tip. Follow the [release operations](docs/features/ci-main-trunk/operations.md) for verification, dispatch, recovery, and branch cleanup.

## Test server

Run automated iOS tests on simulators. Deliver builds for physical iPhone validation exclusively through internal TestFlight and record the delivered version and build.

Run integration tests against a dedicated Docker container running the latest stable Deluge. Give it its own configuration, credentials, and download directory. Use the test-only Unraid instance for this project and record the Deluge version when reporting results. Keep server addresses, passwords, and session cookies out of Git.
