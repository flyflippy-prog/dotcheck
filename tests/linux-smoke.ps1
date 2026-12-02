#requires -Version 7.0
param([Parameter(Mandatory)][string]$Tool, [Parameter(Mandatory)][string]$Simulator)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$Tool = (Resolve-Path -LiteralPath $Tool).Path
$Simulator = (Resolve-Path -LiteralPath $Simulator).Path
$oldPath = $env:PATH
$bash = (Get-Command bash -CommandType Application | Select-Object -First 1).Source
$version = ([xml](Get-Content -LiteralPath "$PSScriptRoot/../src/dotcheck/dotcheck.csproj" -Raw)).Project.PropertyGroup.Version
$root = [IO.Directory]::CreateTempSubdirectory('dotcheck-linux-smoke-').FullName
$checks = 0

function Assert([bool]$Condition, [string]$Name) {
    if (-not $Condition) { throw "FAIL $Name" }
    $script:checks++
}

function Invoke-Dotcheck([int]$Exit, [string[]]$Arguments) {
    $json = & $Tool @Arguments -Json
    Assert ($LASTEXITCODE -eq $Exit) "exit $Exit for $($Arguments[0]); $json"
    return ($json | ConvertFrom-Json)
}

Push-Location $root
try {
    New-Item -Type Directory -Path 'empty', 'project with spaces', 'case reports', 'cleanup/nested' | Out-Null
    Copy-Item "$PSScriptRoot/NativeSmoke/*.cs*" 'project with spaces'
    Copy-Item -LiteralPath "$PSScriptRoot/../global.json" -Destination $root
    $project = Join-Path $root 'project with spaces/NativeSmoke.csproj'
    $env:PATH = Join-Path $root 'empty'
    $identity = Invoke-Dotcheck 0 @('--version')
    Assert ($identity.runtimeId -eq 'linux-x64' -and $identity.buildMode -eq 'managed' -and $identity.toolVersion -eq $version) 'self-contained identity'
    $help = Invoke-Dotcheck 0 @('-Help')
    Assert ($help.help[0] -like '*linux-x64*') 'platform help'
    $fixture = Join-Path $PSScriptRoot 'fixtures/passed.trx'
    $saved = Invoke-Dotcheck 0 @('-Path', $fixture)
    Assert ($saved.passed -eq 1) 'self-contained TRX reader'
    foreach ($action in @('-Install', '-Uninstall')) {
        $unsupported = Invoke-Dotcheck 2 @($action)
        Assert ($unsupported.error -eq 'path_action_windows_only') 'Linux PATH registration refusal'
    }

    $env:PATH = $oldPath
    $build = Invoke-Dotcheck 0 @('-Build', '-Project', $project, '-Configuration', 'Release', '-Framework', 'net11.0')
    Assert ($build.processTreeCompleted) 'published executable builds with the real SDK'
    $run = @('-Run', '-Project', $project, '-Configuration', 'Release', '-Framework', 'net11.0', '-Runner', 'Auto', '-NoBuild')
    $journal = Join-Path $root "run's journal.jsonl"
    $pass = Invoke-Dotcheck 0 ($run + @('-Filter', 'FullyQualifiedName=Smoke.BclArithmetic', '-ResultsDirectory', 'passed results',
        '-JournalPath', $journal, '-Reason', 'Verify packaged VSTest and replay'))
    Assert ($pass.total -eq 1 -and $pass.passed -eq 1 -and $pass.processTreeCompleted) 'real filtered VSTest'
    'PASS VSTest on net11.0'
    Assert ($pass.reports[0].StartsWith((Join-Path $root 'passed results/'))) 'caller relative results path'
    $record = Invoke-Dotcheck 0 @('-LastRun', '-JournalPath', $journal, '-CheckReuse')
    Assert ($record.reuse.knownInputs.projectSha256 -eq 'matched' -and $record.reuse.noBuild -eq 'unknown') 'project reuse evidence'
    $failureJournal = Join-Path $root "failure's journal.jsonl"
    $failure = Invoke-Dotcheck 1 ($run + @('-Filter', 'FullyQualifiedName=Smoke.ExplicitlySelectedFailure',
        '-JournalPath', $failureJournal, '-Reason', 'Verify Bash replay command'))
    Assert ($failure.failed -eq 1 -and (Test-Path -LiteralPath $failure.reports[0]) -and $failure.nextCommand) 'failed VSTest with default TRX location'
    $emptyRun = Invoke-Dotcheck 2 ($run + @('-Filter', 'FullyQualifiedName=Smoke.NoSuchTest', '-ResultsDirectory', 'empty filter'))
    Assert ($emptyRun.status -eq 'invalid') 'zero matching tests rejected'

    $env:PATH = (Split-Path $Tool)
    $bashOutput = & $bash -c ($failure.nextCommand + ' -Json')
    $bashExit = $LASTEXITCODE
    $replayed = $bashOutput | ConvertFrom-Json
    Assert ($bashExit -eq 1 -and $replayed.runId -eq $failure.runId -and $replayed.reportIdentityVerification -eq 'matched') 'Bash replays apostrophe in journal path'
    $replayed = Invoke-Dotcheck 0 @('-LastRun', '-JournalPath', $journal)
    Assert ($replayed.reportIdentityVerification -eq 'matched') 'self-contained journal replay'
    [IO.File]::AppendAllText($project, "`n<!-- changed after the recorded attempt -->`n")
    $record = Invoke-Dotcheck 0 @('-LastRun', '-JournalPath', $journal, '-CheckReuse')
    Assert ($record.reuse.knownInputs.projectSha256 -eq 'mismatch') 'journal detects a changed project'

    $env:PATH = (Split-Path $Simulator) + [IO.Path]::PathSeparator + $oldPath
    $env:DOTCHECK_SIM_CASE = 'case-reports'
    $caseJournal = Join-Path $root 'case.jsonl'
    $cases = Invoke-Dotcheck 1 ($run + @('-ResultsDirectory', 'case reports', '-JournalPath', $caseJournal, '-Reason', 'Verify distinct report paths'))
    Assert ($cases.reports.Count -eq 2 -and $cases.reportIdentities.Count -eq 2) 'native case-distinct paths and hashes'
    $aggregate = Invoke-Dotcheck 1 @('-Path', 'case reports')
    Assert ($aggregate.reports -eq 2 -and $aggregate.passed -eq 1 -and $aggregate.failed -eq 1) 'case-distinct TRX aggregation'
    $replay = Invoke-Dotcheck 1 @('-LastRun', '-JournalPath', $caseJournal)
    Assert ($replay.reportIdentityVerification -eq 'matched') 'case-distinct journal identities'
    [IO.File]::AppendAllText((Join-Path $root 'case reports/a.trx'), "`n")
    $replay = Invoke-Dotcheck 1 @('-LastRun', '-JournalPath', $caseJournal)
    Assert ($replay.reportIdentityVerification -eq 'changed') 'changed lower-case TRX identity'
    $env:PATH = $oldPath

    $foreign = 'C:\foreign.trx'
    [IO.File]::WriteAllBytes([IO.Path]::Combine($root, $foreign), [IO.File]::ReadAllBytes($fixture))
    $foreignJournal = Join-Path $root 'foreign.jsonl'
    $runId = [guid]::NewGuid().ToString()
    $started = [DateTimeOffset]::UtcNow.AddMinutes(-1).ToString('o')
    $foreignEntries = @(
        @{ schemaVersion = 1; event = 'started'; runId = $runId; startedUtc = $started },
        @{ schemaVersion = 1; event = 'finished'; runId = $runId; startedUtc = $started; result = @{
            status = 'pass'; exit = 0; outcome = 'passed'; reports = @($foreign)
        } }
    )
    $foreignEntries | ForEach-Object { $_ | ConvertTo-Json -Compress -Depth 4 } | Set-Content -LiteralPath $foreignJournal
    $replay = Invoke-Dotcheck 2 @('-LastRun', '-JournalPath', $foreignJournal)
    Assert ($replay.reportVerification -eq 'failed' -and $replay.inspection.errors[0].error -eq 'path_unavailable') 'Windows journal path cannot bind to a Linux filename'

    foreach ($file in @('A.trx', 'a.trx', 'upper.TRX', 'keep.log', 'nested/keep.trx')) {
        [IO.File]::WriteAllText((Join-Path $root "cleanup/$file"), 'synthetic')
    }
    $stamp = [DateTime]::UtcNow
    foreach ($file in @('A.trx', 'a.trx')) { [IO.File]::SetLastWriteTimeUtc((Join-Path $root "cleanup/$file"), $stamp) }
    $cleanup = Invoke-Dotcheck 0 @('-Clean', '-ResultsDirectory', 'cleanup/', '-KeepReports', '1')
    Assert ($cleanup.deleted -eq 1 -and (Test-Path 'cleanup/a.trx')) 'ordinal tie and trailing separator'
    $locked = [IO.File]::Open((Join-Path $root 'cleanup/a.trx'), 'Open', 'ReadWrite', 'None')
    try {
        $cleanup = Invoke-Dotcheck 1 @('-Clean', '-ResultsDirectory', 'cleanup', '-KeepReports', '0')
        Assert ($cleanup.skipped -eq 1 -and (Test-Path 'cleanup/a.trx')) 'cooperating lock held in another process'
    } finally { $locked.Dispose() }
    & ln -s -- (Join-Path $root 'cleanup') (Join-Path $root 'cleanup-alias')
    if ($LASTEXITCODE) { throw 'Directory symlink creation failed' }
    & ln -s -- $fixture (Join-Path $root 'cleanup/linked.trx')
    if ($LASTEXITCODE) { throw 'File symlink creation failed' }
    & ln -s -- (Join-Path $root 'missing') (Join-Path $root 'cleanup/dangling.trx')
    if ($LASTEXITCODE) { throw 'Dangling symlink creation failed' }
    foreach ($path in @('cleanup-alias', 'cleanup-alias/nested')) {
        $unsafe = Invoke-Dotcheck 2 @('-Clean', '-ResultsDirectory', $path, '-KeepReports', '0')
        Assert ($unsafe.error -eq 'unsafe_run_store') 'symlink root or ancestor refused'
    }
    $cleanup = Invoke-Dotcheck 1 @('-Clean', '-ResultsDirectory', 'cleanup', '-KeepReports', '0')
    Assert ($cleanup.deleted -eq 1 -and $cleanup.skipped -eq 2 -and (Test-Path $fixture) -and
        (Test-Path 'cleanup/upper.TRX') -and (Test-Path 'cleanup/keep.log') -and (Test-Path 'cleanup/nested/keep.trx')) 'cleanup scope and file symlinks'
    "PASS linuxSmokeChecks=$checks"
} finally {
    Pop-Location
    $env:PATH = $oldPath
    Remove-Item -LiteralPath $root -Recurse -Force
}
