#requires -Version 7.0
$ErrorActionPreference = 'Stop'
$verify = Join-Path $PSScriptRoot '../scripts/verify-release-assets.ps1'
$root = Join-Path ([IO.Path]::GetTempPath()) "dotcheck-release-assets-$([guid]::NewGuid())"
$version = '9.8.7'
$names = @("dotcheck-$version-win-x64.zip", "dotcheck-$version-linux-x64.tar.gz")
function New-Fixture([string]$Path) {
    New-Item -ItemType Directory -Path $Path -Force | Out-Null
    foreach ($name in $names) {
        $archive = Join-Path $Path $name
        Set-Content -LiteralPath $archive -Value "synthetic payload $name"
        $hash = (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash.ToLowerInvariant()
        Set-Content -LiteralPath "$archive.sha256" -Value "$hash  $name"
    }
}
function Expect-Failure([string]$Case, [scriptblock]$Mutation) {
    $path = Join-Path $root $Case
    New-Fixture $path
    & $Mutation $path
    $failed = $false
    try { & $verify -Directory $path -Version $version } catch { $failed = $true }
    if (-not $failed) { throw "Unexpected acceptance: $Case" }
    Write-Host "PASS refused $Case"
}
try {
    New-Fixture (Join-Path $root 'valid')
    & $verify -Directory (Join-Path $root 'valid') -Version $version
    Expect-Failure 'tampered-archive' { param($p) Add-Content -LiteralPath (Join-Path $p $names[0]) -Value 'changed' }
    Expect-Failure 'wrong-filename' {
        param($p)
        $file = Join-Path $p ($names[0] + '.sha256')
        $hash = (Get-FileHash -LiteralPath (Join-Path $p $names[0]) -Algorithm SHA256).Hash
        Set-Content -LiteralPath $file -Value "$hash  unrelated.zip"
    }
    Expect-Failure 'invalid-checksum' {
        param($p)
        Set-Content -LiteralPath (Join-Path $p ($names[1] + '.sha256')) -Value 'not-a-checksum'
    }
    Expect-Failure 'missing-asset' { param($p) Remove-Item -LiteralPath (Join-Path $p $names[1]) }
    Expect-Failure 'extra-asset' { param($p) Set-Content -LiteralPath (Join-Path $p 'extra.txt') -Value 'extra' }
    Expect-Failure 'directory-instead-of-file' {
        param($p)
        $file = Join-Path $p $names[0]
        Remove-Item -LiteralPath $file
        New-Item -ItemType Directory -Path $file | Out-Null
    }
    Write-Host 'PASS release asset validation cases'
} finally {
    if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
}
