# Development

Use Windows x64 or Ubuntu 24.04 or 26.04 x64, the SDK selected by `global.json`, and PowerShell 7 for scripts.
The checkout uses SDK 11.0.100. The CLI, behavioral executable, NativeSmoke,
Simulator and CancelGate target `net11.0`. The published v1.0.0 release targeted .NET 10.
The installed CLI does not require PowerShell. Runtime code uses the BCL; MSTest
and Microsoft.NET.Test.Sdk belong to the synthetic NativeSmoke test project.

## Build and test

```powershell
pwsh -NoProfile -File .\scripts\verify.ps1
```

Verification builds projects sequentially, checks formatting, runs the behavioral
executable, publishes a fresh binary, and runs compatibility, differential,
process, contract, run-evidence, VSTest, cleanup, and cancellation tests. The main behavioral
project is a console application; `dotnet test` does not execute it.

File-symlink tests require Developer Mode or suitable privileges. A blocked local
symlink check is reported explicitly. Release verification uses
`-RequireFileSymlink` to make that check mandatory.

For Native AOT, install the Visual Studio Desktop development with C++ workload
and Windows SDK, then run:

```powershell
pwsh -NoProfile -File .\scripts\verify.ps1 -NativeAot
```

GitHub Actions defines managed and Native AOT Windows x64 jobs. The Linux jobs
test one archive built on Ubuntu 26.04 x64 on both Ubuntu releases. Run the Linux gate with
`pwsh -NoProfile -File ./scripts/verify-linux.ps1`. Its PowerShell harness is a
development dependency. Tests use synthetic
inputs and owned temporary directories; no database, IIS, or external application
is required. NativeSmoke contains an intentionally failing test and an expected
test analyzer warning; the published smoke selects its passing test.

The Ubuntu 26.04 package job also runs one restricted Docker profile against the
same extracted binary. Use `./scripts/verify-linux.ps1 -Archive <archive> -RestrictedDocker`
or pass a self-contained Linux x64 executable to
`./scripts/verify-linux-restricted.ps1 -Tool <dotcheck>`. The runtime image has
only the system libraries from the installation guide, with no SDK or PowerShell.
It runs as a non-root user with the default seccomp profile, no capabilities, no
new privileges, no network and a read-only root. A test-only preload library
stacks a filter in the isolated worker for specific syscall refusals and
verifies that the cleanup lease stays held until the child is reaped.

The Ubuntu 26.04 package job also runs the shared MTP smoke on the extracted
binary. Use `-MtpSmoke` with `verify-linux.ps1` to include it locally, or run
`./tests/mtp-smoke.ps1 -Tool <dotcheck>` on its own against the intended binary.

## Mise distribution

The separate [Mise installation workflow](../.github/workflows/mise.yml)
installs the published Linux package through Mise on both supported Ubuntu
versions, checks payload integrity, command resolution and TRX inspection,
changes versions, and removes the tool. It does not rebuild dotcheck.
To run the same check in a disposable Ubuntu x64 environment with Mise,
GitHub CLI, jq and the system libraries from the installation guide:

```bash
bash tests/mise-install.sh v1.3.2
```

The test uses temporary Mise configuration and installation directories; its
cleanup removes only those directories. The GitHub CLI may need authentication for release metadata requests. CI
reuses its read-only GitHub token for Mise installation requests to avoid
anonymous API rate limits. The token is not exported to installed dotcheck
commands; the test checks their execution environment.

## Focused checks

```powershell
dotnet build dotcheck.slnx -c Release -m:1 /nodeReuse:false
& .\tests\dotcheck.tests\bin\Release\net11.0\dotcheck.tests.exe tests/fixtures
pwsh -NoProfile -File .\tests\published-smoke.ps1 -Tool '<published-dotcheck.exe>'
pwsh -NoProfile -File .\tests\mtp-smoke.ps1 -Tool '<published-dotcheck.exe>'
```

`tests/runner-smoke.ps1 -Tool <dotcheck>` runs real VSTest and MTP acceptance
(multi-targeting, fixed report names, MTP collisions, filters and concurrent
report replacement) over synthetic projects. It needs the checkout SDK and,
for the SDK 10 cases, `-Sdk10 <installed version>`.

Use matching outputs when passing NoBuild/NoRestore. Reuse saved TRX for diagnostic
inspection. Keep raw logs, journals, and machine-specific evidence out of commits.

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
