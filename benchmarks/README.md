# Reproducing dotcheck benchmarks

Read [methodology](methodology.md) before running. The benchmark scripts are
maintained in [tests](../tests); no benchmark dependency is added to dotcheck.

## Windows x64

Use a clean checkout containing the benchmark protocol, PowerShell 7, Git,
the SDK selected by global.json and .NET 10 runtime for the synthetic projects.
Run on AC power with stable power mode and no competing build workloads.
Run a short pilot first (3 repetitions); after reviewing it, use 15 or 21.

```powershell
pwsh -NoProfile -File .\tests\released-benchmarks.ps1 -Repetitions 3 -IncludeTokenInputs
```

The runner downloads and verifies both published managed ZIPs, builds the
synthetic simulator and writes a new private evidence directory. It does not
install dotcheck, change persistent PATH, modify releases or submit WinGet
manifests. Existing results are not overwritten. Read the console for the
actual evidence path. The current protocol intentionally includes failing,
skipped, invalid and timeout scenarios.

For the measured run, change the repetition count to 15 or 21. Record the
environment conditions required by the methodology.

## Optional token counts

Use an isolated Python environment with an explicitly chosen and pinned
tiktoken package version. Pre-cache the chosen encoding data before measuring
and keep tokenization out of timed trials. For example, using o200k_base:

```powershell
python .\tests\benchmark-tokens.py '<private-results.json>' --encoding o200k_base --output '<new-private-tokens.json>'
```

This reports output-only literal tokens, not model usage. The script makes no
model API calls; tiktoken may need its encoding data if not cached.

## Prepare a report for review

Generate a numeric-only report (optionally include the token file):

```powershell
python .\tests\benchmark-summary.py '<private-evidence-directory>' --tokens '<private-tokens.json>' --output '<new-private-summary.json>'
```

Omit `--tokens` if not measured. The summary validates pairing, hashes, sample
counts and diagnostic assertions; reports medians, quartiles and paired ratios;
and excludes raw streams and fixture paths. Still review environment metadata,
negative results and all limitations before committing any public report.

## Results

No protocol-1 results are published yet. Do not commit raw private evidence.
Public results belong in results/v1.1.0/ after review, including sanitized
metadata and numeric samples. See [benchmark overview](../docs/benchmarks.md).
