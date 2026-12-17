#requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Directory,
    [Parameter(Mandatory)][string]$Version
)

$ErrorActionPreference = 'Stop'
if ($Version -cnotmatch '^\d+\.\d+\.\d+$') { throw 'Expected a stable package version' }
$archives = @("dotcheck-$Version-win-x64.zip", "dotcheck-$Version-linux-x64.tar.gz")
$expected = @($archives | ForEach-Object { $_; "$_.sha256" })
$files = @(Get-ChildItem -LiteralPath $Directory -Force)
if ($files.Count -ne $expected.Count -or
    ($files | Where-Object { $_.PSIsContainer -or ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $_.Length -eq 0 }) -or
    (Compare-Object $expected $files.Name -CaseSensitive)) {
    throw 'Unexpected release asset set'
}
foreach ($name in $archives) {
    $archive = Join-Path $Directory $name
    $checksum = (Get-Content -LiteralPath "$archive.sha256" -Raw).TrimEnd([char[]]@(13, 10))
    if ($checksum -cnotmatch '^([a-fA-F0-9]{64})  ([^\r\n]+)$') {
        throw "Malformed companion SHA-256: $name"
    }
    $expectedHash = $Matches[1]
    $expectedName = $Matches[2]
    if ($expectedName -cne $name -or
        (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne $expectedHash) {
        throw "Companion SHA-256 mismatch: $name"
    }
}
Write-Host "PASS exact release asset set and companion SHA-256 hashes ($Version)"
