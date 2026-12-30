# Changelog

This changelog records user-facing changes and compatibility notes for dotcheck.

## Unreleased

### Changed

- Later default MTP runs try to remove completed temporary reports after seven
  days. Use `-ResultsDirectory` for long-term retention and journal replay.

## 1.4.0

### Fixed

- `-Run` no longer accepts TRX found by timestamp in a results directory, a
  report set missing started modules, a second VSTest report without a second
  execution, or an MTP summary that is cut or differs from the reports. New
  codes: `report_set_incomplete`, `report_set_unverified`.
- MTP runs without `-ResultsDirectory` find their reports.
- Bounded output keeps `reportIdentityVerification` and an unconfirmed
  `processTreeCompleted`.

### Compatibility

- MTP without `-ResultsDirectory` writes to a new temporary directory per run.
- VSTest accepts a partial filter when each empty report confirms the filter
  matched no tests in its module and another report contains results.
  An empty selection or empty MTP module still fails with `no_tests`.
  Retried MTP tests that recover can report
  `report_set_incomplete`.

## 1.3.5

### Changed

- Speed up TRX inspection by parsing durations only for matching Slow results,
  skipping subtree readers for self-closing results, avoiding temporary arrays
  in outcome checks and splitting diagnostic lines only for stack traces.

## 1.3.4

### Added

- Publish signed SLSA build provenance using GitHub Artifact Attestations for
  both release archives and their companion SHA-256 files. Verify the exact
  source tag, commit, release workflow and GitHub-hosted runner before creating
  a release draft.
- Document independent provenance verification with GitHub CLI.

### Changed

- Refine CLI internals, including typed synchronization for native diagnostic
  capture and more explicit private state. No new CLI options or journal schema
  changes are introduced.

### Compatibility

- Windows x64 and Ubuntu 24.04/26.04 x64 distribution formats and installation
  commands remain unchanged. Authenticode signing is not part of this release.
- Earlier published releases are not rebuilt or retroactively attested.

## 1.3.3

### Added

- Accept POSIX-style long option aliases such as `--max-output-bytes` and
  `--journal-path` alongside existing spellings.
- Document installation via Mise and verify published Linux packages on Ubuntu
  24.04 and 26.04.

## 1.3.2

### Changed

- Update the NativeSmoke test harness to Microsoft.NET.Test.Sdk 18.13.0.

## 1.3.1

Harden Linux startup in restricted containers and agent sandboxes.

### Fixed

- Check that the isolated Linux worker can wait for children before allowing
  native execution. A denied wait operation, including persistent interruption,
  now fails at startup instead of leaving the worktree leased indefinitely.
- Report distinct startup conditions for unavailable session creation,
  subreaper registration, waitpid, pidfd opening and pidfd signaling.
  Handshake failures report `owned_worker_start_failed` rather than an
  apparent failure to find or run dotnet.

### Compatibility

- Startup refusals return exit 2 with `outcome=runner_failed` and
  `processTreeCompleted=null`. Existing cleanup confirmation and lease
  guarantees remain in place.
- Document Linux system libraries, including ICU, and the need for external
  coordination when containers in different network namespaces share outputs
  or journals.
- Add a restricted non-root Docker regression gate for the standalone package,
  startup denials and a late signal denial. Real VSTest execution remains
  covered by the Ubuntu verification jobs.

## 1.3.0

- Add a self-contained x64 archive for Ubuntu 24.04 and 26.04 with VSTest execution, TRX and
  journal inspection, and cleanup of owned processes.
- Preserve case-distinct Linux report paths and generate Bash replay commands.

## 1.2.0

A concise first response for .NET test runs, with detailed diagnostics available
on demand from saved evidence.

### Added

- `-Run -Full` requests the previous detailed text format.
- `-Run -Json -Compact` requests outcome-specific summary fields in JSON.
- `--version -Json` advertises the `compactRun` capability.

### Changed

- `-Run` in Summary mode now defaults to compact text. Successful summaries
  retain nonzero warning counts; failures retain the verdict, actionable facts
  and a saved run ID when available.
- Compact summaries preserve relevant secondary causes, counter differences,
  compiler codes and locations, and process-state information. Under
  `-MaxOutputBytes`, short facts are considered before long messages.
- Without a saved journal record, a compact failure can identify an existing
  diagnostic TRX by its exact path or an available log for follow-up inspection.

### Compatibility

- Text consumers that expect the previous Summary layout should add `-Full`.
  Plain `-Json` retains the full JSON contract; explicit diagnostic modes stay
  detailed. Output selection does not change native execution, exit semantics
  or journal schema 1.
- The release remains a self-contained managed Windows x64 ZIP with .NET 11.
  No general token-saving or speedup claim is made.

[Usage](docs/usage.md) · [Compatibility contract](docs/compatibility.md)

## 1.1.0

Start triage from the failed check's first response and revisit the same
attempt from its journal.

### Added

- Failed journaled runs include a diagnostic fact and a PowerShell command to
  read the saved attempt by `runId`.
- `-MaxOutputBytes` limits UTF-8 stdout. A compact response preserves the verdict,
  reason, run ID and count of hidden records when the cap is reached.
- `--version -Json` identifies the executable and reports its capabilities.
  New journals retain tool build identity, SDK and Git observations and TRX hashes.
- `-CheckReuse` compares recorded project and Git observations. Reuse eligibility
  remains `unknown` when resolved dependencies and build outputs are unverified.

### Fixed

- A warning threshold rejection reports `diagnostics_exceeded`, a skip policy
  rejection reports `skipped_disallowed`, and an unexplained nonzero native exit
  with healthy TRX reports `test_run_failed`.
- TRX counter mismatches identify the report and show summary and result-row
  counts for each affected counter.
- Report ordering follows Windows locale collation for Unicode filenames.

### Compatibility and distribution

- Existing JSON field types, native exit precedence and journal schema 1 remain
  supported. Integrations that branch on `outcome` should handle the corrected
  outcomes listed above.
- The Windows x64 ZIP includes the .NET 11 runtime. Build and Run use the
  project's SDK. Filtered MTP with its TRX extension has a separate smoke gate.

[Usage](docs/usage.md) · [Compatibility contract](docs/compatibility.md)

## 1.0.0 — 2026-10-21

First public release of dotcheck for automated Windows x64 build and test checks.

### Features

- Self-contained .NET 10 CLI for Windows x64 with no PowerShell runtime dependency.
- Build/test execution with bounded diagnostics, native exit codes, timeouts,
  cancellation, worktree locking, and Windows process-tree ownership.
- TRX validation and inspection, legacy journal reading, and explicit report cleanup.
- Apache-2.0 licensing with separate Microsoft .NET license materials.

### Compatibility and distribution

- Retains the PowerShell-style CLI and introduces journal schema 1 with support
  for legacy journal timestamps.
- Rejects inconsistent reports and saved results, compiler errors reported with
  native exit 0, and attempts to override managed build options.
- Distributes a managed ZIP and companion SHA-256 file. Windows x64 managed and
  Native AOT were covered by the verification suite. VSTest was the verified
  runner for this release.

[Published release and checksums](https://github.com/flyflippy-prog/dotcheck/releases/tag/v1.0.0)
