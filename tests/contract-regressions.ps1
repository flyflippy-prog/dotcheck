#requires -Version 7.0
param([string]$Tool=(Join-Path $PSScriptRoot '../artifacts/dotcheck-1.1.0-win-x64/dotcheck.exe'))
$ErrorActionPreference='Stop';$Tool=[IO.Path]::GetFullPath($Tool)
$root=Join-Path ([IO.Path]::GetTempPath()) ('dotcheck-contract-'+[guid]::NewGuid().ToString('N'));[void](New-Item -ItemType Directory $root)
$baseline=Join-Path $PSScriptRoot '../reference/powershell/dotcheck.ps1';$sim=Join-Path $PSScriptRoot 'Simulator/bin/Release/net10.0/dotnet.exe'
$oldPath=$env:PATH;$oldMode=$env:DOTCHECK_SIM_CASE;$ps=(Get-Process -Id $PID).Path
$oldLaunchFile=$env:DOTCHECK_SIM_LAUNCH_FILE
$oldCounterFixture=$env:DOTCHECK_SIM_TRX_FIXTURE
$oldFinishJournal=$env:DOTCHECK_SIM_FINISH_JOURNAL
$evidence=[Collections.Generic.List[object]]::new();$checks=0
function Compare-Contract([string]$Name,[string[]]$Arguments,[int]$Before,[int]$After){
    # pwsh -File cannot marshal a String[] whose first element resembles a parameter.
    # Splat typed synthetic values in a separate reference host; never rewrite the captured source.
    $bound=@{};for($i=0;$i -lt $Arguments.Count;$i++){$key=$Arguments[$i].TrimStart('-');if($key -in @('Json','Build','Run','LastRun')){$bound[$key]=$true}else{$bound[$key]=$Arguments[++$i]}}
    if($bound.ContainsKey('DotnetArgs')){$bound.DotnetArgs=@($bound.DotnetArgs)}
    $argumentsPath=Join-Path $root ([guid]::NewGuid().ToString('N')+'.args.json');$bound|ConvertTo-Json -Depth 5|Set-Content $argumentsPath
    $left=& $ps -NoProfile -File (Join-Path $PSScriptRoot 'invoke-reference.ps1') -Tool $baseline -ArgumentsPath $argumentsPath;$leftExit=$LASTEXITCODE
    $right=& $Tool @Arguments;$rightExit=$LASTEXITCODE
    $evidence.Add(@{name=$Name;before=@{exit=$leftExit;payload=($left|ConvertFrom-Json -AsHashtable)};after=@{exit=$rightExit;payload=($right|ConvertFrom-Json -AsHashtable)}})
    if($leftExit -ne $Before -or $rightExit -ne $After){throw "FAIL contract regression $Name"};$script:checks++
}
function Assert([bool]$Pass, [string]$Name) {
    if (!$Pass) { throw "FAIL $Name" }
    $script:checks++
}
function Read-ReplayArgv([string]$Command) {
    $tokens = $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseInput($Command, [ref]$tokens, [ref]$errors)
    if ($errors -or $ast.EndBlock.Statements.Count -ne 1 -or $ast.EndBlock.Statements[0] -isnot [System.Management.Automation.Language.PipelineAst]) {
        throw 'Expected one replay pipeline'
    }
    $pipeline = $ast.EndBlock.Statements[0]
    if ($pipeline.PipelineElements.Count -ne 1 -or $pipeline.PipelineElements[0] -isnot [System.Management.Automation.Language.CommandAst]) {
        throw 'Expected one replay command'
    }
    $node = $pipeline.PipelineElements[0]
    if ($node.Extent.Text -cne $Command -or $node.InvocationOperator -ne 'Unknown' -or
        $node.Redirections.Count -ne 0 -or $node.GetCommandName() -cne 'dotcheck') {
        throw 'Unexpected replay executable or syntax'
    }
    foreach ($element in ($node.CommandElements | Select-Object -Skip 1)) {
        if ($element -is [System.Management.Automation.Language.CommandParameterAst] -and !$element.Argument) {
            $element.Extent.Text
        } elseif ($element -is [System.Management.Automation.Language.StringConstantExpressionAst]) {
            $element.Value
        } elseif ($element -is [System.Management.Automation.Language.ConstantExpressionAst] -and $element.Value -is [int]) {
            $element.Extent.Text
        } else {
            throw 'Unexpected replay argument expression'
        }
    }
}
try{
    $env:PATH=[IO.Path]::GetFullPath((Split-Path $sim))+[IO.Path]::PathSeparator+$oldPath
    $env:DOTCHECK_SIM_CASE='compilerzero'
    Compare-Contract 'compiler error with native success' @('-Build','-Project',(Join-Path $PSScriptRoot 'Simulator/Simulator.csproj'),'-Json') 0 1
    $env:DOTCHECK_SIM_CASE='quick'
    Compare-Contract 'MSBuild managed property override' @('-Build','-Project',(Join-Path $PSScriptRoot 'Simulator/Simulator.csproj'),'-DotnetArgs','-p:Configuration=Release','-Json') 0 2
    $id=[guid]::NewGuid().ToString('D');$journal=Join-Path $root 'contradiction.jsonl'
    @(@{event='started';runId=$id;startedUtc='2026-10-20T00:00:00Z';verb='build'},@{event='finished';runId=$id;startedUtc='2026-10-20T00:00:00Z';result=@{exit=0;status='pass';outcome='aborted'}})|ForEach-Object{$_|ConvertTo-Json -Depth 6 -Compress}|Set-Content $journal
    Compare-Contract 'contradictory historical success' @('-LastRun','-JournalPath',$journal,'-Json') 0 2
    $project = Join-Path $PSScriptRoot 'Simulator/Simulator.csproj'
    $journal = Join-Path $root 'private жур нал''s.jsonl'
    $launches = Join-Path $root 'launches'
    $env:DOTCHECK_SIM_LAUNCH_FILE = $launches
    foreach ($case in @(
        @{name='warnpass'; exit=1; native=0; outcome='diagnostics_exceeded'; extra=@('-MaxWarningDiagnostics','0')},
        @{name='skip'; exit=1; native=0; outcome='skipped_disallowed'; extra=@('-FailOnSkipped')},
        @{name='testfail'; exit=1; native=1; outcome='tests_failed'; extra=@()},
        @{name='invalid'; exit=2; native=0; outcome='report_invalid'; extra=@()},
        @{name='invalidnonzero'; exit=7; native=7; outcome='report_invalid'; extra=@('-MaxWarningDiagnostics','0')},
        @{name='nonzero'; exit=7; native=7; outcome='test_run_failed'; extra=@()},
        @{name='missing'; exit=2; native=0; outcome='report_invalid'; extra=@()}
    )) {
        $env:DOTCHECK_SIM_CASE = $case.name
        $arguments = @('-Run','-Project',$project,'-ResultsDirectory',(Join-Path $root $case.name),'-JournalPath',$journal,'-Reason','contract') + $case.extra
        $initial = & $Tool @arguments -Json | ConvertFrom-Json
        Assert ($LASTEXITCODE -eq $case.exit -and $initial.exit -eq $case.exit -and $initial.nativeExit -eq $case.native -and
            $initial.outcome -eq $case.outcome -and $initial.causes[0] -eq $case.outcome -and $initial.fact -and $initial.nextCommand) "JSON and code $($case.name)"
        if ($case.name -eq 'invalidnonzero') {
            Assert ($initial.causes[1] -eq 'diagnostics_exceeded' -and $initial.childExit -eq 7) 'secondary warning policy and child exit survive invalid TRX'
        }
        if ($case.name -eq 'testfail') {
            Assert ($initial.fact -match 'Synthetic assertion .*\[redacted\]' -and $initial.fact -notmatch 'synthetic-private' -and
                $initial.nextCommand -match '-Mode Detail -Test') 'multiline failure is redacted before replay and rendering'
        }
        $launchCount = @(Get-Content -LiteralPath $launches).Count
        $replayMode = switch ($case.name) {
            warnpass { 'Warnings' }
            skip { 'Skipped' }
            testfail { 'Detail' }
            nonzero { 'RunErrors' }
            default { 'Summary' }
        }
        $expected = @('-RunId', $initial.runId, '-JournalPath', $journal, '-Mode', $replayMode)
        if ($case.name -eq 'testfail') { $expected += @('-Test', 'Synthetic.Native') }
        $expected += @('-Top', '5')
        if ($case.name -eq 'testfail') { $expected += @('-StackLines', '3') }
        $replayArgv = @(Read-ReplayArgv $initial.nextCommand)
        Assert (($replayArgv -join "`0") -ceq ($expected -join "`0")) "generated replay argv $($case.name)"
        $text = & $Tool @replayArgv
        Assert ($LASTEXITCODE -eq $case.exit -and ($text -join "`n") -match [regex]::Escape($initial.runId) -and
            ($text -join "`n") -match "outcome=$($case.outcome)" -and @(Get-Content -LiteralPath $launches).Count -eq $launchCount) "replay command, quoted path and no rerun $($case.name)"
        if ($case.name -eq 'testfail') {
            Assert (($text -join "`n") -match 'at Synthetic.Native') 'generated replay retrieves stack'
        }
        $saved = & $Tool -RunId $initial.runId -JournalPath $journal -Json | ConvertFrom-Json
        Assert ($LASTEXITCODE -eq $case.exit -and $saved.recordedExit -eq $case.exit -and $saved.nativeExit -eq $case.native -and
            $saved.outcome -eq $case.outcome -and $saved.fact) "saved JSON $($case.name)"
        $compactText = & $Tool @arguments
        Assert ($LASTEXITCODE -eq $case.exit -and @($compactText).Count -eq 1 -and
            $compactText -match "^(FAIL|INVALID) $($case.outcome) exit=$($case.exit)( |$)") "compact text $($case.name)"
        $text = & $Tool @arguments -Full
        Assert ($LASTEXITCODE -eq $case.exit -and $text[0] -match "outcome=$($case.outcome).*runId=" -and
            $text[1] -match '^fact=' -and ($case.exit -eq $case.native -or $text[0] -match "nativeExit=$($case.native)")) "first text $($case.name)"
    }

    $env:DOTCHECK_SIM_TRX_FIXTURE = Join-Path $PSScriptRoot 'fixtures/agent/counter-conflict.trx'
    $compactDir = Join-Path $root 'compact reports'
    foreach ($case in @(
        @{name='testfail'; exit=1; outcome='tests_failed'; extra=@(); matched=$true},
        @{name='skip'; exit=1; outcome='skipped_disallowed'; extra=@('-FailOnSkipped'); matched=$true},
        @{name='timeout'; exit=124; outcome='timeout'; extra=@('-TimeoutSeconds','1'); matched=$false},
        @{name='counterconflict'; exit=2; outcome='report_invalid'; extra=@(); matched=$false}
    )) {
        foreach ($json in @($false, $true)) {
            $env:DOTCHECK_SIM_CASE = $case.name
            $argv = @('-Run','-Project',$project,'-ResultsDirectory',$compactDir,'-JournalPath',$journal,'-Reason','compact replay') + $case.extra
            if ($json) { $argv += @('-Json','-Compact') }
            $response = & $Tool @argv
            $actualExit = $LASTEXITCODE
            $runId = if ($json) { ($response | ConvertFrom-Json).runId } else { [regex]::Match($response, 'runId=([a-f0-9-]{36})').Groups[1].Value }
            Assert ($actualExit -eq $case.exit -and $runId) "compact replay ID $($case.name) json=$json"
            $env:DOTCHECK_SIM_CASE = 'trxpass'
            $newer = & $Tool -Run -Project $project -ResultsDirectory $compactDir -JournalPath $journal -Reason newer -Json | ConvertFrom-Json
            Assert ($LASTEXITCODE -eq 0 -and $newer.runId -ne $runId) 'newer journal entry'
            $launchCount = @(Get-Content -LiteralPath $launches).Count
            $detail = if ($case.name -eq 'testfail') { @('-Mode','Detail','-Test','Synthetic.Native','-StackLines','3') } else { @() }
            $saved = & $Tool -RunId $runId -JournalPath $journal -Json @detail | ConvertFrom-Json
            Assert ($LASTEXITCODE -eq $case.exit -and $saved.runId -eq $runId -and $saved.outcome -eq $case.outcome -and
                $saved.recordedExit -eq $case.exit -and (!$case.matched -or $saved.reportIdentityVerification -eq 'matched') -and
                @(Get-Content -LiteralPath $launches).Count -eq $launchCount) "replay exact compact launch $($case.name) json=$json"
            if ($case.name -eq 'testfail') {
                Assert ($saved.inspection.items[0].stack -match 'at Synthetic.Native') 'compact replay retrieves saved stack'
            }
        }
    }

    $env:DOTCHECK_SIM_CASE = 'same-name-reports'
    $duplicateDir = Join-Path $root 'duplicate report names'
    $duplicateArgs = @('-Run','-Project',$project,'-ResultsDirectory',$duplicateDir)
    $value = & $Tool @duplicateArgs -Json -Compact | ConvertFrom-Json
    Assert ($LASTEXITCODE -eq 1 -and $value.outcome -eq 'tests_failed' -and
        $value.report -eq (Join-Path $duplicateDir 'z-failing/shared.trx') -and
        [IO.File]::Exists((Join-Path $duplicateDir 'a-passing/shared.trx'))) 'compact selects exact failure among duplicate report names'

    $env:DOTCHECK_SIM_CASE = 'compactcompiler'
    foreach ($json in @($false, $true)) {
        $output = Join-Path $root "compact-capped-$json.txt"
        $argv = @('-Run','-Project',$project,'-ResultsDirectory',$compactDir,'-MaxWarningDiagnostics','0','-MaxChars','4096','-MaxOutputBytes','1024')
        if ($json) { $argv += @('-Json','-Compact') }
        $previousReports = @(Get-ChildItem -LiteralPath $compactDir -Filter '*.trx').FullName
        & $Tool @argv > $output
        $actualExit = $LASTEXITCODE
        $created = @(Get-ChildItem -LiteralPath $compactDir -Filter '*.trx' | Where-Object FullName -NotIn $previousReports)
        $bytes = [IO.File]::ReadAllBytes($output)
        $text = [Text.UTF8Encoding]::new($false,$true).GetString($bytes)
        Assert ($actualExit -eq 2 -and $bytes.Length -le 1024 -and $created.Count -eq 1) "compact compiler exit and UTF-8 limit json=$json"
        if ($json) {
            $value = $text | ConvertFrom-Json
            Assert ($value.outputTruncated -and $value.exit -eq 2 -and $value.code -eq 'CS1525' -and
                $value.location -eq 'src/services/Options.cs(15,2)' -and $value.warningDiagnostics -eq 1 -and
                $value.maxWarningDiagnostics -eq 0 -and $value.counter -eq 'notExecuted' -and $value.summary -eq 0 -and
                $value.rows -eq 1 -and 'report_invalid' -in $value.causes -and $value.report -eq $created[0].FullName -and
                !$value.runId) 'capped JSON retains facts and current report'
        } else {
            Assert ($text -match 'outputTruncated=true' -and $text -match 'code=CS1525' -and
                $text -match 'location=src/services/Options.cs\(15,2\)' -and $text -match 'warningDiagnostics=1' -and
                $text -match 'maxWarningDiagnostics=0' -and $text -match 'counter=notExecuted summary=0 rows=1' -and
                $text -match 'report_invalid' -and $text.Contains("report=$($created[0].FullName)")) 'capped text retains facts and report'
        }
    }

    $env:DOTCHECK_SIM_CASE = 'compilerzero'
    $log = Join-Path $root 'compact raw.log'
    $value = & $Tool -Run -Project $project -ResultsDirectory $compactDir -LogPath $log -Json -Compact | ConvertFrom-Json
    Assert ($LASTEXITCODE -eq 2 -and $value.log -eq $log -and [IO.File]::Exists($log) -and !$value.report) 'compact identifies log when report is absent'

    $env:DOTCHECK_SIM_CASE = 'finishjournalfailure'
    $failedJournal = Join-Path $root 'finish-failure.jsonl'
    $env:DOTCHECK_SIM_FINISH_JOURNAL = $failedJournal
    try {
        $value = & $Tool -Run -Project $project -ResultsDirectory $compactDir -JournalPath $failedJournal -Reason failure -Json -Compact | ConvertFrom-Json
        Assert ($LASTEXITCODE -eq 2 -and $value.condition -eq 'journal_write_failed' -and !$value.runId -and
            [IO.File]::Exists($value.report) -and @(Get-Content -LiteralPath $failedJournal).Count -eq 1) 'failed journal finish retains report without replay ID'
    } finally {
        if (Test-Path -LiteralPath $failedJournal -PathType Leaf) { (Get-Item -LiteralPath $failedJournal).IsReadOnly = $false }
    }

    $env:DOTCHECK_SIM_CASE = 'manywarnings'
    foreach ($json in @($false, $true)) {
        $output = Join-Path $root "capped-$json.txt"
        & $Tool -Run -Project $project -ResultsDirectory (Join-Path $root 'capped') -Mode Warnings -Top 30 -MaxWarningDiagnostics 0 -JournalPath $journal -Reason budget -MaxOutputBytes 1024 "-Json:$json" > $output
        $actualExit = $LASTEXITCODE
        $bytes = [IO.File]::ReadAllBytes($output)
        $text = [Text.UTF8Encoding]::new($false,$true).GetString($bytes)
        Assert ($actualExit -eq 1 -and $bytes.Length -le 1024 -and $text -notmatch 'synthetic-private') 'byte cap and UTF-8 output'
        if ($json) {
            $value = $text | ConvertFrom-Json
            Assert ($value.outputTruncated -and $value.hiddenRecords -ge 40 -and $value.outcome -eq 'diagnostics_exceeded' -and $value.runId) 'complete compact JSON'
        } else {
            Assert ($text -match 'reason=diagnostics_exceeded' -and $text -match 'hiddenRecords=' -and $text -match 'runId=') 'compact text'
        }
    }
    $version = & $Tool --version -Json | ConvertFrom-Json
    $expectedVersion = ([xml](Get-Content -LiteralPath (Join-Path $PSScriptRoot '../src/dotcheck/dotcheck.csproj') -Raw)).Project.PropertyGroup.Version
    Assert ($LASTEXITCODE -eq 0 -and $version.toolVersion -eq $expectedVersion -and $version.buildId -and
        $version.runtimeId -eq 'win-x64' -and $version.buildMode -in @('managed','nativeAot') -and 'maxOutputBytes' -in $version.capabilities) 'version and capabilities'

    $oldJournal = Join-Path $root 'legacy.jsonl'
    '{"event":"started","startedUtc":"2026-10-20T00:00:00Z","verb":"build"}' | Set-Content -LiteralPath $oldJournal
    $old = & $Tool -LastRun -JournalPath $oldJournal -Json | ConvertFrom-Json
    Assert ($LASTEXITCODE -eq 1 -and $old.status -eq 'unconfirmed' -and $old.outcome -eq 'unfinished') 'legacy unfinished journal'
    $missing = & $Tool -RunId ([guid]::NewGuid().ToString()) -JournalPath $journal -Json | ConvertFrom-Json
    Assert ($LASTEXITCODE -eq 2 -and $missing.error -eq 'journal_run_not_found') 'unknown run id'

    $gitRoot = Join-Path $root 'git fixture'
    & git init -q $gitRoot
    if ($LASTEXITCODE) { throw 'Could not initialize synthetic worktree' }
    $env:DOTCHECK_SIM_CASE = 'trxpass'
    $clean = & $Tool -Run -Project $gitRoot -ResultsDirectory (Join-Path $root 'identity') -JournalPath $journal -Reason provenance -Json | ConvertFrom-Json
    Assert ($LASTEXITCODE -eq 0 -and $clean.provenance.gitDirty -eq $false -and $clean.reportIdentities[0].sha256) 'clean worktree and TRX hash'
    $changed = Join-Path $gitRoot 'untracked.txt'
    Set-Content -LiteralPath $changed -Value 'synthetic'
    $dirty = & $Tool -Build -Project $gitRoot -JournalPath $journal -Reason provenance -Json | ConvertFrom-Json
    Assert ($LASTEXITCODE -eq 0 -and $dirty.provenance.gitDirty -eq $true) 'dirty worktree'
    $view = & $Tool -RunId $clean.runId -JournalPath $journal -CheckReuse -Json | ConvertFrom-Json
    Assert ($LASTEXITCODE -eq 0 -and $view.reportIdentityVerification -eq 'matched' -and $view.reuse.knownInputs.gitDirty -eq 'mismatch' -and
        $view.reuse.noBuild -eq 'unknown' -and $view.reuse.noRestore -eq 'unknown') 'report identity and conservative reuse'
    Add-Content -LiteralPath $clean.reports[0] -Value ' '
    $view = & $Tool -RunId $clean.runId -JournalPath $journal -Json | ConvertFrom-Json
    Assert ($LASTEXITCODE -eq 0 -and $view.reportIdentityVerification -eq 'changed') 'changed report is distinct from report health'
    $evidence|ConvertTo-Json -Depth 20|Set-Content (Join-Path $root 'before-after.json')
    "PASS contractChecks=$checks evidence=$root"
}finally{$env:PATH=$oldPath;$env:DOTCHECK_SIM_CASE=$oldMode;$env:DOTCHECK_SIM_LAUNCH_FILE=$oldLaunchFile;$env:DOTCHECK_SIM_TRX_FIXTURE=$oldCounterFixture;$env:DOTCHECK_SIM_FINISH_JOURNAL=$oldFinishJournal}
