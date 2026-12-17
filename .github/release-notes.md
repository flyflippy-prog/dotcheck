dotcheck 1.3.4 adds cryptographically verifiable build provenance for the Windows
and Linux release downloads. GitHub Artifact Attestations bind each archive
and its companion SHA-256 file to the release workflow, source tag and commit.

CLI internals have also been refined, including typed synchronization for native
diagnostic capture. Existing command-line options and journal schema are unchanged.

## Install or upgrade

Windows x64 (after WinGet catalog indexing):

```powershell
winget upgrade --id flyflippy.dotcheck --exact --source winget
```

Ubuntu 24.04 or 26.04 x64, with the required system libraries and Mise installed:

```bash
mise use -g github:flyflippy-prog/dotcheck@1.3.4
mise exec -- dotcheck --version --json
```

## Verify downloads

Download the matching archive and its `.sha256` file. With an authenticated
current GitHub CLI, verify the release provenance before extracting the archive.

```powershell
gh attestation verify dotcheck-1.3.4-win-x64.zip --repo flyflippy-prog/dotcheck --signer-workflow flyflippy-prog/dotcheck/.github/workflows/release.yml --source-ref refs/tags/v1.3.4 --deny-self-hosted-runners
```

```bash
gh attestation verify dotcheck-1.3.4-linux-x64.tar.gz --repo flyflippy-prog/dotcheck --signer-workflow flyflippy-prog/dotcheck/.github/workflows/release.yml --source-ref refs/tags/v1.3.4 --deny-self-hosted-runners
```

Verify the companion checksum file with the same command using its `.sha256`
filename, then check the archive SHA-256 as described in the installation guide.
Attestations verify provenance and integrity, not the absence of vulnerabilities,
and are not Windows Authenticode signatures.

Both archives bundle .NET 11. Build and Run use the project SDK. The release
gate covers Windows x64, Ubuntu 24.04 and 26.04 x64, VSTest, MTP on Windows and
Ubuntu 26.04, restricted Linux containers, and WinGet portable installation.

[Installation](https://github.com/flyflippy-prog/dotcheck/blob/v1.3.4/docs/installation.md) · [Compatibility contract](https://github.com/flyflippy-prog/dotcheck/blob/v1.3.4/docs/compatibility.md) · [Changelog](https://github.com/flyflippy-prog/dotcheck/blob/v1.3.4/CHANGELOG.md)
