#requires -Version 7.0
if (!('BenchmarkCapture' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Threading;
using System.Threading.Tasks;

public static class BenchmarkCapture
{
    public static async Task<byte[]> Read(Stream stream, CancellationToken token)
    {
        using var buffer = new MemoryStream();
        var chunk = new byte[16384];
        int count;
        while ((count = await stream.ReadAsync(chunk.AsMemory(), token).ConfigureAwait(false)) != 0)
        {
            if (buffer.Length + count > 8 * 1024 * 1024)
                throw new IOException("Synthetic benchmark exceeded its per-stream capture limit");
            buffer.Write(chunk, 0, count);
        }
        return buffer.ToArray();
    }
}
'@
}

function Measure-Command([string]$Exe, [string[]]$Arguments, [string]$WorkingDirectory, [int]$TimeoutMs, [switch]$SampleMemory) {
    $psi = [Diagnostics.ProcessStartInfo]::new($Exe)
    $psi.UseShellExecute = $false
    $psi.WorkingDirectory = $WorkingDirectory
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.Environment['DOTNET_CLI_UI_LANGUAGE'] = 'en'
    $psi.Environment['DOTNET_CLI_USE_MSBUILD_SERVER'] = '0'
    $psi.Environment['MSBUILDDISABLENODEREUSE'] = '1'
    foreach ($argument in $Arguments) { $psi.ArgumentList.Add($argument) }
    $process = [Diagnostics.Process]::new()
    $process.StartInfo = $psi
    $cancel = [Threading.CancellationTokenSource]::new()
    $started = $terminated = $false
    $peak = $null
    try {
        $time = [Diagnostics.Stopwatch]::StartNew()
        $started = $process.Start()
        $stdoutTask = [BenchmarkCapture]::Read($process.StandardOutput.BaseStream, $cancel.Token)
        $stderrTask = [BenchmarkCapture]::Read($process.StandardError.BaseStream, $cancel.Token)
        while (!$process.WaitForExit(2)) {
            if ($stdoutTask.IsFaulted) { $null = $stdoutTask.GetAwaiter().GetResult() }
            if ($stderrTask.IsFaulted) { $null = $stderrTask.GetAwaiter().GetResult() }
            if ($SampleMemory) {
                try { $process.Refresh(); $peak = [math]::Max([long]$peak, $process.PeakWorkingSet64) }
                catch { if (!$process.HasExited) { throw } }
            }
            if ($time.ElapsedMilliseconds -ge $TimeoutMs) {
                try { $process.Kill($true); $terminated = $true }
                catch [InvalidOperationException] { if (!$process.HasExited) { throw } }
                if (!$process.WaitForExit(5000)) { throw 'Synthetic benchmark process did not exit' }
                break
            }
        }
        if (![Threading.Tasks.Task]::WaitAll([Threading.Tasks.Task[]]@($stdoutTask, $stderrTask), 5000)) {
            throw 'Synthetic benchmark streams did not drain'
        }
        $time.Stop()
        $utf8 = [Text.UTF8Encoding]::new($false, $true)
        $outBytes = $stdoutTask.GetAwaiter().GetResult()
        $errBytes = $stderrTask.GetAwaiter().GetResult()
        return @{ exit=$process.ExitCode; terminated=$terminated; elapsedMs=$time.Elapsed.TotalMilliseconds
            stdoutBytes=$outBytes.Length; stderrBytes=$errBytes.Length; bytes=$outBytes.Length+$errBytes.Length
            stdout=$utf8.GetString($outBytes); stderr=$utf8.GetString($errBytes)
            peakRootBytes=$(if ($peak -gt 0) { $peak }) }
    } finally {
        $cancel.Cancel()
        if ($started -and !$process.HasExited) {
            $process.Kill($true)
            [void]$process.WaitForExit(5000)
        }
        $process.Dispose()
        $cancel.Dispose()
    }
}
