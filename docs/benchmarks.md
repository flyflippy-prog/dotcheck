# Benchmarks

The benchmark uses the published Windows x64 managed ZIPs for dotcheck v1.0.0
and v1.1.0. It covers release comparisons, native diagnostic workflows,
saved-evidence inspection and capped output.

The measured dataset contains 21 pairs per scenario. The report includes
diagnostic assertions, exact output bytes, literal token counts under two
encodings, and sampled root memory. See the [report and sanitized JSON](../benchmarks/results/v1.1.0/README.md).

The workloads are synthetic. Follow the [methodology](../benchmarks/methodology.md)
and [reproduction instructions](../benchmarks/README.md) to repeat the run.
