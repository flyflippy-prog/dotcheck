# Installation

## Verify build provenance

Starting with v1.3.4, the release workflow provides GitHub
Artifact Attestations (SLSA build provenance) for both archives and their SHA-256
files. Older releases, including v1.3.3, do not have these attestations.

Download the archive for your platform and use a current, authenticated
[GitHub CLI](https://cli.github.com/) to verify it. For v1.4.0 on Linux:

```bash
gh attestation verify dotcheck-1.4.0-linux-x64.tar.gz --repo flyflippy-prog/dotcheck --signer-workflow flyflippy-prog/dotcheck/.github/workflows/release.yml --source-ref refs/tags/v1.4.0 --deny-self-hosted-runners
```

On Windows use the same command with `dotcheck-1.4.0-win-x64.zip`. For a
later release, use its exact version in both the filename and source ref. You can
also verify the corresponding `.sha256` file the same way. To require a
specific source commit, add `--source-digest <commit-sha>`. Do not execute a
download if the expected attestation fails verification.

Attestations bind file digests to the GitHub Actions build identity; they do not
replace Authenticode signing, antivirus checks, or trust in the source code.
The existing archive SHA-256 and internal payload checks remain applicable.
See the [GitHub CLI verification guide](https://cli.github.com/manual/gh_attestation_verify).

## Windows x64 via WinGet

Install the community catalog package for the current user:

```powershell
winget install --id flyflippy.dotcheck --exact --source winget --scope user
```

Open a new terminal and run `dotcheck --version`. To upgrade or remove a
WinGet-managed installation, use the corresponding command:

```powershell
winget upgrade --id flyflippy.dotcheck --exact --source winget
winget uninstall --id flyflippy.dotcheck --exact --source winget
```

WinGet removes the previous managed installation before installing the new
version.

Use `winget show --id flyflippy.dotcheck --exact --source winget --versions`
to see which versions are indexed. Catalog updates follow a separate submission
and indexing process after a GitHub Release.

## Linux x64

Install the system libraries before running the self-contained package on a
minimal Ubuntu image. Both releases need `libc6`, `libgcc-s1`, `libstdc++6`,
`zlib1g`, `libssl3t64` and `libgssapi-krb5-2`. Install `libicu74` on Ubuntu
24.04 or `libicu78` on Ubuntu 26.04 for Unicode and locale support.

### Mise (Ubuntu 24.04 and 26.04 x64)

With [Mise](https://mise.jdx.dev/getting-started.html) installed, use its
[GitHub backend](https://mise.jdx.dev/dev-tools/backends/github.html) to install
the published self-contained package without root access (system libraries
above must already be installed). Use Mise v2026.12.8 or later; the workflow
tests that version. No dotcheck registry shorthand or GitHub token is required
for public releases, subject to GitHub API rate limits. If GitHub returns an
API rate-limit error, authenticate Mise using an existing read-only GitHub
token as described in its [GitHub token guide](https://mise.jdx.dev/dev-tools/github-tokens.html).
GitHub Actions can use its built-in token with `contents: read`; no PAT is needed.

```bash
mise use -g github:flyflippy-prog/dotcheck@latest
mise exec -- dotcheck --version --json
```

With Mise activated in your shell, run `dotcheck` directly. In CI and coding
agents, use `mise exec -- dotcheck` to avoid requiring interactive activation.
For a project-specific pinned version, run from the project directory:

```bash
mise use github:flyflippy-prog/dotcheck@1.4.0
mise exec -- dotcheck --version
```

For reproducible CI, pin a tested version and commit the project's Mise config
and lockfile when enabled. The first Linux release is v1.3.0. To switch the
global installation to the latest release or remove the global request and its
unused installations:

```bash
mise use -g github:flyflippy-prog/dotcheck@latest
mise unuse -g github:flyflippy-prog/dotcheck
```

The global and project requests are separate; remove a project request without
`-g` from its project directory. Keep manual and package-managed copies distinct.
Mise selects release assets by platform and verifies their checksums. The
existing Ubuntu x64 support boundary remains unchanged; do not infer support
for ARM64, macOS or Alpine from the use of Mise.

### Manual Linux archive

For Ubuntu 24.04 or 26.04 x64, download the matching `dotcheck-<version>-linux-x64.tar.gz`
and its `.sha256` file from the [release assets](https://github.com/flyflippy-prog/dotcheck/releases).
Use a new directory and substitute the downloaded filename:

```bash
archive='dotcheck-<version>-linux-x64.tar.gz'
sha256sum --strict -c "$archive.sha256" &&
  tar -xzf "$archive" &&
  "./${archive%.tar.gz}/dotcheck" --version -Json
```

For manual installs, invoke the extracted executable by path in CI. It includes the .NET runtime.
Build and test commands use the project SDK. From the project workspace, use
the path to the extracted executable and select VSTest, which the Linux gate
exercises:

```bash
"/path/to/dotcheck" --run --project ./tests/App.Tests/App.Tests.csproj --runner VSTest
```

Option names are case-insensitive. Both `-MaxOutputBytes` and `--maxoutputbytes`
are accepted. See the [CLI inventory](compatibility.md#complete-cli-inventory)
for the option names.

For Microsoft.Testing.Platform, see the
[smoke-tested combination](compatibility.md#native-execution).

Linux sandboxes must allow the isolated worker to create a session, become a
child subreaper, wait for children and use pidfds. A startup refusal reports an
`owned_worker_*` condition before the requested native command starts.

**Shared build outputs across containers require external coordination.**
Linux worktree and journal locks coordinate processes with the same UID and
network namespace. Use separate worktrees, build outputs and journal files, or
serialize access externally if containers share them.

## Windows x64 ZIP

This guide targets v1.4.0. Before publication, use the [latest published release](https://github.com/flyflippy-prog/dotcheck/releases/latest) and its matching guide.

Download the [Windows x64 ZIP](https://github.com/flyflippy-prog/dotcheck/releases/download/v1.4.0/dotcheck-1.4.0-win-x64.zip) and [SHA-256 file](https://github.com/flyflippy-prog/dotcheck/releases/download/v1.4.0/dotcheck-1.4.0-win-x64.zip.sha256) for v1.4.0 into a new directory. In that directory:

```powershell
$zip = '.\dotcheck-1.4.0-win-x64.zip'
$expected = ((Get-Content -LiteralPath "$zip.sha256" -Raw).Trim() -split '\s+')[0]
if ($expected -notmatch '^[0-9a-fA-F]{64}$' -or (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash -ne $expected) { throw 'ZIP checksum mismatch' }
if (Test-Path '.\dotcheck-1.4.0-win-x64') { throw 'Choose a new extraction directory' }
Expand-Archive -LiteralPath $zip -DestinationPath .
$dc = (Resolve-Path '.\dotcheck-1.4.0-win-x64\dotcheck.exe').Path
& $dc --version -Json
```

The managed ZIP includes the .NET 11 runtime. Report and journal inspection need
neither a separate runtime nor PowerShell; PowerShell is the shell used in these
examples. Build/Run use your project's SDK. PATH registration is optional.

Keep LICENSE, NOTICE, both DOTNET license/notice files, and the documentation
with the executable. Extract each version into a separate directory. For v1.3.3, use its
[versioned installation guide](https://github.com/flyflippy-prog/dotcheck/blob/v1.3.3/docs/installation.md). For v1.0.0,
see the [original installation guide](https://github.com/flyflippy-prog/dotcheck/blob/v1.0.0/docs/installation.md). For v1.1.0, see its [installation guide](https://github.com/flyflippy-prog/dotcheck/blob/v1.1.0/docs/installation.md). For v1.2.0 and v1.3.0, use their [v1.2.0 guide](https://github.com/flyflippy-prog/dotcheck/blob/v1.2.0/docs/installation.md) and [v1.3.0 guide](https://github.com/flyflippy-prog/dotcheck/blob/v1.3.0/docs/installation.md), respectively.

Run the executable by its full path, or register the directory for the current user:

```powershell
& 'C:\tools\dotcheck\dotcheck-1.4.0-win-x64\dotcheck.exe' -Help
& 'C:\tools\dotcheck\dotcheck-1.4.0-win-x64\dotcheck.exe' -Install
```

`-Install` registers the current executable's directory in User PATH and records
its location in `DOTCHECK_TOOL_FILE`. It does not copy files. Registration checks
ownership and refuses a directory containing a competing dotcheck script or
command. Keep earlier versions in separate directories.

Open a new terminal after registration. If an IDE retains the old PATH, restart
it. Check command resolution before use:

```powershell
Get-Command dotcheck -All
dotcheck --version --json
```

Aliases, functions, and older commands can take precedence. Use the explicit
executable path when resolution is uncertain.

## Manual upgrade

Download and verify the new release into a separate directory. Stop active runs;
use the previously registered executable's `-Uninstall` to remove owned
registration, then register the new executable with `-Install` if needed. Open a
new shell and confirm the resolved command and version. Keep the previous ZIP
and directory for rollback. Never mix manual registration with a package manager.

## Manual removal and rollback

For a manually registered copy:

```powershell
& 'C:\tools\dotcheck\dotcheck-1.4.0-win-x64\dotcheck.exe' -Uninstall
```

This removes owned registration, not files. Stop active runs before removing the
version directory. Re-register a retained version to roll back. Do not remove
unrelated PATH entries, commands, or reports.
