# Benchmark methodology

Protocol 1 · target: published dotcheck 1.1.0, Windows x64 managed.

## Questions and comparisons

| Track | Reference | Candidate | Interpretation |
|---|---|---|---|
| Version regression | Published dotcheck 1.0.0 | Published 1.1.0 | Startup, 10,000-row TRX, 1,000-run journal; versions bundle different runtimes |
| Diagnostic workflow | Quiet native dotnet test, TRX and scenario-specific PowerShell inspection | dotcheck Run with JSON, journal, Top 3 and the same project/filter/build selection | Cost of this specific diagnostic workflow, not an actual LLM evaluation |
| Output tokens | The captured reference output | The captured candidate output | Literal output-only tokens under an explicit tokenizer; no universal token or cost claim |

Do not combine these tracks into a single speedup or infer CPU, RAM or compilation
speed from root-process metrics. The legacy PowerShell port comparison remains a
separate engineering test (tests/measure.ps1), not the primary product baseline.

## Provenance and reproducibility

Use tests/released-benchmarks.ps1 from a clean checkout on Windows x64. It downloads
the exact versioned published ZIPs and checks pinned SHA-256 values before
extraction. The candidate must report the release version, build ID, runtime ID
and managed build mode. The test scripts use synthetic data, not a customer's
project. Record the benchmark source commit, executable and ZIP hashes, selected
SDK, installed runtime versions, PowerShell, OS, CPU, RAM, storage, power mode,
AC/battery status and concurrent workloads. Do not publish host/user identifiers.

Use one excluded warm-up per variant and workload, then 15 or 21 measured
paired repetitions (odd counts). Alternate execution order, run sequentially,
keep power mode and environment constant and avoid other builds. Do not discard
outliers retrospectively. Record failed trials with reasons; if a correctness
assertion fails, investigate and repeat the complete affected experiment under
a new identifier. Keep every accepted sample. Warm OS cache is not cold startup.

Use tests/benchmark-summary.py to generate a reviewable report from numeric
samples and allowlisted metadata. Report median and interquartile range. The existing nearest-rank p95 is descriptive;
with 15 or 21 samples it is close to the maximum, not a stable tail estimate.
Report paired differences/ratios per scenario; do not aggregate unrelated
scenarios into a global percentage. For general claims, repeat on independent
machines and representative projects, not just this synthetic suite.

## Existing agent scenarios (scope)

| Scenario | Expected diagnostic | Workload |
|---|---|---|
| green | passing selected test | real VSTest |
| failing-stack | intentional assertion failure | real VSTest; first sufficient assertion, not a full stack retrieval task |
| warnings | warning threshold of zero rejected | real VSTest with rebuild; report the observed warning count |
| skipped | valid skipped result rejected | simulator for both variants |
| counter-conflict | inconsistent TRX rejected | simulator for both variants |
| timeout | deadline enforcement | real slow selected test; external baseline termination versus wrapper timeout |

Both variants share a project, filter and configuration. The non-warning real
workloads use matching prebuilt outputs; warnings rebuild after restore. The
baseline uses scenario-specific inspection and policy reasoning; it is not a
general-purpose TRX validator. Its native exit may be zero despite policy
rejection. The simulator tests do not establish native runner compatibility.
The timeout budgets begin at different boundaries; report this as an enforcement
comparison, not test-execution speed or proof of equivalent cleanup.

## Metrics

- LF-normalized UTF-8 output bytes: stdout + stderr + emitted baseline inspection
  summary. This is not exact wire bytes or the v1.1.0 stdout budget.
- Token estimates: optionally retain those three literal synthetic streams in
  private results; tokenize each independently with an explicit encoding and
  recorded tiktoken version. Count ordinary text, not API message framing,
  agent prompts, tool parameters, cached tokens, hidden reasoning or billing.
- Actions: one invocation or explicit TRX read in the scripted workflow. They
  are not measured model tool calls. No test reruns in either existing variant.
- First useful latency: first scenario-specific assertion/JSON line, enforced
  deadline, or completed inspection; not first token or complete answer latency.
- Total wall time: measured process and any explicit baseline inspection.
- Native/child interval is approximate and measured at different boundaries.
  Outside-child time is not a pure dotcheck overhead measurement.
- Root PeakWorkingSet64 in the version comparison excludes descendant memory;
  a short-lived process may have no live sample. Report missing values, not zero.
- Correctness: check expected outcome, exit, saved evidence and confirmed
  process cleanup where supported. Baseline diagnosis is scenario-specific.
  Do not convert a failing test, missing evidence or policy rejection into PASS.

## Additional experiments before broader claims

Protocol 1 does not measure a real agent, replay overhead, capped response
behavior, general TRX correctness or compile-error triage. Extend the existing
scripts rather than create a second product implementation. Preregister tasks
and required evidence before measuring.

1. Saved-evidence investigation: failed test name, message, stack and follow-up
   detail from the same TRX. Compare direct PowerShell inspection of saved TRX,
   dotcheck reader, and journal replay. Require the same diagnostic content;
   report initial and follow-up output separately. Neither side should rerun.
2. Output budget: 1024/4096/16384 bytes versus uncapped output, check valid JSON,
   exact stdout byte count including newline, verdict and exit preservation,
   omitted records and whether requested facts survive. Do not compare a
   truncated response with an equivalent full answer without noting lost detail.
3. Invalid/stale/missing/empty reports and compiler errors: compare correctness
   against independently defined fixtures and expected decisions, not speed alone.
4. Real agent experiment: same fixed tasks, model snapshot, prompts, tools,
   budget, environment and stopping criteria; randomize paired order and use
   multiple independent trials. Record tool calls, task success, actual reported
   input/output/cached tokens and wall time. No claim until this is run.

## Publication gate

Keep raw outputs, TRX, journals, absolute paths and environment details under
ignored evidence/. Publish only sanitized metadata, numeric samples, scenario
definitions, versioned source and a reproducible procedure. Review for secrets
even though inputs are synthetic. Record negatives and nulls, and report
limitations alongside results. Do not claim token savings, faster builds,
correctness rates or cost savings from unexecuted tests.

A public report must link the exact artifact versions and benchmark commit,
provide all scenario-level measurements and distinguish recorded developer runs
from independent reproduction. No results are published by this PR.
