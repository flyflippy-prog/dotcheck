# WinGet distribution

The official community catalog lists `flyflippy.dotcheck` for Windows x64.
See the [installation guide](installation.md#windows-x64-via-winget) for
installation, upgrade, and removal. The initial [v1.0.0 submission](https://github.com/microsoft/winget-pkgs/pull/458040)
and the [v1.3.2 update](https://github.com/microsoft/winget-pkgs/pull/506066) and
[v1.3.3 update](https://github.com/microsoft/winget-pkgs/pull/507137) have merged.
Each catalog update follows a separate submission after the GitHub Release.
Preserve published tags, archives, checksums, and version-specific URLs.

The WinGet manifest uses a ZIP containing the Windows x64 executable.
The installation instructions select user scope. The ZIP includes documentation,
LICENSE, NOTICE, and the Microsoft .NET license/third-party notices. It is self-contained, so the
manifest does not require an installed runtime. An SDK is needed only for Build/Run.

WinGet supports ZIP archives with `NestedInstallerType: portable` and an explicit
executable path/command alias. See the [Microsoft manifest specification](https://github.com/microsoft/winget-pkgs/blob/master/doc/manifest/schema/1.12.0/installer.md).
WinGet's [portable installation implementation](https://github.com/microsoft/winget-cli/blob/master/src/AppInstallerCLICore/Workflows/PortableFlow.cpp)
retains archive contents; installation tests must confirm that all four
license/notice files remain present on the target machine.

## Required release information

Before generating the final manifest, confirm:

- The repository is `https://github.com/flyflippy-prog/dotcheck`.
- The package identifier is `flyflippy.dotcheck`; the publisher display name is
  flyflippy. Check for an existing package or submission before opening a PR.
- A published, version-specific GitHub ZIP URL and the matching local archive.
- Successful clean-machine installation, command resolution, upgrade, and removal.

Use `flyflippy.dotcheck` in install and uninstall commands.

## Generate manifests

Publish the verified ZIP from the draft GitHub Release, then run:

```powershell
pwsh -NoProfile -File .\scripts\new-winget-manifest.ps1 `
  -Archive .\artifacts\dotcheck-1.3.2-win-x64.zip `
  -PackageIdentifier flyflippy.dotcheck `
  -RepositoryUrl https://github.com/flyflippy-prog/dotcheck `
  -InstallerUrl https://github.com/flyflippy-prog/dotcheck/releases/download/v1.3.2/dotcheck-1.3.2-win-x64.zip
```

The script reads the version, architecture, and executable path from the actual
ZIP and computes its SHA-256. It requires project/runtime license materials and
rejects evidence-bearing packages and unversioned download URLs. It generates
version, installer, and en-US locale manifests under `artifacts/winget`, using
schema 1.12.0. Existing output is never overwritten.

The installer declares a portable ZIP, the `dotcheck` alias, and
uninstall-before-upgrade behavior. Portable manifests omit `Scope`; choose
`--scope user` when installing. WinGet owns registration and removal. Do not
configure installer switches that call dotcheck's manual `-Install` or `-Uninstall`;
mixing both mechanisms leaves ambiguous PATH ownership.

## Validate and test

```powershell
winget validate --manifest .\artifacts\winget
```

Download the published asset into a fresh directory and compare its SHA-256 with
`InstallerSha256`. A local archive hash does not verify the uploaded download.
Then test in Windows Sandbox or a disposable Windows x64 VM, with local manifests
enabled in that environment:

```powershell
winget settings --enable LocalManifestFiles
winget install --manifest .\artifacts\winget --scope user
Get-Command dotcheck -All
dotcheck -Help
dotcheck -Path .\synthetic-passed.trx -Json
```

Check installed license files, Apps & Features registration, behavior without an
installed runtime, spaces in paths, and an existing unrelated command. Check that
a fresh shell resolves the intended copy. Test upgrade from a prior disposable
test version, then removal:

```powershell
winget uninstall --name dotcheck --exact --scope user
```

Verify owned files/aliases are removed while unrelated PATH entries, commands,
and reports remain intact. Do not run installation tests against a working copy.
Before community-source indexing, local manifests may appear under an ARP ID;
the command above selects the test installation by its exact name. Once indexed,
use `--id flyflippy.dotcheck --exact` for normal package operations.

The manually dispatched `WinGet installation` workflow runs portable package
installation tests on a disposable GitHub-hosted Windows runner. It validates
the generated manifests, serves the candidate archive over loopback, and checks
installation, a synthetic-version upgrade, installed application behavior,
license retention, command resolution, removal, and reinstallation. Its temporary
localhost manifests and synthetic prior version are never submitted. The runner
includes an SDK; this does not replace a separate check on a machine without .NET.
The test script refuses existing dotcheck installations. Local execution requires
the explicit `-AllowLocalInstallation` switch, WinGet 1.12 or later, and locally
enabled manifests; it installs and removes a user-scoped test copy.

## Automatic submission

The separate `Submit WinGet release` workflow runs after a stable GitHub Release
is published, not when a tag or draft is created. It downloads the public Windows
ZIP and companion checksum, verifies both against GitHub release metadata,
checks the tag commit and internal payload hashes, generates the same three
manifests with the existing script, and runs WinGet validation. No package is
rebuilt. The existing release lifecycle tests remain unchanged.

Configure the repository environment `winget-publish` with deployment rules
allowing the protected default branch and stable release tags (`v*`). Do not
allow pull request refs to access this environment. Create a classic GitHub
personal access token belonging to `flyflippy-prog`, with no expiration and only
`public_repo` scope (no `repo`, `delete_repo` or `workflow` scope). WingetCreate
does not support fine-grained tokens for this submission flow. Store it as the
environment secret `WINGET_CREATE_GITHUB_TOKEN`. Never paste it into a workflow,
log, issue, or command argument. See the [WingetCreate token guide](https://github.com/microsoft/winget-create/blob/v1.28.1.0/doc/token.md).
Store it interactively from a terminal:

```powershell
gh secret set WINGET_CREATE_GITHUB_TOKEN --env winget-publish --repo flyflippy-prog/dotcheck
```

Only the submit step receives the token. The submission job installs a pinned,
SHA-256-checked official WingetCreate bundle on a separate disposable runner.

Before enabling automatic submission, manually run the workflow with the
published tag and `submit=false` (the default). This verifies assets and saves
the generated manifests and smoke-tests the pinned WingetCreate without a token
or a PR. Pull requests changing the workflow or generator also run this read-only
verification. Successful submissions report and verify the actual PR URL and file set. For a retry, run
from `main` with the published tag and `submit=true`. The catalog and existing
open submissions are checked first: an already present or newer version, or an
open submission of the same version, is skipped; a competing package update
stops the run for inspection. Do not retry blindly after an ambiguous failure.
Overlapping releases may require a manual retry for the latest stable version.

Before submitting, the workflow fast-forwards `flyflippy-prog/winget-pkgs`
master from Microsoft when the fork is behind. It stops if the fork has
independent commits. Dry runs and skipped submissions leave the fork untouched.

This automatically opens a normal PR, not a catalog publication. Microsoft
must still validate, approve, merge and index it. Keep the token valid and
review failures in Actions. The release is not rolled back if submission fails.
A release published using a workflow's built-in `GITHUB_TOKEN` may not trigger
the release event; the current manual Publish release step does trigger it.

## Manual submission

Copy the validated manifests into the community repository structure:
`manifests/<publisher-initial>/<publisher>/<package>/<version>/`.
Follow [Microsoft's submission guide](https://learn.microsoft.com/en-us/windows/package-manager/package/manifest).
Manual submission is also supported through WingetCreate when automation is
not configured or needs recovery. Never replace a published ZIP in place.
