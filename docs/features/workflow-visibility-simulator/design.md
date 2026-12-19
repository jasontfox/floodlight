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

Use existing job results and validated evidence outputs. Capture the fresh checkout tree on the simulator runner and expose the attempt-specific artifact upload outcome. The existing coverage step still enforces the current gate and produces signing authorization according to the current rules. A following step in that job uses the actual coverage step outcome. When selection requests a fresh run, the summary says no hosted result was reused and the selection log carries the detailed decision. When selection rejects the request, the summary points to the evidence job. Release-specific authorization and outcomes belong to the next increment.

Render a bounded, typed allowlist. Accept fixed enum values, canonical public refs for the currently supported triggers, lowercase Git object IDs, and decimal run and attempt IDs. Build evidence links only from verified numeric identifiers and a canonical repository URL. Keep arbitrary ref text, branch names, dispatch text, exception messages, raw contexts, logs, and credentials out of the summary. Pass values as step environment fields. A summary write failure reports a warning and the gate’s original success or failure remains authoritative.

## Acceptance

A fresh PR shows a running simulator and the actual result and tested tree after completion. A same-tree dry dispatch or PR shows the successful source run and attempt when selected, and the skipped simulator. A failed simulator or evidence selection shows a failed gate and its reason. A successful fresh run with missing artifact shows that later runs cannot reuse it. Compare summary values against GitHub job metadata and the evidence manifest, and exercise failures and invalid display values without intentionally failing a protected branch. [Workflow decision visibility theme](../../themes/workflow-decision-visibility.md)
