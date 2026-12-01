#requires -Version 7.0
[CmdletBinding()]
param(
    [ValidateRange(3, 31)][int]$Repetitions = 21,
    [switch]$IncludeTokenInputs,
    [Parameter(DontShow)][switch]$OwnedWorker
)
$ErrorActionPreference = 'Stop'
if (!$IsWindows -or [Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString() -ne 'X64') {
    throw 'Released benchmark protocol requires Windows x64'
}
if ($Repetitions % 2 -eq 0) { throw 'Use an odd repetition count' }
if (!$OwnedWorker) {
    . (Join-Path $PSScriptRoot 'benchmark-process.ps1')
    $workerArgs = @('-Repetitions',[string]$Repetitions)
    if ($IncludeTokenInputs) { $workerArgs += '-IncludeTokenInputs' }
    exit (Invoke-BenchmarkWorker $PSCommandPath $workerArgs)
}
$handshake = [Console]::In.ReadLineAsync()
if (!$handshake.Wait(15000) -or $handshake.Result -cne 'go') { throw 'Benchmark worker did not acquire process ownership' }
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
Push-Location $repo
try {
    $revision = (& git rev-parse HEAD).Trim()
    if ($LASTEXITCODE -ne 0) { throw 'Cannot identify benchmark source revision' }
    $dirty = @(& git status --porcelain --untracked-files=normal)
    if ($LASTEXITCODE -ne 0 -or $dirty.Count -gt 0) { throw 'Use a clean checkout of the benchmark sources' }
    $root = Join-Path $repo ('evidence/released-' + [guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($root)
    $packages = @(
        @{ version='1.0.0'; buildId='f8cf5b16d1ad80a5667f10a825bcc5e75951e2a7'; sha256='6f3f10f67dad5d22abb2aead15081b3cd0019d126598a6793e3f16e098a30991' },
        @{ version='1.1.0'; buildId='1650d0e6bd22f79ef818b7b1f6f7aeebb0f38022'; sha256='1c7966c09a6f8e6cd0d43d9bb030f84a586e1e7bff6f8552634eeb1759a08655' }
    )
    foreach ($package in $packages) {
        $version = $package.version
        $name = "dotcheck-$version-win-x64"
        $url = "https://github.com/flyflippy-prog/dotcheck/releases/download/v$version/$name.zip"
        $zip = Join-Path $root "$name.zip"
        Invoke-WebRequest -Uri $url -OutFile $zip
        if ((Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash -ne $package.sha256) { throw "Published ZIP hash mismatch for $version" }
        Expand-Archive -LiteralPath $zip -DestinationPath $root
        $package.exe = (Resolve-Path -LiteralPath (Join-Path $root "$name/dotcheck.exe")).Path
        $product = (Get-Item -LiteralPath $package.exe).VersionInfo.ProductVersion
        if ($product -cne "$version+$($package.buildId)") { throw "PE product version mismatch for $version" }
        $package.exeSha256 = (Get-FileHash -LiteralPath $package.exe -Algorithm SHA256).Hash
        $package.url = $url
    }
    $candidate = $packages[1].exe
    $reference = $packages[0].exe
    $identity = & $candidate --version -Json | ConvertFrom-Json
    if ($LASTEXITCODE -ne 0 -or $identity.toolVersion -ne '1.1.0' -or
        $identity.runtimeId -ne 'win-x64' -or $identity.buildMode -ne 'managed' -or
        $identity.buildId -ne '1650d0e6bd22f79ef818b7b1f6f7aeebb0f38022') { throw 'Candidate release identity mismatch' }
    $sdk = (& dotnet --version).Trim()
    if ($LASTEXITCODE -ne 0) { throw 'Cannot identify project SDK' }
    & dotnet build (Join-Path $repo 'tests/Simulator/Simulator.csproj') -c Release -m:1 /nodeReuse:false
    if ($LASTEXITCODE -ne 0) { throw 'Simulator build failed' }
    $cpu = Get-CimInstance Win32_Processor | Select-Object -First 1 -Property Name,NumberOfCores,NumberOfLogicalProcessors
    $ram = (Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory
    Add-Type -AssemblyName System.Windows.Forms
    $powerLine = [Windows.Forms.SystemInformation]::PowerStatus.PowerLineStatus.ToString()
    $power = & powercfg /getactivescheme
    if ($LASTEXITCODE -ne 0 -or $power -notmatch '[a-f0-9-]{36}') { throw 'Cannot identify active power scheme' }
    $powerScheme = $Matches[0]
    $runtimes = @(& dotnet --list-runtimes)
    if ($LASTEXITCODE -ne 0) { throw 'Cannot identify installed runtimes' }
    $runtimes = @($runtimes | ForEach-Object { ($_ -split ' \[')[0] })
    $load = @((Get-CimInstance Win32_Processor).LoadPercentage)
    $disk = Get-CimInstance Win32_LogicalDisk -Filter ("DeviceID='" + [IO.Path]::GetPathRoot($repo).TrimEnd('\') + "'")
    $metadata = @{
        protocolVersion=2; utc=[datetime]::UtcNow.ToString('o'); benchmarkRevision=$revision
        os=[Environment]::OSVersion.VersionString; architecture='X64'; cpu=$cpu; ramBytes=$ram
        sdk=$sdk; powershell=$PSVersionTable.PSVersion.ToString(); repetitions=$Repetitions
        candidateIdentity=$identity; packages=@(foreach ($p in $packages) { @{ version=$p.version; buildId=$p.buildId; url=$p.url; zipSha256=$p.sha256; exeSha256=$p.exeSha256 } })
        powerScheme=$powerScheme; powerLine=$powerLine; cpuLoadBeforePercent=$load; runtimes=$runtimes
        fileSystem=$disk.FileSystem
    }
    $metadata | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $root 'environment.json') -Encoding utf8
    $output = Join-Path $root 'results.json'
    & (Join-Path $PSScriptRoot 'review-benchmarks.ps1') -ReferenceTool $reference -CandidateTool $candidate -Repetitions $Repetitions -AgentScenarios -SavedScenarios -IncludeTokenInputs:$IncludeTokenInputs -FixtureRoot (Join-Path $root 'fixtures') -OutputFile $output
    if (!(Test-Path -LiteralPath $output)) { throw 'No benchmark result produced' }
    $metadata.cpuLoadAfterPercent = @((Get-CimInstance Win32_Processor).LoadPercentage)
    $metadata | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $root 'environment.json') -Encoding utf8
    Write-Output "Private evidence: $root"
} finally { Pop-Location }
