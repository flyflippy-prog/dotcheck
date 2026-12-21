# Interpreting dotcheck evidence

These semantics are from the v1.3.4
[CLI contract](https://github.com/flyflippy-prog/dotcheck/blob/v1.3.4/docs/compatibility.md).

## Verdicts and output

- Reader: 0 healthy, 1 unhealthy, 2 invalid input. Build/Run preserves native
  nonzero exits; do not interpret every runner exit 1 or 2 as a reader verdict.
  Timeout, capture/diagnostic limit and cancellation return 124, 125 and 130.
- Runner outcome identifies the primary classification: `passed`,
  `build_failed`, `tests_failed`, `test_run_failed`, `report_invalid`,
  `aborted`, `skipped_disallowed`, `diagnostics_exceeded`, `timeout` or
  `runner_failed`. Inspect the actual exit, fact, causes and conditions when
  present; outcome and exit selection are separate. A native exit of zero
  alone is insufficient.
- For a native Build/Run, `processTreeCompleted=true` confirms the owned tree
  is empty. False/null are not confirmation. Compact successful Run output
  intentionally omits this field and the run ID: absence is not a reported
  false/null. An actual zero exit with a consistent `passed` outcome and
  expected nonzero executed-test evidence can establish the intended check.
  If explicit cleanup evidence is needed or any required facts are omitted,
  inspect the dedicated journal; do not infer missing fields.
- Reader Summary JSON uses a numeric reports count; runner/inspection results
  use an array of report paths. Do not interchange the two.
- Use `--json --compact` only with Run Summary. Build uses `--json`.
  Run Summary defaults to compact text; `--full` requests detailed text.
  `--max-output-bytes` limits UTF-8 stdout (minimum 1024, including newline).
  It does not bound stderr. Compact/capped results omit fields; a missing
  field is not a zero count. Inspect saved evidence if `outputTruncated`,
  `hiddenRecords` or absent needed details indicate an incomplete view.
- `--top` limits rows, `--max-chars` bounds fields, and
  `--stack-lines` is only for Detail. `--filter` selects executed tests;
  `--test` selects diagnostic rows by literal case-insensitive substring.
  A filtered or missing diagnostic row cannot clear an overall failure.

## Inspect an existing report or journal

Use actual report paths. When establishing freshness, pass the actual start
timestamp with offset, not a guessed time. Example:

```bash
dotcheck --path private-evidence/run-001/results.trx --not-before "2026-12-18T08:30:00Z" --mode Summary --json
dotcheck --path private-evidence/run-001/results.trx --mode RunErrors --json
dotcheck --path private-evidence/run-001/results.trx --mode Skipped --json
dotcheck --run-id RUN_ID --journal-path private-evidence/build-001/runs.jsonl --mode Errors --json
dotcheck --run-id RUN_ID --journal-path private-evidence/build-001/runs.jsonl --check-reuse --json
```

- TRX counter mismatches, missing/empty reports, invalid input and run-level
  errors must not be a successful test gate. Report freshness checks timestamps;
  they cannot prove the current sources produced the report. Combined reports
  can include repeated attempts; summed durations are not parallel wall time.
- LastRun selects the latest started entry, including unfinished attempts.
  Prefer RunId. For a unique journal created for one known attempt, LastRun
  can recover the ID omitted from compact success. Verify the selected
  attempt's scope and completion. Inspection does not execute dotnet, repair
  records or upgrade an earlier failure to success.
- Check `reportVerification` for health/availability independently of
  `reportIdentityVerification` (matched/changed/unknown). Changed or unavailable
  evidence cannot establish the original run's exact report identity.
  A rechecked healthy TRX can still have changed identity; even if replay
  returns zero, do not claim it establishes the original run's exact evidence.
  A recorded build success is historical, not proof after edits.
- CheckReuse compares observed project and Git inputs; it cannot establish
  matching dependencies, generated files or output binaries, and does not
  authorize no-build/no-restore by itself.
- If compiler rows were not retained, report that diagnostics are unavailable,
  not that no warnings or errors occurred.

If evidence is incomplete, report what is confirmed, what remains unknown and
the smallest permitted follow-up. Obtain fresh verification after actual
changes when the task requires it.
