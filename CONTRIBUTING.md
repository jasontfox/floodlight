# Contributing

Keep Swift code and documentation short, direct, and useful. Prefer platform features and simple designs. Ask before adding a major dependency.

## Plan and review

Use the [design reference](DESIGN.md) when a feature adds or changes a screen.

1. Group related work into themes. Research each theme, draft its high-level design and feature sequence, then have it reviewed independently before finalizing it.
2. For each feature, write and review the design. Once the findings are resolved, write the implementation plan and have it reviewed independently before coding.
3. Give each reviewer the current document and relevant references without the prior discussion. Resolve findings and repeat reviews as needed before moving forward.

## Branches and releases

`main` tracks releases. `develop` is the integration branch. Both require pull requests. Summarize the change and test results in each PR and link the relevant design or issue.

1. Branch from current `develop` as `feature/<name>`. Merge the implementation into `develop` through a PR.
2. Cut `release/<version>` from `develop`. Verify the feature against the test server, merge into `main` by PR, and publish the version with a `v<version>` tag on the resulting `main` commit. Use a merge commit for the release PR.
3. Merge `main` back into `develop` by PR with a merge commit. Fetch the updated branches and bring local `main` and `develop` up to date with `git pull --ff-only` on each before starting the next feature.
4. After the release is merged and reconciled, delete shipped `feature/*` and `release/*` branches that are no longer needed. Check each branch is included in the release, switch to `develop`, then use `git push origin --delete <branch>` and `git branch -d <branch>`.

## Test server

Run automated iOS tests on simulators. Deliver builds for physical iPhone validation through internal TestFlight and record the delivered version and build.

Run integration tests against a dedicated Docker container running the latest stable Deluge. Give it its own configuration, credentials, and download directory. Use the test-only Unraid instance for this project and record the Deluge version when reporting results. Keep server addresses, passwords, and session cookies out of Git.
