#requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ReferenceTool,
    [Parameter(Mandatory)][string]$CandidateTool,
    [ValidateRange(3, 31)][int]$Repetitions = 7,
    [switch]$AgentScenarios,
    [switch]$ReaderScenarios,
    [string]$OutputFile = (Join-Path $PSScriptRoot '../evidence/code-review-benchmarks.json')
)
$ErrorActionPreference = 'Stop'
$ReferenceTool = (Resolve-Path -LiteralPath $ReferenceTool).Path
$CandidateTool = (Resolve-Path -LiteralPath $CandidateTool).Path
if (Test-Path -LiteralPath $OutputFile) { throw 'Choose a new output file; measurements are preserved' }
$root = Join-Path ([IO.Path]::GetTempPath()) ('dotcheck-review-benchmark-' + [guid]::NewGuid().ToString('N'))
[void](New-Item -ItemType Directory $root)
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

function Sample([string]$Tool, [string[]]$Arguments, [int]$ExpectedExit = 0, [switch]$ReturnText) {
    $process = [Diagnostics.Process]::new()
    $process.StartInfo = [Diagnostics.ProcessStartInfo]::new($Tool)
    $process.StartInfo.UseShellExecute = $false
    $process.StartInfo.RedirectStandardOutput = $true
    $process.StartInfo.RedirectStandardError = $true
    $process.StartInfo.WorkingDirectory = $root
    foreach ($argument in $Arguments) { $process.StartInfo.ArgumentList.Add($argument) }
    try {
        $timer = [Diagnostics.Stopwatch]::StartNew()
        [void]$process.Start()
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        $peak = 0L
        while (-not $process.WaitForExit(2)) {
            try { $process.Refresh(); $peak = [math]::Max($peak, $process.PeakWorkingSet64) } catch { }
            if ($timer.ElapsedMilliseconds -gt 15000) { $process.Kill($true); throw 'Benchmark timeout' }
        }
        $timer.Stop()
        $text = $stdout.GetAwaiter().GetResult()
        $null = $stderr.GetAwaiter().GetResult()
        if ($process.ExitCode -ne $ExpectedExit) { throw "Expected exit $ExpectedExit, received $($process.ExitCode)" }
        $null = $text | ConvertFrom-Json
        if ($ReturnText) { return $text }
        return @{ milliseconds=$timer.Elapsed.TotalMilliseconds; peakRootBytes=$(if ($peak -gt 0) { $peak }) }
    } finally { $process.Dispose() }
}

