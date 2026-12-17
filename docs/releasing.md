# Releasing dotcheck

## Version and verification

Update the version in the project. Help, `--version` and new journal records
derive their version from the build. Journal schemaVersion is independent of the
application version. Update CHANGELOG.md and
`.github/release-notes.md` for the release.

Write the changelog for readers comparing versions. Group user-facing changes
under Added, Fixed, Changed or compatibility headings as appropriate. Record
the publication date when known and keep historical entries.

Write GitHub release notes for users choosing whether to upgrade. Lead with the
user-visible outcome. Include a working example, any changes users must make
to integrations, the distribution asset and checksum, and the platforms and
runner combinations verified. Link to documentation at the release tag so
instructions stay aligned with the downloaded executable.

Use a clean source revision and a new package directory:

```powershell
pwsh -NoProfile -File .\scripts\verify.ps1 -RequireFileSymlink `
  -PackageOutputDirectory artifacts/dotcheck-1.3.4-win-x64
```

This packages the managed Windows x64 executable and tests that binary. Release
verification fails if the live file-symlink check is blocked. Test clean-machine
installation, command resolution, upgrade, and removal before publishing.
On Ubuntu 26.04 x64, build the Linux archive and verify it after extraction:

```powershell
pwsh -NoProfile -File ./scripts/verify-linux.ps1 -PackageOutputDirectory artifacts/dotcheck-linux-x64 -RestrictedDocker
```

Verify the same archive and its companion checksum on Ubuntu 24.04 x64:

```powershell
pwsh -NoProfile -File ./scripts/verify-linux.ps1 -Archive ./artifacts/dotcheck-linux-x64.tar.gz
```

## Package review

Each ZIP or tar.gz must contain:

- The verified executable and current documentation. The tar.gz preserves the Linux executable bit.
- dotcheck LICENSE and NOTICE.
- DOTNET-LICENSE.TXT and DOTNET-THIRD-PARTY-NOTICES.TXT from the bundled runtime pack.
- build-metadata.json with version, source revision, SDK/runtime versions, and SPDX.
- SHA256SUMS.txt covering the payload, plus the external archive `.sha256` file.

Compare the archive contents and hashes after extraction. Source fixtures,
internal reports, raw logs, journals, credentials, and IDE files do not belong in
a release archive. Preserve third-party notices; do not replace them with Apache-2.0.

## GitHub Release

Create and push a `vMAJOR.MINOR.PATCH` tag matching the project version.
`.github/workflows/release.yml` checks the tag, builds both managed packages, runs
acceptance on Windows and the extracted package on both Ubuntu versions, and creates a draft
with both archives and their SHA-256 files.
It runs filtered MTP with its TRX extension and tests the portable ZIP with
WinGet on the disposable build runner before uploading release assets.
An existing empty stable draft can be populated. Published releases and existing assets
are preserved. Only the draft job has `contents: write`. The separate attestation job
has OIDC and attestation write permissions; build/test jobs keep read-only permissions.

### Build provenance

After all Windows and Linux release checks pass, the release workflow verifies
the exact four assets and both companion SHA-256 hashes. The pinned official
`actions/attest` action generates signed SLSA build provenance for both archives
and their checksum files. Before creating a draft, a separate job downloads the
assets from the same workflow run and verifies every attestation using GitHub CLI,
requiring the release workflow, the exact source tag and commit, and a GitHub-hosted
runner. Verification failures stop draft preparation. No additional release assets,
PATs, signing keys or secrets are required.

For a manual retry, select the same unpublished tag as the workflow ref and tag
input, for example (substitute the actual new tag):

```bash
gh workflow run release.yml --ref vX.Y.Z -f tag=vX.Y.Z
```

A branch-based dispatch is rejected because OIDC provenance identifies the triggering
ref, not just the checked-out source. Published releases are not rebuilt or
retroactively attested. Run the synthetic asset validation tests with
`pwsh -NoProfile -File ./tests/release-assets.ps1`.

See [installation.md](installation.md#verify-build-provenance) for consumer verification.

Review the draft's notes, source revision, assets, and checksums before publishing.
Download the published ZIP and verify its hash before preparing WinGet manifests.
Do not replace published assets in place.

## Mise

The GitHub backend installs directly from the published release assets, so no
separate submission, token, or rebuilt package is needed. The
`Mise installation` workflow verifies the public Linux x64 archive on Ubuntu
24.04 and 26.04 after a stable GitHub Release is published. It also runs on
relevant pull requests or by manual dispatch for an existing stable tag.
Keep the versioned Linux archive layout, executable permissions and checksums
compatible. A failed post-publication check does not replace or roll back the
release; investigate before advertising the new version.

## WinGet

Follow [winget.md](winget.md) for portable ZIP manifests and disposable
installation tests. Once the [WinGet submission workflow](winget.md#automatic-submission)
is configured, publishing a stable GitHub Release starts manifest verification
and submission automatically. Microsoft moderation and catalog indexing remain
separate. Use the workflow's dry run before enabling submissions.

Signing, other platforms/architectures, and changes to installation ownership
require their own distribution tests. [licensing.md](licensing.md) describes
project and runtime license materials.
