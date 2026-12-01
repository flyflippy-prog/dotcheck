#requires -Version 7.0
param([string]$Reference, [string]$Candidate, [string]$Root, [int]$Repetitions, [switch]$IncludeTokenInputs)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'benchmark-process.ps1')

$failures = Join-Path $Root 'saved-failures.trx'
$xml = [Text.StringBuilder]::new('<TestRun><Results>')
foreach ($i in 1..10000) {
    $name = 'Synthetic.Pass'
    $outcome = 'Passed'
    $output = ''
    if ($i -le 100) {
        $name = "Synthetic.Failure$i"
        $outcome = 'Failed'
        $stack = (1..80 | ForEach-Object { "at Synthetic.Frame$_()" }) -join '&#10;'
        $message = "Synthetic assertion $i " + ('synthetic context ' * 35)
        $output = "<Output><ErrorInfo><Message>$message</Message><StackTrace>$stack</StackTrace></ErrorInfo></Output>"
    }
    [void]$xml.Append("<UnitTestResult testName='$name' outcome='$outcome'>$output</UnitTestResult>")
}
[void]$xml.Append("</Results><ResultSummary outcome='Failed'><Counters total='10000' passed='9900' failed='100' notExecuted='0'/></ResultSummary></TestRun>")
[IO.File]::WriteAllText($failures, $xml.ToString())

$journal = Join-Path $Root 'failing-stack-0-wrapper.jsonl'
$entry = Get-Content -LiteralPath $journal | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object event -eq finished
$saved = @($entry.result.reports)
if ($saved.Count -ne 1) { throw 'Expected one saved failure from setup' }
$fixture = Join-Path $PSScriptRoot 'fixtures'
$corrupt = Join-Path $Root 'corrupt.trx'
[IO.File]::WriteAllText($corrupt, '<TestRun>')
$empty = Join-Path $Root 'empty-file.trx'
[IO.File]::WriteAllText($empty, '')
$tracked = foreach ($path in @($journal, $saved[0], $failures)) { Get-FileHash -LiteralPath $path }
$cases = @(
    @{ name='saved-reread'; args=@('-Path',$failures,'-Json'); exit=1 },
    @{ name='journal-replay'; args=@('-LastRun','-JournalPath',$journal,'-Mode','Detail','-Test','ExplicitlySelectedFailure','-StackLines','20','-Json'); exit=1 },
    @{ name='saved-investigation'; args=@('-Path',$failures,'-Mode','Failed','-Top','3','-Json'); exit=1 },
    @{ name='missing-trx'; args=@('-Path',(Join-Path $Root 'missing.trx'),'-Json'); exit=2; error='path_unavailable' },
    @{ name='empty-trx'; args=@('-Path',(Join-Path $fixture 'empty.trx'),'-Json'); exit=2; error='no_tests' },
    @{ name='empty-file'; args=@('-Path',$empty,'-Json'); exit=2; error='unreadable_or_invalid_xml' },
    @{ name='corrupt-trx'; args=@('-Path',$corrupt,'-Json'); exit=2; error='unreadable_or_invalid_xml' },
    @{ name='stale-trx'; args=@('-Path',(Join-Path $fixture 'passed.trx'),'-NotBefore','2099-01-01T00:00:00Z','-Json'); exit=2; error='no_fresh_reports' },
    @{ name='contradictory-trx'; args=@('-Path',(Join-Path $fixture 'mismatch.trx'),'-Json'); exit=2; error='counter_result_mismatch' }
)
foreach ($cap in 1024,4096,16384) {
    $cases += @{ name="budget-$cap"; cap=$cap; args=@('-Path',$failures,'-Mode','Detail','-Test','Synthetic.Failure','-Top','100','-StackLines','20','-MaxChars','4096','-Json'); exit=1 }
}

