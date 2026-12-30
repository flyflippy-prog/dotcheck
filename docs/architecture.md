# Architecture

dotcheck is a .NET CLI with BCL-only runtime dependencies. Windows x64 and Linux x64
distributions are self-contained. Build/Run delegates to the SDK selected by the user's
project; report and journal inspection do not launch dotnet.

## From command to result

```mermaid
flowchart TD
    CLI --> Build --> CompilerDiagnostics --> Result
    CLI --> Run --> Runner[VSTest or MTP]
    Runner --> Reports[Announced TRX reports]
    Reports --> Validation[Validate reports and compare with runner output]
    Validation --> Result
    Runner --> Result
    CLI --> Inspection[Read saved TRX or journal] --> Result
    Result --> Exit[Exit code]
    Result --> Output[Compact text, detailed text or JSON]
```

## Responsibilities

| Component | Responsibility |
|---|---|
| Options.cs | Argument parsing, ranges, and action/mode validation |
| ReportReader.cs | Streaming TRX parsing, report health, input limits, retained rows |
| Runner.cs | Native invocation, worktree locking, result selection, journal lifecycle |
| RunProvenance.cs | Bounded SDK and Git observations and comparison of known inputs |
| OwnedProcess.cs, LinuxOwnedProcess.cs | Worker handshake, platform process ownership and shutdown |
| NativeCapture.cs | Concurrent bounded stdout/stderr capture and compiler diagnostics |
| RunEvidence.cs | Runner announcements, TRX result-to-assembly links, report-set and path checks |
| Journal.cs | Paired records, bounded snapshots, legacy reading, report revalidation |
| Setup.cs | Explicit report cleanup and transactional manual PATH registration |
| TemporaryReports.cs | Temporary MTP directories and expiry of completed reports |
| Output.cs | UTF-8 response budget, rendering and diagnostic redaction |
| ToolIdentity.cs | Version, build identity and executable capabilities |
| JsonOutputContext.cs | Source-generated JSON metadata |

Native arguments use ProcessStartInfo.ArgumentList. A worker handshake assigns
process ownership before native code starts. Parent death, timeout, cancellation,
and capture limits stop owned descendants; pipe draining has a finite bound.
On Windows, a Job Object confirms process-tree completion. On Linux x64 the
isolated worker acts as a subreaper, signals its children through pidfds, and
confirms completion after reaping them. The control socket closing requests
shutdown, including when the CLI dies. A separate worktree lease stays held
while the worker is cleaning up.
Before acknowledging readiness, the Linux worker verifies that a nonblocking
wait reports no children and that it can open and signal via a pidfd. The
worker reports a startup failure before it can receive permission to spawn.

TRX is streamed with DTDs and external entities disabled. Input size/count limits
and bounded retained rows constrain memory. Compiler diagnostics have independent
byte and cardinality limits. XML and journal inconsistencies fail the operation.

JSON, regular expressions, and Win32 interop use source generation. Reflection
fallback is disabled for JSON. Register additional concrete JSON value types in
JsonOutputContext and verify published output when extending the contract.

## Compatibility fixtures

`reference/powershell/` and `reference/manifest.json` are immutable test inputs from
the original implementation. Preserve their bytes and hashes. They are not the
production executable or current user documentation. Tests use synthetic reports,
owned temporary resources, a process simulator, and a minimal VSTest project.

See [compatibility.md](compatibility.md) for the CLI and JSON contract and
[development.md](development.md) for verification commands.
