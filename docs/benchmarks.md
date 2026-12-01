# Benchmarks

dotcheck is designed to help developers and coding agents retrieve sufficient
build/test diagnostics without parsing a full console transcript or rerunning
a test solely to retrieve saved details. It does not accelerate the compiler
or guarantee a model token or cost reduction.

We are preparing reproducible measurements of the **published v1.1.0 Windows x64
managed release**, with two distinct comparisons: version regression against
v1.0.0 and a scripted native dotnet test + TRX inspection workflow.

The protocol, workloads, limitations and reproduction steps are in
[benchmarks/](../benchmarks/README.md) and its [methodology](../benchmarks/methodology.md).
No results for this protocol have been published yet. We will report results per
scenario, including overhead, larger outputs and slower cases, where observed.
