# dotcheck compatibility contract

This contract describes v1.4.0. For older installations use the [v1.3.3 contract](https://github.com/flyflippy-prog/dotcheck/blob/v1.3.3/docs/compatibility.md), [v1.3.0 contract](https://github.com/flyflippy-prog/dotcheck/blob/v1.3.0/docs/compatibility.md), [v1.2.0 contract](https://github.com/flyflippy-prog/dotcheck/blob/v1.2.0/docs/compatibility.md), [v1.1.0 contract](https://github.com/flyflippy-prog/dotcheck/blob/v1.1.0/docs/compatibility.md)
or the [v1.0.0 contract](https://github.com/flyflippy-prog/dotcheck/blob/v1.0.0/docs/compatibility.md). New options and fields are not a promise of availability
in earlier releases.

The baseline is captured PowerShell 1.1.2 source, SHA-256
`E0795C30A9E5F408911E20ABAEC2A1F9392D04640AD6B66E8C194AD4CD9AB7F1`.
Reference hashes are in `reference/manifest.json`. Its README is historical;
the tables below describe the .NET implementation. Verification commands are in
[development.md](development.md).

## CLI and output

Arguments accept case-insensitive PowerShell-style names and POSIX-style long
aliases. Actions, defaults, ranges,
JSON field types, reader decisions, native exit codes, and legacy journals are
preserved except for the deliberate fixes below. JSON uses stdout; heartbeats
report elapsed time on stderr. Diagnostic selection does not change the result.
Optional raw logs may contain secrets.

Starting in v1.2.0 (the `compactRun` capability and `-Full` in help),
`-Run` in Summary mode emits compact text by default. Use `-Full` for the
previous detailed text. `-Json` emits the full JSON contract and adding
`-Compact` selects the same outcome-specific summary fields as compact text.
Other modes keep their detailed output. Journal inspection can retrieve more
evidence from the same journal. Failure summaries include a run ID when the
journal record was saved. Successful summaries include nonzero warning counts.
Without a saved journal record, a failure summary can include the existing TRX
associated with the diagnostic or an available log path for follow-up inspection.

Stdout is UTF-8. When `-MaxOutputBytes` would be exceeded, text or JSON is
re-rendered with the verdict, reason and run ID when available. `hiddenRecords`
counts omitted listing rows, report paths, error entries, captured diagnostic
lines and help lines, including rows already omitted by `Top`. Counts can include
parallel representations of the same evidence. The final newline counts toward
the limit. The limit affects stdout only and preserves the exit code.
Compact responses prioritize process state, causes, diagnostic counts, counter
differences and compiler location before long messages. Compiler locations
retain their directories where possible. A diagnostic row whose full contents
were omitted counts as hidden even if some of its fields fit. A truncated
response keeps the verdict and exit, `reportVerification`, a computed
`reportIdentityVerification`, `processTreeCompleted` when it is false or null,
and the primary report code. These survive the 1024-byte minimum. A truncated
response of a payload without a status (help or version) has no status.

## Run evidence

[Runner and report rules](#native-execution) · [Reader exits](#reader) · [Journal replay](#journals) · [JSON outcomes](#json-and-outcomes)

`-Run` reads only the TRX files announced by its own process output; it never
picks files from a directory by timestamp. Freshness checks still apply.

- VSTest: paths from `Results File:` lines, modules from
  `Test run for <dll> (.NET…,Version=v…)` lines on stdout. Such a line in an
  unknown form leaves the set unverified. Each such line counts as one
  execution of its module; a repeated `Results File:` path counts once.
- MTP: the artifact list of the last `Test run summary:` block, modules from
  `Running tests from` lines. The block needs a known result line and the
  `total`, `failed`, `succeeded` and `skipped` counters, ended by `duration`.
  A cut, damaged or retried (`total: 2 (+1 retried)`) summary is not replaced
  by an earlier one.

Announced files must stay inside an explicit or automatic results directory
without crossing a link below it. A directory is not accepted as a report.
With native exit 0, executed tests are linked through
`UnitTestResult@testId`, `UnitTest@id` and `storage`, and the resulting
assemblies must match the observed modules. For VSTest, the number of reports
containing tests of a module must equal the number of its executions: fewer is
incomplete and more is unverified. A filtered VSTest run can include an empty
TRX when its single warning explicitly identifies the requested filter and
a module started exactly once, with results in another report. Replay requires
the recorded digest for each such empty file. The order of
lines from parallel modules does not matter. For MTP, the summary counters
must equal the sums of the report counters. `Passed!` allows no failed test,
`Zero tests ran` allows no failed or succeeded test (SDK 10 prints it for an
all-skipped run), and a `Failed!` or minimum-test-policy result contradicts a
zero native exit. Failures use the existing `reportErrors` and `fact` fields
with exit 2 and `outcome=report_invalid`:

| Code | Meaning |
|---|---|
| `missing_trx` | No announced report, or an announced report is missing |
| `report_set_incomplete` | Modules, executions or totals contradict the reports |
| `report_set_unverified` | The set cannot be checked: a clipped or unfinished announcement, no module or `storage`, an ambiguous case-only match, a path outside the results directory, or a safety limit |
| `no_tests` | Empty selection, unexplained empty report, or an explicitly empty MTP module |

A native nonzero exit, timeout, cancellation and ownership failures keep their
existing priority. With them, a set code is listed in `reportErrors` without
changing `outcome` or `fact`. Report-file errors keep their specific codes. The
set check does not apply to `-Path` or journal replay; replay preserves the
recorded failure. Link limits are 1,000,000 distinct test ids per report,
16 MiB of non-GUID ids, 4096 modules, and 1,048,576 characters of distinct
`storage` values kept for the whole run.

Process output is not authenticated. In a shared results directory, another
process writing the same assembly with the same number of tests and a
different filter cannot be detected; give concurrent writers separate
directories. Verified formats are VSTest with MSTest, xUnit and NUnit
adapters and MTP with MSTest.Sdk 4.5.3 on SDK 10.0.405 and 11.0.101.
Executed tests whose definitions carry no `storage` make the run report
`report_set_unverified`.

Reader exits are 0/1/2 for healthy/failure/invalid. Missing or invalid reports,
aborted runs, and run-level errors cannot establish success. Timeout,
output/diagnostic limits, and cancellation return 124/125/130.

## Reader

The XML reader rejects DTDs/external entities, unsupported hierarchical results,
inconsistent counters, and reports outside size/count limits. `-NotBefore` checks
file and report freshness. TRX stdout/stderr are not displayed. Aggregated counts
include separate attempts; summed durations are not wall time.
Counter mismatches report differences between `ResultSummary/Counters` and
`Results/UnitTestResult` rows. The list has at most five entries per retained
report. Each difference has a logical `counter`, numeric `summary` and numeric
`rows`. `failed` groups Failed, Error, Timeout and Aborted. `notExecuted`
groups NotExecuted and Skipped. `other` is the residual from summary total
and the count of other row outcomes. This retains the reader's existing grouping.

## Native execution

Native arguments use `ProcessStartInfo.ArgumentList`, without shell interpolation.
On Linux, `dotnet` and `git` are resolved in PATH order. Empty PATH entries
are skipped. A candidate must exist and be executable by the current process.
Symbolic links to executable targets are accepted.
VSTest runs in the published smoke gate. The separate Microsoft.Testing.Platform
smoke runs on Windows x64 at release and in the Ubuntu 26.04 x64 package job.
It uses the SDK pinned by the checkout and MSTest.Sdk 4.5.3 (MTP and TRX report
extension 2.5.3). It checks passing, failing and unmatched filters and rejects
replay of a recorded success whose TRX has been removed. Ubuntu 24.04 and the
restricted Docker profile run the VSTest checks.
Relative results paths resolve from the caller's current directory.
Without `-ResultsDirectory`, VSTest keeps its own layout. MTP, including
Auto selection, receives a new `dotcheck-*` directory under the system temp
directory for every run. Its reports stay there for replay until the operating
system or the user removes them; dotcheck never deletes them. Pass an explicit
directory for long-term retention. If the temporary directory cannot be
created, the run stops before launch with exit 2 and
`condition=results_directory_unavailable`.
The worktree lock refuses competing dotcheck runs immediately. Linux lock keys
resolve existing symbolic links and preserve path case. Linux worktree and
journal locks coordinate processes with the same UID and network namespace.
Identical `-LockRoot` values in different network namespaces do not share a
lock. Separate build outputs and journals or coordinate access externally
when containers share them.
Independent native dotnet commands are outside that lock.

Windows jobs own native descendants. Timeout, cancellation, parent death, and
capture limits trigger owned-process shutdown with bounded pipe draining.
`SIGTERM` requests cancellation on Linux. A Linux x64 subreaper worker keeps
the worktree leased through shutdown and confirms that no children remain.
`processTreeCompleted=true` requires confirmation; false and null are distinct.
Starting in v1.3.1, the worker checks `setsid`, subreaper registration, `waitpid` and both pidfd
operations before starting the native command. Startup failures return exit 2
with `outcome=runner_failed` and `processTreeCompleted=null`. A failed
mechanism reports its own `owned_worker_*` condition; handshake EOF and timeout
report `owned_worker_start_failed`.

## Journals

New records use schemaVersion=1 and GUID runId; supported legacy timestamps remain
readable. Started is persisted before native startup/lock refusal, finished after
reporting. Failed persistence fails the action. Reads and writes share a separate
bounded mutex and size-limited snapshot protocol.

`LastRun` selects the last started entry, including unfinished runs. Inspection
never launches dotnet, repairs a journal, or clears a recorded failure. Available
TRX is rechecked; recorded build success does not verify current sources.
New records keep the tool build ID, runtime ID and build mode and preserve the
requested project, runner, configuration and framework. Additional native
arguments are represented by a count. Run provenance includes the SHA-256 of
an explicit project or solution file when readable, Git HEAD and a dirty flag
when observable, and an SDK version observed via a bounded `dotnet --version`
probe in the native invocation directory. This is a separate observation prior to
execution. An empty framework denotes no explicit selection. Git status
includes untracked entries and does not account for ignored inputs.

Readable TRX has a SHA-256 of the bytes parsed for that attempt. A valid TRX GUID
is also retained when present. Replay adds `reportIdentityVerification` when
fingerprints exist, with `matched`, `changed` or `unknown`. It keeps the
health and exit semantics of `reportVerification`. A matched fingerprint confirms
identity of the parsed bytes, not test success or current source validity.
The journal and referenced report files must remain accessible; a GUID alone
is not sufficient for replay on another machine. Linux treats Windows absolute
paths in a saved journal as unavailable. Linux compares report paths with case
preserved. Directory inspection accepts `.trx` in any case. Native fallback
enumeration and cleanup on Linux match lowercase `.trx`. `-CheckReuse` compares
only recorded project and Git observations and marks `noBuild` and `noRestore`
unknown because resolved dependencies, imported MSBuild inputs, generated files
and build outputs are unverified. It never replaces explicit caller flags.

Malformed/duplicate records and inconsistent metadata are rejected, subject only
to the specific historical orphan exception implemented in Journal.cs.

## Cleanup and installation

Cleanup removes eligible top-level TRX only, after native processes stop. Locked
files and reparse paths are protected. `KeepReports=0` removes all eligible reports;
logs, attachments, and directories remain untouched.
Linux skips symbolic links and honors cooperating file locks. Unix permits unlinking
files opened by programs that don't participate in file locking.

Windows Install/Uninstall modifies owned registration without copying executables
or deleting files. WinGet uses separate package-manager ownership; see
[winget.md](winget.md).

## Complete CLI inventory

Names are case-insensitive. PowerShell-style `-Name` is preserved, with `--Name`
also accepted. Since v1.3.3, `--kebab-case` is accepted for long options
(for example, `--max-log-mib`). Put dotcheck options before `--dotnet-args`.
Within that array, `--no-build`, `--no-restore` and `--results-directory`
remain native overrides and are rejected. Short aliases are `-p` / `--p` for Path and `-h` / `--h` / `-?` / `--?` for Help. Quote question marks in shells that expand wildcards.
Native argv does not run PowerShell's
parameter binder: arrays use separate tokens or repeated Path/DotnetArgs, while
`a,b` is a literal filename. With no action, the CLI reads Path. Help supports
an action context. Active Build/Run/Clean/Install/Uninstall/LastRun/RunId actions
are mutually exclusive.

Switch values: absent=false, `-Json`=true, `-Json:true`, `-Json:false`; PowerShell
may also pass `'-Json:$true'`/`'-Json:$false'` as literal argv. Do not pass a switch
value as a separate token. Unknown names and invalid modes return exit 2.

| POSIX long option | PowerShell-style option | Default / range / purpose |
|---|---|---|
| `--path` | `-Path` | []; literal files/directory/array |
| `--mode` | `-Mode` | Summary; Failed, Skipped, Slow, Detail, RunErrors; runner/journal also support Errors and Warnings |
| `--test` | `-Test` | ''; case-insensitive literal substring; required with Detail; forbidden with Summary/RunErrors/Errors/Warnings |
| `--top` | `-Top` | 5; 1..100 |
| `--max-chars` | `-MaxChars` | 350; 32..4096 |
| `--max-output-bytes` | `-MaxOutputBytes` | no cap by default; 1024..2147483647 UTF-8 stdout bytes including newline |
| `--stack-lines` | `-StackLines` | 0; 0..20, Detail only |
| `--json`, `--recurse`, `--fail-on-skipped` | `-Json`, `-Recurse`, `-FailOnSkipped` | false |
| `--compact` | `-Compact` | false; requires Run, Json and Summary where capability compactRun is available |
| `--full` | `-Full` | false; use with Run text to show detailed output |
| `--help` | `-Help` | false |
| `--version` | `-Version` | `--version` or `-Version`, optionally with `-Json` and `-MaxOutputBytes` |
| `--install`, `--uninstall`, `--build`, `--run`, `--clean`, `--last-run` | `-Install`, `-Uninstall`, `-Build`, `-Run`, `-Clean`, `-LastRun` | false |
| `--project` | `-Project` | .; file or directory; Build/Run |
| `--configuration` | `-Configuration` | Debug |
| `--framework`, `--filter` | `-Framework`, `-Filter` | ''; Filter selects executed tests |
| `--runner` | `-Runner` | Auto; Auto/VSTest/MTP, case-insensitive |
| `--no-restore`, `--no-build` | `-NoRestore`, `-NoBuild` | false; Build forbids NoBuild |
| `--dotnet-args` | `-DotnetArgs` | []; managed arguments are forbidden; arrays end at the next known option |
| `--timeout-seconds` | `-TimeoutSeconds` | 600; 1..86400 |
| `--results-directory`, `--log-path`, `--journal-path` | `-ResultsDirectory`, `-LogPath`, `-JournalPath` | ''; relative to CWD; journal parent must exist |
| `--run-id` | `-RunId` | ''; GUID or legacy ISO startedUtc |
| `--check-reuse` | `-CheckReuse` | false; journal inspection only |
| `--heartbeat-seconds` | `-HeartbeatSeconds` | 0; 0..86400; Build/Run only |
| `--reason` | `-Reason` | ''; nonempty for journal execution; displayed text is bounded/redacted |
| `--lock-root` | `-LockRoot` | ''; nearest .git ancestor of the project, otherwise the project directory |
| `--max-warning-diagnostics` | `-MaxWarningDiagnostics` | -1; -1..2147483647; -1 disables the threshold |
| `--keep-reports` | `-KeepReports` | 10; 0..10000 |
| `--max-log-mib` | `-MaxLogMiB` | 64; 1..1024; total native capture / journal snapshot |
| `--not-before` | `-NotBefore` | null; ISO/offset preferred, invariant culture first then current culture; local timezone if omitted; comparisons in UTC |
| `--max-files` | `-MaxFiles` | 100; 1..10000 |
| `--max-file-mib` | `-MaxFileMiB` | 128; 1..1024 |

Scalar parameters cannot be repeated. The native executable accepts exact names,
not PowerShell unique-prefix binding or common parameters such as Verbose.
This is an explicit shell-migration boundary; functional source parameters are
preserved. Ranges are checked before inputs are processed. Arrays and booleans
are passed as argv without shell evaluation. There is no PowerShell wrapper.

`Runner Auto` reads the nearest global.json from caller CWD, matching the captured
source. MTP receives --project/--solution and -- --report-trx. The runner and
TRX extension combination has a separate smoke gate. Native dotnet selects the SDK;
dotcheck does not replace the user's global.json. VSTest keeps quiet, -m:1,
/nodeReuse:false, --tl:off, TRX, and console minimal loggers.

## JSON and outcomes

| Surface | Preserved fields and semantics |
|---|---|
| Reader Summary | status, reports (number), total/passed/failed/skipped/other/runErrors (numbers); optional sumReportSeconds; invalid/errors only for input failures |
| Reader listings | status, reports, matched, omitted, items[]; optional unranked; row fields report/test/outcome/seconds/message/stack/truncated depend on mode |
| Input errors | status=invalid, error; invalid_arguments may contain diagnostic with message/argument/value/minimum/maximum; user strings are not echoed |
| Runner | phase, status, exit, nativeExit, seconds, outcome, runId, processTreeCompleted (null/false/true), warningDiagnostics; optional errorDiagnostics, condition, reportErrors, items, omitted, diagnostics, log, maxWarningDiagnostics |
| Test runner | reports is an array of absolute paths; total/passed/failed/skipped/other |
| Additive runner evidence (1.1.0+) | childExit (observed integer or null), nativeSeconds, fact, causes[], secondaryConditions[], reportIssues[] with optional counterDifferences[], journalRecorded, nextCommand, provenance, reportIdentities[] |
| Version (1.1.0+) | toolVersion, buildId (string or null), runtimeId, buildMode, capabilities[] |
| Journal inspection | runId, startedUtc, status, outcome, reportVerification, exit; recordedExit for finished runs; metadata, reports[], optional inspection/recordedDiagnostics/diagnosticsAvailable/logAvailable/startEventMissing |
| Cleanup | deleted, skipped; exit 1 if files were skipped |
| Setup | status installed/uninstalled, path, changed, restartShell |

Do not confuse the reader's numeric reports field with the reports array in
runner/inspection results. Missing optional fields do not mean zero. Unfinished
inspection uses exit 1, status unconfirmed, outcome unfinished, and verification
not_attempted. Verification values checked/failed/unavailable/not_applicable
retain their original meanings. New journal entries use schemaVersion=1,
the artifact's toolVersion, and GUID runId. Legacy timestamps remain supported. Unicode
JSON escaping may differ textually; compare JSON values and types.

In v1.1.0 the first applicable row determines the outcome. The result retains all supported
causes in priority order, including policy failures alongside native or report
failures.

| Priority | Evidence | Outcome |
|---|---|---|
| 1 | Timeout | timeout |
| 2 | Cancellation, capture limit or capture error, startup or ownership failure | runner_failed with the specific condition |
| 3 | Compiler errors | build_failed |
| 4 | TRX run outcome Aborted | aborted |
| 5 | Missing, invalid, incomplete, unverified or otherwise unconfirmed TRX | report_invalid |
| 6 | Valid TRX with a run-level error or unsuccessful run without failed rows | test_run_failed |
| 7 | Valid TRX with failed rows or other unsuccessful outcomes | tests_failed |
| 8 | Unexplained nonzero native exit | build_failed for Build, test_run_failed for Run |
| 9 | FailOnSkipped rejected valid skipped results | skipped_disallowed |
| 10 | Warning diagnostics exceeded the configured threshold | diagnostics_exceeded |
| 11 | All checks passed | passed |

Outcome selection is independent of exit selection. Native nonzero exits take
precedence over report exits. With a successful child, reader exit 2 takes
precedence over policy or test failure exit 1. Timeout, capture limit and Ctrl+C
keep codes 124, 125 and 130 respectively. Diagnostic selection cannot clear a
failure. A Detail query with no matching rows returns `test_not_found` and exit 2
when the report is otherwise valid.
The historical `nativeExit` can carry a wrapper exit for a stopped action. Use
`childExit` for the process exit observed before wrapper adjudication. Warning
and skip policies can now be the primary outcome, and `tests_failed` requires
evidence from valid TRX rows. A journaled failure gives a PowerShell command
to read available evidence from the same run.

## Deliberate fixes and mechanical adaptations

| Difference from captured source | Rationale, contract, and regression evidence |
|---|---|
| Helper handshake closes the Process.Start -> Assign race | Native dotnet starts only inside the job. Before the handshake, the worker exits on stdin EOF or after 10 s; parent death cannot leave an untracked native spawn. process-gates early/delayed/runner kill |
| Root exit is handled BEFORE full pipe draining | The captured runner could wait for inherited pipes until timeout. The new runner stops the job, checks its active count, then allows at most 2 s for drains plus 1 s cancellation. parentkill/pipes gates |
| Chunk-based capture; native lines over 8192 characters are omitted entirely | ReadLineAsync could accumulate an unbounded single line. Aggregate UTF-8 capture is bounded; flood/longline regression. An oversized line cannot expose a partially displayed credential |
| Compiler error + native exit 0 -> failure 1 | The oracle could return pass with outcome=build_failed. This confirmed fail-open defect is not mandatory compatibility. Simulator compilerzero and contract-regressions evidence |
| Managed MSBuild property/response-file bypasses are forbidden | The captured regex allowed -p:Configuration, VSTestTestCaseFilter, and response files. These override managed options or hide arguments. Regressions include property lists and @file; ordinary custom arguments remain literal |
| Contradictory saved success metadata is rejected | exit=0 with outcome!=passed or nativeExit!=0 is rejected; duplicate JSON keys are rejected. Synthetic journal regressions, without general tolerance of damaged records |
| Cleanup does not replace an earlier signed failure with 1 | On revalidation with tree=false, an earlier nonzero exit is preserved; a healthy record becomes failure. Failures cannot improve |
| Native Install/Uninstall | User/process environment transaction through an abstraction; metadata ownership, rollback, foreign markers preserved. No profiles/aliases/functions or ps1 file. Registration is tested separately from package-manager installation |
| Clean also rejects reparse ancestors | A junction/child cannot bypass target checks. Junction and file-symlink behavior is verified in Windows CI |
| Report discovery skips reparse directories | Recursive traversal does not escape the input directory tree; literal file paths remain supported |
| Distinct compiler diagnostics are capped at 65,536 | Full SHA-256 value keys replace allocated hex strings. Exceeding the cap fails closed with exit 125 and condition=diagnostic_limit, independently of MaxLogMiB; process regression verifies bounded output and completed ownership cleanup |
| Duplicate Results File announcements do not exhaust MaxFiles | The limit counts distinct paths rather than repeated announcements of the same TRX; behavioral regression with MaxFiles=1 |
| Runner reports come only from the current run's announcements | The captured runner fell back to fresh directory contents and accepted unrelated or partial report sets. Module and total verification replaces that fallback; evidence-regressions, runner-smoke and mtp-smoke |
| Trailing directory separators share the same worktree lock | Normalize the directory key before hashing; two-process regression verifies immediate refusal rather than concurrent output access |
| Additional contradictory journal metadata is rejected | A saved PASS cannot contain failed/other tests or compiler errors. When all five test counters exist, their sum must match total without overflow. Partial legacy metadata remains supported; focused journal regressions verify rejection and a consistent success |
| Oversized diagnostic values are omitted | Inputs longer than 32,768 characters are replaced before redaction. Source-generated redaction regexes have finite timeouts; no oversized prefix is emitted |
| JSON serialization is reflection-free | Source-generated metadata covers concrete contract value types. Optional fields, nulls, signed exits, numeric types, and Unicode values retain their JSON meanings; managed builds also disable reflection fallback |
| Help/text rendering | Mode meanings and bounded diagnostics are preserved; Help text and line formatting are adapted to the executable. JSON is the machine contract. Text listings show health; parse errors do not expose arguments |

Reader ordering was restored to culture-sensitive FullName ordering, matching
Sort-Object. Builds enable globalization so Windows locale collation is available.
The differential gate checks that Unicode report filenames keep baseline ordering.
