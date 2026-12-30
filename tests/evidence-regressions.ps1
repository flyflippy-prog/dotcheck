#requires -Version 7.0
# Report selection, run-set verification, containment and bounded trust fields, driven by the process simulator.
param([string]$Tool = (Join-Path $PSScriptRoot '../src/dotcheck/bin/Release/net11.0/dotcheck.exe'))
$ErrorActionPreference = 'Stop'
$Tool = [IO.Path]::GetFullPath($Tool)
$root = Join-Path ([IO.Path]::GetTempPath()) ('dotcheck-evidence-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($root)
$simulator = Join-Path $PSScriptRoot 'Simulator/bin/Release/net11.0'
$project = Join-Path $PSScriptRoot 'Simulator/Simulator.csproj'
$saved = @{}
foreach ($name in 'PATH', 'TMP', 'TEMP', 'TMPDIR', 'DOTCHECK_SIM_CASE', 'DOTCHECK_SIM_SCRIPT', 'DOTCHECK_SIM_LAUNCH_FILE') { $saved[$name] = [Environment]::GetEnvironmentVariable($name) }
$checks = 0
$failures = [Collections.Generic.List[string]]::new()
$temporary = [Collections.Generic.List[string]]::new()

function Assert([bool]$Pass, [string]$Name) {
    $script:checks++
    if (!$Pass) { $script:failures.Add($Name) }
}

function Invoke-Trace([object[]]$Lines, [string]$Runner = 'VSTest', [string[]]$Extra = @(), [string]$Directory) {
    if (!$Directory) { $Directory = Join-Path $root ([guid]::NewGuid().ToString('N')) }
    $trace = Join-Path $root 'trace.txt'
    Set-Content -LiteralPath $trace -Value @($Lines | ForEach-Object { $_ })
    $env:DOTCHECK_SIM_CASE = 'script'
    $env:DOTCHECK_SIM_SCRIPT = $trace
    $text = & $Tool -Run -Project $project -Runner $Runner -ResultsDirectory $Directory -Json @Extra
    $exit = $LASTEXITCODE
    $value = $text | ConvertFrom-Json
    $value | Add-Member -NotePropertyName processExit -NotePropertyValue $exit
    $value | Add-Member -NotePropertyName directory -NotePropertyValue $Directory
    $value
}

function Expect($Value, [int]$Exit, [string]$Code, [string]$Name) {
    $matches = $Value.processExit -eq $Exit -and $Value.exit -eq $Exit
    if ($Code) { $matches = $matches -and $Value.reportErrors -contains $Code }
    elseif ($Exit -eq 0) { $matches = $matches -and $Value.status -eq 'pass' -and !$Value.reportErrors }
    Assert $matches "$Name (exit=$($Value.processExit) outcome=$($Value.outcome) errors=$($Value.reportErrors -join ','))"
}

$a = '{cwd}/m/A/A.dll'
$b = '{cwd}/m/B/B.dll'
function Vs([string]$Module, [string]$Report) {
    "Test run for $Module (.NETCoreApp,Version=v11.0)"
    "Results File: {dir}/$Report"
}
function Running([string]$Module) { "Running tests from $Module (net11.0|x64)" }
function Artifacts([string[]]$Reports, [string]$Kind = 'In') {
    # SDK headers are 'In process' and 'Out of process'.
    if ($Kind -eq 'Out') { $Kind = 'Out of' }
    "  $Kind process file artifacts produced:"
    foreach ($report in $Reports) { "    - {dir}/$report" }
}
function Summary($Total, [string[]]$Modules = @()) {
    ''
    'Test run summary: Passed!'
    $Modules
    ''
    if ($null -ne $Total) { "  total: $Total" }
    '  failed: 0'
    "  succeeded: $(if ($null -ne $Total) { $Total } else { 1 })"
    '  skipped: 0'
    '  duration: 1ms'
}

try {
    $env:PATH = $simulator + [IO.Path]::PathSeparator + $saved.PATH

    # T01: a fresh report that was not announced is not evidence.
    foreach ($runner in 'VSTest', 'MTP') {
        $lines = if ($runner -eq 'MTP') { @("@trx foreign.trx|$a") } else { @("@trx foreign.trx|$a", "Test run for $a (.NETCoreApp,Version=v11.0)") }
        Expect (Invoke-Trace $lines $runner) 2 'missing_trx' "T01 $runner foreign only"
        $own = if ($runner -eq 'MTP') { @((Running $a), (Artifacts 'own.trx'), (Summary 1)) } else { @(Vs $a 'own.trx') }
        $value = Invoke-Trace (@("@trx foreign.trx|$b", "@trx own.trx|$a") + $own) $runner
        Expect $value 0 '' "T01 $runner announced only"
        Assert ($value.total -eq 1 -and @($value.reports).Count -eq 1 -and $value.reports[0] -like '*own.trx') "T01 $runner selection"
    }

    # T02: VSTest announcements without a confirming module never pass.
    Expect (Invoke-Trace @("@trx x.trx|$a", 'Results File: {dir}/x.trx')) 2 'report_set_unverified' 'T02 path without module'
    Expect (Invoke-Trace @("Test run for $a (.NETCoreApp,Version=v11.0)")) 2 'missing_trx' 'T02 module without report'
    Expect (Invoke-Trace @("@trx x.trx|$a", "Test run for $a (.NETCoreApp,Version=v11.0)", ('Results File: {dir}/' + ('x' * 9000) + '.trx'))) 2 'report_set_unverified' 'T02 clipped report line'

    # T03: only the last bound MTP block counts.
    $value = Invoke-Trace (@("@trx early.trx|$b", "@trx own.trx|$a", (Running $a), (Artifacts 'early.trx'), (Summary 99), (Artifacts 'own.trx'), (Summary 1))) MTP
    Expect $value 0 '' 'T03 two blocks'
    Assert ($value.total -eq 1 -and $value.reports[0] -like '*own.trx') 'T03 last block selected'
    Expect (Invoke-Trace (@("@trx one.trx|$a", "@trx two.trx|$b", (Running $a), (Running $b), (Artifacts 'one.trx'), '', (Artifacts 'two.trx' 'Out'), (Summary 2))) MTP) 0 '' 'T03 adjacent sections'
    Expect (Invoke-Trace (@("@trx merged/merged.trx|$a,$b", (Running $a), (Running $b), (Artifacts 'merged/merged.trx' 'Out'), (Summary 2))) MTP) 0 '' 'T03 merged report'
    Expect (Invoke-Trace (@("@trx own.trx|$a", (Running $a), (Artifacts 'own.trx'), 'unrelated text', (Summary 1))) MTP) 2 'missing_trx' 'T03 unrelated text ends a block'
    Expect (Invoke-Trace (@("@trx own.trx|$a", "(try 2) $(Running $a)", (Artifacts 'own.trx'), (Summary 1))) MTP) 0 '' 'T03 attempt prefix'

    # T04: an unfinished or incomplete final block never falls back to an earlier success.
    $first = @("@trx own.trx|$a", (Running $a), (Artifacts 'own.trx'), (Summary 1))
    $retry = "(try 2) Running tests from $b"
    Expect (Invoke-Trace ($first + "$retry (unknown)") MTP) 2 'report_set_unverified' 'R36 unknown retry format'
    Expect (Invoke-Trace ($first + ($retry + ('x' * 9000))) MTP) 2 'report_set_unverified' 'R36 clipped retry'
    Expect (Invoke-Trace ($first + "diagnostic: $retry (unknown)") MTP) 0 '' 'R36 diagnostic text'
    Expect (Invoke-Trace ($first + (Artifacts 'own.trx')) MTP) 2 'report_set_unverified' 'T04 unfinished second block'
    Expect (Invoke-Trace ($first + (Artifacts 'own.trx') + (Summary $null)) MTP) 2 'report_set_unverified' 'T04 summary without total'
    Expect (Invoke-Trace ($first + 'diagnostic' + '  total: 7') MTP) 0 '' 'T04 later total is ignored'
    Expect (Invoke-Trace (@("@trx own.trx|$a", (Running $a), (Summary 1))) MTP) 2 'missing_trx' 'T04 summary without list'
    Expect (Invoke-Trace (@("@trx own.trx|$a", (Running $a), (Artifacts 'own.trx'), (Summary '99999999999999999999'))) MTP) 2 'report_set_unverified' 'T04 overflowing total'
    $value = Invoke-Trace (@("@trx own.trx|$a", (Running $a), (Artifacts 'own.trx'), '@exit 7')) MTP
    Assert ($value.processExit -eq 7 -and $value.status -eq 'fail' -and $value.nativeExit -eq 7) 'T04 native exit survives a missing summary'

    # T05: modules, executions and totals must agree.
    Expect (Invoke-Trace (@("@trx x.trx|$b") + (Vs $a 'x.trx'))) 2 'report_set_incomplete' 'T05 another assembly with an equal total'
    Expect (Invoke-Trace (@("@trx x.trx|$a") + (Vs $a 'x.trx') + (Vs $b 'x.trx'))) 2 'report_set_incomplete' 'T05 overwritten module'
    Expect (Invoke-Trace (@("@trx x.trx|$a") + (Vs $a 'x.trx') + 'Results File: {dir}/x.trx')) 0 '' 'T05 repeated notification'
    Expect (Invoke-Trace (@("@trx x.trx|$a") + (Vs $a 'x.trx') + (Vs $a 'x.trx'))) 2 'report_set_incomplete' 'T05 lost execution'
    Expect (Invoke-Trace (@("@trx x.trx|$a", "@trx y.trx|$a") + (Vs $a 'x.trx') + (Vs $a 'y.trx'))) 0 '' 'T05 two retained executions'
    Expect (Invoke-Trace (@("@trx own.trx|$a", (Running $a), (Artifacts 'own.trx'), (Summary 2))) MTP) 2 'report_set_incomplete' 'T05 total mismatch'
    $zero = "  $b (net11.0|x64) Zero tests ran [+0/x0/?0] (1ms)"
    $value = Invoke-Trace (@("@trx own.trx|$a", (Running $a), (Running $b), (Artifacts 'own.trx'), (Summary 1 $zero))) MTP @('-Filter', 'Name~A')
    Expect $value 2 'no_tests' 'T14 explicit zero module'
    Assert ($value.fact -like 'no_tests*-Filter*') 'T14 zero module explains the filter'
    Expect (Invoke-Trace (@("@trx x.trx|$a") + (Vs $a 'x.trx') + "No test is available in $b. Make sure that test discoverer is registered." + "Test run for $b (.NETCoreApp,Version=v11.0)" + "No test is available in $b. Make sure that test discoverer is registered.")) 2 'no_tests' 'T14 VSTest module without tests'

    # T07: report limits count distinct files, not modules or notifications.
    Expect (Invoke-Trace (@("@trx merged.trx|$a,$b,{cwd}/m/C/C.dll", (Running $a), (Running $b), (Running '{cwd}/m/C/C.dll'), (Artifacts 'merged.trx' 'Out'), (Summary 3))) MTP @('-MaxFiles', '1')) 0 '' 'T07 one merged report'
    Expect (Invoke-Trace (@("@trx x.trx|$a") + (Vs $a 'x.trx') + 'Results File: {dir}/./x.trx') VSTest @('-MaxFiles', '1')) 0 '' 'T07 repeated path'
    $value = Invoke-Trace (@("@trx x.trx|$a", "@trx y.trx|$b") + (Vs $a 'x.trx') + (Vs $b 'y.trx')) VSTest @('-MaxFiles', '1')
    Assert ($value.processExit -eq 125 -and $value.condition -eq 'log_limit') 'T07 two files exceed MaxFiles'

    # T17: announced paths stay inside an explicit results directory.
    Expect (Invoke-Trace (@("@trx nested/deeper/x.trx|$a") + (Vs $a 'nested/deeper/x.trx'))) 0 '' 'T17 nested report'
    $outside = Join-Path $root 'outside'
    [void][IO.Directory]::CreateDirectory($outside)
    $directory = Join-Path $root 'bounded'
    [void][IO.Directory]::CreateDirectory($directory)
    Expect (Invoke-Trace (@("@trx ../outside/x.trx|$a") + (Vs $a '../outside/x.trx')) -Directory $directory) 2 'report_set_unverified' 'T17 parent escape'
    $directory = Join-Path $root 'bounded-prefix'
    Expect (Invoke-Trace (@("@trx ../bounded-prefix-other/x.trx|$a") + (Vs $a '../bounded-prefix-other/x.trx')) -Directory $directory) 2 'report_set_unverified' 'T17 sibling with common prefix'
    $directory = Join-Path $root 'linked'
    [void][IO.Directory]::CreateDirectory($directory)
    $linkType = if ($IsWindows) { 'Junction' } else { 'SymbolicLink' }
    [void](New-Item -ItemType $linkType -Path (Join-Path $directory 'link') -Target $outside)
    Expect (Invoke-Trace (@("@trx link/x.trx|$a") + (Vs $a 'link/x.trx')) -Directory $directory) 2 'report_set_unverified' 'T17 link under the root'
    $directory = Join-Path $root 'directory-report'
    [void][IO.Directory]::CreateDirectory((Join-Path $directory 'x.trx'))
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'fixtures/passed.trx') -Destination (Join-Path $directory 'x.trx/inner.trx')
    Expect (Invoke-Trace @(Vs $a 'x.trx') -Directory $directory) 2 'missing_trx' 'T17 directory named like a report'

    # T09: journal replay keeps recorded failures and never expands a replaced file.
    $journal = Join-Path $root 'runs.jsonl'
    $journalArgs = @('-JournalPath', $journal, '-Reason', 'evidence gate')
    $failed = Invoke-Trace (@("@trx x.trx|$a") + (Vs $a 'x.trx') + (Vs $b 'x.trx')) VSTest $journalArgs
    Assert ($failed.fact -eq 'report_set_incomplete' -and $failed.nextCommand) 'T09 recorded set failure'
    $replay = & $Tool -RunId $failed.runId -JournalPath $journal -Json | ConvertFrom-Json
    Assert ($LASTEXITCODE -eq 2 -and $replay.fact -eq 'report_set_incomplete' -and $replay.status -eq 'invalid') 'T09 replay keeps set failure'
    $passed = Invoke-Trace (@("@trx x.trx|$a") + (Vs $a 'x.trx')) VSTest $journalArgs
    Add-Content -LiteralPath $passed.reports[0] -Value ' '
    $replay = & $Tool -RunId $passed.runId -JournalPath $journal -Json | ConvertFrom-Json
    Assert ($LASTEXITCODE -eq 0 -and $replay.reportIdentityVerification -eq 'changed') 'T09 changed healthy report'

    # T08: trust fields survive the smallest budget in JSON and text.
    $longReason = 'r' * 3000
    $source = Invoke-Trace (@("@trx x.trx|$a") + (Vs $a 'x.trx')) VSTest
    $id = [guid]::NewGuid().ToString('D')
    $start = [datetime]::UtcNow.AddMinutes(-5).ToString('o')
    $hash = (Get-FileHash -LiteralPath $source.reports[0] -Algorithm SHA256).Hash
    @(@{event = 'started'; runId = $id; startedUtc = $start; verb = 'test'; reason = $longReason },
        @{event = 'finished'; runId = $id; startedUtc = $start; result = @{ exit = 0; status = 'pass'; outcome = 'passed'; fact = $longReason; reports = @($source.reports[0]); reportIdentities = @(@{ reportIndex = 0; sha256 = $hash }) } }) |
        ForEach-Object { $_ | ConvertTo-Json -Depth 6 -Compress } | Add-Content -LiteralPath $journal
    Add-Content -LiteralPath $source.reports[0] -Value ' '
    foreach ($limit in 1024, 1025) {
        foreach ($json in $true, $false) {
            $output = Join-Path $root 'limited.txt'
            & $Tool -RunId $id -JournalPath $journal -MaxChars 4096 -MaxOutputBytes $limit "-Json:$json" > $output
            $exit = $LASTEXITCODE
            $text = [IO.File]::ReadAllText($output)
            $bytes = [IO.File]::ReadAllBytes($output).Length
            $seen = if ($json) {
                $value = $text | ConvertFrom-Json
                $value.reportIdentityVerification -eq 'changed' -and $value.reportVerification -eq 'checked' -and $value.outputTruncated -and $value.exit -eq 0
            } else {
                $text -match 'reportIdentityVerification=changed' -and $text -match 'outputTruncated=' -and $text -match 'exit=0'
            }
            Assert ($exit -eq 0 -and $bytes -le $limit -and $seen) "T08 changed identity limit=$limit json=$json bytes=$bytes"
        }
    }
    & $Tool -RunId $id -JournalPath $journal -MaxOutputBytes 1023 -Json > $null
    Assert ($LASTEXITCODE -eq 2) 'T08 1023 rejected'
    foreach ($tree in $false, $null) {
        $id = [guid]::NewGuid().ToString('D')
        $start = '2026-10-20T00:00:00Z'
        @(@{event = 'started'; runId = $id; startedUtc = $start; verb = 'build'; reason = $longReason },
            @{event = 'finished'; runId = $id; startedUtc = $start; result = @{ exit = 124; status = 'fail'; outcome = 'timeout'; condition = 'timeout'; processTreeCompleted = $tree; phase = 'BUILD' } }) |
            ForEach-Object { $_ | ConvertTo-Json -Depth 5 -Compress } | Add-Content -LiteralPath $journal
        foreach ($json in $true, $false) {
            $output = Join-Path $root 'tree.txt'
            & $Tool -RunId $id -JournalPath $journal -MaxChars 4096 -MaxOutputBytes 1024 "-Json:$json" > $output
            $exit = $LASTEXITCODE
            $text = [IO.File]::ReadAllText($output)
            $expected = if ($null -eq $tree) { 'null' } else { 'false' }
            $seen = if ($json) { $text -match "`"processTreeCompleted`":$expected" } else { $text -match "processTreeCompleted=$expected" }
            Assert ($exit -eq 124 -and $seen -and [IO.File]::ReadAllBytes($output).Length -le 1024) "T08 tree=$expected json=$json"
        }
    }

    $reviewMtp = @(
        '@trx a.trx|{cwd}/a.dll'
        'Running tests from {cwd}/a.dll (net11.0|x64)'
        '  In process file artifacts produced:'
        '    - {dir}/a.trx'
    )
    $reviewPass = @(
        'Test run summary: Passed!'
        '  total: 1'
        '  failed: 0'
        '  succeeded: 1'
        '  skipped: 0'
        '  duration: 1ms'
    )
    $reviewVs = @(
        '@trx a.trx|{cwd}/a.dll'
        'Test run for {cwd}/a.dll (.NETCoreApp,Version=v11.0)'
        'Results File: {dir}/a.trx'
    )
    function Summarize([hashtable]$Change) {
        $lines = $reviewPass.Clone()
        foreach ($index in $Change.Keys) { $lines[$index] = $Change[$index] }
        $reviewMtp + $lines
    }
    Expect (Invoke-Trace ($reviewMtp + $reviewPass) MTP) 0 '' 'R30 healthy MTP'
    Expect (Invoke-Trace $reviewVs VSTest) 0 '' 'R32 healthy VSTest'

    # R-30: the final header and counters must agree with the reports.
    Expect (Invoke-Trace (Summarize @{0 = 'Test run summary: Failed!' }) MTP) 2 'report_set_incomplete' 'R30a failed header'
    Expect (Invoke-Trace (Summarize @{2 = '  failed: 1'; 3 = '  succeeded: 0' }) MTP) 2 'report_set_incomplete' 'R30b failed counter'
    Expect (Invoke-Trace (Summarize @{0 = 'Test run summary: Failed!'; 2 = '  failed: 1'; 3 = '  succeeded: 0' }) MTP) 2 'report_set_incomplete' 'R30c failed summary'
    Expect (Invoke-Trace (Summarize @{0 = 'Test run summary: Exploded!' }) MTP) 2 'report_set_unverified' 'R30d unknown header'
    Expect (Invoke-Trace (Summarize @{2 = '  failed: many' }) MTP) 2 'report_set_unverified' 'R30d damaged number'
    Expect (Invoke-Trace (Summarize @{2 = '  failed: -0' }) MTP) 2 'report_set_unverified' 'R30d signed number'
    Expect (Invoke-Trace (Summarize @{3 = '' }) MTP) 2 'report_set_unverified' 'R30d missing counter'
    Expect (Invoke-Trace (Summarize @{4 = "  skipped: 0`n  failed: 1" }) MTP) 2 'report_set_unverified' 'R30d conflicting repeat'
    Expect (Invoke-Trace (Summarize @{1 = '  total: 1 (+1 retried)' }) MTP) 2 'report_set_unverified' 'R30d retried total'
    Expect (Invoke-Trace (Summarize @{3 = '  succeeded: 0'; 4 = '  skipped: 1' }) MTP) 2 'report_set_incomplete' 'R30 skipped counter'
    Expect (Invoke-Trace (Summarize @{0 = 'Test run summary: Zero tests ran' }) MTP) 2 'report_set_incomplete' 'R30 zero header with a success'
    Expect (Invoke-Trace (Summarize @{0 = 'Test run summary: Minimum expected tests policy violation, tests ran 1, minimum expected 9' }) MTP) 2 'report_set_incomplete' 'R30 policy header with exit 0'
    # SDK 10 names an all-skipped run 'Zero tests ran' and exits 0; SDK 11 says 'Passed!'.
    foreach ($header in 'Zero tests ran', 'Passed!') {
        $lines = Summarize @{0 = "Test run summary: $header"; 3 = '  succeeded: 0'; 4 = '  skipped: 1' }
        $lines[0] = '@trx a.trx|{cwd}/a.dll|NotExecuted'
        Expect (Invoke-Trace $lines MTP) 0 '' "R30 all skipped $header"
    }

    # R-31: a summary counts only once its terminating duration arrives.
    Expect (Invoke-Trace ($reviewMtp + $reviewPass[0..1]) MTP) 2 'report_set_unverified' 'R31a cut after total'
    $second = $reviewMtp + $reviewPass + $reviewMtp[2..3] + $reviewPass[0..3]
    Expect (Invoke-Trace $second MTP) 2 'report_set_unverified' 'R31b cut second summary'
    Expect (Invoke-Trace ($reviewMtp + $reviewPass + $reviewPass[0..1] + 'diagnostic') MTP) 2 'report_set_unverified' 'R31b repeated header without list'
    $value = Invoke-Trace ($reviewMtp + $reviewPass + 'diagnostic' + '  total: 7') MTP
    Expect $value 0 '' 'R31c later total is ignored'
    Assert ($value.total -eq 1) 'R31c total'

    # R-32: every distinct report needs its own observed module start.
    $extra = $reviewVs + @('@trx b.trx|{cwd}/a.dll', 'Results File: {dir}/b.trx')
    Expect (Invoke-Trace $extra VSTest) 2 'report_set_unverified' 'R32 unexplained second report'
    $extra = @('@trx b.trx|{cwd}/a.dll', 'Results File: {dir}/b.trx') + $reviewVs
    Expect (Invoke-Trace $extra VSTest) 2 'report_set_unverified' 'R32 unexplained earlier report'
    $dup = Invoke-Trace ($reviewVs + 'Results File: {dir}/a.trx') VSTest @('-MaxFiles', '1')
    Expect $dup 0 '' 'R32 same announcement'
    Assert ($dup.total -eq 1) 'R32 repeated line must not double count'
    $value = Invoke-Trace $extra VSTest @('-MaxFiles', '1')
    Assert ($value.processExit -eq 125) 'R32 second report over MaxFiles'
    $start = { param($Module) "Test run for $Module (.NETCoreApp,Version=v11.0)" }
    $interleaved = @("@trx A/x.trx|$a", "@trx B/x.trx|$b", (& $start $a), (& $start $b), 'Results File: {dir}/B/x.trx', 'Results File: {dir}/A/x.trx')
    Expect (Invoke-Trace $interleaved VSTest) 0 '' 'R32 interleaved modules, same file name'
    Expect (Invoke-Trace (@("@trx y.trx|$a") + $interleaved + 'Results File: {dir}/y.trx') VSTest) 2 'report_set_unverified' 'R32 extra report among two modules'

    # R-33: a VSTest module line in an unknown form is not ignored.
    $bad = $reviewVs + 'Test run for {cwd}/b.dll (unknown)'
    Expect (Invoke-Trace $bad VSTest) 2 'report_set_unverified' 'R33 unknown module format'
    Expect (Invoke-Trace (@('Test run for {cwd}/b.dll (unknown)') + $reviewVs) VSTest) 2 'report_set_unverified' 'R33 later good line keeps damage'
    $known = $reviewVs + 'Test run for {cwd}/b.dll (.NETCoreApp,Version=v11.0)'
    Expect (Invoke-Trace $known VSTest) 2 'report_set_incomplete' 'R33 missing second module'
    Expect (Invoke-Trace ($reviewVs + '  Test run for {cwd}/b.dll (unknown)' + 'message: Test run for {cwd}/b.dll (unknown)') VSTest) 0 '' 'R33 phrase inside a message'
    $spaced = '{cwd}/m (x64)/My Tests/A.dll'
    Expect (Invoke-Trace (@("@trx x.trx|$spaced") + (Vs $spaced 'x.trx')) VSTest) 0 '' 'R33 path with spaces and parentheses'

    # R-34: an unconfirmed report set does not replace the native failure.
    $journal = Join-Path $root 'native.jsonl'
    $journalArgs = @('-JournalPath', $journal, '-Reason', 'native failure')
    $control = Invoke-Trace ($reviewMtp + $reviewPass + '@exit 7') MTP $journalArgs
    Assert ($control.exit -eq 7 -and $control.status -eq 'fail' -and $control.outcome -eq 'test_run_failed' -and !$control.reportErrors) 'R34 control'
    $cases = [ordered]@{
        'cut summary' = $reviewMtp + @('Test run summary: Passed!', '@exit 7')
        'list without summary' = $reviewMtp + '@exit 7'
        'contradicting summary' = (Summarize @{2 = '  failed: 1'; 3 = '  succeeded: 0' }) + '@exit 7'
    }
    foreach ($case in $cases.Keys) {
        $seven = Invoke-Trace $cases[$case] MTP $journalArgs
        Assert ($seven.processExit -eq 7 -and $seven.exit -eq 7 -and $seven.nativeExit -eq 7) "R34 exit $case"
        Assert ($seven.status -eq $control.status -and $seven.outcome -eq $control.outcome -and
            ($seven.causes -join ',') -eq ($control.causes -join ',') -and $seven.fact -eq $control.fact) "R34 primary $case (outcome=$($seven.outcome) causes=$($seven.causes -join ',') fact=$($seven.fact))"
        $code = if ($case -eq 'contradicting summary') { 'report_set_incomplete' } else { 'report_set_unverified' }
        Assert ($seven.reportErrors -contains $code) "R34 evidence $case"
        # Replay keeps its field set, so the set code is checked in the stored record.
        $recorded = Get-Content -LiteralPath $journal | ForEach-Object { ConvertFrom-Json -InputObject $_ } | Where-Object { $_.runId -eq $seven.runId -and $_.event -eq 'finished' }
        Assert ($recorded.result.outcome -eq 'test_run_failed' -and $recorded.result.reportErrors -contains $code) "R34 journal $case"
        $replay = & $Tool -RunId $seven.runId -JournalPath $journal -Json | ConvertFrom-Json
        Assert ($LASTEXITCODE -eq 7 -and $replay.outcome -eq $control.outcome -and $replay.fact -eq $control.fact -and
            ($replay.causes -join ',') -eq ($control.causes -join ',')) "R34 replay $case"
        $compact = Invoke-Trace $cases[$case] MTP @('-Compact')
        Assert ($compact.processExit -eq 7 -and $compact.exit -eq 7 -and $compact.outcome -eq 'test_run_failed' -and $compact.fact -eq $control.fact) "R34 compact $case"
        $text = (& $Tool -RunId $seven.runId -JournalPath $journal) -join "`n"
        Assert ($text -match 'test_run_failed' -and $text -notmatch 'report_invalid') "R34 text $case"
    }
    # A real file error stays visible next to a native failure.
    $value = Invoke-Trace (@("@trx a.trx|$a") + (Running $a) + (Artifacts @('a.trx', 'gone.trx')) + (Summary 1) + '@exit 7') MTP
    Assert ($value.exit -eq 7 -and $value.outcome -eq 'report_invalid' -and $value.reportErrors -contains 'missing_trx') 'R34 missing announced file'

    # T08: each set reason stays visible in a truncated 1024 byte response.
    $noise = 1..40 | ForEach-Object { "diagnostic $_ " + ('n' * 200) }
    foreach ($case in @(
            @{ Code = 'report_set_incomplete'; Lines = $reviewVs + 'Test run for {cwd}/b.dll (.NETCoreApp,Version=v11.0)' + $noise }
            @{ Code = 'report_set_unverified'; Lines = $reviewVs + 'Test run for {cwd}/b.dll (unknown)' + $noise })) {
        $trace = Join-Path $root 'trace.txt'
        Set-Content -LiteralPath $trace -Value $case.Lines
        $env:DOTCHECK_SIM_CASE = 'script'
        $env:DOTCHECK_SIM_SCRIPT = $trace
        foreach ($json in $true, $false) {
            $output = Join-Path $root 'set-limited.txt'
            # Compact text is short on its own; detailed text carries the diagnostics that get truncated.
            & $Tool -Run -Project $project -Runner VSTest -ResultsDirectory (Join-Path $root ([guid]::NewGuid().ToString('N'))) -MaxChars 4096 -MaxOutputBytes 1024 "-Json:$json" "-Full:$(!$json)" > $output
            $exit = $LASTEXITCODE
            $text = [IO.File]::ReadAllText($output)
            $bytes = [IO.File]::ReadAllBytes($output).Length
            $seen = if ($json) {
                $value = $text | ConvertFrom-Json
                $value.outputTruncated -and $value.exit -eq 2 -and $value.status -eq 'invalid' -and $text.Contains($case.Code)
            } else {
                $text -match 'outputTruncated=' -and $text -match 'exit=2' -and $text.Contains($case.Code)
            }
            Assert ($exit -eq 2 -and $bytes -le 1024 -and $text.EndsWith("`n") -and $seen) "T08 $($case.Code) json=$json bytes=$bytes"
        }
    }

    # T09: a report replaced by a directory is rejected without expanding it.
    $journal = Join-Path $root 'replaced.jsonl'
    $passed = Invoke-Trace $reviewVs VSTest @('-JournalPath', $journal, '-Reason', 'replaced report')
    $path = $passed.reports[0]
    Remove-Item -LiteralPath $path
    [void][IO.Directory]::CreateDirectory($path)
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'fixtures/passed.trx') -Destination (Join-Path $path 'inner.trx')
    $text = (& $Tool -RunId $passed.runId -JournalPath $journal -Json) -join ''
    $exit = $LASTEXITCODE
    $replay = $text | ConvertFrom-Json
    Assert ($exit -eq 2 -and $replay.exit -eq 2 -and $replay.status -ne 'pass' -and !$text.Contains('inner.trx')) "T09 report replaced by a directory (exit=$exit status=$($replay.status))"

    # T12: default MTP runs get their own directories and need no journal.
    $env:TMP = $env:TEMP = $env:TMPDIR = $root
    $env:DOTCHECK_SIM_CASE = 'trxpass'
    $runs = foreach ($n in 1..2) {
        $value = & $Tool -Run -Project $project -Runner MTP -Json | ConvertFrom-Json
        Assert ($LASTEXITCODE -eq 0 -and @($value.reports).Count -eq 1) "T12 default MTP run $n"
        if ($value.reports) { $temporary.Add((Split-Path $value.reports[0])) }
        $value
    }
    Assert ($temporary.Count -eq 2 -and $temporary[0] -ne $temporary[1] -and
        (Split-Path $temporary[0] -Leaf) -like 'dotcheck-*') 'T12 separate temporary directories'

    # Age only our completion markers. The runner must never sweep unrelated temp files.
    $marker = '.dotcheck-completed-v3'
    $expired = [DateTime]::UtcNow.AddDays(-8)
    $old = $temporary[0]
    $recent = $temporary[1]
    [IO.File]::SetLastWriteTimeUtc((Join-Path $old $marker), $expired)
    [IO.File]::SetLastWriteTimeUtc((Join-Path $recent $marker), [DateTime]::UtcNow.AddDays(-6))
    $foreign = Join-Path $root 'dotcheck-mtp-foreign'
    [void][IO.Directory]::CreateDirectory($foreign)
    $temporary.Add($foreign)
    Copy-Item -LiteralPath $runs[0].reports[0] -Destination $foreign
    $cursor = Join-Path $root '.dotcheck-mtp-cursor-v2'
    [IO.File]::WriteAllText($cursor, '')
    if ($IsLinux) {
        $name = '.dotcheck-pending-' + [IO.File]::ReadAllLines((Join-Path $old $marker))[1]
        $pending = Join-Path $old $name
        [void][IO.Directory]::CreateDirectory($pending)
        & chmod 700 $pending
        [IO.File]::WriteAllText((Join-Path $pending '.owner'), $name)
        [IO.File]::Move($runs[0].reports[0], (Join-Path $pending (Split-Path $runs[0].reports[0] -Leaf)))
    }
    $next = & $Tool -Run -Project $project -Runner MTP -Json | ConvertFrom-Json
    Assert ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $next.reports[0])) 'MTP cleanup preserves the current result'
    $changed = Split-Path $next.reports[0]
    $temporary.Add($changed)
    Assert (!(Test-Path -LiteralPath $old)) 'MTP expires completed reports'
    Assert ([IO.File]::Exists($cursor) -and [IO.FileInfo]::new($cursor).Length -eq 0) 'MTP skips corrupt cursor without overwriting it'
    if ($IsLinux) {
        [IO.File]::Delete($cursor)
        & mkfifo $cursor
        if ($LASTEXITCODE) { throw 'Cannot create FIFO fixture' }
        $start = [Diagnostics.ProcessStartInfo]::new($Tool)
        foreach ($arg in '-Run', '-Project', $project, '-Runner', 'MTP', '-Json') { $start.ArgumentList.Add($arg) }
        $start.UseShellExecute = $false
        $start.RedirectStandardOutput = $true
        $child = [Diagnostics.Process]::Start($start)
        if (!$child.WaitForExit(30000)) { $child.Kill($true); throw 'FIFO blocked cleanup' }
        $fifoRun = $child.StandardOutput.ReadToEnd() | ConvertFrom-Json
        Assert ($child.ExitCode -eq 0) 'MTP skips FIFO cursor'
        $temporary.Add((Split-Path $fifoRun.reports[0]))
        [IO.File]::Delete($cursor)
    }
    Assert (Test-Path -LiteralPath $runs[1].reports[0]) 'MTP retains recent reports'
    Assert (Test-Path -LiteralPath (Join-Path $foreign (Split-Path $runs[0].reports[0] -Leaf))) 'MTP skips unmarked directories'
    [IO.File]::SetLastWriteTimeUtc((Join-Path $recent $marker), $expired)
    [IO.File]::SetLastWriteTimeUtc((Join-Path $changed $marker), $expired)
    $stamp = [IO.File]::GetLastWriteTimeUtc($next.reports[0])
    $bytes = [IO.File]::ReadAllBytes($next.reports[0])
    $bytes[0] = 33
    [IO.File]::WriteAllBytes($next.reports[0], $bytes)
    [IO.File]::SetLastWriteTimeUtc($next.reports[0], $stamp)
    $extra = Join-Path $recent 'foreign.trx'
    Copy-Item -LiteralPath $runs[1].reports[0] -Destination $extra
    $last = & $Tool -Run -Project $project -Runner MTP -Json | ConvertFrom-Json
    Assert ($LASTEXITCODE -eq 0) 'MTP skips unexpected files without affecting execution'
    $temporary.Add((Split-Path $last.reports[0]))
    Assert ((Test-Path -LiteralPath $extra) -and (Test-Path -LiteralPath $runs[1].reports[0])) 'MTP preserves directories with additional reports'
    Assert (Test-Path -LiteralPath $next.reports[0]) 'MTP skips changed reports'

    $trace = Join-Path $root 'trace.txt'
    Set-Content -LiteralPath $trace -Value @("@trx a.trx|$a", "@trx b.trx|$b", (Running $a), (Running $b), (Artifacts 'a.trx'), '', (Artifacts 'b.trx' 'Out'), (Summary 2))
    $env:DOTCHECK_SIM_CASE = 'script'
    $env:DOTCHECK_SIM_SCRIPT = $trace
    $pair = & $Tool -Run -Project $project -Runner MTP -Json | ConvertFrom-Json
    Assert ($LASTEXITCODE -eq 0 -and $pair.reports.Count -eq 2) 'MTP pair registered'
    $directory = Split-Path $pair.reports[0]
    $temporary.Add($directory)
    [IO.File]::SetLastWriteTimeUtc((Join-Path $directory $marker), $expired)
    $env:DOTCHECK_SIM_CASE = 'trxpass'
    $lock = [IO.File]::Open((Join-Path $directory 'b.trx'), 'Open', 'Read', 'None')
    try {
        $busy = & $Tool -Run -Project $project -Runner MTP -Json | ConvertFrom-Json
        Assert ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $lock.Name)) 'MTP leaves locked report'
        $temporary.Add((Split-Path $busy.reports[0]))
    } finally { $lock.Dispose() }
    $retry = & $Tool -Run -Project $project -Runner MTP -Json | ConvertFrom-Json
    Assert ($LASTEXITCODE -eq 0 -and !(Test-Path -LiteralPath $directory)) 'MTP retries partial cleanup'
    $temporary.Add((Split-Path $retry.reports[0]))

    # Fill the first batch with directories that cannot be removed.
    $queue = Join-Path $root 'queue'
    [void][IO.Directory]::CreateDirectory($queue)
    $env:TMP = $env:TEMP = $env:TMPDIR = $queue
    [IO.File]::WriteAllText((Join-Path $queue '.dotcheck-mtp-cursor-v2'), '')
    $source = Split-Path $retry.reports[0]
    $template = [IO.File]::ReadAllText((Join-Path $source $marker))
    foreach ($n in 0..32) {
        $name = 'dotcheck-mtp-{0:D3}' -f $n
        $folder = Join-Path $queue $name
        [void][IO.Directory]::CreateDirectory($folder)
        $temporary.Add($folder)
        Copy-Item -LiteralPath $retry.reports[0] -Destination $folder
        $stampPath = Join-Path $folder $marker
        [IO.File]::WriteAllText($stampPath, $template.Replace((Split-Path $source -Leaf), $name))
        [IO.File]::SetLastWriteTimeUtc($stampPath, $expired)
        if ($n -lt 32) { [IO.File]::WriteAllText((Join-Path $folder 'keep.log'), 'foreign') }
    }
    $firstSweep = & $Tool -Run -Project $project -Runner MTP -Json | ConvertFrom-Json
    Assert ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $folder)) 'MTP limits the first sweep to 32 candidates'
    $temporary.Add((Split-Path $firstSweep.reports[0]))
    $secondSweep = & $Tool -Run -Project $project -Runner MTP -Json | ConvertFrom-Json
    Assert ($LASTEXITCODE -eq 0 -and !(Test-Path -LiteralPath $folder)) 'MTP advances past 32 protected directories'
    $temporary.Add((Split-Path $secondSweep.reports[0]))
    Assert (@(Get-ChildItem -LiteralPath $queue -Recurse -Filter 'keep.log').Count -eq 32) 'MTP preserves all protected directories'
    if ($IsLinux) {
        $protected = Split-Path $firstSweep.reports[0]
        $unowned = Join-Path $protected ('.dotcheck-pending-' + [IO.File]::ReadAllLines((Join-Path $protected $marker))[1])
        [void][IO.Directory]::CreateDirectory($unowned)
        & chmod 700 $unowned
        [IO.File]::SetLastWriteTimeUtc((Join-Path $protected $marker), $expired)
        $check = & $Tool -Run -Project $project -Runner MTP -Json | ConvertFrom-Json
        $temporary.Add((Split-Path $check.reports[0]))
        Assert ($LASTEXITCODE -eq 0 -and [IO.Directory]::Exists($unowned) -and [IO.File]::Exists($firstSweep.reports[0])) 'MTP preserves unowned empty staging directory'
    }
    $env:TMP = $env:TEMP = $env:TMPDIR = $root

    # T17: an unavailable temporary directory stops before the native launch.
    $launches = Join-Path $root 'launches'
    $env:DOTCHECK_SIM_LAUNCH_FILE = $launches
    $blocked = Join-Path $root 'not-a-directory'
    Set-Content -LiteralPath $blocked -Value 'file'
    $start = [Diagnostics.ProcessStartInfo]::new($Tool)
    foreach ($argument in '-Run', '-Project', $project, '-Runner', 'MTP', '-Json') { $start.ArgumentList.Add($argument) }
    $start.UseShellExecute = $false
    $start.RedirectStandardOutput = $true
    $start.Environment['TMP'] = $blocked
    $start.Environment['TEMP'] = $blocked
    $start.Environment['TMPDIR'] = $blocked
    $process = [Diagnostics.Process]::Start($start)
    $text = $process.StandardOutput.ReadToEnd()
    if (!$process.WaitForExit(30000)) { $process.Kill($true); throw 'Temporary directory case did not finish' }
    $value = $text | ConvertFrom-Json
    Assert ($process.ExitCode -eq 2 -and $value.condition -eq 'results_directory_unavailable' -and !(Test-Path -LiteralPath $launches)) 'T17 temporary directory unavailable'

    if ($failures.Count) {
        $failures | ForEach-Object { "FAIL $_" }
        throw "Evidence regressions failed: $($failures.Count) of $checks checks; evidence=$root"
    }
    "PASS evidenceChecks=$checks evidence=$root"
} finally {
    foreach ($name in $saved.Keys) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) }
    foreach ($directory in $temporary) {
        if ((Split-Path $directory -Leaf) -like 'dotcheck-*' -and (Test-Path -LiteralPath $directory)) { Remove-Item -LiteralPath $directory -Recurse -Force }
    }
}