$results = [Collections.Generic.List[object]]::new()
$workloads = @(
    @{ name='startup'; arguments=@('-Help','-Json') },
    @{ name='reader10000'; arguments=@('-Path',$large,'-Json') },
    @{ name='journal1000'; arguments=@('-LastRun','-JournalPath',$journal,'-Json') }
)
if ($ReaderScenarios) {
    $flat = Join-Path $root 'flat.trx'
    $expanded = Join-Path $root 'expanded.trx'
    $mixed = Join-Path $root 'mixed.trx'
    foreach ($path in @($flat, $expanded, $mixed)) {
        $count = if ($path -eq $mixed) { 10000 } else { 100000 }
        $writer = [IO.StreamWriter]::new($path)
        try {
            $writer.WriteLine('<TestRun><Results>')
            for ($i = 1; $i -le $count; $i++) {
                $group = if ($i % 100 -eq 0) { 'SelectedGroup' } else { 'Synthetic' }
                $duration = [TimeSpan]::FromMilliseconds(($i % 10000) + 1).ToString('c', [Globalization.CultureInfo]::InvariantCulture)
                $writer.Write("<UnitTestResult testName='$group.Test$i' duration='$duration' ")
                if ($path -eq $expanded) {
                    $writer.WriteLine("outcome='Passed'><Output><StdOut>Synthetic output</StdOut></Output></UnitTestResult>")
                } elseif ($path -eq $mixed -and $i % 20 -eq 1) {
                    $writer.WriteLine("outcome='Failed'><Output><ErrorInfo><Message>Ошибка 世界&#10;password=synthetic-secret</Message><StackTrace>First&#10;&#10;Second&#10;Third</StackTrace></ErrorInfo></Output></UnitTestResult>")
                } elseif ($path -eq $mixed -and $i % 20 -eq 2) {
                    $writer.WriteLine("outcome='NotExecuted'/>")
                } else {
                    $writer.WriteLine("outcome='Passed'/>")
                }
            }
            if ($path -eq $mixed) {
                $writer.Write("</Results><ResultSummary outcome='Failed'><Counters total='10000' passed='9000' failed='500' notExecuted='500'/>")
            } else {
                $writer.Write("</Results><ResultSummary outcome='Completed'><Counters total='$count' passed='$count' failed='0' notExecuted='0'/>")
            }
            $writer.WriteLine('</ResultSummary></TestRun>')
        } finally { $writer.Dispose() }
    }
    $workloads += @(
        @{ name='reader100000'; arguments=@('-Path',$flat,'-Json') },
        @{ name='readerExpanded100000'; arguments=@('-Path',$expanded,'-Json') },
        @{ name='readerMixed10000'; expectedExit=1; arguments=@('-Path',$mixed,'-Json') },
        @{ name='readerSlow100000'; arguments=@('-Path',$flat,'-Mode','Slow','-Top','20','-Json') },
        @{ name='readerSlowFiltered100000'; arguments=@('-Path',$flat,'-Mode','Slow','-Test','SelectedGroup','-Top','20','-Json') },
        @{ name='readerDetail10000'; expectedExit=1; arguments=@('-Path',$mixed,'-Mode','Detail','-Test','Synthetic','-Top','100','-StackLines','3','-Json') }
    )
}
foreach ($workload in $workloads) {
    $samples = @{ reference=[Collections.Generic.List[object]]::new(); candidate=[Collections.Generic.List[object]]::new() }
    $expectedExit = [int]$workload.expectedExit
    $referenceText = Sample $ReferenceTool $workload.arguments $expectedExit -ReturnText
    $candidateText = Sample $CandidateTool $workload.arguments $expectedExit -ReturnText
    if ($ReaderScenarios -and $workload.name.StartsWith('reader')) {
        if (![string]::Equals($referenceText, $candidateText, [StringComparison]::Ordinal) -or $candidateText.Contains('synthetic-secret')) {
            throw "Reader output mismatch or leaked diagnostic in $($workload.name)"
        }
    }
    foreach ($i in 1..$Repetitions) {
        # Alternate order to reduce systematic ordering bias.
        $order = if ($i % 2) { @('reference','candidate') } else { @('candidate','reference') }
        foreach ($variant in $order) {
            $tool = if ($variant -eq 'reference') { $ReferenceTool } else { $CandidateTool }
            $samples[$variant].Add((Sample $tool $workload.arguments $expectedExit))
        }
    }
    foreach ($variant in @('reference','candidate')) {
        $times = @($samples[$variant].milliseconds | Sort-Object)
        $memory = @($samples[$variant].peakRootBytes | Where-Object { $null -ne $_ } | Sort-Object)
        $medianMemory = if ($memory.Count -gt 0) { $memory[[int][math]::Floor($memory.Count/2)] }
        $results.Add(@{ workload=$workload.name; variant=$variant; samples=$samples[$variant].ToArray(); medianMs=$times[[int][math]::Floor($Repetitions/2)]; p95Ms=$times[[int][math]::Ceiling(.95*$Repetitions)-1]; medianPeakRootBytes=$medianMemory; livePeakSamples=$memory.Count })
    }
}
$payload = @{
    utc=[datetime]::UtcNow.ToString('o'); repetitions=$Repetitions; fixtureRoot=$root
    method='One warm-up per variant/workload, alternating measured launches and warm OS caches. Root PeakWorkingSet64 is sampled while alive about every 2 ms. Fast launches can have a timing result and a missing memory sample.'
    reference=@{ sha256=(Get-FileHash $ReferenceTool).Hash; bytes=(Get-Item $ReferenceTool).Length }
    candidate=@{ sha256=(Get-FileHash $CandidateTool).Hash; bytes=(Get-Item $CandidateTool).Length }
    largeTrxBytes=(Get-Item $large).Length; journalBytes=(Get-Item $journal).Length; results=$results.ToArray()
}
if ($AgentScenarios) {
    $payload.agent = & (Join-Path $PSScriptRoot 'agent-benchmark.ps1') -Tool $CandidateTool -Root $root -Repetitions $Repetitions
}
if ($ReaderScenarios) {
    $payload.readerBytes = @{ flat=(Get-Item $flat).Length; expanded=(Get-Item $expanded).Length; mixed=(Get-Item $mixed).Length }
    $payload.firstVariant = 'reference'
}
$outputPath = [IO.Path]::GetFullPath($OutputFile)
[void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($outputPath))
$stream = [IO.FileStream]::new($outputPath, [IO.FileMode]::CreateNew)
try {
    $bytes = [Text.Encoding]::UTF8.GetBytes(($payload | ConvertTo-Json -Depth 10))
    $stream.Write($bytes)
} finally { $stream.Dispose() }
"PASS benchmark results=$OutputFile fixtures=$root"
