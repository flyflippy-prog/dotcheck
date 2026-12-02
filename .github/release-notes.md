dotcheck 1.3.0 adds a self-contained Linux x64 package for Ubuntu 24.04 and
26.04 LTS. Use the same CLI for builds, filtered VSTest execution, and replay
of saved TRX reports and journals on Ubuntu and Windows.

## Ubuntu in CI

Verify the archive before extraction. Build and Run use the .NET SDK selected
by your project.

```bash
sha256sum --strict -c dotcheck-1.3.0-linux-x64.tar.gz.sha256 &&
  tar -xzf dotcheck-1.3.0-linux-x64.tar.gz &&
  ./dotcheck-1.3.0-linux-x64/dotcheck -Run -Project tests/App.Tests/App.Tests.csproj -Runner VSTest -Json
```

The same Linux archive is built on Ubuntu 26.04 and verified after extraction
on both Ubuntu LTS versions. Linux cleanup covers owned descendants after
timeouts and interruption. Case-distinct TRX paths remain distinct, and
journal replay commands use Bash quoting.

## Downloads and compatibility

Choose the Linux x64 tar.gz or Windows x64 ZIP and its matching SHA-256 file.
Both packages include the .NET 11 runtime and can inspect saved reports without
PowerShell or a separately installed .NET runtime. The Windows ZIP remains
the Windows distribution. The release gate covers Windows filtered MTP and
portable installation checks. Linux verification covers VSTest on .NET 11.

[Installation](https://github.com/flyflippy-prog/dotcheck/blob/v1.3.0/docs/installation.md) · [Compatibility contract](https://github.com/flyflippy-prog/dotcheck/blob/v1.3.0/docs/compatibility.md) · [Changelog](https://github.com/flyflippy-prog/dotcheck/blob/v1.3.0/CHANGELOG.md)
