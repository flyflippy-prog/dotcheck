#requires -Version 7.0
param([string]$Tool, [string]$Root, [int]$Repetitions, [switch]$IncludeTokenInputs)
$ErrorActionPreference = 'Stop'
$sdk = (Get-Command dotnet -CommandType Application | Select-Object -First 1).Source
$simulator = Join-Path $PSScriptRoot 'Simulator/bin/Release/net10.0/dotnet.exe'
if (!(Test-Path -LiteralPath $simulator)) { throw 'Build tests/Simulator in Release before measuring agent scenarios' }
$project = Join-Path $Root 'NativeSmoke.csproj'
Copy-Item -LiteralPath (Join-Path $PSScriptRoot '../global.json') -Destination $Root
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'NativeSmoke/NativeSmoke.csproj'), (Join-Path $PSScriptRoot 'NativeSmoke/Smoke.cs') -Destination $Root
@'
using Microsoft.VisualStudio.TestTools.UnitTesting;
[TestClass] public sealed class AgentCases
{
    [TestMethod, Ignore("Synthetic skip")] public void GateSkip() {}
    [TestMethod] public void GateTimeout() => System.Threading.Thread.Sleep(30000);
}
'@ | Set-Content -LiteralPath (Join-Path $Root 'AgentCases.cs')
$warningsFile = Join-Path $Root 'Warnings.cs'
1..40 | ForEach-Object { "#warning Synthetic warning $_" } | Set-Content -LiteralPath $warningsFile

. (Join-Path $PSScriptRoot 'benchmark-process.ps1')

