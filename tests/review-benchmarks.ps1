#requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ReferenceTool,
    [Parameter(Mandatory)][string]$CandidateTool,
    [ValidateRange(3, 31)][int]$Repetitions = 7,
    [switch]$AgentScenarios,
    [switch]$IncludeTokenInputs,
    [switch]$SavedScenarios,
    [string]$FixtureRoot,
    [string]$OutputFile = (Join-Path $PSScriptRoot '../evidence/code-review-benchmarks.json')
)
$ErrorActionPreference = 'Stop'
if ($Repetitions % 2 -eq 0) { throw 'Use an odd repetition count for the median' }
if ($IncludeTokenInputs -and !$AgentScenarios) { throw 'Token inputs require -AgentScenarios' }
if ($SavedScenarios -and !$AgentScenarios) { throw 'Saved scenarios require -AgentScenarios' }
$ReferenceTool = (Resolve-Path -LiteralPath $ReferenceTool).Path
$CandidateTool = (Resolve-Path -LiteralPath $CandidateTool).Path
if (Test-Path -LiteralPath $OutputFile) { throw 'Choose a new output file; measurements are preserved' }
$root = if ($FixtureRoot) { [IO.Path]::GetFullPath($FixtureRoot) } else { Join-Path ([IO.Path]::GetTempPath()) ('dotcheck-review-benchmark-' + [guid]::NewGuid().ToString('N')) }
if (Test-Path -LiteralPath $root) { throw 'Fixture directory must be new' }
[void][IO.Directory]::CreateDirectory($root)
$large = Join-Path $root 'large.trx'
$builder = [Text.StringBuilder]::new('<TestRun><Results>')
foreach ($i in 1..10000) {
    [void]$builder.Append("<UnitTestResult testName='Synthetic.Test$i' outcome='Passed' duration='00:00:00.001'/>")
}
[void]$builder.Append("</Results><ResultSummary outcome='Completed'><Counters total='10000' passed='10000' failed='0' notExecuted='0'/></ResultSummary></TestRun>")
[IO.File]::WriteAllText($large, $builder.ToString())
$journal = Join-Path $root 'journal.jsonl'
[void]$builder.Clear()
foreach ($i in 1..1000) {
    $id = [guid]::NewGuid().ToString('D')
    [void]$builder.AppendLine((@{ event='started'; runId=$id; startedUtc='2026-10-20T00:00:00Z'; verb='build' } | ConvertTo-Json -Compress))
    [void]$builder.AppendLine((@{ event='finished'; runId=$id; startedUtc='2026-10-20T00:00:00Z'; result=@{ exit=0; status='pass'; outcome='passed' } } | ConvertTo-Json -Depth 4 -Compress))
}
[IO.File]::WriteAllText($journal, $builder.ToString())

. (Join-Path $PSScriptRoot 'benchmark-process.ps1')

