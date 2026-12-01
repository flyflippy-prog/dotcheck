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

function Measure-Command([string]$Exe, [string[]]$Arguments, [string]$FirstPattern, [int]$TimeoutMs) {
    $psi = [Diagnostics.ProcessStartInfo]::new($Exe)
    $psi.UseShellExecute = $false
    $psi.WorkingDirectory = $Root
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = $psi.StandardErrorEncoding = [Text.Encoding]::UTF8
    $psi.Environment['DOTNET_CLI_UI_LANGUAGE'] = 'en'
    $psi.Environment['DOTNET_CLI_USE_MSBUILD_SERVER'] = '0'
    $psi.Environment['MSBUILDDISABLENODEREUSE'] = '1'
    foreach ($argument in $Arguments) { $psi.ArgumentList.Add($argument) }
    $process = [Diagnostics.Process]::new()
    $process.StartInfo = $psi
    try {
        $time = [Diagnostics.Stopwatch]::StartNew()
        [void]$process.Start()
        $readers = @($process.StandardOutput, $process.StandardError)
        $pending = @($readers[0].ReadLineAsync(), $readers[1].ReadLineAsync())
        $lines = @([Collections.Generic.List[string]]::new(), [Collections.Generic.List[string]]::new())
        $useful = $null
        $terminated = $false
        $exitAt = $null
        while ($null -eq $exitAt -or $pending[0] -or $pending[1]) {
            if ($null -eq $exitAt -and $process.HasExited) { $exitAt = $time.Elapsed.TotalMilliseconds }
            if ($null -eq $exitAt -and !$terminated -and $time.ElapsedMilliseconds -gt $TimeoutMs) {
                try { $process.Kill($true); $terminated = $true; $useful = $time.Elapsed.TotalMilliseconds }
                catch { if (!$process.HasExited) { throw } }
            }
            if ($time.ElapsedMilliseconds -gt $TimeoutMs + 5000) { throw 'Synthetic process did not drain within deadline' }
            $read = $false
            foreach ($stream in 0..1) {
                if (!$pending[$stream] -or !$pending[$stream].IsCompleted) { continue }
                $read = $true
                $line = $pending[$stream].GetAwaiter().GetResult()
                if ($null -eq $line) { $pending[$stream] = $null; continue }
                $lines[$stream].Add($line)
                if ($null -eq $useful -and $FirstPattern -and $line -match $FirstPattern) { $useful = $time.Elapsed.TotalMilliseconds }
                $pending[$stream] = $readers[$stream].ReadLineAsync()
            }
            if (!$read) { Start-Sleep -Milliseconds 2 }
        }
        # Preserve the measured LF-normalized representation, including one LF per read line.
        $normalized = @(foreach ($stream in 0..1) {
            if ($lines[$stream].Count -gt 0) { ($lines[$stream] -join "`n") + "`n" } else { '' }
        })
        $stdoutBytes = [Text.Encoding]::UTF8.GetByteCount($normalized[0])
        $stderrBytes = [Text.Encoding]::UTF8.GetByteCount($normalized[1])
        return @{ exit=$process.ExitCode; terminated=$terminated; elapsedMs=$time.Elapsed.TotalMilliseconds; processMs=$exitAt
            firstUsefulMs=$useful; bytes=($stdoutBytes + $stderrBytes); stdoutBytes=$stdoutBytes; stderrBytes=$stderrBytes
            stdout=$normalized[0]; stderr=$normalized[1] }
    } finally {
        if (!$process.HasExited) { $process.Kill($true); [void]$process.WaitForExit(5000) }
        $process.Dispose()
    }
}

