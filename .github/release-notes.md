dotcheck 1.3.1 hardens Linux process startup for coding agents and restricted
containers. It detects unavailable process-management operations before
launching the requested native build or test command.

## What’s fixed

- Check `waitpid` before native execution, preventing a denied wait operation
  from leaving a worktree leased indefinitely at startup.
- Report specific `owned_worker_*` conditions for blocked Linux worker
  operations; distinguish handshake failures from missing dotnet.
- Preserve the existing cleanup lease until owned descendants are confirmed
  gone. Startup refusals return exit 2 with `outcome=runner_failed` and
  `processTreeCompleted=null`.

## Restricted containers

The regression gate exercises the self-contained binary as a non-root user
under default Docker seccomp, with no capabilities, no new privileges, no
network and a read-only root filesystem. It covers standalone report reading,
startup refusals and a late signal denial. Real SDK and VSTest checks run
separately on Ubuntu.

Minimal Ubuntu images require the documented system libraries, including ICU.
Containers in different network namespaces must use separate build outputs
and journals or coordinate access externally. These checks do not establish
compatibility with every cloud agent sandbox.

## Download and verify

Choose the Windows x64 ZIP or Linux x64 tar.gz and its companion SHA-256 file.
For Ubuntu 24.04 or 26.04 x64, with the required system libraries installed:

```bash
sha256sum --strict -c dotcheck-1.3.1-linux-x64.tar.gz.sha256 &&
  tar -xzf dotcheck-1.3.1-linux-x64.tar.gz &&
  ./dotcheck-1.3.1-linux-x64/dotcheck --version -Json
```

Both archives include the .NET 11 runtime; Build and Run use the project SDK.
The Linux archive is built on Ubuntu 26.04 and checked on both Ubuntu LTS
versions. Windows retains its existing verification and portable installation
checks. Linux MTP, Linux Native AOT, ARM64 and other distributions need
separate verification.

[Installation](https://github.com/flyflippy-prog/dotcheck/blob/v1.3.1/docs/installation.md) · [Compatibility contract](https://github.com/flyflippy-prog/dotcheck/blob/v1.3.1/docs/compatibility.md) · [Changelog](https://github.com/flyflippy-prog/dotcheck/blob/v1.3.1/CHANGELOG.md)
