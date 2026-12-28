dotcheck 1.3.5 speeds up TRX inspection and reduces temporary allocations.
On Windows x64, median CLI time fell by 14.3% for 100,000 self-closing test
results and by 7.2% for 100,000 results with nested output. These measurements
compare 21 paired runs of managed builds with warm caches on synthetic reports.
They cover report inspection only. Existing integrations require no changes.

Try it on a saved report:

```powershell
dotcheck --path results.trx --mode slow --top 10
```

## Install or upgrade

Windows x64 (after WinGet catalog indexing):

```powershell
winget upgrade --id flyflippy.dotcheck --exact --source winget
```

Ubuntu 24.04 or 26.04 x64, with the required system libraries and Mise installed:

```bash
mise use -g github:flyflippy-prog/dotcheck@1.3.5
mise exec -- dotcheck --version --json
```

## Verify downloads

Download the matching archive and its `.sha256` file. With an authenticated
current GitHub CLI, verify the release provenance before extracting the archive.

```powershell
gh attestation verify dotcheck-1.3.5-win-x64.zip --repo flyflippy-prog/dotcheck --signer-workflow flyflippy-prog/dotcheck/.github/workflows/release.yml --source-ref refs/tags/v1.3.5 --deny-self-hosted-runners
```

```bash
gh attestation verify dotcheck-1.3.5-linux-x64.tar.gz --repo flyflippy-prog/dotcheck --signer-workflow flyflippy-prog/dotcheck/.github/workflows/release.yml --source-ref refs/tags/v1.3.5 --deny-self-hosted-runners
```

Verify the companion checksum file with the same command using its `.sha256`
filename, then check the archive SHA-256 as described in the installation guide.
Attestations verify provenance and integrity, not the absence of vulnerabilities,
and are not Windows Authenticode signatures.

Both archives bundle .NET 11. Build and Run use the project SDK. The release
gate covers Windows x64, Ubuntu 24.04 and 26.04 x64, VSTest, MTP on Windows and
Ubuntu 26.04, restricted Linux containers, and WinGet portable installation.

[Installation](https://github.com/flyflippy-prog/dotcheck/blob/v1.3.5/docs/installation.md) · [Compatibility contract](https://github.com/flyflippy-prog/dotcheck/blob/v1.3.5/docs/compatibility.md) · [Changelog](https://github.com/flyflippy-prog/dotcheck/blob/v1.3.5/CHANGELOG.md)