foreach ($case in $cases) {
    Write-Host "Saved diagnostic comparison: $($case.name)"
    foreach ($rep in 0..$Repetitions) {
        $order = if ($rep % 2) { @('baseline','wrapper') } else { @('wrapper','baseline') }
        $position = 0
        foreach ($variant in $order) {
            $position++
            $tool = if ($variant -eq 'wrapper' -or $case.cap) { $Candidate } else { $Reference }
            $arguments = $case.args
            if ($case.cap -and $variant -eq 'wrapper') { $arguments += @('-MaxOutputBytes',[string]$case.cap) }
            $clock = [Diagnostics.Stopwatch]::StartNew()
            $run = Measure-Command $tool $arguments $Root 15000
            $value = $run.stdout | ConvertFrom-Json
            if ($run.exit -ne $case.exit -or $run.terminated) { throw "Unexpected exit in $($case.name) / $variant" }
            $samples = @($run)
            $hidden = 0
            switch ($case.name) {
                'saved-reread' {
                    if ($value.total -ne 10000 -or $value.failed -ne 100 -or $value.passed -ne 9900) { throw 'Wrong saved counts' }
                }
                'journal-replay' {
                    $item = $value.inspection.items[0]
                    if ($value.outcome -ne 'tests_failed' -or $value.reportVerification -ne 'failed' -or
                        ($variant -eq 'wrapper' -and $value.reportIdentityVerification -ne 'matched') -or
                        $item.test -ne 'ExplicitlySelectedFailure' -or $item.message -notmatch 'Synthetic intentional native test failure' -or
                        $item.stack -notmatch 'at Smoke\.ExplicitlySelectedFailure') { throw 'Journal replay diagnostic incomplete' }
                }
                'saved-investigation' {
                    if ($value.matched -ne 100 -or $value.items[0].test -ne 'Synthetic.Failure1') { throw 'Wrong initial failure list' }
                    $detail = Measure-Command $tool @('-Path',$failures,'-Mode','Detail','-Test','Synthetic.Failure1','-Top','1','-StackLines','20','-MaxChars','4096','-Json') $Root 15000
                    $item = ($detail.stdout | ConvertFrom-Json).items[0]
                    if ($detail.terminated -or $detail.exit -ne 1 -or $item.test -ne 'Synthetic.Failure1' -or
                        $item.message -notmatch 'Synthetic assertion 1 ' -or $item.stack -notmatch 'Synthetic.Frame20\(' -or
                        $item.stack -match 'Synthetic.Frame21\(') { throw 'Saved follow-up diagnostic incomplete' }
                    $samples += $detail
                }
                default {
                    if ($case.error -and ($value.status -ne 'invalid' -or @($value.errors.error) -notcontains $case.error)) {
                        throw "Wrong report diagnosis in $($case.name) / $variant"
                    }
                    if ($case.cap) {
                        if ($value.status -ne 'fail') { throw 'Output budget changed the verdict' }
                        if ($variant -eq 'wrapper') {
                            if ($run.stdoutBytes -gt $case.cap -or !$value.outputTruncated -or $value.hiddenRecords -lt 100) {
                                throw 'Output budget did not account for omitted diagnostics'
                            }
                            $hidden = $value.hiddenRecords
                        } elseif ($value.items.Count -ne 100 -or $run.stdoutBytes -le $case.cap) {
                            throw 'Uncapped response did not exercise the budget'
                        }
                    }
                }
            }
            if ($rep -eq 0) { continue }
            $row = @{
                scenario=$case.name; variant=$variant; repetition=$rep; orderPosition=$position
                exit=$run.exit; diagnosticAssertionPassed=$true; hiddenRecords=$hidden
                repeatedTestRuns=0; actions=$samples.Count; inspectionBytes=0
                stdoutBytes=[long]($samples.stdoutBytes | Measure-Object -Sum).Sum
                stderrBytes=[long]($samples.stderrBytes | Measure-Object -Sum).Sum
                totalMs=$clock.Elapsed.TotalMilliseconds
                stepStdoutBytes=@($samples.stdoutBytes); stepStderrBytes=@($samples.stderrBytes); stepMs=@($samples.elapsedMs)
            }
            $row.bytes = $row.stdoutBytes + $row.stderrBytes
            if ($IncludeTokenInputs) {
                $row.tokenInputs = @{ stdout=$samples[0].stdout; stderr=$samples[0].stderr; inspection='' }
                $row.followupTokenInputs = @(foreach ($step in ($samples | Select-Object -Skip 1)) {
                    @{ stdout=$step.stdout; stderr=$step.stderr }
                })
            }
            $row
        }
    }
}
foreach ($file in $tracked) {
    if ((Get-FileHash -LiteralPath $file.Path).Hash -ne $file.Hash) { throw 'Saved evidence changed during inspection' }
}
