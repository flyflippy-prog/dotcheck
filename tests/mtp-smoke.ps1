#requires -Version 7.0
param([Parameter(Mandatory)][string]$Tool)
$ErrorActionPreference = 'Stop'
$Tool = (Resolve-Path -LiteralPath $Tool).Path
$root = Join-Path ([IO.Path]::GetTempPath()) ('dotcheck mtp ' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($root)
$env:TMP = $env:TEMP = $env:TMPDIR = $root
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
$temporary = [Collections.Generic.List[string]]::new()
try {
    function Invoke-MtpCase([string]$Name, [string]$Filter, [switch]$ReuseBuild) {
        $arguments = @('-Run', '-Project', './MtpSmoke.csproj', '-Filter', $Filter,
            '-ResultsDirectory', "test results/$Name", '-LogPath', "$Name.log",
            '-JournalPath', 'runs.jsonl', '-Reason', "MTP smoke: $Name", '-Json')
        if ($ReuseBuild) { $arguments += '-NoBuild', '-NoRestore' }
        $json = & $Tool @arguments
        $exitCode = $LASTEXITCODE
        $result = $json | ConvertFrom-Json
        if ($result.processTreeCompleted -ne $true -or $result.exit -ne $exitCode -or
            $result.journalRecorded -ne $true) {
            throw "MTP $Name did not produce confirmed execution evidence (exit=$exitCode outcome=$($result.outcome))"
        }
        $result
    }

    $passed = Invoke-MtpCase 'pass' 'FullyQualifiedName~BclArithmetic'
    if ($passed.exit -ne 0 -or $passed.status -ne 'pass' -or $passed.total -ne 1 -or $passed.passed -ne 1) {
        throw "MTP passing filter failed (exit=$($passed.exit) outcome=$($passed.outcome))"
    }
    $reportPath = $passed.reports[0]
    $report = [xml](Get-Content -LiteralPath $reportPath -Raw)
    if ($report.TestRun.Results.UnitTestResult.testName -notlike '*BclArithmetic*') { throw 'Filter selected an unexpected test' }

    $failed = Invoke-MtpCase 'fail' 'FullyQualifiedName~ExplicitlySelectedFailure' -ReuseBuild
    if ($failed.exit -eq 0 -or $failed.exit -ne $failed.nativeExit -or $failed.status -eq 'pass' -or
        $failed.causes -notcontains 'tests_failed' -or $failed.total -ne 1 -or $failed.failed -ne 1) {
        throw "MTP failing filter produced unexpected evidence (exit=$($failed.exit) outcome=$($failed.outcome))"
    }
    $empty = Invoke-MtpCase 'empty' 'FullyQualifiedName~DotcheckNoMatchingTest' -ReuseBuild
    if ($empty.exit -eq 0 -or $empty.status -eq 'pass' -or $empty.total -gt 0 -or
        $empty.outcome -notin @('report_invalid', 'test_run_failed')) {
        throw "MTP empty filter produced unexpected evidence (exit=$($empty.exit) outcome=$($empty.outcome))"
    }

    $starts = @(Get-Content -LiteralPath 'runs.jsonl' | ForEach-Object { ConvertFrom-Json -InputObject $_ } |
        Where-Object event -eq 'started')
    if ($starts.Count -ne 3 -or ($starts | Where-Object runner -ne 'MTP')) {
        throw 'Expected three runs with automatic MTP selection'
    }

    # Remove the real report to exercise replay of a recorded success without its evidence.
    Remove-Item -LiteralPath $reportPath
    $json = & $Tool -RunId $passed.runId -JournalPath 'runs.jsonl' -Json
    $exitCode = $LASTEXITCODE
    $replay = $json | ConvertFrom-Json
    if ($exitCode -ne 2 -or $replay.exit -ne $exitCode -or $replay.status -eq 'pass' -or
        $replay.reportVerification -ne 'failed') {
        throw "MTP replay accepted a missing report (exit=$exitCode verification=$($replay.reportVerification))"
    }
    $explicit = Join-Path $root 'test results/fail'
    if ((Split-Path $failed.reports[0]) -ne $explicit) { throw 'An explicit results directory must be used as given' }

    # Default runs need neither a results directory nor a journal and never share a location.
    $defaults = foreach ($n in 1..2) {
        $json = & $Tool -Run -Project './MtpSmoke.csproj' -Filter 'FullyQualifiedName~BclArithmetic' -NoBuild -NoRestore -Json
        $exitCode = $LASTEXITCODE
        $result = $json | ConvertFrom-Json
        if ($exitCode -ne 0 -or $result.total -ne 1 -or @($result.reports).Count -ne 1) {
            throw "MTP default run failed (exit=$exitCode outcome=$($result.outcome))"
        }
        $temporary.Add((Split-Path $result.reports[0]))
        $result
    }
    if ($temporary[0] -eq $temporary[1] -or (Split-Path $temporary[0] -Leaf) -notlike 'dotcheck-*') {
        throw 'MTP default runs must use separate temporary directories'
    }
    $json = & $Tool -Run -Project './MtpSmoke.csproj' -Filter 'FullyQualifiedName~BclArithmetic' -NoBuild -NoRestore -JournalPath 'default.jsonl' -Reason 'default replay' -Json
    $recorded = $json | ConvertFrom-Json
    if ($LASTEXITCODE -ne 0) { throw 'MTP default journal run failed' }
    $temporary.Add((Split-Path $recorded.reports[0]))
    $json = & $Tool -RunId $recorded.runId -JournalPath 'default.jsonl' -Json
    $replay = $json | ConvertFrom-Json
    if ($LASTEXITCODE -ne 0 -or $replay.reportVerification -ne 'checked' -or $replay.reportIdentityVerification -ne 'matched') {
        throw 'MTP default report was not replayable'
    }
    # Expire only this run's marker, then exercise real MTP and journal replay.
    $expired = Split-Path $recorded.reports[0]
    [IO.File]::SetLastWriteTimeUtc((Join-Path $expired '.dotcheck-completed-v3'), [DateTime]::UtcNow.AddDays(-8))
    $json = & $Tool -Run -Project './MtpSmoke.csproj' -Filter 'FullyQualifiedName~BclArithmetic' -NoBuild -NoRestore -Json
    $code = $LASTEXITCODE
    $fresh = $json | ConvertFrom-Json
    if ($fresh.reports) { $temporary.Add((Split-Path $fresh.reports[0])) }
    if ($code -ne 0 -or (Test-Path -LiteralPath $expired) -or !(Test-Path -LiteralPath $defaults[0].reports[0])) {
        throw 'MTP cleanup must expire only the old report directory'
    }
    $json = & $Tool -RunId $recorded.runId -JournalPath 'default.jsonl' -Json
    $replay = $json | ConvertFrom-Json
    if ($LASTEXITCODE -ne 2 -or $replay.status -eq 'pass') {
        throw 'MTP replay accepted an expired report'
    }
    $assets = Get-Content -LiteralPath (Join-Path $root 'obj/project.assets.json') -Raw | ConvertFrom-Json -AsHashtable
    $versions = @($assets.libraries.Keys | Where-Object { $_ -match '^Microsoft\.Testing\.(Platform|Extensions\.TrxReport)/' })
    if ($versions.Count -ne 2) { throw 'Expected resolved platform and TRX extension package versions' }
    $version = & dotnet --version
    if ($LASTEXITCODE) { throw 'Could not read the SDK version' }
    "PASS MTP filtered pass, failure, no matches, missing-report replay, default directories and expiry SDK=$version MSTest.Sdk=4.5.3 $($versions -join ' ')"
} finally {
    Pop-Location
    foreach ($directory in $temporary) {
        if ((Split-Path $directory -Leaf) -like 'dotcheck-*' -and (Test-Path -LiteralPath $directory)) { Remove-Item -LiteralPath $directory -Recurse -Force }
    }
}
