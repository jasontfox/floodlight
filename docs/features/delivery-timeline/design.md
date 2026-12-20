# Delivery timeline

For [increment 1](../../themes/feature-delivery-performance.md), give the release coordinator a read-only answer to three questions. What still blocks this head? How long did we wait once ready? When did this exact build reach internal testers?

Keep a local JSON record per PR. Combine coordinator observations with GitHub PR, run, job and attempt times and fixed UTC milestone lines from workflow logs and summaries. Identify revisions by head, base and synthetic tree, attempts by run and attempt number, and deliveries by landed commit, annotated tag, version and build. Retain superseded attempts, failures and metadata rechecks. Allow only fixed event names, timestamps and typed identifiers in shared output. Never publish raw logs, fixtures, secrets or endpoints. Missing instrumentation remains unknown and cannot change CI results.

Measure wall time by endpoint subtraction from both implementation start and PR creation to the first matching Apple readback with saved notes, internal group and IN_BETA_TESTING. Leave incomplete and abandoned records visible. Sum distinct Mac job durations separately. Record local check starts and finishes, hosted queues, compilation, simulator readiness, suite boundaries, evidence, protected status, merge, release, dry run, signing, archive and upload. Ready time is the latest required local pass, review completion and protected green for the same current candidate. Separate outstanding local wait after green from ready-to-merge delay. A changed base or head invalidates readiness.

Prepare scenarios in parallel and rerun affected ones on final source. The coordinator checks fresh GitHub state and follows [protected operations](../ci-main-trunk/operations.md), targeting merge within a minute. The report cannot merge or dispatch. Require explicit release authority, verified landed tree and tag, then successful dry run before live dispatch. Recover accepted uploads through notes only.

Verify the six baseline totals to one second and exercise overlapping revisions, a failure, notes rechecks and blocked decisions. Roll back via protected revert. Existing evidence, signing and delivery rules remain authoritative.
