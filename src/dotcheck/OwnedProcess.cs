using System.Diagnostics;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace Dotcheck;

// The worker cannot launch native code before the parent assigns it to a kill-on-close job.
// If the owner dies before assignment, stdin closes and the worker exits without spawning.
internal sealed partial class OwnedProcess : IDisposable
{
    private const uint KillOnJobClose = 0x2000;
    private const int ExtendedLimitInformation = 9;
    private const int BasicAccountingInformation = 1;
    private readonly SafeFileHandle? _job;
    private readonly LinuxOwnedProcess? _linux;
    public Process Process
    {
        get;
    }
    public static string? FindOnPath(string name)
    {
        bool linux = OperatingSystem.IsLinux();
        foreach (string dir in (Environment.GetEnvironmentVariable("PATH") ?? "").Split(Path.PathSeparator))
        {
            if (linux ? dir.Length == 0 : string.IsNullOrWhiteSpace(dir))
            {
                continue;
            }

            string path = Path.Combine(linux ? dir : dir.Trim('"'), name);
            if (File.Exists(path) && (!linux || LinuxOwnedProcess.CanExecute(path)))
            {
                return Path.GetFullPath(path);
            }
        }
        return null;
    }

    public OwnedProcess(ProcessStartInfo native, string? cleanupLease = null, CancellationToken startupCancellation = default)
    {
        if (OperatingSystem.IsLinux() && RuntimeInformation.ProcessArchitecture == Architecture.X64)
        {
            _linux = new(native, cleanupLease, startupCancellation);
            Process = _linux.Process;
            return;
        }

        if (!OperatingSystem.IsWindows())
        {
            throw new CliError("runner_windows_only");
        }

        _job = CreateJobObject(IntPtr.Zero, null);
        if (_job.IsInvalid)
        {
            _job.Dispose();
            throw new CliError("owned_job_creation_failed");
        }
        var info = new ExtendedLimit { Basic = new BasicLimit { Flags = KillOnJobClose } };
        if (!SetInformationJobObject(_job, ExtendedLimitInformation, ref info, (uint)Marshal.SizeOf<ExtendedLimit>()))
        {
            _job.Dispose();
            throw new CliError("owned_job_creation_failed");
        }
        Process = new Process();
        try
        {
            Process.StartInfo = WorkerStartInfo(native, "--internal-worker");
            if (!Process.Start())
            {
                throw new CliError("cannot_run_dotnet");
            }

            if (!AssignProcessToJobObject(_job, Process.SafeHandle))
            {
                throw new CliError("owned_job_assignment_failed");
            }

            Process.StandardInput.WriteLine("go");
            Process.StandardInput.Flush();
            Process.StandardInput.Close();
        }
        catch
        {
            try
            {
                Process.StandardInput.Close();
                if (!Process.WaitForExit(1000))
                {
                    Process.Kill();
                    Process.WaitForExit(1000);
                }
            }
            catch { }
            Process.Dispose();
            _job.Dispose();
            throw;
        }
    }

    internal static ProcessStartInfo WorkerStartInfo(ProcessStartInfo native, string mode, params string[] control)
    {
        var psi = new ProcessStartInfo(Environment.ProcessPath!) { UseShellExecute = false, CreateNoWindow = true, RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true, WorkingDirectory = native.WorkingDirectory };
        // Also supports invoking the framework-dependent DLL through dotnet.
        if (string.Equals(Path.GetFileNameWithoutExtension(Environment.ProcessPath), "dotnet", StringComparison.OrdinalIgnoreCase))
        {
            psi.ArgumentList.Add(Path.Combine(AppContext.BaseDirectory, "dotcheck.dll"));
        }
        psi.ArgumentList.Add(mode);
        foreach (string value in control)
            psi.ArgumentList.Add(value);
        psi.ArgumentList.Add(native.FileName);
        foreach (string argument in native.ArgumentList)
            psi.ArgumentList.Add(argument);
        psi.Environment.Clear();
        foreach (var (key, value) in native.Environment)
            psi.Environment[key] = value;
        return psi;
    }

    public bool WaitForExit(int milliseconds) => _linux?.WaitForExit(milliseconds) ?? Process.WaitForExit(milliseconds);
    public Task WaitForExitAsync(CancellationToken token) => _linux?.WaitForExitAsync(token) ?? Process.WaitForExitAsync(token);
    public int ExitCode => _linux?.ExitCode ?? Process.ExitCode;

    public bool StopAndWait()
    {
        if (_linux != null)
            return _linux.StopAndWait();
        if (!TerminateJobObject(_job!, 1))
        {
            return false;
        }

        var timer = Stopwatch.StartNew();
        do
        {
            if (!QueryInformationJobObject(_job!, BasicAccountingInformation, out Accounting data, (uint)Marshal.SizeOf<Accounting>(), IntPtr.Zero))
            {
                return false;
            }

            if (data.ActiveProcesses == 0)
            {
                return true;
            }

            Thread.Sleep(10);
        } while (timer.ElapsedMilliseconds < 5000);
        return false;
    }
    public void Dispose()
    {
        _linux?.Dispose();
        _job?.Dispose();
        Process.Dispose();
    }
    public static int Worker(string[] args)
    {
        try
        {
            // A bounded handshake also prevents an accidentally invoked worker from staying alive.
            var handshake = Console.In.ReadLineAsync();
            if (!handshake.Wait(10000) || handshake.Result != "go" || args.Length == 0)
            {
                return 2;
            }

            var psi = new ProcessStartInfo(args[0]) { UseShellExecute = false, CreateNoWindow = true, RedirectStandardInput = true };
            foreach (var a in args[1..])
            {
                psi.ArgumentList.Add(a);
            }

            using var child = Process.Start(psi)!;
            child.StandardInput.Close();
            child.WaitForExit();
            return child.ExitCode;
        }
        catch { return 2; }
    }
    [StructLayout(LayoutKind.Sequential)]
    private struct BasicLimit
    {
        public long ProcessTime, JobTime; public uint Flags; public nuint MinimumWorkingSet, MaximumWorkingSet; public uint ActiveLimit; public nuint Affinity; public uint Priority, Scheduling;
    }
    [StructLayout(LayoutKind.Sequential)]
    private struct IoCounters
    {
        public ulong ReadOps, WriteOps, OtherOps, ReadBytes, WriteBytes, OtherBytes;
    }
    [StructLayout(LayoutKind.Sequential)]
    private struct ExtendedLimit
    {
        public BasicLimit Basic; public IoCounters Io; public nuint ProcessMemory, JobMemory, PeakProcessMemory, PeakJobMemory;
    }
    [StructLayout(LayoutKind.Sequential)]
    private struct Accounting
    {
        public long UserTime, KernelTime, PeriodUser, PeriodKernel; public uint PageFaults, TotalProcesses, ActiveProcesses, TerminatedProcesses;
    }
    [LibraryImport("kernel32.dll", EntryPoint = "CreateJobObjectW", StringMarshalling = StringMarshalling.Utf16, SetLastError = true)]
    private static partial SafeFileHandle CreateJobObject(IntPtr attributes, string? name);

    [LibraryImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool SetInformationJobObject(SafeFileHandle job, int infoClass, ref ExtendedLimit info, uint length);

    [LibraryImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool AssignProcessToJobObject(SafeFileHandle job, SafeProcessHandle process);

    [LibraryImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool TerminateJobObject(SafeFileHandle job, uint exit);

    [LibraryImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool QueryInformationJobObject(SafeFileHandle job, int infoClass, out Accounting data, uint length, IntPtr returned);
}