$setup = Measure-Command $sdk @('build', $project, '-c', 'Release', '-v:q', '-m:1', '/nodeReuse:false') '' 60000
if ($setup.exit) { throw 'Synthetic benchmark project did not build' }
$cases = @(
    @{ name='green'; filter='BclArithmetic'; outcome='passed'; exit=0 },
    @{ name='failing-stack'; filter='ExplicitlySelectedFailure'; outcome='tests_failed'; exit=1 },
    @{ name='warnings'; filter='BclArithmetic'; outcome='diagnostics_exceeded'; exit=1 },
    @{ name='skipped'; filter='GateSkip'; outcome='skipped_disallowed'; exit=1 },
    @{ name='counter-conflict'; filter='BclArithmetic'; outcome='report_invalid'; exit=2 },
    @{ name='timeout'; filter='GateTimeout'; outcome='timeout'; exit=124 }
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
        $conflict = $case.name -eq 'counter-conflict'
        $syntheticSkip = $case.name -eq 'skipped'
        $warnings = $case.name -eq 'warnings'
        $timeout = $case.name -eq 'timeout'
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
                    $args += if ($warnings) { @('-NoRestore','-MaxWarningDiagnostics','0') } else { @('-NoBuild') }
                    if ($timeout) { $args += @('-TimeoutSeconds','3') }
                    $run = Measure-Command $Tool $args '"outcome":' 60000
                    $value = $run.stdout | ConvertFrom-Json
                    if ($run.exit -ne $case.exit -or $value.outcome -ne $case.outcome) {
                        throw "Wrapper diagnosis for $($case.name) was $($value.outcome), exit=$($run.exit)"
                    }
                    if ($value.processTreeCompleted -ne $true -or $value.journalRecorded -ne $true) { throw "Wrapper evidence or process cleanup unconfirmed for $($case.name)" }
                    $childMs = if ($null -ne $value.nativeSeconds) { 1000*$value.nativeSeconds }
                    $outsideMs = if ($null -ne $childMs) { [math]::Max(0, $run.elapsedMs - $childMs) }
                    Add-Sample @{ scenario=$case.name; variant=$variant; bytes=$run.bytes; actions=1; repeatedTestRuns=0
                        firstUsefulMs=$run.firstUsefulMs; totalMs=$run.elapsedMs; childIntervalMs=$childMs
                        outsideChildIntervalMs=$outsideMs; exit=$run.exit; nativeExit=$value.nativeExit; outcome=$value.outcome
                        expectedOutcome=$case.outcome; warningDiagnostics=$value.warningDiagnostics; processTreeCompleted=$value.processTreeCompleted; journalRecorded=$value.journalRecorded } $run '' $rep $position
                    continue
                }

                $args = @('test',$project,'-v:q','-c','Release','-m:1','/nodeReuse:false','--tl:off','--filter',$filter,'--logger','trx','--logger','console;verbosity=minimal','--results-directory',$dir)
                $args += if ($warnings) { @('--no-restore') } else { @('--no-build') }
                $exe = if ($conflict -or $syntheticSkip) { $simulator } else { $sdk }
                $pattern = if ($case.name -eq 'failing-stack') { 'Synthetic intentional native test failure' } else { '' }
                $run = Measure-Command $exe $args $pattern $(if ($timeout) { 3000 } else { 60000 })
                $actions = 1
                $extraBytes = 0
                $inspection = ''
                $readClock = [Diagnostics.Stopwatch]::StartNew()
                if ($case.name -eq 'timeout') {
                    if (!$run.terminated) { throw 'Baseline timeout did not terminate the slow test' }
                } elseif ($case.name -eq 'failing-stack' -and $run.exit -eq 1 -and $null -ne $run.firstUsefulMs) {
                    # The assertion diagnostic supplies the next action directly.
                } elseif ($warnings -and $run.exit -eq 0 -and ($run.stdout + $run.stderr) -match 'warning CS1030' -and
                    (Test-Path -LiteralPath $dir)) {
                    # One known compiler diagnostic is sufficient for a threshold of zero.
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
                        ($case.name -eq 'skipped' -and $skipped -ne 1) -or ($case.name -eq 'green' -and $passed -ne 1) -or
                        ($case.name -eq 'failing-stack') -or $warnings) {
                        throw "Baseline did not establish expected diagnosis for $($case.name): $summary"
                    }
                }
                $readMs = $readClock.Elapsed.TotalMilliseconds
                $first = if ($null -ne $run.firstUsefulMs) { $run.firstUsefulMs } else { $run.elapsedMs + $readMs }
                Add-Sample @{ scenario=$case.name; variant=$variant; bytes=$run.bytes+$extraBytes; actions=$actions; repeatedTestRuns=0
                    firstUsefulMs=$first; totalMs=$run.elapsedMs+$readMs; childIntervalMs=$run.processMs
                    outsideChildIntervalMs=[math]::Max(0, $run.elapsedMs+$readMs-$run.processMs); exit=$run.exit; nativeExit=$run.exit; expectedOutcome=$case.outcome; diagnosticAssertionPassed=$true; externallyTerminated=$run.terminated } $run $inspection $rep $position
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
    method='One excluded warm-up per case and variant; measured launches alternate order. Windows x64. Both variants use the same project, filter, build flags and matching prebuilt outputs. Warnings rebuild from restored dependencies. Counter conflict and a consistent skip use the same synthetic native simulator for both variants. The wrapper records a journal. One action is one CLI invocation or one explicit TRX read. UTF-8 byte counts normalize line endings to LF and cover both streams plus any baseline TRX summary. Time is sampled from the first sufficient assertion or JSON line, timeout enforcement, or after exit and any TRX read. The wrapper child interval includes owned process startup. Report parsing and journaling are outside it. The direct child interval is measured from process launch to exit detection.'
    samples=$samples.ToArray()
}
