dotcheck 1.3.3 accepts POSIX-style long options such as
`--max-output-bytes` alongside existing PowerShell-style options.

```bash
dotcheck --path results.trx --mode failed --max-output-bytes 4096
```

Place dotcheck options before `--dotnet-args`. On Ubuntu x64, Mise can
install the GitHub release directly with
`mise use github:flyflippy-prog/dotcheck@1.3.3`.

## Download and verify

Choose the Windows x64 ZIP or Linux x64 tar.gz and its companion SHA-256 file.
For Ubuntu 24.04 or 26.04 x64 with the required system libraries installed:

```bash
sha256sum --strict -c dotcheck-1.3.3-linux-x64.tar.gz.sha256 &&
  tar -xzf dotcheck-1.3.3-linux-x64.tar.gz &&
  ./dotcheck-1.3.3-linux-x64/dotcheck --version --json
```

Both archives bundle .NET 11. Build and Run use the project SDK.
VSTest is checked on Windows x64 and both Ubuntu x64 versions.
The release checks also cover MTP on Windows x64 and Ubuntu 26.04 x64.

[Installation](https://github.com/flyflippy-prog/dotcheck/blob/v1.3.3/docs/installation.md) · [Compatibility contract](https://github.com/flyflippy-prog/dotcheck/blob/v1.3.3/docs/compatibility.md) · [Changelog](https://github.com/flyflippy-prog/dotcheck/blob/v1.3.3/CHANGELOG.md)
