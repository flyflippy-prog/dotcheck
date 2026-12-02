#requires -Version 7.0
param([Parameter(Mandatory)][string]$Tool)
$ErrorActionPreference = 'Stop'
$Tool = (Resolve-Path -LiteralPath $Tool).Path
$root = Join-Path ([IO.Path]::GetTempPath()) ('dotcheck mtp ' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($root)
$sdk = Get-Content -LiteralPath (Join-Path $PSScriptRoot '../global.json') -Raw | ConvertFrom-Json
$sdk | Add-Member -NotePropertyName test -NotePropertyValue @{ runner = 'Microsoft.Testing.Platform' }
$sdk | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $root 'global.json')
@'
<Project Sdk="MSTest.Sdk/4.5.3">
  <PropertyGroup>
    <TargetFramework>net11.0</TargetFramework>
    <TestingExtensionsProfile>None</TestingExtensionsProfile>
    <EnableMicrosoftTestingExtensionsTrxReport>true</EnableMicrosoftTestingExtensionsTrxReport>
  </PropertyGroup>
</Project>
'@ | Set-Content -LiteralPath (Join-Path $root 'MtpSmoke.csproj')
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'NativeSmoke/Smoke.cs') -Destination $root
Push-Location $root
try {
    $log = Join-Path $root 'native.log'
    $result = & $Tool -Run -Project ./MtpSmoke.csproj -Filter 'FullyQualifiedName~BclArithmetic' -ResultsDirectory 'test results' -LogPath $log -Json | ConvertFrom-Json
    $exitCode = $LASTEXITCODE
    if ($exitCode -ne 0 -or $result.total -ne 1 -or $result.passed -ne 1 -or !$result.processTreeCompleted) {
        throw "MTP filtered smoke failed (exit=$exitCode outcome=$($result.outcome), evidence=$root)"
    }
    $assets = Get-Content -LiteralPath (Join-Path $root 'obj/project.assets.json') -Raw | ConvertFrom-Json -AsHashtable
    $versions = @($assets.libraries.Keys | Where-Object { $_ -match '^Microsoft\.Testing\.(Platform|Extensions\.TrxReport)/' })
    if ($versions.Count -ne 2) { throw 'Expected resolved platform and TRX extension package versions' }
    $report = [xml](Get-Content -LiteralPath $result.reports[0] -Raw)
    if ($report.TestRun.Results.UnitTestResult.testName -notlike '*BclArithmetic*') { throw 'Filter selected an unexpected test' }
    $version = & dotnet --version
    "PASS filtered MTP SDK=$version MSTest.Sdk=4.5.3 $($versions -join ' ') evidence=$root"
} finally {
    Pop-Location
}
