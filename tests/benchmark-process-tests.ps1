#requires -Version 7.0
param([switch]$OwnedWorker, [string]$Signal, [switch]$Owner)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'benchmark-process.ps1')
$pwsh = Join-Path $PSHOME 'pwsh.exe'
if ($OwnedWorker) {
    if ([Console]::ReadLine() -cne 'go') { exit 2 }
    $child = Start-Process -FilePath $pwsh -ArgumentList '-NoProfile -Command Start-Sleep -Seconds 30' -WindowStyle Hidden -PassThru
    [IO.File]::WriteAllText($Signal, [string]$child.Id)
    $child.WaitForExit()
    exit 0
}
if ($Owner) { exit (Invoke-BenchmarkWorker $PSCommandPath @('-Signal',$Signal)) }

$root = Join-Path (Join-Path $PSScriptRoot '../evidence') ('benchmark-test-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($root)
$controller = $null
$childProcess = $null
try {
    $artifact = Join-Path $root 'check[fixture].zip'
    [IO.File]::WriteAllText($artifact, 'abc')
    $hash = 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad'
    Assert-BenchmarkSha256 $artifact $hash
    [IO.File]::AppendAllText($artifact, 'x')
    $rejected = $false
    try { Assert-BenchmarkSha256 $artifact $hash } catch { $rejected = $true }
    if (!$rejected) { throw 'Tampered artifact admitted' }

    $streams = Measure-Command $pwsh @('-NoProfile','-Command','[Console]::Write("a" + [char]13 + [char]10); [Console]::Error.Write("b"); exit 7') $root 10000
    if ($streams.exit -ne 7 -or $streams.stdoutBytes -ne 3 -or $streams.stderrBytes -ne 1 -or
        $streams.stdout -cne "a`r`n" -or $streams.stderr -cne 'b') { throw 'Capture changed raw stream boundaries' }

    $timeout = Measure-Command $pwsh @('-NoProfile','-Command','Start-Sleep -Seconds 20') $root 1000
    if (!$timeout.terminated -or $timeout.elapsedMs -gt 7000) { throw 'Timeout was not bounded' }

    $captureFailed = $false
    try {
        $null = Measure-Command $pwsh @('-NoProfile','-Command','[Console]::Write("a" * 9000000)') $root 10000
    } catch { $captureFailed = $_.Exception.ToString().Contains('capture limit') }
    if (!$captureFailed) { throw 'Over-limit stream accepted' }

    $signal = Join-Path $root 'child.pid'
    $start = [Diagnostics.ProcessStartInfo]::new($pwsh)
    $start.UseShellExecute = $false
    foreach ($arg in @('-NoProfile','-File',$PSCommandPath,'-Owner','-Signal',$signal)) { $start.ArgumentList.Add($arg) }
    $controller = [Diagnostics.Process]::Start($start)
    $timer = [Diagnostics.Stopwatch]::StartNew()
    while (!(Test-Path -LiteralPath $signal) -and $timer.ElapsedMilliseconds -lt 10000 -and !$controller.HasExited) { Start-Sleep -Milliseconds 25 }
    $childProcess = [Diagnostics.Process]::GetProcessById([int][IO.File]::ReadAllText($signal))
    $controller.Kill()
    if (!$controller.WaitForExit(5000) -or !$childProcess.WaitForExit(5000)) { throw 'Owned descendant survived controller death' }
    'PASS benchmark SHA-256, byte capture, timeout, capture limit and owner death'
} finally {
    if ($controller) {
        if (!$controller.HasExited) { $controller.Kill($true); [void]$controller.WaitForExit(5000) }
        $controller.Dispose()
    }
    if ($childProcess) { $childProcess.Dispose() }
    $rootPath = [IO.Path]::GetFullPath($root)
    $parentPath = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../evidence'))
    if ([IO.Path]::GetDirectoryName($rootPath) -eq $parentPath -and [IO.Path]::GetFileName($rootPath) -match '^benchmark-test-[a-f0-9]{32}$') {
        Remove-Item -LiteralPath $rootPath -Recurse -Force
    }
}
