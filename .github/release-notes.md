dotcheck 1.2.0 gives coding agents and developers a concise first response to
.NET test runs, with detailed evidence available on demand.

## What’s new

- Run Summary defaults to compact text. Successful runs retain test counts and
  nonzero warning counts. Failures retain the outcome, exit code and relevant
  diagnostic facts.
- Use `-Full` for the previous detailed text, `-Json` for the full structured
  contract, or `-Json -Compact` for concise JSON.
- Compact failures retain the saved run ID when available. Without a saved
  journal record, they can identify the exact existing diagnostic TRX or an
  available log.
- Under a stdout byte cap, compact output prioritizes short diagnostic facts,
  process state, secondary causes, counter differences and compiler location.

## Try it

```powershell
New-Item -ItemType Directory -Force .\private-results | Out-Null
dotcheck -Run -Project .\tests\App.Tests\App.Tests.csproj -JournalPath '.\private-results\runs.jsonl' -Reason 'Check changes' -MaxOutputBytes 4096
```

If a journaled run fails, use the returned run ID to inspect the same attempt.
Replace the placeholder below with the actual ID:

```powershell
dotcheck -RunId '<run-id>' -JournalPath '.\private-results\runs.jsonl'
```

For a selected failed test, use Detail with a literal test name and bounded
StackLines. Journal inspection does not rerun tests. Keep the journal and
referenced reports accessible and private.

## Compatibility

This release intentionally changes the default Run Summary text layout.
Use `-Full` if a consumer depends on the earlier layout. The full JSON contract,
explicit diagnostic modes, exit semantics, and journal schema are preserved.
The new format does not imply a measured reduction in real-agent token usage.
[Compatibility contract](https://github.com/flyflippy-prog/dotcheck/blob/v1.2.0/docs/compatibility.md)

## Download and upgrade

Choose the Windows x64 ZIP or Ubuntu x64 tar.gz and verify it against the companion
`.sha256` file. Extract the complete archive to a separate directory and keep
its license and notices. Confirm the selected executable with
`dotcheck --version -Json`.
[Installation and upgrade](https://github.com/flyflippy-prog/dotcheck/blob/v1.2.0/docs/installation.md)

Both archives are self-contained managed builds that include .NET 11.
Build and Run use the project SDK. The Ubuntu gate runs filtered VSTest and
verifies the extracted executable. The Windows release gate also requires
filtered MTP and portable installation checks. ARM64 and other operating systems need
their own verification. [Full changelog](https://github.com/flyflippy-prog/dotcheck/blob/v1.2.0/CHANGELOG.md)
