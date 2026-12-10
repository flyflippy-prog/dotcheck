dotcheck 1.3.2 refreshes its release verification. The NativeSmoke harness uses
Microsoft.NET.Test.Sdk 18.13.0 for its VSTest checks. Existing dotcheck command
lines and integrations continue to work.

## Download and verify

Choose the Windows x64 ZIP or Linux x64 tar.gz and its companion SHA-256 file.
For Ubuntu 24.04 or 26.04 x64, with the required system libraries installed:

```bash
sha256sum --strict -c dotcheck-1.3.2-linux-x64.tar.gz.sha256 &&
  tar -xzf dotcheck-1.3.2-linux-x64.tar.gz &&
  ./dotcheck-1.3.2-linux-x64/dotcheck --version -Json
```

Both archives include the .NET 11 runtime; Build and Run use the project SDK.
The Linux archive is built on Ubuntu 26.04 and checked on both Ubuntu LTS
versions. Windows retains its existing verification and portable installation
checks. Linux MTP, Linux Native AOT, ARM64 and other distributions need
separate verification.

[Installation](https://github.com/flyflippy-prog/dotcheck/blob/v1.3.2/docs/installation.md) · [Compatibility contract](https://github.com/flyflippy-prog/dotcheck/blob/v1.3.2/docs/compatibility.md) · [Changelog](https://github.com/flyflippy-prog/dotcheck/blob/v1.3.2/CHANGELOG.md)
