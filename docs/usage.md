# Using dotcheck

Examples target v1.4.0 unless a version is explicitly pinned. For earlier releases,
see the [v1.3.3 usage guide](https://github.com/flyflippy-prog/dotcheck/blob/v1.3.3/docs/usage.md), [v1.3.0 usage guide](https://github.com/flyflippy-prog/dotcheck/blob/v1.3.0/docs/usage.md), [v1.2.0 usage guide](https://github.com/flyflippy-prog/dotcheck/blob/v1.2.0/docs/usage.md), [v1.1.0 usage guide](https://github.com/flyflippy-prog/dotcheck/blob/v1.1.0/docs/usage.md)
or [v1.0.0 usage guide](https://github.com/flyflippy-prog/dotcheck/blob/v1.0.0/docs/usage.md).

dotcheck turns .NET build/test output and TRX reports into a result you can act on.
It is useful when you need a quick answer, a focused diagnostic, or a result that
a script can process without parsing a console transcript.

Examples use PowerShell and an installed `dotcheck` command. You can also invoke
the executable by its full path; see [installation](installation.md). Run build
and test commands from the project checkout so the intended `global.json` and
SDK selection apply. Replace example project paths and test names with your own.

Both styles work in Bash and PowerShell. Choose one of these equivalent commands.

```bash
dotcheck --run --project tests/App.Tests/App.Tests.csproj --json --compact --max-output-bytes 4096
```

```powershell
dotcheck -Run -Project tests/App.Tests/App.Tests.csproj -Json -Compact -MaxOutputBytes 4096
```

See the [complete CLI inventory](compatibility.md#complete-cli-inventory).
Place dotcheck options before `--dotnet-args` or `-DotnetArgs`.

## What it adds to a development workflow

| Need | Mechanism | Practical benefit |
|---|---|---|
| Decide what to fix after a build | Summary and bounded compiler diagnostics | Read the relevant output before opening the full log |
| Investigate failing tests | Failed and Detail views of saved TRX | Ask follow-up questions without executing the tests again |
| Automate a check | Structured JSON and explicit exit codes | Consume a defined result rather than infer success from a log message |
| Detect incomplete evidence | TRX validation, freshness checks, and run-level errors | Missing or inconsistent reports cannot silently become a successful gate |
| Work with a coding agent | Bounded rows, text, and optional stack lines | Keep routine output from crowding code and task instructions out of context |
| Interrupt a long run | Timeouts and Windows process ownership | Stop owned descendants and avoid waiting indefinitely for inherited output pipes |
| Share build outputs | Immediate worktree lock refusal | Avoid overlapping dotcheck runs writing to the same outputs |
| Keep a record of a check | Journal entries with a reason and run ID | Find a particular run and inspect the evidence that remains available |

dotcheck uses the project's SDK and test tooling. It does not replace the compiler,
test framework, debugger, or CI system, and it does not make compilation faster.
The self-contained executable needs no separately installed .NET runtime or
PowerShell; building and testing projects still requires an appropriate SDK.

## Everyday development

When nativeExit is 0, check the JSON for `report_set_incomplete` (conflicting results) or `report_set_unverified` (verification unavailable). See the [run evidence rules](compatibility.md#run-evidence).

Build when the question is whether the project compiles:

```powershell
dotcheck -Build -Project .\src\App\App.csproj -Configuration Release
```

Run tests when the question is whether behavior still works:

```powershell
dotcheck -Run -Project .\tests\App.Tests\App.Tests.csproj -Configuration Release
```

`dotnet test` normally builds as part of the run, so a separate preceding build
is usually unnecessary. After a small change, select the relevant tests:

```powershell
dotcheck -Run -Project .\tests\App.Tests\App.Tests.csproj -Filter 'FullyQualifiedName~OrderTests'
```

`-Filter` changes which tests execute. A passing filtered run covers that selection,
not the entire suite. `-Test` instead selects rows when inspecting diagnostics;
it does not select tests to execute or turn an unhealthy report into a pass.

Use `-NoBuild` or `-NoRestore` only when existing outputs and dependencies match
the sources, configuration, and target framework. dotcheck does not establish
that match. For multi-target projects, use `-Framework` to select the intended TFM.

## Investigate once, read several ways

Keep the TRX path from the run and start with a short failure list:

```powershell
dotcheck -Path .\TestResults\current.trx -Mode Failed -Top 5 -MaxChars 200
dotcheck -Path .\TestResults\current.trx -Mode Detail -Test Namespace.FailingTest -Top 1 -MaxChars 800 -StackLines 3
```

The second command reads the same report and includes failure details and selected
stack lines. `-Test` is a case-insensitive literal substring, so choose a specific
name if several tests match. Neither command rebuilds or reruns tests.

Other views answer different questions:

```powershell
dotcheck -Path .\TestResults\current.trx -Mode RunErrors
dotcheck -Path .\TestResults\current.trx -Mode Skipped
dotcheck -Path .\TestResults\current.trx -Mode Slow -Top 10
```

RunErrors helps investigate test-host or run-level failures. Skipped shows tests
that did not execute. Slow ranks reported test durations; it is a starting point
for investigation, not a profiler or a reliable benchmark. Summed durations are
not wall-clock time when tests run in parallel.

Prefer exact report paths. Reading a directory combines matching reports and may
include earlier attempts; counts are not deduplicated by test identity. Directory
recursion requires `-Recurse`. Use an ISO timestamp with an explicit offset when
checking freshness:

```powershell
dotcheck -Path .\TestResults -NotBefore '2026-10-21T10:00:00Z' -Mode Summary
```

Choose the actual start of your run. Freshness checks examine file and report
timestamps; they do not prove that the current sources produced a report.

## Keep useful context for a coding agent

With v1.2.0, Run Summary defaults to compact text. Request `-Full` for the
previous detailed text, `-Json` for full JSON, or `-Json -Compact` for concise JSON.
Use a journal for exact follow-up inspection by `-RunId`. When a journal entry
was not saved, a failure summary may identify an existing diagnostic report
or log. Explicit diagnostic modes keep their detailed output.

Start with Summary or Failed, then request Detail only for the relevant test.
`-Top` limits selected rows, `-MaxChars` bounds individual displayed text values,
and `-StackLines` enables stack output in Detail mode. Use `-MaxOutputBytes 4096`
(v1.1.0+) for a total stdout limit measured in UTF-8 bytes, including the final newline; minimum 1024 bytes.
When the full result exceeds the cap, dotcheck returns a compact response with
the verdict, reason, run ID if available and `hiddenRecords`. The compact JSON remains syntactically valid but may omit fields. The exit code stays the same and heartbeats stay on stderr.

When tool output is included in model context, selecting fewer diagnostics can
reduce token consumption and leave more room for code, requirements, and previous
decisions. Reusing saved reports also avoids repeating test execution and its
output solely to answer a follow-up question. Keep full evidence separately so
the agent can request more detail when needed.

This matters throughout an edit–test–fix loop, rather than just for one large log.
Repeated checks can otherwise add similar build messages, successful-test output,
and long stack traces to the conversation. Bounded results reduce that routine
output at each step. If the integration retains earlier tool results in later
model requests, the smaller transcript can also reduce subsequent input context.
Actual token accounting depends on the integration, including caching and pruning.

A practical agent workflow is:

1. Run the relevant tests after a code change and read the overall result.
2. If they fail, select a failure and request Detail from the saved TRX.
3. Read additional details from that report as needed, without repeating execution.
4. After applying a fix, run the appropriate tests again to obtain fresh evidence.

The same CLI and report views work across projects, so an agent can reuse these
instructions instead of assembling new console filters or XML parsing scripts.
This can save investigation steps as well as output tokens. It does not remove
the need to choose adequate test coverage or inspect details omitted by a summary.

The saving depends on the original output, selected options, tokenizer, and tool
integration. dotcheck does not count tokens, manage context automatically, or
guarantee a cost reduction. JSON is useful for structured processing; it is not
necessarily shorter than text. See the [complete AGENTS.md section](../README.md#complete-section-to-copy-into-agentsmd)
for reusable instructions.

## Use results in CI and scripts

A plain `dotcheck -Run -Project <tests.csproj>` needs no extra setup. It reads
only the reports that run announced and checks that they cover the modules the
runner started. If they cannot be matched, the run fails with a short reason:
`missing_trx`, `report_set_incomplete`, `report_set_unverified` or `no_tests`
(see [run evidence](compatibility.md#run-evidence)). VSTest can run a filter
across a solution when some modules have no matches. Each empty TRX must
confirm that filter and module, and the selection must contain results.
With MTP, a solution
filter that leaves a test module empty reports `no_tests`; run the matching
project instead.

MTP runs without `-ResultsDirectory` write to a new system temporary
directory, listed in `reports`; copy them or pass a directory if they must
outlive temporary storage. When several processes may write the same test
assembly, give each its own results directory.

Use a separate results directory for each run and preserve the exit code before
parsing or processing output. This example creates a new directory and returns
dotcheck's result to the caller:

```powershell
$runDirectory = Join-Path $PWD ('.dotcheck-runs/' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $runDirectory -ErrorAction Stop | Out-Null
$output = & dotcheck -Run -Project .\tests\App.Tests\App.Tests.csproj `
    -Configuration Release -ResultsDirectory $runDirectory -FailOnSkipped -Json
$checkExit = $LASTEXITCODE
$output | Set-Content -LiteralPath (Join-Path $runDirectory 'result.json') -Encoding utf8
if ($output) {
    $result = $output | ConvertFrom-Json
    $result | Select-Object outcome, fact, nativeExit, exit, processTreeCompleted, reports
}
exit $checkExit
```

Keep `.dotcheck-runs/` out of source control. Retain or upload its contents only
according to your project's artifact and confidentiality rules. JSON is emitted
on stdout; optional heartbeats go to stderr. Runner JSON lists TRX paths in
`reports`; report-reader JSON uses `reports` for the number of reports.

Reader exits are 0 for healthy reports, 1 for unhealthy reports, and 2 for invalid
input. Build/Run preserves native nonzero exit codes. Timeout, capture/diagnostic
limits, and cancellation return 124, 125, and 130. A missing report or unconfirmed
completion must not be interpreted as a pass.

Set policy explicitly. `-FailOnSkipped` makes skipped tests fail the check.
`-MaxWarningDiagnostics 0` fails a build/run with any distinct captured compiler
warning. Warning counts deduplicate identical compiler diagnostic lines; they
are not a substitute for the project's analyzer configuration.

### Minimal GitHub Actions example (synthetic fixture only)

This Windows job demonstrates report inspection, exit propagation and evidence
retention without a project or SDK. The check is intentionally red because the
public fixture contains a failing synthetic test. Adapt the preceding Run example
for a real project with its SDK and checkout; do not upload private evidence by default.

```yaml
name: dotcheck synthetic report example
on: workflow_dispatch
permissions:
  contents: read
jobs:
  inspect:
    runs-on: windows-2025
    steps:
      - name: Download and verify dotcheck v1.1.0
        shell: pwsh
        run: |
          $zip = 'dotcheck-1.1.0-win-x64.zip'
          Invoke-WebRequest -Uri 'https://github.com/flyflippy-prog/dotcheck/releases/download/v1.1.0/dotcheck-1.1.0-win-x64.zip' -OutFile $zip
          if ((Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash -ne '1c7966c09a6f8e6cd0d43d9bb030f84a586e1e7bff6f8552634eeb1759a08655') { throw 'ZIP checksum mismatch' }
          Expand-Archive -LiteralPath $zip -DestinationPath .
          New-Item -ItemType Directory -Path synthetic-evidence | Out-Null
          Invoke-WebRequest -Uri 'https://raw.githubusercontent.com/flyflippy-prog/dotcheck/v1.0.0/tests/fixtures/failed.trx' -OutFile synthetic-evidence/failed.trx
      - name: Inspect synthetic failure
        shell: pwsh
        run: |
          $PSNativeCommandUseErrorActionPreference = $false
          $output = & .\dotcheck-1.1.0-win-x64\dotcheck.exe -Path .\synthetic-evidence\failed.trx -Mode Failed -Json
          $checkExit = $LASTEXITCODE
          $output | Set-Content -LiteralPath synthetic-evidence/result.json -Encoding utf8
          exit $checkExit
      - name: Retain synthetic evidence
        if: always()
        uses: actions/upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9 # v7.0.2
        with:
          name: synthetic-dotcheck-evidence
          path: synthetic-evidence/
          if-no-files-found: warn
          retention-days: 7
```

This reader-only CI example intentionally pins the published v1.1.0 archive
and its verified digest. To upgrade, use the new version-specific URL and
verified digest together. The pinned archive digest is specific to v1.1.0. Real TRX, journals and native
logs may contain sensitive data. Limit access and retention, and review artifacts
before publication. `if: always()` does not override those confidentiality rules.

## Save and revisit a run

Create the journal's parent directory first. A journaled Build/Run requires a
nonempty reason:

```powershell
New-Item -ItemType Directory -Force .\private-results | Out-Null
dotcheck -Run -Project .\tests\App.Tests\App.Tests.csproj -JournalPath .\private-results\runs.jsonl -Reason 'Order validation regression'
dotcheck -LastRun -JournalPath .\private-results\runs.jsonl -Json
dotcheck -RunId '<GUID from the recorded run>' -JournalPath .\private-results\runs.jsonl -Mode Failed
```

Inspection never launches dotnet. LastRun selects the last started entry, which
may be unfinished or refused, rather than the last successful run. Use RunId when
you need a stable reference. Available TRX reports are rechecked, and recorded
failures remain failures. A recorded build success is historical evidence; it
does not verify changes made since then.

In v1.1.0, a failed run includes the outcome and a diagnostic fact when available. For
example `diagnostics_exceeded` identifies the observed warning count and threshold,
while `skipped_disallowed` identifies a policy rejection. An invalid counter
conflict identifies the TRX and lists differences like `notExecuted summary=0
rows=1`. A `nextCommand` in text or JSON, when present, points to the exact saved attempt.
To transfer investigation to another agent, provide the journal and access to
TRX at their recorded paths. A GUID alone cannot retrieve remote evidence.

New journals retain bounded warning and error rows regardless of the initial
display mode. Older journals show the diagnostics they originally retained.

```powershell
dotcheck -Build -Project .\src\App\App.csproj -Mode Warnings -JournalPath .\private-results\runs.jsonl -Reason 'Review compiler warnings'
dotcheck -LastRun -JournalPath .\private-results\runs.jsonl -Mode Warnings
dotcheck -LastRun -JournalPath .\private-results\runs.jsonl -CheckReuse -Json
```

An unavailable diagnostic list does not mean there were no warnings. Journals are
not a replacement for the original reports or raw logs.

v1.1.0 entries include requested launch parameters, bounded observations of the SDK
and Git state, and hashes of readable report bytes. If a fixed filename was
overwritten, `reportIdentityVerification=changed` indicates that inspection saw
different content. `-CheckReuse` compares the recorded project hash, Git HEAD and
dirty indicator where known. It returns `unknown` for `-NoBuild` and `-NoRestore`
because those observations do not verify resolved dependencies and output files.

## Identify the executable

```powershell
Get-Command dotcheck -All
dotcheck --version -Json
```

`--version` reports the CLI version, embedded build ID, runtime ID, build mode
and capabilities. The SDK observed in a journaled run belongs to the child
invocation. If an older executable rejects `--version`, inspect its
`VersionInfo.ProductVersion`. The historical PowerShell adapter has its own
command contract.

## Control long runs and shared outputs

```powershell
dotcheck -Run -Project .\tests\App.Tests\App.Tests.csproj -TimeoutSeconds 1200 -MaxLogMiB 64 -HeartbeatSeconds 60
```

Choose limits for the expected workload. The defaults are 600 seconds and 64 MiB
of native output capture. Exceeding a limit stops the run; it does not establish
test completion. Heartbeats report elapsed time, not measured progress.

dotcheck refuses concurrent Build/Run actions in the same worktree immediately;
it does not queue them. If separate projects share output directories, give them
the same `-LockRoot`. This lock does not coordinate independent `dotnet` commands.
Windows Job Objects and the Linux worker manage owned descendants during
interruption. `processTreeCompleted=true` confirms that the owned tree is empty.

## Retain evidence deliberately

Add `-LogPath <new-private-file>` to Build/Run only when full native output is
needed. The parent directory must exist and the file must be new. Displayed
diagnostics use best-effort redaction; raw logs, TRX, and journals may contain
secrets, private paths, or application data. Review them before sharing.

After processes finish, trim a results directory you own:

```powershell
dotcheck -Clean -ResultsDirectory .\owned-results -KeepReports 10
```

This keeps the newest eligible top-level TRX files, skips locked and reparse
files, and leaves logs, attachments, and directories intact. Cleanup is explicit;
`-KeepReports 0` removes all eligible reports.

The distribution targets are Windows x64 and Ubuntu 24.04 and 26.04 x64. See the
[CLI contract](compatibility.md) for limits and supported runner behavior.
dotcheck does not sandbox untrusted build/test code, detect flaky tests, or display
all TRX stdout, stderr, and attachments. Keep the native tooling available for
investigations that need those details.
