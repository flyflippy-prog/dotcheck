dotcheck 1.1.0 improves the first response to failed .NET build and test checks.

- See the primary failure, its evidence, and a command to revisit a journaled attempt.
- Distinguish failed tests, invalid TRX, and policy rejections from one another.
- Inspect counter mismatches with the summary value and the observed result-row count.
- Bound stdout in UTF-8 bytes with `-MaxOutputBytes` and identify the executable
  with `--version -Json`.
- Use report fingerprints and `-CheckReuse` to compare known inputs from a saved attempt.

Download `dotcheck-1.1.0-win-x64.zip` and compare its SHA-256 with the accompanying
`.sha256` file. Extract the complete archive, including LICENSE, NOTICE, and the
Microsoft .NET license and third-party notices. The archive includes the runtime.
Build and Run use the .NET SDK selected by your project.

The ZIP contains the self-contained managed Windows x64 build. The separate
MTP smoke gate exercises filtered execution and the TRX extension on Windows x64.
See the compatibility contract for the corrected `outcome` values and runner scope.

See README.md for usage and SECURITY.md for vulnerability reporting.
