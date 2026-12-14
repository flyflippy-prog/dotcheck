#requires -Version 7.0
[CmdletBinding()]
param([string]$Tag)
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot
$repository = 'flyflippy-prog/dotcheck'

function Get-GitHubJson([string]$Path) {
    $json = & gh api $Path
    if ($LASTEXITCODE) { throw 'GitHub API request failed' }
    $json | ConvertFrom-Json
}

function Save-VerifiedAsset($Asset, [string]$Destination) {
    if ($Asset.state -ne 'uploaded' -or $Asset.digest -notmatch '^sha256:([a-fA-F0-9]{64})$') {
        throw 'Published asset has no valid SHA-256 digest'
    }
    $expectedHash = $Matches[1]
    $expectedUrl = "https://github.com/$repository/releases/download/$Tag/$($Asset.name)"
    if ($Asset.browser_download_url -cne $expectedUrl) { throw 'Unexpected release asset URL' }
    Invoke-WebRequest $expectedUrl -OutFile $Destination -TimeoutSec 120
    if ((Get-FileHash -LiteralPath $Destination -Algorithm SHA256).Hash -ne $expectedHash) {
        throw "Published asset checksum mismatch: $($Asset.name)"
    }
}

if ([string]::IsNullOrEmpty($Tag)) {
    $Tag = (Get-GitHubJson "repos/$repository/releases/latest").tag_name
}
if ($Tag -cnotmatch '^v(\d+\.\d+\.\d+)$') { throw 'Expected a stable vMAJOR.MINOR.PATCH tag' }
$version = $Matches[1]
$release = Get-GitHubJson "repos/$repository/releases/tags/$Tag"
if ($release.tag_name -cne $Tag -or $release.draft -or $release.prerelease -or -not $release.published_at) {
    throw 'Only published stable releases can be submitted'
}
$tagObject = (Get-GitHubJson "repos/$repository/git/ref/tags/$Tag").object
for ($depth = 0; $tagObject.type -eq 'tag' -and $depth -lt 8; $depth++) {
    if ($tagObject.sha -notmatch '^[a-fA-F0-9]{40}$') { throw 'Invalid tag object SHA' }
    $tagObject = (Get-GitHubJson "repos/$repository/git/tags/$($tagObject.sha)").object
}
if ($tagObject.type -ne 'commit' -or $tagObject.sha -notmatch '^[a-fA-F0-9]{40}$') { throw 'Tag must resolve to a commit' }