function Sample([string]$Tool, [hashtable]$Workload, [int]$Repetition, [int]$Position) {
    $run = Measure-Command $Tool $Workload.arguments $root 15000 -SampleMemory
    if ($run.exit -ne 0 -or $run.terminated) { throw "Workload $($Workload.name) failed (exit=$($run.exit))" }
    $value = $run.stdout | ConvertFrom-Json
    if ($Workload.name -eq 'startup' -and !$value.help) { throw 'Help output missing' }
    if ($Workload.name -eq 'reader10000' -and ($value.total -ne 10000 -or $value.passed -ne 10000)) { throw 'Incorrect reader counts' }
    if ($Workload.name -eq 'journal1000' -and ($value.outcome -ne 'passed' -or $value.exit -ne 0)) { throw 'Incorrect journal result' }
    $sample = @{ milliseconds=$run.elapsedMs; peakRootBytes=$run.peakRootBytes; repetition=$Repetition; orderPosition=$Position
        stdoutBytes=$run.stdoutBytes; stderrBytes=$run.stderrBytes }
    if ($IncludeTokenInputs -and $Repetition -gt 0) {
        $sample.tokenInputs = @{ stdout=$run.stdout; stderr=$run.stderr; inspection='' }
    }
    return $sample
}
$results = [Collections.Generic.List[object]]::new()
foreach ($workload in @(
    @{ name='startup'; arguments=@('-Help','-Json') },
    @{ name='reader10000'; arguments=@('-Path',$large,'-Json') },
    @{ name='journal1000'; arguments=@('-LastRun','-JournalPath',$journal,'-Json') }
)) {
    Write-Host "Version comparison: $($workload.name)"
    $samples = @{ reference=[Collections.Generic.List[object]]::new(); candidate=[Collections.Generic.List[object]]::new() }
    $null = Sample $ReferenceTool $workload 0 1
    $null = Sample $CandidateTool $workload 0 2
    foreach ($i in 1..$Repetitions) {
        # Alternate order to reduce systematic ordering bias.
        $order = if ($i % 2) { @('reference','candidate') } else { @('candidate','reference') }
        $position = 0
        foreach ($variant in $order) {
            $position++
            $tool = if ($variant -eq 'reference') { $ReferenceTool } else { $CandidateTool }
            $samples[$variant].Add((Sample $tool $workload $i $position))
        }
    }
    foreach ($variant in @('reference','candidate')) {
        $times = @($samples[$variant].milliseconds | Sort-Object)
        $memory = @($samples[$variant].peakRootBytes | Where-Object { $null -ne $_ } | Sort-Object)
        $medianMemory = if ($memory.Count -gt 0) { ($memory[[int][math]::Floor(($memory.Count-1)/2)] + $memory[[int][math]::Floor($memory.Count/2)])/2 }
        $results.Add(@{ workload=$workload.name; variant=$variant; samples=$samples[$variant].ToArray(); medianMs=$times[[int][math]::Floor($Repetitions/2)]; p95Ms=$times[[int][math]::Ceiling(.95*$Repetitions)-1]; medianPeakRootBytes=$medianMemory; livePeakSamples=$memory.Count })
    }
}
$payload = @{
    utc=[datetime]::UtcNow.ToString('o'); repetitions=$Repetitions; fixtureRoot=$root
    method='One warm-up per variant/workload, alternating measured launches and warm OS caches. Root PeakWorkingSet64 is sampled while alive about every 2 ms. Fast launches can have a timing result and a missing memory sample.'
    reference=@{ sha256=(Get-FileHash -LiteralPath $ReferenceTool).Hash; bytes=(Get-Item -LiteralPath $ReferenceTool).Length }
    candidate=@{ sha256=(Get-FileHash -LiteralPath $CandidateTool).Hash; bytes=(Get-Item -LiteralPath $CandidateTool).Length }
    largeTrxBytes=(Get-Item -LiteralPath $large).Length; journalBytes=(Get-Item -LiteralPath $journal).Length; results=$results.ToArray()
}
if ($AgentScenarios) {
    $payload.agent = & (Join-Path $PSScriptRoot 'agent-benchmark.ps1') -Tool $CandidateTool -Root $root -Repetitions $Repetitions -IncludeTokenInputs:$IncludeTokenInputs
}
if ($SavedScenarios) {
    $payload.saved = @(& (Join-Path $PSScriptRoot 'benchmark-saved.ps1') -Reference $ReferenceTool -Candidate $CandidateTool -Root $root -Repetitions $Repetitions -IncludeTokenInputs:$IncludeTokenInputs)
}
$outputPath = [IO.Path]::GetFullPath($OutputFile)
[void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($outputPath))
$stream = [IO.FileStream]::new($outputPath, [IO.FileMode]::CreateNew)
try {
    $bytes = [Text.Encoding]::UTF8.GetBytes(($payload | ConvertTo-Json -Depth 10))
    $stream.Write($bytes)
} finally { $stream.Dispose() }
"PASS benchmark results=$OutputFile fixtures=$root"
