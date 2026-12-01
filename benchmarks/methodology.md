# Benchmark methodology

Protocol 2 measures the public managed Windows x64 ZIPs for dotcheck 1.0.0
and 1.1.0. Each comparison states what constitutes a sufficient diagnosis.

| Scenario | Baseline / candidate | Required evidence |
|---|---|---|
| startup | 1.0.0 / 1.1.0 | JSON help and exit 0 |
| reader10000 | 1.0.0 / 1.1.0 | 10,000 passed rows and exit 0 |
| journal1000 | 1.0.0 / 1.1.0 | Successful last run in 1,000 synthetic start/finish pairs |
| green | Native VSTest + TRX / dotcheck Run | Selected test passed |
| failing-stack | Native VSTest / dotcheck Run | Name and assertion message for the selected failure. Stack retrieval is measured in the saved scenarios. |
| warnings | Native VSTest / dotcheck Run | CS1030 during a rebuild, threshold zero, and distinguish native success from policy rejection |
| skipped | Same simulator / dotcheck Run with simulator | One valid skip and rejection by the no-skips policy |
| counter-conflict | Same simulator with TRX read / dotcheck Run with simulator | Skipped counter differs from row count, so success cannot be established |
| timeout | Native VSTest / dotcheck Run | Enforce a 3 s limit on a selected slow test; deadline origins differ |
| compile-error | Native VSTest / dotcheck Run | Nonzero exit, CS1525 and CompilerError.cs, no successful test verdict |
| saved-reread | 1.0.0 / 1.1.0 | 10,000 rows, 100 failures, 9,900 passes, exit 1 |
| journal-replay | 1.0.0 / 1.1.0 | Same journal and TRX, retained failed verdict, test, assertion and stack frame. 1.1.0 additionally confirms the report fingerprint. |
| saved-investigation | 1.0.0 / 1.1.0 | List the failures, then retrieve the selected test name, assertion and first 20 of 80 stack frames from the same TRX |
| missing-trx | 1.0.0 / 1.1.0 | Exit 2 and path_unavailable |
| empty-trx | 1.0.0 / 1.1.0 | Valid XML with zero rows, exit 2 and no_tests |
| empty-file, corrupt-trx | 1.0.0 / 1.1.0 | Exit 2 and unreadable_or_invalid_xml |
| stale-trx | 1.0.0 / 1.1.0 | Exit 2 and no_fresh_reports against fixed UTC cutoff |
| contradictory-trx | 1.0.0 / 1.1.0 | Exit 2 and counter_result_mismatch |
| budget-1024, budget-4096, budget-16384 | Uncapped 1.1.0 / capped 1.1.0 | Full response contains 100 details and exceeds cap. Capped response fits including newline, parses as JSON, preserves fail and exit 1, and accounts for hidden details. |

The saved scenarios launch reader or journal inspection only. They check that the
saved file hashes remain unchanged and report follow-up timings and byte counts
separately. The budget experiments compare a complete diagnostic response with
a smaller failure verdict. Losing the detail is part of the observed result.
Version comparisons bundle the runtime shipped with each artifact.

Native and wrapped tests use the same project, test filter, VSTest loggers,
configuration and build flags. Non-build cases share prebuilt outputs; warnings
and compiler errors rebuild with restored dependencies. Invalid counters and
consistent skips use a simulator on both sides, so these rows establish no
VSTest compatibility. Native inspection is scenario-specific. It does not serve
as a general TRX validator. The wrapped run also performs journaling for each
trial. The external timeout requests tree termination, whereas the wrapper
must report confirmed process-tree completion. Neither timeout result proves a
test assertion was reached.

## Run and measure

Run a 3-pair pilot on Windows x64 and validate all samples and both token files.
Freeze the protocol commit before the main run. Run 21 paired repetitions per
scenario, alternately starting with each variant, sequentially and after one
excluded warm-up per variant. Use AC power, a stable power scheme, and no
competing builds. Keep all measured repetitions. A failed gate invalidates
the run and leaves its evidence private. Diagnose the failure before repeating
the full run with a new identifier. Warm-up primes the OS cache.

A clean checkout identifies the protocol commit. Verify ZIP SHA-256 before
extraction, then check the version/build in both PE file resources and candidate
runtime identity via its JSON version command. The worker starts inside an
owned Windows kill-on-close Job. Each capture has concurrent bounded streams,
a process deadline and a finite pipe-drain deadline. The coordinator records
OS, architecture, SDK, applicable runtime inventory, PowerShell, CPU, RAM,
filesystem, power plan and AC status. It records before/after CPU load snapshots,
which describe two observations and cannot establish sustained idle conditions.

- Process wall time covers launch through capture drain. Baseline native trials
  add explicit inspection time where applicable. Saved workflows also include
  elapsed time across the steps and diagnostic validation. No metric isolates
  wrapper overhead or estimates first-token latency.
- Byte counts use exact UTF-8 bytes from stdout and stderr plus the emitted
  inspection string when applicable. Explicit follow-up process streams are
  counted separately. No line-ending normalization is applied.
- Tokens use tiktoken 0.12.0, o200k_base as the primary encoding and cl100k_base
  as sensitivity analysis. Count each literal stream and step separately. Cache
  encoding data and tokenize after the timed run. These are output-only counts
  with no message framing, prompt, tool parameters, cached tokens or billing.
- Root PeakWorkingSet64 is polled while the version process is alive. It does
  not include descendants and can be missing. Retain nulls and report the count
  of usable matched pairs. No metric estimates total process-tree memory.
- Use medians and inclusive linear-interpolation quartiles. Compute differences
  and ratios within each repetition before summarizing. A zero denominator has
  no ratio. Keep all valid paired observations, including slower trials.
- Actions count native invocations or explicit TRX reads. These are scripted
  workflows. No model participates in these measurements.

## Publication and independent reproduction

Keep raw outputs, TRX, journals and machine paths under ignored evidence/.
Publish only allowlisted metadata and numeric samples. Inspect the sanitized
artifact before pushing. Report every scenario, including missing measurements
and cases with larger outputs or longer elapsed times. Include protocol commit
and both release hashes. One machine and synthetic workloads cannot establish
a general performance effect. Record independent reruns as separate datasets.

For a real-agent experiment, preregister fixed tasks and pass/fail diagnostics,
model snapshot, prompts, tool access, token budget and stop criteria. Blind the
grading where possible, randomize variant order in paired independent sessions,
and record task success, reruns, latency and actual API usage (input, output and
cached tokens where reported). Test multiple projects and publish incomplete
trials as well as successes.
