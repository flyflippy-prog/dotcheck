#requires -Version 7.0
param([string]$PackageOutputDirectory, [string]$Archive, [switch]$RestrictedDocker, [switch]$MtpSmoke)

$ErrorActionPreference = 'Stop'
if (-not $IsLinux -or [Runtime.InteropServices.RuntimeInformation]::OSArchitecture -ne 'X64') {
    throw 'Verification requires Linux x64'
}
if ($Archive -and $PackageOutputDirectory) { throw 'Choose an existing archive or a new package directory' }
if ($Archive) { $Archive = [IO.Path]::GetFullPath($Archive) }

function Invoke-Checked([string]$File, [string[]]$Arguments) {
    & $File @Arguments
    if ($LASTEXITCODE -ne 0) { throw "Verification command failed: $File (exit $LASTEXITCODE)" }
}

$repo = Split-Path $PSScriptRoot
$pwsh = (Get-Process -Id $PID).Path
$output = Join-Path $repo ("artifacts/verify-linux-" + [guid]::NewGuid().ToString('N'))
Push-Location $repo
try {
    $manifest = Get-Content -LiteralPath 'reference/manifest.json' -Raw | ConvertFrom-Json
    foreach ($file in $manifest.files) {
        if ((Get-FileHash -LiteralPath $file.relativePath -Algorithm SHA256).Hash -ne $file.sha256) {
            throw "Captured baseline hash mismatch: $($file.relativePath)"
        }
    }

    if (-not $Archive) {
        Invoke-Checked dotnet @('build', 'dotcheck.slnx', '-c', 'Release', '-m:1', '/nodeReuse:false')
        Invoke-Checked dotnet @('format', 'whitespace', 'dotcheck.slnx', '--verify-no-changes', '--no-restore')
        Invoke-Checked './tests/dotcheck.tests/bin/Release/net11.0/dotcheck.tests' @('tests/fixtures')
    }
    Invoke-Checked dotnet @('build', 'tests/Simulator/Simulator.csproj', '-c', 'Release', '-m:1', '/nodeReuse:false')
    if ($PackageOutputDirectory) {
        Invoke-Checked $pwsh @('-NoProfile', '-File', 'scripts/package.ps1', '-OutputDirectory', $PackageOutputDirectory)
        $Archive = [IO.Path]::GetFullPath((Join-Path $repo "$PackageOutputDirectory.tar.gz"))
    }
    if ($Archive) {
        Push-Location (Split-Path $archive)
        try {
            Invoke-Checked sha256sum @('--strict', '-c', ((Split-Path $archive -Leaf) + '.sha256'))
        } finally { Pop-Location }
        New-Item -ItemType Directory -Path $output | Out-Null
        Invoke-Checked tar @('-xzf', $archive, '-C', $output)
        $entries = @(Get-ChildItem -LiteralPath $output -Force)
        if ($entries.Count -ne 1 -or -not $entries[0].PSIsContainer) { throw 'Unexpected archive layout' }
        $output = $entries[0].FullName
        $files = @(Get-ChildItem -LiteralPath $output -File -Recurse -Force)
        $checksums = @(Get-Content -LiteralPath (Join-Path $output 'SHA256SUMS.txt'))
        if ($files.Count -ne ($checksums.Count + 1) -or ($files | Where-Object LinkType)) { throw 'Unexpected archive payload' }
        foreach ($name in @('dotcheck', 'LICENSE', 'NOTICE', 'README.md', 'DOTNET-LICENSE.TXT', 'DOTNET-THIRD-PARTY-NOTICES.TXT', 'build-metadata.json')) {
            if (-not (Test-Path -LiteralPath (Join-Path $output $name) -PathType Leaf)) { throw "Missing $name in archive" }
        }
        Push-Location $output
        try { Invoke-Checked sha256sum @('--strict', '-c', 'SHA256SUMS.txt') }
        finally { Pop-Location }
        $metadata = Get-Content -LiteralPath (Join-Path $output 'build-metadata.json') -Raw | ConvertFrom-Json
        $head = & git rev-parse --verify HEAD
        if ($LASTEXITCODE -ne 0 -or $metadata.gitHead -cne $head -or $metadata.target -ne 'linux-x64') {
            throw 'Unexpected archive build metadata'
        }
    } else {
        Invoke-Checked dotnet @('publish', 'src/dotcheck/dotcheck.csproj', '-c', 'Release', '-r', 'linux-x64', '--self-contained', 'true', '-o', $output, '-m:1', '/nodeReuse:false')
    }
    $tool = Join-Path $output 'dotcheck'
    Invoke-Checked test @('-x', $tool)
    Invoke-Checked $pwsh @('-NoProfile', '-File', 'tests/process-gates.ps1', '-Tool', $tool, '-Simulator',
        (Join-Path $repo 'tests/Simulator/bin/Release/net11.0/dotnet'))
    Invoke-Checked $pwsh @('-NoProfile', '-File', 'tests/linux-smoke.ps1', '-Tool', $tool,
        '-Simulator', (Join-Path $repo 'tests/Simulator/bin/Release/net11.0/dotnet'))
    if ($MtpSmoke) {
        Invoke-Checked $pwsh @('-NoProfile', '-File', 'tests/mtp-smoke.ps1', '-Tool', $tool)
    }
    if ($RestrictedDocker) {
        Invoke-Checked $pwsh @('-NoProfile', '-File', 'scripts/verify-linux-restricted.ps1', '-Tool', $tool)
    }
    Write-Output 'PASS Linux x64 managed verification'
} finally {
    Pop-Location
}
