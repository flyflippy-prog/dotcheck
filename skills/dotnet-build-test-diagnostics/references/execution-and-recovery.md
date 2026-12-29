# Execution and recovery

Examples target dotcheck v1.4.0. Consult the installed version's help and
capabilities for older or newer versions. The canonical versioned contract is
[compatibility.md](https://github.com/flyflippy-prog/dotcheck/blob/v1.4.0/docs/compatibility.md).
Read network documentation only if access is allowed; the following is sufficient
for the normal workflow.

## Environment and runner selection

- The self-contained executable can inspect reports and journals without an
  installed .NET SDK. Build and Run require the target project's SDK.
- Published packages target Windows x64 and Ubuntu 24.04/26.04 x64. Do not
  assume macOS, ARM64, Alpine or arbitrary cloud-sandbox support. On minimal
  Ubuntu images the documented system libraries, including ICU, are needed.
- Use a verified executable path when aliases, wrappers or multiple versions
  make resolution uncertain. If Mise is already configured, an existing
  installation can be invoked via `mise exec -- dotcheck` when it does not
  require installing or activating something outside the authorized scope.
- `--runner Auto` reads the nearest global.json from the caller's working
  directory. Identify the actual runner and repository entry point before using
  filters or overriding runner selection. Do not force VSTest onto a project
  configured for native MTP. MTP requires its TRX extension and appropriate
  filter support; the v1.4.0 release tests a specific MTP combination on Windows
  x64 and Ubuntu 26.04 x64, not every MTP setup.
- For report_set_incomplete or report_set_unverified, inspect the runner output and TRX. A zero native exit alone is insufficient. Use separate results directories for concurrent runs. MTP can reject empty modules and successful retries. VSTest accepts verified partial filter matches.
- Prefer the repository's own verification workflow when it performs additional
  steps or a different test scope. Complement other .NET skills (runner
  selection, binlog analysis, test authoring); do not override their
  repository-specific requirements.

## Retain evidence from one execution

Choose a unique, owned, private location outside the repository or verify it
is ignored by source control. Ensure access is restricted to authorized users;
do not change repository ignore rules or permissions beyond the allowed scope.
Create the example parent directory first and substitute the actual project and
runner. Use a new directory and a new journal for every independent attempt.
If journaling alone is disallowed, state what cannot be recovered from bounded
output. If required build outputs or test reports cannot be written safely,
report the execution blocker instead of silently using an unsafe default path.

```bash
dotcheck --run --project tests/App.Tests/App.Tests.csproj --configuration Release --runner VSTest --results-directory private-evidence/run-001 --journal-path private-evidence/run-001/runs.jsonl --reason "Verify order validation regression" --json --compact --max-output-bytes 4096
```

The VSTest example is only for a VSTest-compatible project. For a build journal:

```bash
dotcheck --build --project src/App/App.csproj --journal-path private-evidence/build-001/runs.jsonl --reason "Investigate compilation errors" --json --max-output-bytes 4096
```

Use the selected run ID, not an unrelated latest run. Compact success does not
include the run ID; use LastRun only when the new journal belongs to this one
known attempt, then verify its scope and completion and retain the returned ID.
Preserve its journal and referenced TRX at their recorded paths. A GUID alone
cannot transfer evidence. Journals retain bounded diagnostic rows, not a full
native transcript, and may lack details. Do not promise recovery of every
omitted diagnostic.
See the exact evidence command in the result when available, but reconstruct
trusted argv rather than evaluating generated shell text.

- Set `--fail-on-skipped` for gates requiring no skipped tests. Set
  `--max-warning-diagnostics 0` only if a zero-warning gate is required.
- Set `--timeout-seconds` and `--max-log-mib` for long workloads when justified.
  `--heartbeat-seconds` is optional and reports elapsed time to stderr.
- Pass any extra native arguments as separate argv tokens after
  `--dotnet-args`, not a shell string. Managed-option and response-file
  overrides are rejected. Do not change project settings to bypass validation.
- Concurrent dotcheck executions may be refused. Use separate worktrees and
  outputs; serialize checks sharing outputs, including independent dotnet
  commands. On Linux, locks only coordinate the same UID and network namespace.
- Raw logging via `--log-path` requires a new file and an existing parent
  directory. Use it only when needed and keep it private.

## Fallback without dotcheck

If there is no usable trusted installation, do not silently install one.
Continue with the repository's documented native commands when permitted.
For a conventional SDK-style VSTest project with no custom entry point, choose
one of the following according to the task. Do not build separately before
testing unless the repository needs that step. Create a fresh private results
directory for the test attempt.

```bash
dotnet build src/App/App.csproj
dotnet test tests/App.Tests/App.Tests.csproj --logger trx --results-directory private-evidence/native-001
```

Use the repository's runner-specific syntax instead for MTP or other tooling.
The native path is not a dotcheck verdict: preserve the exit code, verify that
the intended tests actually ran, and distinguish missing evidence from success.
If reading TRX without dotcheck, use an available safe XML reader with external
entities and DTDs disabled; read only relevant data. Do not invent counts or
claim equivalent strict validation. If no suitable parser or SDK is available,
report the limitation and retain the evidence.

If a dotcheck attempt has already started or may have started, inspect its
retained output and process state before considering a new native execution;
do not automatically rerun a failed test, timeout, cancellation, capture limit,
or unclear cleanup. For a documented Linux `owned_worker_*` startup refusal
with no native command started, report the refusal. Only consider native
fallback if the task and environment independently permit native execution,
there is no security-policy bypass, and no conflicting processes or outputs
remain. If startup or cleanup cannot be established, stop and report the blocker.
Never loosen security settings or invoke an alternate runner to evade a policy.
If process ownership/cleanup is not confirmed, do not start a competing run.
