# TestFlight decisions in the workflow summary

## Outcome

On the Internal TestFlight run’s **Summary** page, a **TestFlight decision** section explains why signing is eligible, skipped, or blocked. If the signing or notes jobs run, their sections show actual outcomes. For a rejected dispatch, the gate section still explains whether intent, evidence selection, or simulator coverage blocked delivery. The existing simulator section continues to show its own actual decision and source proof.

| Section | What a reader sees |
| --- | --- |
| TestFlight decision | Request type, requested version, protected release ref and owner checks, dry-run setting, upload switch, intent result, simulator proof selection, gate authorization and result, and a short reason. |
| TestFlight archive and upload | Actual outcomes of the rerun guard, authorization recheck, signing preparation, archive, upload, and cleanup. Show a verified archive version and build if available. Show whether the upload job completed successfully and notes can proceed to their own scheduling guards. |
| What to Test | The verified version and build passed from upload and the actual notes step outcome. An optional Apple availability detail remains in the sanitized notes log. |

For an ordinary PR, show **Skipped** because delivery requires an explicit workflow dispatch. For a manual request, distinguish the wrong repository or protected ref, owner mismatch, intent rejection, evidence selection failure, simulator coverage failure, dry run, disabled upload switch, and **Eligible**. Report eligibility at the simulator gate. The upload job independently applies the current upload switch and the full existing security rules when scheduled or rerun. The actual archive and notes summaries show whether those jobs did their work. A denied or unscheduled GitHub environment, a cancellation, or an infrastructure failure may prevent those jobs from writing a summary. The run’s job status remains visible in that case.

## Security and reporting

Keep the actual upload, authorization rechecks, credential scoping, rerun checks, environment, and notes conditions as they are. Expose the original outcomes of the release intent and proof selection steps so a failure can be attributed without copying their error text. Use the same inputs and predicate values as the actual guards. Wire CI tests to compare every upload and notes guard clause against the report inputs and to pin rerun eligibility and the authorization recheck before credentials. Cover cancellation, gate result and authorization, repository, exact release ref, ref protection, upload switch, dispatch, typed dry-run flag, owner actor ID, and triggering actor. The notes guard also checks upload job success, notes presence, and an exact version match. The upload report distinguishes the upload step result from the upload job status so failed cleanup does not misreport an Apple upload or likely notes execution. Do not make a new reporting output a prerequisite for signing or a substitute for current GitHub eligibility checks.

Render only fixed status labels, typed booleans, a validated numeric marketing version, and positive decimal build identifiers. Read the requested version from the workflow event file and validate it before writing to the summary or logs. The reporter never dumps workflow contexts, dispatch fields other than validated metadata, signing files, or secrets. Run each reporter after ordinary success or failure using `!cancelled()` and best effort, without new permissions, runners, or credential inputs. Use the same safe Markdown in the report and the corresponding authenticated job log.

## Fixed reports

The gate decision reports **Skipped** for a PR, **Rejected** for unsupported repository/ref/actor context or failed intent/evidence selection, **Blocked** for failed coverage or missing authorization, **Skipped** for a valid dry run or disabled upload switch, and **Eligible at gate** when all current guards permit signing to be scheduled. Use fixed reason text for each condition, including separate failed intent and failed evidence labels. Report boolean or status values only when they match an allowlisted value, with `Unset` for absence and `Unexpected` for malformed metadata. Display a requested version only when it is a validated numeric major.minor.patch. Keep the raw requested commit and malformed versions out of the report.

The upload and notes sections show original step outcomes. Display archive version and build only when archive verification succeeded and the values pass format checks. The notes condition row reports an unsuccessful upload job, missing archive notes, or a version mismatch separately. A successful upload job with matching archive notes can proceed to the notes job’s own current release guards. The notes section shows the actual notes step outcome independent of upload success.

## Alternatives

| Approach | Consequence |
| --- | --- |
| Use only job condition logs | Detailed evaluation is available for jobs with a log, but skipped upload and notes jobs may have none. |
| Make a new centralized release gate own execution and reporting | It can share one eligibility decision. It changes authorization behavior and has to account for policy variables changing between the gate and a job rerun. |
| Report in the existing gate and release jobs | It preserves the live checks and explains skipped work upstream, while recording actual archive, upload and notes results where they occur. This is the chosen approach. |

## Acceptance and reader path

- A PR shows the simulator decision and an explicit reason delivery skipped. The actual upload and notes jobs are skipped.
- A valid dry run points to the exact verified release and reused simulator attempt. It explicitly explains that dry-run mode skipped signing and What to Test.
- Rejected dispatches distinguish intent and simulator evidence failures. Verify one live dry dispatch with an ineligible prior source. It must stop before signing. Exercise the other rejection and disabled-switch states offline.
- A live dispatch records the actual verified signed version and build, upload result, and saved notes outcome. Exercise signing preparation failure, failed archive, failed upload, failed cleanup after a successful upload, missing notes, failed notes, and malformed display inputs offline. Assert the reporting steps are scheduled after failure under `!cancelled()`, read original step outcomes, and write exactly the same safe table to the authenticated log and summary file.
- From the PR’s **Checks** tab, open an **Internal TestFlight** check and return to the workflow run’s **Summary**. The `Floodlight / protected simulator` check opens the separate protected publisher. Verify the ordinary PR route reaches the skipped signing/notes explanation. Verify the live signed run reaches the archive/upload and What to Test sections. Follow the PR check’s run link, verify report emission in authenticated logs, and verify GitHub’s rendering of the report Markdown. Keep the original condition-log procedure available for individual expressions. If a signed-in workflow summary page cannot be inspected, record that separately from the verified emission and rendering checks. [Workflow decision visibility theme](../../themes/workflow-decision-visibility.md) · [Job condition logs](https://docs.github.com/en/actions/how-tos/monitor-workflows/view-job-condition-logs)
