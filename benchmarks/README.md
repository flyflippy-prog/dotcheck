# Reproducing dotcheck benchmarks

Read [methodology](methodology.md). Use Windows x64, PowerShell 7, Git, the SDK
selected by global.json and the .NET 10 runtime. Use a clean checkout and run
the pilot first.

```powershell
pwsh -NoProfile -File .\tests\released-benchmarks.ps1 -Repetitions 3 -IncludeTokenInputs
```

The runner verifies the two public ZIPs, builds the synthetic workloads and
writes private evidence to a new directory. Its console reports that path.

Use an isolated Python environment and the versions in [benchmark-requirements.txt](../tests/benchmark-requirements.txt).
Set TIKTOKEN_CACHE_DIR to a private cache, preload both encodings and use
the same cache for tokenization. Set PYTHONDONTWRITEBYTECODE=1 to keep the
checkout clean. Run the tests and process the pilot evidence.

```powershell
python -m pip install -r .\tests\benchmark-requirements.txt
pwsh -NoProfile -File .\tests\benchmark-process-tests.ps1
python .\tests\benchmark-summary-tests.py
python -c "import tiktoken; [tiktoken.get_encoding(x) for x in ('o200k_base','cl100k_base')]"
python .\tests\benchmark-tokens.py "$evidence/results.json" --encoding o200k_base --output "$evidence/o200k.json"
python .\tests\benchmark-tokens.py "$evidence/results.json" --encoding cl100k_base --output "$evidence/cl100k.json"
python .\tests\benchmark-summary.py $evidence --tokens "$evidence/o200k.json" --tokens "$evidence/cl100k.json" --output "$evidence/summary.json"
```

After reviewing a successful pilot, repeat with -Repetitions 21. Preserve failed
runs privately and use new evidence directories. Publish reviewed numeric
samples and allowlisted metadata. See the [v1.1.0 report and dataset](results/v1.1.0/README.md).
