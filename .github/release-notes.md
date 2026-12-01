dotcheck 1.1.0 makes failed .NET checks easier to triage. The first response
includes the primary outcome, a diagnostic fact and, for journaled runs with
saved evidence, a command to inspect the same attempt.

## What’s new

- TRX counter conflicts report the affected file and the summary and result-row
  counts. For example, `notExecuted summary=0 rows=1` identifies the conflict
  while the report remains invalid.
- `-MaxOutputBytes` bounds UTF-8 stdout. JSON stays valid when the response is
  compacted and includes the count of hidden records.
- `--version -Json` reports the tool version, build identity and capabilities.
  Journals retain report hashes and observations about the SDK and worktree.
  `-CheckReuse` compares known inputs. Reuse eligibility remains `unknown` when
  dependencies and build outputs are unverified.

## Try it

```powershell
New-Item -ItemType Directory -Force .\private-results | Out-Null
dotcheck -Run -Project .\tests\App.Tests\App.Tests.csproj `
  -JournalPath '.\private-results\runs.jsonl' -Reason 'Investigate test failure' `
  -MaxOutputBytes 4096 -Json
```

Use the returned `nextCommand` when present, or select the attempt by `-RunId`.
Journal inspection can recheck saved TRX without starting a new test run.

## Compatibility

| Condition | Corrected `outcome` |
|---|---|
| Warning threshold exceeded | `diagnostics_exceeded` |
| A consistent skipped test was rejected by policy | `skipped_disallowed` |
| Unexplained nonzero native exit with healthy TRX | `test_run_failed` |

Integrations that branch on `outcome` should handle these values. Existing exit
precedence, JSON field types, strict TRX validation and journal schema 1 remain
supported. [Compatibility contract](https://github.com/flyflippy-prog/dotcheck/blob/v1.1.0/docs/compatibility.md)

## Download and upgrade

Download `dotcheck-1.1.0-win-x64.zip` and verify it against the companion
`.sha256` file. Extract the complete archive into a new directory, including
the license and notices. Use the same installation method for the upgrade and
confirm the selected executable with `dotcheck --version -Json`.
[Installation and upgrade](https://github.com/flyflippy-prog/dotcheck/blob/v1.1.0/docs/installation.md)

The ZIP is the self-contained managed build for Windows x64 and includes the
.NET 11 runtime. Build and Run use the SDK selected by the project. Verification
covers managed and Native AOT on Windows x64. The separate MTP smoke covers a
filtered test with the TRX extension. ARM64 and other operating systems require
their own verification. [Full changelog](https://github.com/flyflippy-prog/dotcheck/blob/v1.1.0/CHANGELOG.md)
