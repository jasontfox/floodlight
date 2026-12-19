# Simulator decisions in the workflow summary

## Outcome

From a Floodlight PR, open the Internal TestFlight check and then the run’s **Summary**. A compact **Simulator decision** table shows what GitHub selected, what ran, and whether the gate accepted the available evidence. The table remains available when a failed selection or simulator job blocks the gate. Running this report uses the existing Linux gate job. A cancelled run can lose its summary if GitHub interrupts the job before the reporting step.

| Field | Display |
| --- | --- |
| Source | Event, run ref, PR base when available, run-ref protection value, and candidate commit. On a PR the candidate is the synthetic merge commit. |
| Selection | `fresh`, `reuse`, or `Unset`, plus the evidence job result and a short reason. Link verified reused evidence by run and attempt. |
| Simulator | Actual job result, checkout tree for a fresh job, verified tested tree for reuse, and whether a fresh simulator artifact was published. |
| Gate | The actual coverage step outcome and a reason for passing or failing. |

Use `Unset` for missing fields and a fixed replacement for unexpected field values. Clearly label the checkout tree when a fresh test failed. Report the actual artifact step outcome independently from the simulator job. A fresh successful test can satisfy the gate when recording or uploading its reusable artifact failed. A failed selection remains visible even when GitHub skips the simulator job.

## Source and rendering

Use existing job results and validated evidence outputs. Capture the fresh checkout tree on the simulator runner and expose the attempt-specific artifact upload outcome. The existing coverage step still enforces the current gate and produces signing authorization according to the current rules. A following step uses `if: ${{ !cancelled() }}` so a normal gate failure still reaches the reporter. It reads the actual coverage step outcome. When selection requests a fresh run, the summary says no hosted result was reused and the selection log carries the detailed decision. When selection rejects the request, the summary points to the evidence job. Release-specific authorization and outcomes belong to the next increment.

Render a bounded, typed allowlist. Accept fixed enum values, lowercase Git object IDs, and decimal run and attempt IDs. The only displayed refs are the literal `refs/heads/main`, the literal PR base `main`, and `refs/pull/<decimal-number>/merge` anchored at both ends. A syntactically valid Git ref containing Markdown characters still displays as `Unexpected`. Build evidence links only from verified numeric identifiers and a canonical repository URL. Keep arbitrary ref text, branch names, dispatch text, exception messages, raw contexts, logs, and credentials out of the summary. Pass values as step environment fields. A summary write failure reports a warning and the gate’s original success or failure remains authoritative.

## Alternatives

| Approach | Consequence |
| --- | --- |
| Point readers to job logs | The existing condition and selection logs are useful for details. A reader still needs to open several jobs, and a skipped job may have no condition log. |
| Add a dedicated reporting job | The summary can have a dedicated job name. It adds a runner and another dependency to runs that already use a Linux gate. |
| Report in the existing Linux gate | The summary can use the same selection, simulator and coverage results the gate sees. This is the chosen approach. |

## Acceptance

- A fresh PR shows the synthetic merge commit, fresh selection, simulator checkout tree, actual simulator success, and coverage pass. The fresh upload artifact and check metadata agree with the table.
- A same-tree dry dispatch or PR shows the verified tested tree, exact source run and attempt link, skipped simulator, and coverage pass.
- A simulator failure retains the checkout tree if available, records the simulator and coverage failures, and never describes the tests as passed. Failed evidence selection shows the missing selection as `Unset`, the simulator as skipped, and the coverage failure as the actual step outcome. The reporter runs after both failure cases.
- A fresh run with successful tests distinguishes successful artifact upload, recorder failure with skipped upload, and upload failure. Only an uploaded artifact is described as reusable. The gate still passes on fresh successful tests in all three cases.
- Malformed or missing enum values, refs, Git IDs, and provenance link inputs yield fixed labels and never raw Markdown. Test a syntactically valid hostile Git ref such as `refs/heads/topic|status`, as well as a value containing a newline, and never emit a partial or user-supplied link. A reporting file write failure leaves the original coverage success or failure intact.
- Compare sample live summaries against official job metadata and the manifest. Use offline workflow-step execution to exercise failure paths without failing a protected branch. [Workflow decision visibility theme](../../themes/workflow-decision-visibility.md)
