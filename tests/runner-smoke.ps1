#requires -Version 7.0
# Real VSTest and MTP acceptance over synthetic projects in an owned temporary directory.
param([Parameter(Mandatory)][string]$Tool, [string]$Sdk10 = '10.0.405', [string[]]$Only = @())
$ErrorActionPreference = 'Stop'
$Tool = (Resolve-Path -LiteralPath $Tool).Path
$root = Join-Path ([IO.Path]::GetTempPath()) ('dotcheck runners ' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($root)
$env:TMP = $env:TEMP = $env:TMPDIR = $root
$sdk = (Get-Content -LiteralPath (Join-Path $PSScriptRoot '../global.json') -Raw | ConvertFrom-Json).sdk.version
$installed = @(& dotnet --list-sdks) -replace ' .*'
$results = [Collections.Generic.List[string]]::new()
$failed = 0
$temporary = [Collections.Generic.List[string]]::new()
$processes = [Collections.Generic.List[Diagnostics.Process]]::new()
$env:DOTNET_CLI_UI_LANGUAGE = 'en'

function Write-File([string]$Path, [string]$Content) {
    [void][IO.Directory]::CreateDirectory((Split-Path $Path))
    Set-Content -LiteralPath $Path -Value $Content
}

function New-Workspace([string]$Name, [string]$Runner, [string]$Version = $sdk) {
    $directory = Join-Path $root $Name
    $settings = @{ sdk = @{ version = $Version; rollForward = 'latestPatch'; allowPrerelease = $true } }
    if ($Runner -eq 'MTP') { $settings.test = @{ runner = 'Microsoft.Testing.Platform' } }
    Write-File (Join-Path $directory 'global.json') ($settings | ConvertTo-Json -Depth 4)
    $directory
}

function New-TestProject([string]$Directory, [string]$Name, [string]$Frameworks, [string]$Body, [string]$Kind = 'vstest', [string]$AssemblyName = '', [string]$Extra = '') {
    $framework = if ($Frameworks.Contains(';')) { "<TargetFrameworks>$Frameworks</TargetFrameworks>" } else { "<TargetFramework>$Frameworks</TargetFramework>" }
    if ($AssemblyName) { $framework += "<AssemblyName>$AssemblyName</AssemblyName>" }
    $references = @{
        vstest = @('Microsoft.NET.Test.Sdk/18.13.0', 'MSTest.TestAdapter/4.5.3', 'MSTest.TestFramework/4.5.3')
        xunit  = @('Microsoft.NET.Test.Sdk/18.13.0', 'xunit/2.9.3', 'xunit.runner.visualstudio/3.1.5')
        nunit  = @('Microsoft.NET.Test.Sdk/18.13.0', 'NUnit/4.4.0', 'NUnit3TestAdapter/5.2.0')
        mtp    = @()
    }[$Kind]
    $items = ($references | ForEach-Object { $p = $_.Split('/'); "<PackageReference Include=`"$($p[0])`" Version=`"$($p[1])`" />" }) -join ''
    $project = if ($Kind -eq 'mtp') {
        "<Project Sdk=`"MSTest.Sdk/4.5.3`"><PropertyGroup>$framework<TestingExtensionsProfile>None</TestingExtensionsProfile><EnableMicrosoftTestingExtensionsTrxReport>true</EnableMicrosoftTestingExtensionsTrxReport></PropertyGroup>$Extra</Project>"
    } else {
        "<Project Sdk=`"Microsoft.NET.Sdk`"><PropertyGroup>$framework<IsPackable>false</IsPackable></PropertyGroup><ItemGroup>$items</ItemGroup>$Extra</Project>"
    }
    $path = Join-Path $Directory "$Name/$Name.csproj"
    Write-File $path $project
    $code = if ($Kind -in 'vstest', 'mtp') { "using Microsoft.VisualStudio.TestTools.UnitTesting;`n[TestClass]`npublic class $($Name.Replace('.', '_'))Tests`n{`n$Body`n}" } else { $Body }
    Write-File (Join-Path $Directory "$Name/Tests.cs") $code
    $path
}

function New-Solution([string]$Directory, [string]$Name, [string[]]$Projects) {
    $entries = ($Projects | ForEach-Object { "<Project Path=`"$([IO.Path]::GetRelativePath($Directory, $_).Replace('\', '/'))`" />" }) -join ''
    $path = Join-Path $Directory "$Name.slnx"
    Write-File $path "<Solution>$entries</Solution>"
    $path
}

function Passing([string]$Name) { "    [TestMethod] public void $Name() { }" }

function Build([string]$Directory, [string]$Target) {
    Push-Location $Directory
    try {
        & dotnet build $Target -c Release -v:q -m:1 /nodeReuse:false | Out-Null
        if ($LASTEXITCODE) { throw "Fixture build failed: $Target" }
    } finally { Pop-Location }
}

function Invoke-Run([string]$Directory, [string[]]$Arguments) {
    Push-Location $Directory
    try {
        $text = & $Tool -Run -Configuration Release -Json @Arguments
        $exit = $LASTEXITCODE
    } finally { Pop-Location }
    Read-Result $text $exit
}

function Read-Result($Text, [int]$Exit) {
    $value = "$Text" | ConvertFrom-Json
    $names = @()
    foreach ($report in @($value.reports)) {
        if (!$report) { continue }
        if ((Split-Path $report) -like (Join-Path ([IO.Path]::GetTempPath()) 'dotcheck-*')) { $script:temporary.Add($report) }
        if (Test-Path -LiteralPath $report -PathType Leaf) {
            $names += @(([xml](Get-Content -LiteralPath $report -Raw)).TestRun.Results.UnitTestResult.testName)
        }
    }
    $value | Add-Member -NotePropertyName processExit -NotePropertyValue $Exit
    $value | Add-Member -NotePropertyName names -NotePropertyValue @($names | Sort-Object)
    $value
}

function Check([string]$Id, $Value, [int]$Exit, [string]$Code = '', $Total = $null, [string[]]$Names = @()) {
    $pass = $Value.processExit -eq $Exit -and $Value.exit -eq $Exit
    if ($Code) { $pass = $pass -and $Value.reportErrors -contains $Code }
    if ($null -ne $Total) { $pass = $pass -and $Value.total -eq $Total }
    if ($Names) { $pass = $pass -and (($Value.names -join ',') -ceq (($Names | Sort-Object) -join ',')) }
    Record $Id $pass "exit=$($Value.processExit) outcome=$($Value.outcome) errors=$($Value.reportErrors -join ',') total=$($Value.total) reports=$(@($Value.reports).Count) names=$($Value.names -join ',')"
}

function Record([string]$Id, [bool]$Pass, [string]$Detail) {
    if (!$Pass) { $script:failed++ }
    $script:results.Add("$(if ($Pass) { 'PASS' } else { 'FAIL' }) $Id $Detail")
    $script:results[-1] | Write-Host
}

function Start-Owned([string]$File, [string[]]$Arguments, [string]$Directory) {
    $start = [Diagnostics.ProcessStartInfo]::new($File)
    foreach ($argument in $Arguments) { $start.ArgumentList.Add($argument) }
    $start.WorkingDirectory = $Directory
    $start.UseShellExecute = $false
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $process = [Diagnostics.Process]::Start($start)
    $processes.Add($process)
    @{ Process = $process; Out = $process.StandardOutput.ReadToEndAsync(); Err = $process.StandardError.ReadToEndAsync() }
}

function Complete-Owned($Owned, [int]$Seconds = 180) {
    if (!$Owned.Process.WaitForExit($Seconds * 1000)) { $Owned.Process.Kill($true); throw 'Owned process exceeded its deadline' }
    @{ Exit = $Owned.Process.ExitCode; Text = $Owned.Out.GetAwaiter().GetResult() }
}

function Wait-File([string]$Path, [int]$Seconds = 90) {
    $watch = [Diagnostics.Stopwatch]::StartNew()
    while (!(Test-Path -LiteralPath $Path)) {
        if ($watch.Elapsed.TotalSeconds -gt $Seconds) { return $false }
        Start-Sleep -Milliseconds 25
    }
    $true
}

function Selected([string]$Id) { !$Only -or $Id -in $Only }

try {
    if (Selected 'T10') {
        $w = New-Workspace 'vs' VSTest
        $a = New-TestProject $w 'A' 'net10.0;net11.0' "$(Passing 'OnlyA')`n    [TestMethod, DataRow(1), DataRow(2)] public void DataA(int x) { }"
        $b = New-TestProject $w 'B' 'net11.0' (Passing 'OnlyB')
        $library = Join-Path $w 'Lib/Lib.csproj'
        Write-File $library '<Project Sdk="Microsoft.NET.Sdk"><PropertyGroup><TargetFramework>net11.0</TargetFramework></PropertyGroup></Project>'
        $slnx = New-Solution $w 'All' @($a, $b, $library)
        Push-Location $w
        try {
            & dotnet new sln --name Classic --format sln | Out-Null
            & dotnet sln Classic.sln add $a $b $library | Out-Null
            if ($LASTEXITCODE) { throw 'Could not create the classic solution' }
        } finally { Pop-Location }
        $all = 'OnlyA', 'OnlyA', 'DataA (1)', 'DataA (1)', 'DataA (2)', 'DataA (2)', 'OnlyB'
        Check 'T10 slnx' (Invoke-Run $w @('-Project', $slnx)) 0 '' 7 $all
        Check 'T10 sln' (Invoke-Run $w @('-Project', 'Classic.sln', '-NoBuild', '-NoRestore')) 0 '' 7 $all
        Check 'T10 from project directory' (Invoke-Run (Split-Path $b) @()) 0 '' 1 'OnlyB'
        Check 'T10 framework' (Invoke-Run $w @('-Project', $a, '-Framework', 'net10.0')) 0 '' 3 'OnlyA', 'DataA (1)', 'DataA (2)'
        Check 'T10 filter' (Invoke-Run $w @('-Project', $a, '-Filter', 'Name=OnlyA')) 0 '' 2 'OnlyA', 'OnlyA'
        foreach ($verbosity in 'normal', 'detailed') {
            Check "T10 verbosity $verbosity" (Invoke-Run $w @('-Project', $slnx, '-DotnetArgs', "--verbosity:$verbosity")) 0 '' 7
        }
        $journal = Join-Path $w 'partial.jsonl'
        $partial = Invoke-Run $w @('-Project', $slnx, '-Filter', 'Name=OnlyB', '-JournalPath', $journal, '-Reason', 'partial filter')
        Check 'T14 VSTest partial filter' $partial 0 '' 1 'OnlyB'
        $replay = & $Tool -RunId $partial.runId -JournalPath $journal -Json | ConvertFrom-Json
        Record 'T14 partial replay' ($LASTEXITCODE -eq 0 -and $replay.reportIdentityVerification -eq 'matched') "exit=$LASTEXITCODE"
        $emptyPath = $partial.reports | Where-Object { Select-String -LiteralPath $_ -SimpleMatch 'No test matches the given testcase filter' -Quiet } | Select-Object -First 1
        [IO.File]::AppendAllText($emptyPath, ' ')
        $changed = & $Tool -RunId $partial.runId -JournalPath $journal -Json | ConvertFrom-Json
        Record 'T14 changed empty report loses exemption' ($LASTEXITCODE -eq 2 -and $changed.reportIdentityVerification -eq 'changed') "exit=$LASTEXITCODE"
        Check 'T14 VSTest entire solution empty' (Invoke-Run $w @('-Project', $slnx, '-Filter', 'Name=Missing')) 2 'no_tests'
        Check 'T14 VSTest empty filter' (Invoke-Run $w @('-Project', $b, '-Filter', 'Name=Missing')) 2 'no_tests'
        foreach ($kind in 'xunit', 'nunit') {
            $body = if ($kind -eq 'xunit') { "using Xunit;`npublic class T { [Fact] public void Fact1() { } [Theory] [InlineData(1)] [InlineData(2)] public void Theory1(int x) { Assert.True(x > 0); } }" }
            else { "using NUnit.Framework;`npublic class T { [Test] public void Fact1() { } [TestCase(1)] [TestCase(2)] public void Theory1(int x) { } }" }
            $project = New-TestProject $w "K$kind" 'net11.0' $body $kind
            Check "T10 $kind" (Invoke-Run $w @('-Project', $project)) 0 '' 3
        }
        $fail = New-TestProject $w 'Failing' 'net10.0;net11.0' '    [TestMethod] public void Breaks() { if (typeof(string).Assembly.GetName().Version!.Major == 10) Assert.Fail("intentional"); }'
        $value = Invoke-Run $w @('-Project', $fail)
        Record 'T14 failing TFM keeps native exit' ($value.processExit -eq 1 -and $value.nativeExit -eq 1 -and $value.outcome -eq 'tests_failed') "exit=$($value.processExit) outcome=$($value.outcome)"
    }

    if (Selected 'T11') {
        $w = New-Workspace 'fixed' VSTest
        Write-File (Join-Path $w 'fixed.runsettings') '<RunSettings><LoggerRunSettings><Loggers><Logger friendlyName="trx"><Configuration><LogFileName>fixed.trx</LogFileName></Configuration></Logger></Loggers></LoggerRunSettings></RunSettings>'
        $a = New-TestProject $w 'A' 'net11.0' (Passing 'OnlyA')
        $multi = New-TestProject $w 'M' 'net10.0;net11.0' (Passing 'OnlyM')
        $b = New-TestProject $w 'B' 'net11.0' (Passing 'OnlyB')
        $slnx = New-Solution $w 'All' @($multi, $b)
        $shared = Join-Path $w 'shared'
        $settings = @('-ResultsDirectory', $shared, '-DotnetArgs', "--settings:$(Join-Path $w 'fixed.runsettings')")
        foreach ($verbosity in 'quiet', 'normal') {
            Check "T11 stale fixed file first $verbosity" (Invoke-Run $w (@('-Project', $a) + $settings)) 0 '' 1 'OnlyA'
            Check "T11 stale fixed file repeat $verbosity" (Invoke-Run $w (@('-Project', $a) + $settings)) 0 '' 1 'OnlyA'
        }
        Check 'T11 three executions into one file' (Invoke-Run $w (@('-Project', $slnx) + $settings)) 2 'report_set_incomplete'
        Check 'T11 same name in separate directories' (Invoke-Run $w @('-Project', $slnx)) 0 '' 3
    }

    if (Selected 'T13') {
        foreach ($version in @($Sdk10, $sdk)) {
            $major = $version.Split('.')[0]
            if ($installed -notcontains $version -and $version -eq $Sdk10) { Record "T13 SDK $version" $false 'SDK is not installed; pass -Sdk10 <version>'; continue }
            $w = New-Workspace "collision$major" MTP $version
            $framework = 'net10.0'
            $a = New-TestProject $w 'A' $framework (Passing 'OnlyA') mtp 'Same'
            $c = New-TestProject $w 'C' $framework (Passing 'OnlyC') mtp 'Same'
            $slnx = New-Solution $w 'AC' @($a, $c)
            Check "T13 SDK $major flat collision" (Invoke-Run $w @('-Project', $slnx)) 2 'report_set_incomplete'
            Check "T13 SDK $major per-module" (Invoke-Run $w @('-Project', $slnx, '-DotnetArgs', '--results-directory-layout', '-DotnetArgs', 'per-module')) 0 '' 2 'OnlyA', 'OnlyC'
            # The summary header and counters differ between SDKs for skipped and failing runs.
            $skipped = New-TestProject $w 'S' $framework '    [TestMethod, Ignore] public void Ignored() { }' mtp
            Check "T13 SDK $major all skipped" (Invoke-Run $w @('-Project', $skipped)) 0 '' 1
            $mixed = New-TestProject $w 'F' $framework "$(Passing 'P')`n    [TestMethod] public void Breaks() => Assert.Fail(`"x`");`n    [TestMethod] public void Unsure() => Assert.Inconclusive(`"x`");`n    [TestMethod, Ignore] public void Ignored() { }" mtp
            $value = Invoke-Run $w @('-Project', $mixed)
            # MTP records its own nonzero exit as a run error, so that stays the first cause.
            Record "T13 SDK $major failing summary matches" ($value.processExit -ne 0 -and $value.processExit -eq $value.nativeExit -and $value.causes -contains 'tests_failed' -and !$value.reportErrors -and $value.total -eq 4) "exit=$($value.processExit) causes=$($value.causes -join ',') errors=$($value.reportErrors -join ',') total=$($value.total)"
        }
    }

    if (Selected 'T14') {
        $w = New-Workspace 'mtp14' MTP
        $a = New-TestProject $w 'A' 'net11.0' "$(Passing 'OnlyA')`n    [TestMethod, Ignore] public void Ignored() { }" mtp
        $b = New-TestProject $w 'B' 'net11.0' (Passing 'OnlyB') mtp
        $slnx = New-Solution $w 'All' @($a, $b)
        Check 'T14 MTP skip allowed' (Invoke-Run $w @('-Project', $a)) 0 '' 2
        Check 'T14 MTP skip rejected' (Invoke-Run $w @('-Project', $a, '-FailOnSkipped')) 1
        $value = Invoke-Run $w @('-Project', $slnx, '-Filter', 'Name=OnlyB')
        Check 'T14 MTP partial solution filter' $value 2 'no_tests'
        $value = Invoke-Run $w @('-Project', $b, '-Filter', 'Name=Missing')
        Record 'T14 MTP empty filter' ($value.processExit -ne 0 -and $value.status -ne 'pass') "exit=$($value.processExit) outcome=$($value.outcome)"
        $retry = New-TestProject $w 'R' 'net11.0' '    [TestMethod] public void Flaky() { var marker = System.Environment.GetEnvironmentVariable("DOTCHECK_RETRY_MARKER")!; if (!System.IO.File.Exists(marker)) { System.IO.File.WriteAllText(marker, "x"); Assert.Fail("first attempt"); } }' mtp '' '<PropertyGroup><EnableMicrosoftTestingExtensionsRetry>true</EnableMicrosoftTestingExtensionsRetry></PropertyGroup>'
        $env:DOTCHECK_RETRY_MARKER = Join-Path $w 'retry.marker'
        try {
            $value = Invoke-Run $w @('-Project', $retry, '-DotnetArgs', '--retry-failed-tests', '-DotnetArgs', '2')
            Record 'T14 MTP retry is not a silent pass' ((Test-Path -LiteralPath $env:DOTCHECK_RETRY_MARKER) -and $value.processExit -ne 0 -and $value.status -ne 'pass') "exit=$($value.processExit) native=$($value.nativeExit) outcome=$($value.outcome) errors=$($value.reportErrors -join ',') total=$($value.total) reports=$(@($value.reports).Count)"
        } finally { Remove-Item Env:DOTCHECK_RETRY_MARKER }
    }

    if (Selected 'T15') {
        $w = New-Workspace 'e1' VSTest
        Write-File (Join-Path $w 'fixed.runsettings') '<RunSettings><LoggerRunSettings><Loggers><Logger friendlyName="trx"><Configuration><LogFileName>fixed.trx</LogFileName></Configuration></Logger></Loggers></LoggerRunSettings></RunSettings>'
        $wait = 'var end=System.DateTime.UtcNow.AddSeconds(90); while(!System.IO.File.Exists(Marker) &amp;&amp; System.DateTime.UtcNow&lt;end) System.Threading.Thread.Sleep(25);'
        $barrier = "<UsingTask TaskName=`"WaitForMarker`" TaskFactory=`"RoslynCodeTaskFactory`" AssemblyFile=`"`$(MSBuildToolsPath)\Microsoft.Build.Tasks.Core.dll`"><ParameterGroup><Marker ParameterType=`"System.String`" Required=`"true`" /></ParameterGroup><Task><Code Type=`"Fragment`" Language=`"cs`">$wait</Code></Task></UsingTask><Target Name=`"Barrier`" AfterTargets=`"VSTest`" Condition=`"'`$(DOTCHECK_E1_MARKER)' != ''`"><WaitForMarker Marker=`"`$(DOTCHECK_E1_MARKER)`" /></Target>"
        $a = New-TestProject $w 'A' 'net11.0' (Passing 'OnlyA') vstest '' $barrier
        $b = New-TestProject $w 'B' 'net11.0' (Passing 'OnlyB')
        Build $w $a
        Build $w $b
        $settings = Join-Path $w 'fixed.runsettings'
        foreach ($shared in $true, $false) {
            $label = if ($shared) { 'shared' } else { 'separate' }
            $ours = Join-Path $w "$label-a"
            $theirs = if ($shared) { $ours } else { Join-Path $w "$label-b" }
            $marker = Join-Path $w "$label.marker"
            $journal = Join-Path $w "$label.jsonl"
            $env:DOTCHECK_E1_MARKER = $marker
            try {
                $run = Start-Owned $Tool @('-Run', '-Project', $a, '-Configuration', 'Release', '-NoBuild', '-NoRestore', '-ResultsDirectory', $ours, '-JournalPath', $journal, '-Reason', 'e1', '-Json', '-DotnetArgs', "--settings:$settings") $w
            } finally { Remove-Item Env:DOTCHECK_E1_MARKER }
            try {
                if (!(Wait-File (Join-Path $ours 'fixed.trx'))) { throw 'E1 order not established: A wrote no report' }
                $other = Complete-Owned (Start-Owned 'dotnet' @('test', $b, '-c', 'Release', '--no-build', '--logger', 'trx', '--settings', $settings, '--results-directory', $theirs) $w)
                $stillWaiting = !$run.Process.HasExited
            } finally { Set-Content -LiteralPath $marker -Value 'go' }
            $done = Complete-Owned $run
            $value = Read-Result $done.Text $done.Exit
            if (!$stillWaiting -or $other.Exit) { Record "T15 $label" $false "undetermined order waiting=$stillWaiting competitor=$($other.Exit)"; continue }
            if ($shared) {
                Check 'T15 shared fixed.trx is rejected' $value 2 'report_set_incomplete' $null 'OnlyB'
                Push-Location $w
                try { $replay = & $Tool -RunId $value.runId -JournalPath $journal -Json | ConvertFrom-Json } finally { Pop-Location }
                Record 'T15 replay keeps rejection' ($replay.exit -eq 2 -and $replay.fact -eq 'report_set_incomplete') "exit=$($replay.exit) fact=$($replay.fact)"
            } else {
                Check 'T15 separate directories' $value 0 '' 1 'OnlyA'
            }
        }
    }

    if (Selected 'T16') {
        $w = New-Workspace 'e2' MTP
        $slow = '    [TestMethod] public void OwnSlow() => System.Threading.Thread.Sleep(10000);'
        $fast = New-TestProject (Join-Path $w 'one') 'Fast' 'net11.0' "$(Passing 'OwnFast')`n$(Passing 'OtherFilter')" mtp
        $slowProject = New-TestProject (Join-Path $w 'one') 'Slow' 'net11.0' $slow mtp
        $other = New-TestProject (Join-Path $w 'two') 'Fast' 'net11.0' (Passing 'OtherFast') mtp
        $slnx = New-Solution (Join-Path $w 'one') 'S' @($fast, $slowProject)
        Build $w $slnx
        Build $w $other
        $cases = @(
            @{ Id = 'T16 default, other project'; Explicit = $false; Competitor = $other; Filter = @() }
            @{ Id = 'T16 shared, other project'; Explicit = $true; Competitor = $other; Filter = @() }
            @{ Id = 'T16 boundary shared, same assembly and other filter'; Explicit = $true; Competitor = $fast; Filter = @('--filter', 'Name=OtherFilter') }
        )
        $number = 0
        foreach ($case in $cases) {
            $number++
            $shared = Join-Path $w "shared$number"
            $arguments = @('-Run', '-Project', $slnx, '-Configuration', 'Release', '-NoBuild', '-NoRestore', '-Json', '-Filter', 'Name~Own')
            if ($case.Explicit) { $arguments += '-ResultsDirectory', $shared }
            $before = @(Get-ChildItem -LiteralPath ([IO.Path]::GetTempPath()) -Directory -Filter 'dotcheck-*' | ForEach-Object FullName)
            $run = Start-Owned $Tool $arguments $w
            # Wait until our fast module has written its report, then let the competitor write.
            $watch = [Diagnostics.Stopwatch]::StartNew()
            $written = $null
            while (!$written -and $watch.Elapsed.TotalSeconds -lt 60 -and !$run.Process.HasExited) {
                $directories = if ($case.Explicit) { @($shared) } else { @(Get-ChildItem -LiteralPath ([IO.Path]::GetTempPath()) -Directory -Filter 'dotcheck-*' | ForEach-Object FullName | Where-Object { $_ -notin $before }) }
                $written = $directories | ForEach-Object { Join-Path $_ 'Fast_net11.0_x64.trx' } | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
                if (!$written) { Start-Sleep -Milliseconds 25 }
            }
            Start-Sleep -Milliseconds 300
            $filter = $case.Filter
            $competitor = Complete-Owned (Start-Owned 'dotnet' (@('test', '--project', $case.Competitor, '-c', 'Release', '--no-build', '--results-directory', $shared, '--', '--report-trx') + $filter) $w)
            $stillRunning = !$run.Process.HasExited
            $done = Complete-Owned $run
            $value = Read-Result $done.Text $done.Exit
            if (!$written -or !$stillRunning -or $competitor.Exit) { Record $case.Id $false "undetermined order written=$([bool]$written) running=$stillRunning competitor=$($competitor.Exit)"; continue }
            if (!$case.Explicit) { Check $case.Id $value 0 '' 2 'OwnFast', 'OwnSlow' }
            elseif ($case.Competitor -eq $other) { Check $case.Id $value 2 'report_set_incomplete' }
            else { Record $case.Id $true "documented boundary: exit=$($value.processExit) names=$($value.names -join ',')" }
        }
    }

    "runnerSmoke failed=$failed total=$($results.Count) sdk=$sdk sdk10=$Sdk10 evidence=$root"
    if ($failed) { exit 1 }
} finally {
    foreach ($process in $processes) { if (!$process.HasExited) { $process.Kill($true); [void]$process.WaitForExit(5000) }; $process.Dispose() }
    foreach ($report in $temporary) {
        $directory = Split-Path $report
        while ((Split-Path $directory) -ne [IO.Path]::GetTempPath().TrimEnd('\', '/') -and (Split-Path $directory)) { $directory = Split-Path $directory }
        if ((Split-Path $directory -Leaf) -like 'dotcheck-*' -and (Test-Path -LiteralPath $directory)) { Remove-Item -LiteralPath $directory -Recurse -Force }
    }
}