$setup = Measure-Command $sdk @('build', $project, '-c', 'Release', '-v:q', '-m:1', '/nodeReuse:false') $Root 60000
if ($setup.exit) { throw 'Synthetic benchmark project did not build' }
$cases = @(
    @{ name='green'; filter='BclArithmetic'; outcome='passed'; exit=0 },
    @{ name='failing-stack'; filter='ExplicitlySelectedFailure'; outcome='tests_failed'; exit=1 },
    @{ name='warnings'; filter='BclArithmetic'; outcome='diagnostics_exceeded'; exit=1 },
    @{ name='skipped'; filter='GateSkip'; outcome='skipped_disallowed'; exit=1 },
    @{ name='counter-conflict'; filter='BclArithmetic'; outcome='report_invalid'; exit=2 },
    @{ name='timeout'; filter='GateTimeout'; outcome='timeout'; exit=124 },
    @{ name='compile-error'; filter='BclArithmetic'; outcome='build_failed'; exit=1 }
)
$samples = [Collections.Generic.List[object]]::new()
function Add-Sample([hashtable]$Sample, [hashtable]$Run, [string]$Inspection, [int]$Repeat, [int]$Position) {
    if ($Repeat -eq 0) { return } # one excluded warm-up for each variant and case
    $Sample.repetition = $Repeat
    $Sample.orderPosition = $Position
    $Sample.stdoutBytes = $Run.stdoutBytes
    $Sample.stderrBytes = $Run.stderrBytes
    $Sample.inspectionBytes = [Text.Encoding]::UTF8.GetByteCount($Inspection)
    if ($Sample.bytes -ne ($Sample.stdoutBytes + $Sample.stderrBytes + $Sample.inspectionBytes)) { throw 'Output accounting mismatch' }
    if ($IncludeTokenInputs) {
        $Sample.tokenInputs = @{ stdout=$Run.stdout; stderr=$Run.stderr; inspection=$Inspection }
    }
    $samples.Add($Sample)
}
$oldPath = $env:PATH
$oldCase = $env:DOTCHECK_SIM_CASE
$oldFixture = $env:DOTCHECK_SIM_TRX_FIXTURE
try {
    foreach ($case in $cases) {
        Write-Host "Native diagnostic comparison: $($case.name)"
        $conflict = $case.name -eq 'counter-conflict'
        $syntheticSkip = $case.name -eq 'skipped'
        $warnings = $case.name -eq 'warnings'
        $timeout = $case.name -eq 'timeout'
        $compile = $case.name -eq 'compile-error'
        if ($compile) { 'class SyntheticCompilerError { int Value = ; }' | Set-Content -LiteralPath (Join-Path $Root 'CompilerError.cs') }
        $env:PATH = if ($conflict -or $syntheticSkip) { (Split-Path $simulator) + [IO.Path]::PathSeparator + $oldPath } else { $oldPath }
        $env:DOTCHECK_SIM_CASE = if ($conflict) { 'counterconflict' } elseif ($syntheticSkip) { 'skip' } else { $null }
        $env:DOTCHECK_SIM_TRX_FIXTURE = Join-Path $PSScriptRoot 'fixtures/agent/counter-conflict.trx'
        $filter = "FullyQualifiedName~$($case.filter)"
        for ($rep = 0; $rep -le $Repetitions; $rep++) {
            $order = if ($rep % 2) { @('baseline','wrapper') } else { @('wrapper','baseline') }
            $position = 0
            foreach ($variant in $order) {
                $position++
                $dir = Join-Path $Root "$($case.name)-$rep-$variant"
                if ($warnings) { [IO.File]::SetLastWriteTimeUtc($warningsFile, [datetime]::UtcNow) }
                if ($variant -eq 'wrapper') {
                    $args = @('-Run','-Project',$project,'-Configuration','Release','-Filter',$filter,'-ResultsDirectory',$dir,
                        '-JournalPath',"$dir.jsonl",'-Reason','synthetic agent benchmark','-Json','-Top','3','-FailOnSkipped')
                    $args += if ($warnings) { @('-NoRestore','-MaxWarningDiagnostics','0') } elseif ($compile) { @('-NoRestore') } else { @('-NoBuild') }
                    if ($timeout) { $args += @('-TimeoutSeconds','3') }
                    $run = Measure-Command $Tool $args $Root 60000
                    $value = $run.stdout | ConvertFrom-Json
                    if ($run.exit -ne $case.exit -or $value.outcome -ne $case.outcome) {
                        throw "Wrapper diagnosis for $($case.name) was $($value.outcome), exit=$($run.exit)"
                    }
                    if ($run.terminated -or $value.processTreeCompleted -ne $true -or $value.journalRecorded -ne $true) { throw "Wrapper evidence or process cleanup unconfirmed for $($case.name)" }
                    if ($compile -and ($value.errorDiagnostics -lt 1 -or $run.stdout -notmatch 'CS1525' -or $run.stdout -notmatch 'CompilerError.cs')) { throw 'Wrapper compiler diagnostic missing' }
                    if ($case.name -eq 'failing-stack' -and ($value.items[0].test -ne 'ExplicitlySelectedFailure' -or $value.items[0].message -notmatch 'Synthetic intentional native test failure')) { throw 'Wrapper assertion evidence missing' }
                    if (($case.name -eq 'green' -or $warnings) -and ($value.nativeExit -ne 0 -or $value.total -ne 1 -or $value.passed -ne 1)) { throw 'Wrapper pass evidence missing' }
                    if ($warnings -and ($value.warningDiagnostics -lt 1 -or @($value.items.code) -notcontains 'CS1030')) { throw 'Wrapper warning evidence missing' }
                    if ($syntheticSkip -and ($value.nativeExit -ne 0 -or $value.total -ne 1 -or $value.skipped -ne 1)) { throw 'Wrapper skip evidence missing' }
                    if ($conflict) {
                        $difference = $value.reportIssues | Where-Object error -eq counter_result_mismatch |
                            ForEach-Object counterDifferences | Where-Object counter -eq notExecuted
                        if ($value.nativeExit -ne 0 -or !$difference -or $difference.summary -ne 0 -or $difference.rows -ne 1) { throw 'Wrapper counter evidence missing' }
                    }

                    Add-Sample @{ scenario=$case.name; variant=$variant; bytes=$run.bytes; actions=1; repeatedTestRuns=0
                        totalMs=$run.elapsedMs
                        exit=$run.exit; nativeExit=$value.nativeExit; outcome=$value.outcome
                        expectedOutcome=$case.outcome; warningDiagnostics=$value.warningDiagnostics; processTreeCompleted=$value.processTreeCompleted; journalRecorded=$value.journalRecorded } $run '' $rep $position
                    continue
                }

                $args = @('test',$project,'-v:q','-c','Release','-m:1','/nodeReuse:false','--tl:off','--filter',$filter,'--logger','trx','--logger','console;verbosity=minimal','--results-directory',$dir)
                $args += if ($warnings -or $compile) { @('--no-restore') } else { @('--no-build') }
                $exe = if ($conflict -or $syntheticSkip) { $simulator } else { $sdk }
                $pattern = if ($case.name -eq 'failing-stack') { 'Synthetic intentional native test failure' } else { '' }
                $run = Measure-Command $exe $args $Root $(if ($timeout) { 3000 } else { 60000 })
                $actions = 1
                $extraBytes = 0
                $inspection = ''
                $readClock = [Diagnostics.Stopwatch]::StartNew()
                if ($case.name -eq 'timeout') {
                    if (!$run.terminated) { throw 'Baseline timeout did not terminate the slow test' }
                } elseif ($compile) {
                    if ($run.terminated -or $run.exit -ne 1 -or ($run.stdout + $run.stderr) -notmatch 'CompilerError\.cs.*error CS1525') { throw 'Baseline compiler diagnostic missing' }
                } elseif ($case.name -eq 'failing-stack' -and $run.exit -eq 1 -and $run.stdout -match $pattern -and $run.stdout -match 'ExplicitlySelectedFailure') {
                    # The assertion diagnostic supplies the next action directly.
                } else {
                    $actions++
                    $reports = @(Get-ChildItem -LiteralPath $dir -Filter *.trx)
                    if ($reports.Count -ne 1) { throw 'Expected exactly one baseline TRX' }
                    $trx = [xml](Get-Content -LiteralPath $reports[0].FullName -Raw)
                    $counters = $trx.TestRun.ResultSummary.Counters
                    $passed = @($trx.TestRun.Results.UnitTestResult | Where-Object outcome -eq 'Passed').Count
                    $skipped = @($trx.TestRun.Results.UnitTestResult | Where-Object outcome -in @('NotExecuted','Skipped')).Count
                    $summary = "nativeExit=$($run.exit) passed summary=$($counters.passed) rows=$passed notExecuted summary=$($counters.notExecuted) rows=$skipped"
                    $inspection = $summary + "`n"
                    $extraBytes = [Text.Encoding]::UTF8.GetByteCount($inspection)
                    if ($run.exit -ne 0 -or ($conflict -and [int]$counters.notExecuted -eq $skipped) -or
                        (!$conflict -and ([int]$counters.notExecuted -ne $skipped -or [int]$counters.passed -ne $passed)) -or
                        ($syntheticSkip -and ($skipped -ne 1 -or [int]$counters.total -ne 1)) -or
                        (($case.name -eq 'green' -or $warnings) -and ($passed -ne 1 -or [int]$counters.total -ne 1)) -or
                        ($case.name -eq 'failing-stack') -or ($warnings -and ($run.stdout + $run.stderr) -notmatch 'warning CS1030')) {
                        throw "Baseline did not establish expected diagnosis for $($case.name): $summary"
                    }
                }
                $readMs = $readClock.Elapsed.TotalMilliseconds

                Add-Sample @{ scenario=$case.name; variant=$variant; bytes=$run.bytes+$extraBytes; actions=$actions; repeatedTestRuns=0
                    totalMs=$run.elapsedMs+$readMs
                    exit=$run.exit; nativeExit=$run.exit; expectedOutcome=$case.outcome; diagnosticAssertionPassed=$true; externallyTerminated=$run.terminated } $run $inspection $rep $position
            }
        }
    }
} finally {
    $env:PATH = $oldPath
    $env:DOTCHECK_SIM_CASE = $oldCase
    $env:DOTCHECK_SIM_TRX_FIXTURE = $oldFixture
}
@{
    tokenInputsIncluded=[bool]$IncludeTokenInputs
    method='One excluded warm-up per case and variant; measured launches alternate order. Windows x64. Both variants use the same project, filter, build flags and matching prebuilt outputs. Warnings rebuild from restored dependencies. Counter conflict and a consistent skip use the same synthetic native simulator for both variants. The wrapper records a journal. One action is one CLI invocation or one explicit TRX read. Byte counts are exact UTF-8 bytes from both process streams plus emitted baseline inspection. Wall time includes capture and explicit inspection.'
    samples=$samples.ToArray()
}
