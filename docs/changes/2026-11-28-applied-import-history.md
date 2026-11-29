# Recovering an applied facility or coach import

The Windows usage test fully validated a missing recovery action. An administrator applied a field CSV, saw its rollback button, visited Fields, and returned to Data Import after reloading. The field and its slots remained saved, but the rollback button had disappeared. Static review found that coaches and field availability also rely on an in-memory job ID for this action.

The approved repair gives an administrator a history on Data Import. They choose an import type and review their applied files for the organization and season currently selected. Each entry shows its filename, completion time, season and outcome. Reviewing and canceling leave the records alone. Confirmation sends the selected job ID to the existing rollback RPC. The history reports a completed rollback or the reason some records remain. An error leaves the entry available to retry.

## Design

The existing RLS-protected `import_jobs` rows supply the uploader, season, job type and durable finalization and rollback summaries. The query filters all four dimensions before pagination. Player registrations share a database job type with coaches, so the coach query also requires the coach finalizer's receipt. An administrator can page through a bounded result set. Changing organization, season, account or import kind dismisses the previous selection. Reading the history requests job metadata.

The existing rollback operation remains the writer and retains its booking and audit checks. A reviewed historical job can differ from the current workspace job. Its result must leave another job's local workflow intact. The field-availability mock must reflect the existing SQL receipt so a successful rollback remains visible after another reload.

## Verification

- Exercise a real field CSV through apply, leave Data Import, reopen the history, cancel, then explicitly confirm rollback of the identified file. Verify the receiving facility view and the saved rollback outcome.
- Test the coach and field-availability receipts, shared registration job type, pagination, identical filenames, partial field rollback, retry after failure, and signed-in uploader, role, season and organization boundaries.
- Check keyboard access, confirmation focus, completion feedback and both themes. Run the repository's full gates.
