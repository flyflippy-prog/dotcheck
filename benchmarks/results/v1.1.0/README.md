# dotcheck 1.1.0 Windows x64 benchmark results

The full series contains 462 measured pairs across 22 scenarios and 21 repetitions per scenario. The source commit is [6e92bf753e095169c114e8a66093d3cd1764f880](https://github.com/flyflippy-prog/dotcheck/tree/6e92bf753e095169c114e8a66093d3cd1764f880).

See the [protocol](../../methodology.md), [reproduction steps](../../README.md) and [sanitized samples and statistics](summary.json). The baseline is the older release for version and saved-evidence scenarios, direct native execution for scripted diagnostic scenarios, and uncapped 1.1.0 for output budgets.

## Environment

- Microsoft Windows NT 10.0.26300.0, X64, 13th Gen Intel(R) Core(TM) i7-1365U, 10 cores and 12 logical processors, 63.69 GiB RAM, ReFS.
- .NET SDK 11.0.100, PowerShell 7.7.0. Runtime inventory and public artifact URLs, hashes and build IDs are in the JSON.
- Power source Online. Power scheme 381b4222-f694-41f0-9685-ff5bb260df2e. Processor load snapshots before and after the benchmark were 32% and 56%. These snapshots do not establish idle or consistent load throughout the run.
- CPython 3.13.7 in a local virtual environment with tiktoken 0.12.0. Both encodings were cached before the main run. Tokenization was a separate postprocessing step.

## Findings

- In the warning-threshold workload, median output was 11,129 bytes for native VSTest with inspection and 2,193 bytes for dotcheck. The corresponding o200k_base counts were 4,047 and 808. The wrapper supplied the warning code and policy verdict with a bounded list.
- The compiler-error workload yielded 10,434 bytes and 3,810 o200k_base tokens in the native baseline. The wrapper yielded 1,376 bytes and 487 tokens while retaining the compiler error code and source filename.
- The wrapper emitted more output than the baseline for green, assertion failure, skip, counter conflict and timeout. Its structured output includes fields such as cause, provenance and journal evidence. Output volume depends on the diagnostic scenario and the format and length of paths in the captured streams.
- Both releases recovered the required evidence on the saved two-step workflow without invoking another test. They produced the same byte and token counts on that workload. The 1.1.0 journal replay additionally confirmed the report fingerprint. The contradictory-TRX response also carried more diagnostic detail in 1.1.0.
- The uncapped query emitted 126,151 bytes. Each configured cap yielded the same 86-byte JSON verdict with 100 hidden records, preserving exit 1. The capped output omits the requested failure details.
- In the three version comparisons, 1.1.0 used a higher sampled root peak working set. All pairs had a live root sample on this machine. Descendant working sets are outside the measurement.

## Validation

1. Reviewed the benchmark diff and aligned both variants on project, test filter,
   configuration, loggers and build flags. Checked captured exit and diagnostic
   evidence against fixed criteria. Verified the public ZIP SHA-256 values against
   both downloaded files and GitHub asset metadata. Verified both PE product
   versions and build IDs and the 1.1.0 runtime identity. Separate host traces
   identified the bundled .NET runtimes as 10.0.13 and 11.0.0, respectively.
2. Parsed all benchmark PowerShell and Python sources. Passed nine Python
   regression tests and the capture tests for hash tampering, exact stream bytes,
   process timeout, capture limits and owner death. The published 1.1.0 binary
   passed 35 existing process checks, including inherited pipes. A focused
   post-run path smoke verified a directory with spaces and literal brackets.
3. Intermediate pilots exposed two harness defects. The original fixture could
   fit under the 16 KiB cap and therefore failed to test truncation. PowerShell's
   sum also serialized saved byte counts as fractional JSON numbers. Both were
   corrected before the qualifying three-pair pilot. Both tokenizer summaries
   passed on the qualifying pilot, and every main-series repetition was retained.
4. Recomputed byte counts, both token counts and all public statistics for the
   924 main-series observations using a separate validation script. Checked
   pairing and trial order and scanned the exported fields for host and path
   data. The JSON exports numeric samples and allowlisted environment metadata.

## Limits and a separate agent experiment

This is one Windows machine and a synthetic corpus. The wrapper comparison
includes journaling, and the synthetic skip and counter-conflict rows use a
simulator. The baseline makes scenario-specific diagnoses. The public JSON
field nativeExit for the wrapper carries the CLI's reported value and may hold
the wrapper's adjudicated timeout exit. The baseline timeout exit is observed
after external termination. Read these fields in context.

The token columns count literal tool output. They omit prompts, message
framing, tool parameters, cached tokens and billing. The recorded processor
load changed between the two observations. A separate machine reproduction
remains open.

For a real-agent study, freeze the tasks, model snapshot, prompts, tool access,
budget and stopping rules. Use randomized paired assignments in separate agent
sessions and grade diagnoses against a fixed rubric. Record task success,
correct evidence, reruns, tool calls and actual provider-reported input, output
and cached tokens. Include incomplete trials and repeat across representative
projects. See the [experiment outline in the protocol](../../methodology.md#publication-and-independent-reproduction).

## Exact captured output in bytes

Totals include stdout, stderr and the native baseline's inspection text where applicable. The JSON includes each component. Cells show median [Q1, Q3]. Differences and ratios summarize within-pair comparisons. Warm-ups are excluded.

| Scenario | Baseline | Candidate | Paired candidate − baseline | Paired candidate / baseline | Valid pairs |
|---|---:|---:|---:|---:|---:|
| startup | 1,335 [1,335, 1,335] | 1,523 [1,523, 1,523] | 188 [188, 188] | 1.141 [1.141, 1.141] | 21 |
| reader10000 | 107 [107, 107] | 107 [107, 107] | 0 [0, 0] | 1 [1, 1] | 21 |
| journal1000 | 213 [213, 213] | 213 [213, 213] | 0 [0, 0] | 1 [1, 1] | 21 |
| green | 569 [568, 569] | 866 [865, 866] | 297 [297, 297] | 1.522 [1.522, 1.523] | 21 |
| failing-stack | 989 [988, 989] | 1,488 [1,487, 1,489] | 499 [499, 500] | 1.505 [1.505, 1.506] | 21 |
| warnings | 11,129 [11,128, 11,129] | 2,193 [2,192, 2,194] | -8,936 [-8,936, -8,935] | 0.197 [0.197, 0.197] | 21 |
| skipped | 224 [223, 224] | 1,308 [1,306, 1,309] | 1,084 [1,083, 1,085] | 5.844 [5.844, 5.857] | 21 |
| counter-conflict | 237 [236, 237] | 1,849 [1,845, 1,849] | 1,612 [1,609, 1,612] | 7.802 [7.802, 7.818] | 21 |
| timeout | 216 [216, 216] | 1,141 [1,141, 1,142] | 925 [925, 926] | 5.282 [5.282, 5.287] | 21 |
| compile-error | 10,434 [10,434, 10,434] | 1,376 [1,375, 1,376] | -9,058 [-9,059, -9,058] | 0.132 [0.132, 0.132] | 21 |
| saved-reread | 108 [108, 108] | 108 [108, 108] | 0 [0, 0] | 1 [1, 1] | 21 |
| journal-replay | 1,404 [1,404, 1,404] | 1,960 [1,960, 1,960] | 556 [556, 556] | 1.396 [1.396, 1.396] | 21 |
| saved-investigation | 1,574 [1,574, 1,574] | 1,574 [1,574, 1,574] | 0 [0, 0] | 1 [1, 1] | 21 |
| missing-trx | 177 [177, 177] | 177 [177, 177] | 0 [0, 0] | 1 [1, 1] | 21 |
| empty-trx | 167 [167, 167] | 167 [167, 167] | 0 [0, 0] | 1 [1, 1] | 21 |
| empty-file | 189 [189, 189] | 189 [189, 189] | 0 [0, 0] | 1 [1, 1] | 21 |
| corrupt-trx | 186 [186, 186] | 186 [186, 186] | 0 [0, 0] | 1 [1, 1] | 21 |
| stale-trx | 176 [176, 176] | 176 [176, 176] | 0 [0, 0] | 1 [1, 1] | 21 |
| contradictory-trx | 185 [185, 185] | 367 [367, 367] | 182 [182, 182] | 1.984 [1.984, 1.984] | 21 |
| budget-1024 | 126,151 [126,151, 126,151] | 86 [86, 86] | -126,065 [-126,065, -126,065] | 0.001 [0.001, 0.001] | 21 |
| budget-4096 | 126,151 [126,151, 126,151] | 86 [86, 86] | -126,065 [-126,065, -126,065] | 0.001 [0.001, 0.001] | 21 |
| budget-16384 | 126,151 [126,151, 126,151] | 86 [86, 86] | -126,065 [-126,065, -126,065] | 0.001 [0.001, 0.001] | 21 |

## Output tokens with o200k_base

| Scenario | Baseline | Candidate | Paired candidate − baseline | Paired candidate / baseline | Valid pairs |
|---|---:|---:|---:|---:|---:|
| startup | 386 [386, 386] | 428 [428, 428] | 42 [42, 42] | 1.109 [1.109, 1.109] | 21 |
| reader10000 | 37 [37, 37] | 37 [37, 37] | 0 [0, 0] | 1 [1, 1] | 21 |
| journal1000 | 79 [79, 79] | 79 [79, 79] | 0 [0, 0] | 1 [1, 1] | 21 |
| green | 207 [207, 207] | 348 [344, 351] | 141 [137, 144] | 1.681 [1.662, 1.696] | 21 |
| failing-stack | 305 [305, 305] | 541 [539, 543] | 236 [234, 238] | 1.774 [1.767, 1.78] | 21 |
| warnings | 4,047 [4,047, 4,047] | 808 [804, 809] | -3,239 [-3,243, -3,238] | 0.2 [0.199, 0.2] | 21 |
| skipped | 88 [88, 90] | 507 [503, 510] | 417 [415, 420] | 5.682 [5.644, 5.761] | 21 |
| counter-conflict | 90 [89, 92] | 687 [680, 692] | 597 [590, 601] | 7.634 [7.522, 7.733] | 21 |
| timeout | 71 [71, 71] | 395 [391, 396] | 324 [320, 325] | 5.563 [5.507, 5.577] | 21 |
| compile-error | 3,810 [3,810, 3,810] | 487 [484, 490] | -3,323 [-3,326, -3,320] | 0.128 [0.127, 0.129] | 21 |
| saved-reread | 37 [37, 37] | 37 [37, 37] | 0 [0, 0] | 1 [1, 1] | 21 |
| journal-replay | 438 [438, 438] | 624 [624, 624] | 186 [186, 186] | 1.425 [1.425, 1.425] | 21 |
| saved-investigation | 318 [318, 318] | 318 [318, 318] | 0 [0, 0] | 1 [1, 1] | 21 |
| missing-trx | 56 [56, 56] | 56 [56, 56] | 0 [0, 0] | 1 [1, 1] | 21 |
| empty-trx | 55 [55, 55] | 55 [55, 55] | 0 [0, 0] | 1 [1, 1] | 21 |
| empty-file | 60 [60, 60] | 60 [60, 60] | 0 [0, 0] | 1 [1, 1] | 21 |
| corrupt-trx | 60 [60, 60] | 60 [60, 60] | 0 [0, 0] | 1 [1, 1] | 21 |
| stale-trx | 57 [57, 57] | 57 [57, 57] | 0 [0, 0] | 1 [1, 1] | 21 |
| contradictory-trx | 58 [58, 58] | 109 [109, 109] | 51 [51, 51] | 1.879 [1.879, 1.879] | 21 |
| budget-1024 | 22,522 [22,522, 22,522] | 21 [21, 21] | -22,501 [-22,501, -22,501] | 0.001 [0.001, 0.001] | 21 |
| budget-4096 | 22,522 [22,522, 22,522] | 21 [21, 21] | -22,501 [-22,501, -22,501] | 0.001 [0.001, 0.001] | 21 |
| budget-16384 | 22,522 [22,522, 22,522] | 21 [21, 21] | -22,501 [-22,501, -22,501] | 0.001 [0.001, 0.001] | 21 |

## Output tokens with cl100k_base

| Scenario | Baseline | Candidate | Paired candidate − baseline | Paired candidate / baseline | Valid pairs |
|---|---:|---:|---:|---:|---:|
| startup | 386 [386, 386] | 428 [428, 428] | 42 [42, 42] | 1.109 [1.109, 1.109] | 21 |
| reader10000 | 37 [37, 37] | 37 [37, 37] | 0 [0, 0] | 1 [1, 1] | 21 |
| journal1000 | 78 [78, 78] | 78 [78, 78] | 0 [0, 0] | 1 [1, 1] | 21 |
| green | 208 [208, 208] | 347 [345, 351] | 139 [137, 143] | 1.668 [1.659, 1.688] | 21 |
| failing-stack | 304 [304, 304] | 539 [535, 540] | 235 [231, 236] | 1.773 [1.76, 1.776] | 21 |
| warnings | 4,090 [4,090, 4,090] | 807 [805, 809] | -3,283 [-3,285, -3,281] | 0.197 [0.197, 0.198] | 21 |
| skipped | 90 [89, 91] | 504 [500, 507] | 413 [411, 417] | 5.584 [5.549, 5.633] | 21 |
| counter-conflict | 91 [90, 93] | 683 [676, 689] | 592 [587, 596] | 7.489 [7.409, 7.596] | 21 |
| timeout | 71 [71, 71] | 393 [389, 394] | 322 [318, 323] | 5.535 [5.479, 5.549] | 21 |
| compile-error | 3,849 [3,849, 3,849] | 485 [483, 488] | -3,364 [-3,366, -3,361] | 0.126 [0.125, 0.127] | 21 |
| saved-reread | 37 [37, 37] | 37 [37, 37] | 0 [0, 0] | 1 [1, 1] | 21 |
| journal-replay | 432 [432, 432] | 619 [619, 619] | 187 [187, 187] | 1.433 [1.433, 1.433] | 21 |
| saved-investigation | 316 [316, 316] | 316 [316, 316] | 0 [0, 0] | 1 [1, 1] | 21 |
| missing-trx | 55 [55, 55] | 55 [55, 55] | 0 [0, 0] | 1 [1, 1] | 21 |
| empty-trx | 54 [54, 54] | 54 [54, 54] | 0 [0, 0] | 1 [1, 1] | 21 |
| empty-file | 58 [58, 58] | 58 [58, 58] | 0 [0, 0] | 1 [1, 1] | 21 |
| corrupt-trx | 58 [58, 58] | 58 [58, 58] | 0 [0, 0] | 1 [1, 1] | 21 |
| stale-trx | 56 [56, 56] | 56 [56, 56] | 0 [0, 0] | 1 [1, 1] | 21 |
| contradictory-trx | 57 [57, 57] | 108 [108, 108] | 51 [51, 51] | 1.895 [1.895, 1.895] | 21 |
| budget-1024 | 22,521 [22,521, 22,521] | 21 [21, 21] | -22,500 [-22,500, -22,500] | 0.001 [0.001, 0.001] | 21 |
| budget-4096 | 22,521 [22,521, 22,521] | 21 [21, 21] | -22,500 [-22,500, -22,500] | 0.001 [0.001, 0.001] | 21 |
| budget-16384 | 22,521 [22,521, 22,521] | 21 [21, 21] | -22,500 [-22,500, -22,500] | 0.001 [0.001, 0.001] | 21 |

## Sampled root peak working set in bytes

| Scenario | Baseline | Candidate | Paired candidate − baseline | Paired candidate / baseline | Valid pairs |
|---|---:|---:|---:|---:|---:|
| startup | 60,211,200 [59,916,288, 61,079,552] | 64,655,360 [63,381,504, 66,510,848] | 4,571,136 [3,497,984, 5,369,856] | 1.076 [1.058, 1.089] | 21 |
| reader10000 | 95,154,176 [94,490,624, 95,604,736] | 103,972,864 [102,780,928, 104,882,176] | 9,265,152 [7,626,752, 9,584,640] | 1.097 [1.08, 1.101] | 21 |
| journal1000 | 82,743,296 [82,186,240, 83,480,576] | 88,076,288 [87,146,496, 89,063,424] | 5,419,008 [4,497,408, 6,545,408] | 1.065 [1.056, 1.08] | 21 |

The memory statistic describes the root binary while observable. The JSON gives missing counts for each side.

## Follow-up steps

Stdout (bytes)

| Scenario | Baseline | Candidate | Paired candidate − baseline | Paired candidate / baseline | Valid pairs |
|---|---:|---:|---:|---:|---:|
| Step 1 | 248 [248, 248] | 248 [248, 248] | 0 [0, 0] | 1 [1, 1] | 21 |
| Step 2 | 1,326 [1,326, 1,326] | 1,326 [1,326, 1,326] | 0 [0, 0] | 1 [1, 1] | 21 |

Stderr (bytes)

| Scenario | Baseline | Candidate | Paired candidate − baseline | Paired candidate / baseline | Valid pairs |
|---|---:|---:|---:|---:|---:|
| Step 1 | 0 [0, 0] | 0 [0, 0] | 0 [0, 0] | — | 21 |
| Step 2 | 0 [0, 0] | 0 [0, 0] | 0 [0, 0] | — | 21 |

o200k_base (tokens)

| Scenario | Baseline | Candidate | Paired candidate − baseline | Paired candidate / baseline | Valid pairs |
|---|---:|---:|---:|---:|---:|
| Step 1 | 71 [71, 71] | 71 [71, 71] | 0 [0, 0] | 1 [1, 1] | 21 |
| Step 2 | 247 [247, 247] | 247 [247, 247] | 0 [0, 0] | 1 [1, 1] | 21 |

cl100k_base (tokens)

| Scenario | Baseline | Candidate | Paired candidate − baseline | Paired candidate / baseline | Valid pairs |
|---|---:|---:|---:|---:|---:|
| Step 1 | 70 [70, 70] | 70 [70, 70] | 0 [0, 0] | 1 [1, 1] | 21 |
| Step 2 | 246 [246, 246] | 246 [246, 246] | 0 [0, 0] | 1 [1, 1] | 21 |
