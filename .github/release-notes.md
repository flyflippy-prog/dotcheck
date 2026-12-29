dotcheck 1.4.0 checks the reports announced by the test runner against the modules it started. A missing or contradictory report can now fail a run even when the runner exits successfully. Check the output for `report_set_incomplete` or `report_set_unverified`.

VSTest accepts a filter that matches tests in only some projects when the empty reports confirm that the filter matched nothing there. A completely empty selection still returns `no_tests`.

MTP creates a temporary results directory per run unless you supply `-ResultsDirectory`. Use a separate directory for each concurrent run. A filter that leaves a module empty can return `no_tests`, and a successful retry can return `report_set_incomplete`.

Compact output preserves report identity changes and unconfirmed process cleanup even at the minimum byte limit.

## Verify downloads

Download the matching archive and its `.sha256` file. With an authenticated
current GitHub CLI, verify the release provenance before extracting the archive.

```powershell
gh attestation verify dotcheck-1.4.0-win-x64.zip --repo flyflippy-prog/dotcheck --signer-workflow flyflippy-prog/dotcheck/.github/workflows/release.yml --source-ref refs/tags/v1.4.0 --deny-self-hosted-runners
```

```bash
gh attestation verify dotcheck-1.4.0-linux-x64.tar.gz --repo flyflippy-prog/dotcheck --signer-workflow flyflippy-prog/dotcheck/.github/workflows/release.yml --source-ref refs/tags/v1.4.0 --deny-self-hosted-runners
```

Verify the companion checksum file with the same command using its `.sha256`
filename, then check the archive SHA-256 as described in the installation guide.
Attestations verify provenance and integrity, not the absence of vulnerabilities,
and are not Windows Authenticode signatures.

Both archives bundle .NET 11. Build and Run use the project SDK. The release
gate covers Windows x64, Ubuntu 24.04 and 26.04 x64, VSTest, MTP on Windows and
Ubuntu 26.04, restricted Linux containers, and WinGet portable installation.

[Installation](https://github.com/flyflippy-prog/dotcheck/blob/v1.4.0/docs/installation.md) · [Compatibility contract](https://github.com/flyflippy-prog/dotcheck/blob/v1.4.0/docs/compatibility.md) · [Changelog](https://github.com/flyflippy-prog/dotcheck/blob/v1.4.0/CHANGELOG.md)
