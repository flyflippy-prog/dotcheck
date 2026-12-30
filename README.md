# dotcheck

**Run .NET builds and tests. Get concise, trustworthy results.**

dotcheck is a lightweight CLI for AI coding agents, developers, and CI.
Limit how much output reaches your terminal or agent's context, check test
reports against the current run, and investigate failures from saved results.

[![Release](https://img.shields.io/github/v/release/flyflippy-prog/dotcheck)](https://github.com/flyflippy-prog/dotcheck/releases/latest)
[![CI](https://github.com/flyflippy-prog/dotcheck/actions/workflows/ci.yml/badge.svg)](https://github.com/flyflippy-prog/dotcheck/actions/workflows/ci.yml)
[![License](https://img.shields.io/badge/license-Apache--2.0-blue)](LICENSE)
[![WinGet](https://img.shields.io/winget/v/flyflippy.dotcheck)](docs/installation.md)

**Windows x64 · Ubuntu x64 · Self-contained executables**

[Quick start](#quick-start) · [Coding agents](#coding-agents-run-once-investigate-the-evidence) · [Usage guide](docs/usage.md) · [CLI reference](docs/compatibility.md) · [Latest release](https://github.com/flyflippy-prog/dotcheck/releases/latest)

## Run once. Investigate without rerunning.

A focused test run in this repository with dotcheck v1.4.0 on Windows:

```bash
dotcheck --run --project tests/NativeSmoke/NativeSmoke.csproj --filter "FullyQualifiedName!~Failure"
```

```text
PASS passed exit=0 total=1 passed=1 failed=0 skipped=0 other=0 warningDiagnostics=1
```

For a failure, try these two questions with the [synthetic TRX](tests/fixtures/failed.trx).

Which test failed?

```bash
dotcheck --path failed.trx --mode Failed --top 1
```

```text
FAIL matched=1 omitted=0
test=Synthetic.Fail
```

What was the error, and where did it happen?

```bash
dotcheck --path failed.trx --mode Detail --test Synthetic.Fail --top 1 --stack-lines 2
```

```text
FAIL matched=1 omitted=0
test=Synthetic.Fail | outcome=Failed | message=password=[redacted] Assertion failure | stack=at Synthetic.Fail() | at Synthetic.Run()
```

Both commands read the same saved report and return exit code 1 because the
test failed. [Try it without a project or SDK](#try-it-without-a-project-or-sdk).

## Why dotcheck?

| Feature | What you get |
|---|---|
| Compact diagnostics | Short summaries and focused compiler errors. |
| Report verification | Check TRX against runner output for missing or inconsistent results. |
| Multi-report analysis | Combine results across projects and target frameworks. |
| Bounded output | Set a UTF-8 stdout budget for agents and scripts. |
| JSON and exit codes | Make CI decisions from structured results. |
| Run history | Revisit a recorded run and detect changed reports. |
| Process management | Set timeouts and track child process cleanup. |

## Quick start

Starting with v1.3.4, verify the origin of release downloads using
[GitHub Artifact Attestations](docs/installation.md#verify-build-provenance).

### Windows x64 via WinGet

Install from the official WinGet community catalog:

```powershell
winget install --id flyflippy.dotcheck --exact --source winget
```

Open a new terminal and run `dotcheck --version`. For an existing WinGet
installation, use `winget upgrade --id flyflippy.dotcheck --exact --source winget`.

### Ubuntu x64 via Mise

With [Mise](https://mise.jdx.dev/) installed and the required Ubuntu system
libraries available, install directly from GitHub Releases (no registry entry required):

```bash
mise use -g github:flyflippy-prog/dotcheck@latest
mise exec -- dotcheck --version
```

See the [installation guide](docs/installation.md#linux-x64) for prerequisites,
version pinning, upgrades, removal and manual downloads. For manual Windows
installation, replace `dotcheck` with the extracted executable path when
setting `$dc` below. Report and journal inspection are self-contained. Build and Run
use your project's SDK.

### Try it without a project or SDK

Download a synthetic failing TRX fixture and inspect it twice:

```powershell
Invoke-WebRequest -Uri 'https://raw.githubusercontent.com/flyflippy-prog/dotcheck/v1.0.0/tests/fixtures/failed.trx' -OutFile .\failed.trx
$dc = 'dotcheck' # Use the extracted executable path for a manual installation.
& $dc -Path .\failed.trx -Mode Failed -Top 1
& $dc -Path .\failed.trx -Mode Detail -Test Synthetic.Fail -Top 1 -StackLines 2
```

Compare the results with [the example above](#run-once-investigate-without-rerunning).

### Use it in your project

Choose one command for your task and replace the example paths and test names:

```powershell
$dc = 'dotcheck' # Use the extracted executable path for a manual installation.
& $dc -Build -Project .\src\App\App.csproj
& $dc -Run -Project .\tests\App.Tests\App.Tests.csproj
& $dc -Run -Project .\tests\App.Tests\App.Tests.csproj -Filter 'FullyQualifiedName~OrderTests'
```

Run normally builds the project itself; use Build separately when compilation
is the question. Keep the TRX paths from the run, inspect saved evidence, fix
the code, then run appropriate tests again to verify the fix.

dotcheck can also inspect TRX from another tool or CI job. It does not replace
the compiler, test framework, debugger or CI system.

## Coding agents: run once, investigate the evidence

Codex, Claude Code, Gemini CLI and JetBrains Junie can use the same CLI commands.
[Copy the AGENTS.md instructions](#complete-section-to-copy-into-agentsmd).

For agents that support [Agent Skills](https://agentskills.io/), use the
[portable .NET build and test diagnostics skill](docs/agent-skill.md). It
covers execution, saved evidence, failure diagnosis and native fallback.
The instructions below also work without skill support.

For `AGENTS.md` or `CLAUDE.md`, start with this instruction. The
[complete agent guidance](#complete-section-to-copy-into-agentsmd) covers
output limits, runner selection and sandbox requirements.

> Use `dotcheck --build --project App.csproj` for build diagnostics or
> `dotcheck --run --project Tests.csproj` for tests. Check the exit code.
> Inspect saved results with `dotcheck --path results.trx`. If JSON reports
> `outputTruncated`, inspect the saved evidence before drawing conclusions
> about omitted diagnostics.

Starting in v1.2.0, `-Run` defaults to compact Summary text. Use `-Full` for the
previous detailed text, `-Json` for full structured output, or `-Json -Compact`
for concise structured facts. Explicit diagnostic modes remain detailed.

With v1.1.0+, `-MaxOutputBytes` bounds UTF-8 stdout (minimum 1024 bytes including
the final newline). Compacted JSON retains the verdict, reason and run ID when
available, and reports `outputTruncated` and `hiddenRecords`. Heartbeats stay on stderr.

```powershell
New-Item -ItemType Directory -Force .\private-results | Out-Null
& $dc -Run -Project .\tests\App.Tests\App.Tests.csproj -JournalPath .\private-results\runs.jsonl -Reason 'Investigate test failure' -MaxOutputBytes 4096
```

If the run fails, select the returned `runId` with `-RunId` and the same journal.
For example (replace the placeholder with the returned ID):

```powershell
& $dc -RunId '<run-id>' -JournalPath .\private-results\runs.jsonl -Mode Failed
& $dc -RunId '<run-id>' -JournalPath .\private-results\runs.jsonl -Mode Detail -Test OrderValidation -Top 1
```

Full JSON also provides `nextCommand` when available. This excerpt from a developer-recorded
v1.1.0 synthetic failure is not the complete JSON response:

```json
{
  "outcome": "tests_failed",
  "nativeExit": 1,
  "exit": 1,
  "journalRecorded": true,
  "fact": "ExplicitlySelectedFailure: Assertion failed. Synthetic intentional native test failure"
 }
```

Replay returned `reportVerification=failed`, `reportIdentityVerification=matched`
and exit 1. The saved report records a failure, and its content matches the stored
fingerprint. A run ID alone does not transfer evidence; another agent needs the
journal and access to TRX at its recorded paths.

Selecting fewer diagnostics can reduce context clutter and avoid re-execution
solely to inspect existing results. Actual token consumption depends on the
tokenizer, output and integration. dotcheck does not guarantee token or cost
savings, faster builds, or faster tests.

See the [complete AGENTS.md section](#complete-section-to-copy-into-agentsmd)
and [CI examples](docs/usage.md#use-results-in-ci-and-scripts).

## Release compatibility

This source tree targets v1.4.0. See the [latest published release](https://github.com/flyflippy-prog/dotcheck/releases/latest) for availability.

From v1.3.3, Bash and other shells can use long aliases such as
`dotcheck --path results.trx --mode failed --max-output-bytes 4096`.
Both styles work in Bash and PowerShell. Choose one of these equivalent commands.

```text
dotcheck --path results.trx --mode Failed --top 1
dotcheck -Path results.trx -Mode Failed -Top 1
```

[All option names and aliases](docs/compatibility.md#complete-cli-inventory).
For older installations, use the versioned documentation for [v1.3.3](https://github.com/flyflippy-prog/dotcheck/tree/v1.3.3), [v1.3.0](https://github.com/flyflippy-prog/dotcheck/tree/v1.3.0), [v1.2.0](https://github.com/flyflippy-prog/dotcheck/tree/v1.2.0), [v1.1.0](https://github.com/flyflippy-prog/dotcheck/tree/v1.1.0) or [v1.0.0](https://github.com/flyflippy-prog/dotcheck/tree/v1.0.0).
Starting in v1.2.0, consumers relying on the previous Run Summary text layout
should add `-Full`; plain `-Json` still uses the full contract.
`--version`, `-MaxOutputBytes`, `-CheckReuse`, `nextCommand` and report identity
verification are new in v1.1.0. Outcome classifications also changed; see the [release notes](https://github.com/flyflippy-prog/dotcheck/releases/tag/v1.1.0).

Use `winget show --id flyflippy.dotcheck --exact --source winget --versions`
to check which releases are indexed in the catalog.

## What do you want to find?

| Question | Command |
|---|---|
| Does it build? | `dotcheck --build --project App.csproj` |
| Do tests pass? | `dotcheck --run --project Tests.csproj` |
| What failed? | `dotcheck --path results.trx --mode Failed` |
| Why? | `dotcheck --path results.trx --mode Detail --test Login` |
| What was skipped? | `dotcheck --path results.trx --mode Skipped` |
| Which tests were slow? | `dotcheck --path results.trx --mode Slow --top 10` |
| Runner errors? | `dotcheck --path results.trx --mode RunErrors` |
| Last recorded attempt? | `dotcheck --last-run --journal-path runs.jsonl` |
| Compact JSON? | `dotcheck --path results.trx --json --compact --max-output-bytes 4096` |

Inspect a TRX from CI or Visual Studio with `dotcheck --path results.trx`.
The standalone executable needs no checkout, SDK, PowerShell or separate runtime
for inspection. Build and Run use the project SDK.

## How dotcheck checks test results

`-Filter` selects tests to execute. `-Test` selects diagnostic rows by a
case-insensitive literal substring. `-Mode`, filters, and output limits do not
change the overall result. `dotnet test` normally builds the project itself;
use `-NoBuild` and `-NoRestore` only with matching outputs and dependencies.

Reader exit codes are 0 for healthy reports, 1 for failures, and 2 for invalid
input. Native nonzero exit codes are preserved. Timeout, output/diagnostic limit,
and cancellation return 124, 125, and 130. Missing, stale, empty, or inconsistent
reports cannot establish a successful test run. `-Run` reads only the reports
its own process announced and checks them against the started test modules;
failures appear as `report_set_incomplete` or `report_set_unverified`. See
[run evidence](docs/compatibility.md#run-evidence).

Output is bounded by `-Top` and `-MaxChars`; `-StackLines` is available in Detail
mode. Use `-Json` for structured output. JSON is written to stdout; optional
elapsed-time heartbeats use stderr. Native capture defaults to 64 MiB and stops
at 65,536 distinct compiler diagnostics. Oversized diagnostic values are omitted
before redaction. Raw logs require `-LogPath <new-file>` and may contain secrets.

A worktree lock refuses competing dotcheck runs immediately. Use `-LockRoot` when
projects share outputs. Independent `dotnet` commands are outside this lock.
On Linux, containers in different network namespaces need separate outputs and
journals or external coordination when sharing them.
On Windows, a Job Object manages owned descendants. On Ubuntu, a separate worker
cleans up owned descendants.
`processTreeCompleted=true` requires confirmation that the owned tree is empty.

Relative `-ResultsDirectory` paths resolve from the caller's current directory.
Without it, MTP runs use a new temporary `dotcheck-*` directory and VSTest
keeps its usual location. Give concurrent writers of the same test assembly
separate directories.
Reports are retained unless cleanup is requested explicitly:

```powershell
& $dc -Clean -ResultsDirectory .\owned-results -KeepReports 10
```

Cleanup removes eligible top-level TRX files only. It skips locked and reparse
files and leaves logs, attachments, and directories intact.

## Saved runs

```powershell
& $dc -Run -Project .\tests.csproj -JournalPath .\private.jsonl -Reason 'regression check'
& $dc -LastRun -JournalPath .\private.jsonl -Json
& $dc -RunId '<GUID>' -JournalPath .\private.jsonl -Mode Errors
```

Journal inspection never launches dotnet. `-LastRun` can select an unfinished run.
Available TRX reports are rechecked and recorded failures are preserved. A saved
build success does not verify current sources. Missing retained diagnostics mean
that diagnostics are unavailable, rather than that no diagnostics occurred.

## Documentation

[Architecture](docs/architecture.md) · [Agent Skill](docs/agent-skill.md) · [Compatibility](docs/compatibility.md) · [Development](docs/development.md)

## Development and verification

[Usage](docs/usage.md) · [Installation](docs/installation.md) · [Changelog](CHANGELOG.md) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md) · [License](LICENSE) · [Actions](https://github.com/flyflippy-prog/dotcheck/actions) · [Releases](https://github.com/flyflippy-prog/dotcheck/releases)

Use the SDK specified by `global.json` and PowerShell 7. To build from a source checkout:

```powershell
dotnet publish .\src\dotcheck\dotcheck.csproj -c Release -r win-x64 --self-contained true -o .\artifacts\dev-win-x64 -m:1 /nodeReuse:false
```

Run the same checks as CI:

```powershell
pwsh -NoProfile -File .\scripts\verify.ps1
```

The script builds projects sequentially and runs the behavioral executable,
legacy compatibility, differential, process, cleanup, real VSTest, and cancellation
checks. The behavioral project is a console application; `dotnet test` does not
execute it. NativeSmoke contains an intentionally failing test for failure-path
checks; the normal published smoke selects its passing test.

Create a distributable ZIP in a new directory:

```powershell
pwsh -NoProfile -File .\scripts\package.ps1 -OutputDirectory artifacts/dotcheck-1.4.0-win-x64
```

The release workflow tests the packaged executable and creates a draft GitHub
Release. Maintainer instructions are in [the release guide](docs/releasing.md).

## Support and limitations

The distribution targets are Windows x64 ZIP and a Linux x64 tar.gz for
Ubuntu 24.04 and 26.04.
The verification workflows cover Windows managed and Native AOT builds and the
managed Ubuntu build, including process lifetime, report cleanup, and VSTest.
Both Ubuntu jobs use the archive built on 26.04.
For Bash usage see the [Linux installation guide](docs/installation.md#linux-x64).

To build and verify Native AOT, install the Visual Studio Desktop development
with C++ workload and Windows SDK, then run:

```powershell
pwsh -NoProfile -File .\scripts\verify.ps1 -NativeAot
```

Linux Native AOT, Alpine, other operating systems and ARM64 require their own verification.
The Linux test gate covers VSTest on both Ubuntu releases. The separate
Microsoft.Testing.Platform smoke covers one SDK, runner and TRX extension
combination on Windows x64 and Ubuntu 26.04 x64.
See the [compatibility contract](docs/compatibility.md) and
[development guide](docs/development.md) for verification commands.

## License

Copyright (c) 2026 flyflippy. The project's own C#, PowerShell, tests, fixtures,
scripts, and documentation are licensed under [Apache-2.0](LICENSE). This includes
the captured PowerShell baseline without altering its bytes. [NOTICE](NOTICE)
records attribution; [Licensing](docs/licensing.md) describes the scope.

Microsoft .NET and test dependencies retain their own licenses. Self-contained
packages include `DOTNET-LICENSE.TXT` and `DOTNET-THIRD-PARTY-NOTICES.TXT` alongside
dotcheck's LICENSE and NOTICE. No separate .NET runtime installation is required.

## Complete section to copy into AGENTS.md

Copy this block into the project's `AGENTS.md`. For an older installation, use
the README at its [release tag](https://github.com/flyflippy-prog/dotcheck/tags).

```markdown
### dotcheck

These instructions apply to dotcheck v1.4.0. Replace example paths, filters, test names, timestamps and run IDs with actual values.

- Use POSIX long options in Bash and PowerShell. PowerShell-style aliases are also supported. See the [complete CLI inventory](https://github.com/flyflippy-prog/dotcheck/blob/main/docs/compatibility.md#complete-cli-inventory). Put dotcheck options before `--dotnet-args`.

- Use `dotcheck --build --project App.csproj` for bounded compiler diagnostics; it does not speed up compilation.
- Use `dotcheck --run --project Tests.csproj` for concise test execution. A separate preceding build is normally unnecessary. To select tests, add `--filter 'FullyQualifiedName~OrderTests'`.
- Run Summary defaults to compact text. Use `--full` for detailed text, `--json` for full JSON, or `--json --compact` for compact JSON.
- Reuse sufficient native results; do not repeat a run only to reformat its output.
- Use `--no-build` / `--no-restore` only when outputs and dependencies match current sources, configuration and framework. Journal `--check-reuse` compares known inputs and returns `unknown` for reuse eligibility when dependencies and build outputs are unverified.
- Use `--fail-on-skipped` when skipped tests must fail the gate. Set `--max-warning-diagnostics 0` only when zero compiler warnings are required.
- Read saved TRX with `dotcheck --path results.trx` instead of rerunning tests or writing a custom TRX parser.
- Use `dotcheck --path results.trx --mode Failed` for names or `dotcheck --path results.trx --mode Detail --test OrderValidation` for diagnostics. Other modes include `Skipped`, `Slow` and `RunErrors`.
- `--filter` selects tests to execute; `--test` is a case-insensitive literal substring selecting diagnostic rows only. Diagnostic filters and modes never change overall health.
- VSTest accepts a partial selection when each empty TRX confirms no matches for the requested filter in that module and another report contains results.
- Bound rows and fields with `--top` and `--max-chars`. Use `--max-output-bytes` (minimum 1024 bytes including final newline) for a total UTF-8 stdout limit and check `outputTruncated` and `hiddenRecords`. Use `--stack-lines` with Detail and `--json` for processing.
- Use the actual run start with `--not-before '2026-01-01T12:00:00Z'` when reading TRX to reject stale reports. Prefer exact current-run files. `--path` accepts separate array arguments and directories; recursion requires `--recurse`.
- Preserve exit codes: reader 0/1/2 = healthy/failure/invalid; native nonzero exits are preserved; missing/empty/invalid TRX and unconfirmed runs must not count as success.
- Choose `--timeout-seconds` and `--max-log-mib` for the gate; defaults are 600 seconds and 64 MiB. Timeout 124, output/diagnostic limit 125, and Ctrl+C 130 are not successful completion. More than 65,536 distinct compiler diagnostics returns condition=diagnostic_limit.
- `processTreeCompleted=true` requires confirmation from the platform process owner; false/null do not establish completed cleanup.
- Create the private journal directory first. Use `--journal-path private/runs.jsonl --reason 'Verify order validation'` for execution evidence; new records carry a GUID runId.
- Inspect a journaled failure with its `nextCommand` when available or use `dotcheck --run-id 00000000-0000-0000-0000-000000000001 --journal-path private/runs.jsonl` with the returned `runId`. Add `--mode Detail --test OrderValidation --top 1` for one failed test. Inspection uses saved evidence without launching dotnet. `--last-run` can select an unfinished attempt. Keep the journal and the TRX accessible at their recorded paths.
- If the compact response points to a TRX or log, use that evidence for follow-up.
- Use `outcome`, `fact`, and `causes` when present to distinguish native errors, invalid reports, failed tests, and policy rejections. Compare `nativeExit` with `exit` in the full JSON.
- Inspection rechecks TRX freshness and preserves recorded failures. Check `reportIdentityVerification` to distinguish matched, changed, or unknown content separately from report health.
- Journal `--mode Errors` / `Warnings` shows retained compiler rows; missing rows mean unavailable evidence, not zero errors/warnings.
- Enable `--heartbeat-seconds 60` only for long runs; stderr heartbeats show elapsed time, not actual progress or completion.
- The worktree lock refuses competing dotcheck runs immediately and only coordinates dotcheck. Use `--lock-root` for shared outputs.
- `--configuration` defaults to Debug. Select `--framework` for the intended gate. Pass extra native options as separate `--dotnet-args` arguments, without shell strings; managed-option and response-file overrides are forbidden.
- `--results-directory` preserves native path semantics; relative paths resolve from caller CWD. Use separate directories for independent runs; fixed filenames may overwrite evidence, and a shared directory cannot reveal a same-assembly, same-count report written by another process.
- Run reads only reports announced by that run and verifies them against started test modules. `report_set_incomplete` (contradiction), `report_set_unverified` (cannot be checked), `missing_trx` and `no_tests` mean the run is not confirmed; do not treat a zero native exit as success. With MTP solutions, a filter that empties a module reports `no_tests`; target the matching project.
- MTP without `--results-directory` writes to a new temporary `dotcheck-*` directory listed in `reports`; pass a directory when the TRX must be retained.
- Cleanup is never automatic. After processes stop, verify ownership and run `dotcheck --clean --results-directory owned-results --keep-reports 10` only when cleanup is requested: only eligible top-level TRX, without logs/attachments/directories. Zero removes all eligible reports; locked/reparse files are skipped.
- Enable `--log-path private/run.log` only when full raw evidence is needed: TRX, journals and raw logs may contain secrets despite displayed diagnostic redaction; keep them private and review before sharing.
- Summed report durations are not parallel wall-clock time; aggregate counts include separate attempts.
- `--runner Auto` reads the nearest ancestor global.json. Actual MTP requires its TRX extension, filter support, and a separate runtime gate; simulator coverage is not proof.
- Self-contained Windows x64 and Ubuntu x64 executables need neither PowerShell nor an installed .NET runtime. Build/Run need the project SDK. Use the Linux tar.gz from Bash. VSTest is verified on Ubuntu 24.04 and 26.04 x64. For MTP, check the smoke-tested SDK, runner and TRX extension combination in the compatibility guide before relying on it in CI.
- Minimal Ubuntu images need the documented system libraries, including ICU. Linux worktree and journal locks share scope only across processes with the same UID and network namespace. Use separate outputs and journals or external coordination for shared container mounts.
- Use the verified installed command; if command resolution is uncertain, invoke its explicit executable path. Installation and PATH changes require user authorization. Open a new shell after registration.
- For manual upgrades, keep the previous executable in a separate directory. Use the installation method's removal commands; do not remove foreign commands or files.
```
