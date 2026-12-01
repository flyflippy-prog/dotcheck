# Development

Use Windows x64, the SDK selected by `global.json`, and PowerShell 7 for scripts.
The checkout uses SDK 11.0.100 and targets `net11.0` for the CLI and behavioral
executable. NativeSmoke, Simulator and CancelGate target `net10.0` and need the
.NET 10 runtime. The published v1.0.0 release targeted .NET 10.
The installed CLI does not require PowerShell. Runtime code uses the BCL; MSTest
and Microsoft.NET.Test.Sdk belong to the synthetic NativeSmoke test project.

## Build and test

```powershell
pwsh -NoProfile -File .\scripts\verify.ps1
```

Verification builds projects sequentially, checks formatting, runs the behavioral
executable, publishes a fresh binary, and runs compatibility, differential,
process, contract, VSTest, cleanup, and cancellation tests. The main behavioral
project is a console application; `dotnet test` does not execute it.

File-symlink tests require Developer Mode or suitable privileges. A blocked local
symlink check is reported explicitly. Release verification uses
`-RequireFileSymlink` to make that check mandatory.

For Native AOT, install the Visual Studio Desktop development with C++ workload
and Windows SDK, then run:

```powershell
pwsh -NoProfile -File .\scripts\verify.ps1 -NativeAot
```

GitHub Actions runs managed and Native AOT Windows x64 jobs. Tests use synthetic
inputs and owned temporary directories; no database, IIS, or external application
is required. NativeSmoke contains an intentionally failing test and an expected
test analyzer warning; the published smoke selects its passing test.

## Focused checks

```powershell
dotnet build dotcheck.slnx -c Release -m:1 /nodeReuse:false
& .\tests\dotcheck.tests\bin\Release\net11.0\dotcheck.tests.exe tests/fixtures
pwsh -NoProfile -File .\tests\published-smoke.ps1 -Tool '<published-dotcheck.exe>'
pwsh -NoProfile -File .\tests\mtp-smoke.ps1 -Tool '<published-dotcheck.exe>'
```

Use matching outputs when passing NoBuild/NoRestore. Reuse saved TRX for diagnostic
inspection. Keep raw logs, journals, and machine-specific evidence out of commits.

For the public release benchmark protocol, see [Benchmarks](benchmarks.md) and
[reproduction instructions](../benchmarks/README.md). The existing scripts remain
available for engineering comparisons.

For performance comparisons, `tests/review-benchmarks.ps1` accepts
`-ReferenceTool` and `-CandidateTool`. It alternates launches over identical
synthetic inputs; results describe the measured environment, not compilation
speed or a universal performance guarantee.
Add `-AgentScenarios` to measure the candidate against `dotnet test -v:q` with
TRX and PowerShell inspection. Build the Release Simulator first for the
synthetic counter conflict and consistent skip. The JSON includes normalized UTF-8 output
bytes, action counts, repeated test invocations, first useful latency and the
measured process interval for each sample.

### Reproduce a VSTest skip counter conflict

The agent benchmark's synthetic project includes `GateSkip`, a single MSTest
method with `[Ignore]`. From the benchmark result's `fixtureRoot`, reuse the
matching Release build:

```powershell
dotnet test .\NativeSmoke.csproj -c Release --no-build -v:q `
  --filter 'FullyQualifiedName~GateSkip' --logger trx --results-directory './skip probe'
dotcheck -Path './skip probe' -Json
```

Observed with SDK 11.0.100, Microsoft.NET.Test.Sdk 18.12.0, MSTest.TestAdapter
4.5.3, and the SDK's VSTest console and TRX logger both reporting
`18.12.0-hotfix-26529-118` (file version `18.1200.26.53018`). The native exit
was 0 and the console reported one skipped test. The TRX summary had
`notExecuted=0` and the result row had `outcome=NotExecuted`. The reader
returned `counter_result_mismatch` and exit 2.

See [architecture.md](architecture.md), [compatibility.md](compatibility.md), and
[releasing.md](releasing.md) for implementation boundaries and distribution.