$name = "dotcheck-$version-win-x64.zip"
$rootName = "dotcheck-$version-win-x64"
$archiveAssets = @($release.assets | Where-Object name -ceq $name)
$checksumAssets = @($release.assets | Where-Object name -ceq "$name.sha256")
if ($archiveAssets.Count -ne 1 -or $checksumAssets.Count -ne 1) { throw 'Expected exactly one Windows ZIP and its checksum' }
$root = Join-Path $repo 'artifacts/winget-submit'
if (Test-Path -LiteralPath $root) { throw 'Choose a clean workspace; existing submission output is preserved' }
New-Item -ItemType Directory -Path $root | Out-Null
$archive = Join-Path $root $name
Save-VerifiedAsset $archiveAssets[0] $archive
Save-VerifiedAsset $checksumAssets[0] "$archive.sha256"
$checksum = (Get-Content -LiteralPath "$archive.sha256" -Raw).Trim()
if ($checksum -notmatch '^([a-fA-F0-9]{64})\s+(.+)$') { throw 'Invalid archive checksum file' }
if ($Matches[2] -cne $name -or $Matches[1] -ne (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash) {
    throw 'Archive checksum file does not match the published Windows ZIP'
}

# Verify the full payload before any extraction or execution.
$zip = [IO.Compression.ZipFile]::OpenRead($archive)
try {
    $entries = [Collections.Generic.Dictionary[string,IO.Compression.ZipArchiveEntry]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($entry in $zip.Entries) {
        $path = $entry.FullName
        if (-not $path.StartsWith("$rootName/", [StringComparison]::Ordinal) -or $path -match '\\|:|(^|/)\.\.?(/|$)') {
            throw 'Unexpected ZIP entry path'
        }
        if ($path.EndsWith('/')) { continue }
        $relative = $path.Substring($rootName.Length + 1)
        if (-not $relative -or -not $entries.TryAdd($relative, $entry)) { throw 'Duplicate or empty ZIP entry path' }
    }
    function Read-PackageText([string]$Path) {
        if (-not $entries.ContainsKey($Path)) { throw "Missing package file: $Path" }
        $reader = [IO.StreamReader]::new($entries[$Path].Open())
        try { $reader.ReadToEnd() } finally { $reader.Dispose() }
    }
    $metadata = Read-PackageText 'build-metadata.json' | ConvertFrom-Json
    if ($metadata.version -cne $version -or $metadata.target -cne 'win-x64' -or $metadata.gitHead -ne $tagObject.sha) {
        throw 'Package metadata does not match the published tag'
    }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($line in ((Read-PackageText 'SHA256SUMS.txt').TrimEnd() -split '\r?\n')) {
        if ($line -notmatch '^([a-fA-F0-9]{64})  (.+)$') { throw 'Malformed internal checksum record' }
        $expectedHash = $Matches[1]
        $path = $Matches[2]
        if ($path -eq 'SHA256SUMS.txt' -or -not $entries.ContainsKey($path) -or -not $seen.Add($path)) { throw 'Unexpected internal checksum path' }
        $stream = $entries[$path].Open()
        try {
            $actual = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($stream))
        } finally { $stream.Dispose() }
        if ($actual -ne $expectedHash) { throw "Internal checksum mismatch: $path" }
    }
    if ($seen.Count -ne ($entries.Count - 1) -or -not $seen.Contains('dotcheck.exe')) { throw 'Internal checksums do not cover the complete payload' }
} finally { $zip.Dispose() }

& (Join-Path $PSScriptRoot 'new-winget-manifest.ps1') -Archive $archive -PackageIdentifier 'flyflippy.dotcheck' -RepositoryUrl "https://github.com/$repository" -InstallerUrl $archiveAssets[0].browser_download_url -OutputDirectory 'artifacts/winget-submit/manifests'
$manifest = Join-Path $root 'manifests'

# Use WinGet on the hosted runner, bootstrapping the same pinned client used by
# the existing disposable lifecycle test when necessary.
$winget = Get-Command winget -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
$clientVersion = if ($winget) { [version]((& $winget.Source --version).Trim().TrimStart('v')) } else { [version]'0.0' }
if ($clientVersion -lt [version]'1.12') {
    if (-not ($env:GITHUB_ACTIONS -eq 'true' -and $env:RUNNER_ENVIRONMENT -eq 'github-hosted')) { throw 'WinGet 1.12 or later is required; local installation is not modified' }
    $bootstrap = Join-Path $root 'bootstrap'
    New-Item -ItemType Directory -Path $bootstrap | Out-Null
    $clientRelease = 'https://github.com/microsoft/winget-cli/releases/download/v1.29.380'
    $dependenciesZip = Join-Path $bootstrap 'dependencies.zip'
    $bundle = Join-Path $bootstrap 'winget.msixbundle'
    Invoke-WebRequest "$clientRelease/DesktopAppInstaller_Dependencies.zip" -OutFile $dependenciesZip -TimeoutSec 120
    Invoke-WebRequest "$clientRelease/Microsoft.DesktopAppInstaller_8wekyb3d8bbwe.msixbundle" -OutFile $bundle -TimeoutSec 120
    if ((Get-FileHash $dependenciesZip -Algorithm SHA256).Hash -ne 'ba875afe9d190f61218985ac0292a99d1db710bf93e13c68944ca9d89f0d82d1' -or
        (Get-FileHash $bundle -Algorithm SHA256).Hash -ne '65dea9c01ce08ee7b763366b27c0e651f97db857c11ca9b9c301826c10092f2e') { throw 'WinGet bootstrap checksum mismatch' }
    Expand-Archive -LiteralPath $dependenciesZip -DestinationPath (Join-Path $bootstrap 'dependencies')
    $dependencies = @(Get-ChildItem (Join-Path $bootstrap 'dependencies/x64') -File -Recurse | Where-Object Extension -in '.msix', '.appx' | Select-Object -ExpandProperty FullName)
    Import-Module Appx -UseWindowsPowerShell
    Add-AppxPackage -Path $bundle -DependencyPath $dependencies -ForceApplicationShutdown -ErrorAction Stop
    $env:PATH += ';' + (Join-Path $env:LOCALAPPDATA 'Microsoft/WindowsApps')
    $winget = Get-Command winget -CommandType Application -ErrorAction Stop | Select-Object -First 1
}
& $winget.Source validate --manifest $manifest --disable-interactivity
if ($LASTEXITCODE) { throw 'WinGet manifest validation failed' }
$hash = (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash
"PASS published $Tag, tag commit $($tagObject.sha), Windows ZIP SHA-256 $hash, payload and manifests verified"
if ($env:GITHUB_OUTPUT) { "version=$version" >> $env:GITHUB_OUTPUT }
if ($env:GITHUB_STEP_SUMMARY) { "Verified published $Tag and WinGet manifests (SHA-256: $hash)." >> $env:GITHUB_STEP_SUMMARY }
