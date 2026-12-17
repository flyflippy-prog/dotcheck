using System.Buffers.Binary;
using System.Collections;
using System.Diagnostics;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace Dotcheck;

internal sealed partial class LinuxOwnedProcess : IDisposable
{
    private const string Libc = "libc";
    private const int ChildSubreaper = 36, NoChildren = 10, Interrupted = 4, NoSuchProcess = 3, KillSignal = 9;
    private const int SocketLevel = 1, PeerCredentials = 17;
    private const int CurrentDirectory = -100, ExecutePermission = 1, EffectiveIds = 0x200;

    private enum Startup : byte
    {
        Ready = 1, Session, Subreaper, Wait, PidFdOpen, PidFdSignal
    }

    private readonly Socket _socket;
    private readonly NetworkStream _control;
    private readonly Task<int> _nativeExit;
    private readonly Task<bool> _cleaned;
    public Process Process
    {
        get;
    }
    public int ExitCode => _nativeExit.GetAwaiter().GetResult();

    public LinuxOwnedProcess(ProcessStartInfo native, string? cleanupLease, CancellationToken startupCancellation)
    {
        string address = "\0dotcheck-" + Guid.NewGuid().ToString("N");
        Process = new()
        {
            StartInfo = OwnedProcess.WorkerStartInfo(native, "--internal-linux-worker",
            address[1..], Environment.ProcessId.ToString(System.Globalization.CultureInfo.InvariantCulture), cleanupLease ?? "")
        };
        Socket? accepted = null;
        try
        {
            using var listener = new Socket(AddressFamily.Unix, SocketType.Stream, ProtocolType.Unspecified);
            listener.Bind(new UnixDomainSocketEndPoint(address));
            listener.Listen(1);
            if (!Process.Start())
                throw new CliError("owned_worker_start_failed");
            Process.StandardInput.Close();
            using var deadline = CancellationTokenSource.CreateLinkedTokenSource(startupCancellation);
            deadline.CancelAfter(3000);
            accepted = listener.AcceptAsync(deadline.Token).AsTask().GetAwaiter().GetResult();
            if (PeerPid(accepted) != Process.Id)
                throw new CliError("owned_worker_start_failed");
            _socket = accepted;
            _control = new NetworkStream(_socket);
            byte[] ready = new byte[1];
            _control.ReadExactlyAsync(ready, deadline.Token).AsTask().GetAwaiter().GetResult();
            if ((Startup)ready[0] != Startup.Ready)
                throw new CliError((Startup)ready[0] switch
                {
                    Startup.Session => "owned_worker_setsid_failed",
                    Startup.Subreaper => "owned_worker_subreaper_failed",
                    Startup.Wait => "owned_worker_waitpid_failed",
                    Startup.PidFdOpen => "owned_worker_pidfd_open_failed",
                    Startup.PidFdSignal => "owned_worker_pidfd_send_signal_failed",
                    _ => "owned_worker_start_failed"
                });
            deadline.Token.ThrowIfCancellationRequested();
            _control.WriteByte(1);
            _nativeExit = ReadExit();
            _cleaned = ReadCleanup();
        }
        catch (Exception e)
        {
            // Closing the control channel aborts the worker even if go reached it.
            accepted?.Dispose();
            Process.Dispose();
            if (e is IOException or SocketException or System.ComponentModel.Win32Exception ||
                e is OperationCanceledException && !startupCancellation.IsCancellationRequested)
                throw new CliError("owned_worker_start_failed");
            throw;
        }
    }

    private async Task<int> ReadExit()
    {
        byte[] frame = new byte[4];
        try
        {
            await _control.ReadExactlyAsync(frame).ConfigureAwait(false);
            return BinaryPrimitives.ReadInt32LittleEndian(frame);
        }
        catch (IOException) { return 2; }
    }

    private async Task<bool> ReadCleanup()
    {
        await _nativeExit.ConfigureAwait(false);
        byte[] frame = new byte[1];
        try
        {
            await _control.ReadExactlyAsync(frame).ConfigureAwait(false);
            return frame[0] == 1;
        }
        catch (IOException) { return false; }
    }

    public bool WaitForExit(int milliseconds) => _nativeExit.Wait(milliseconds);
    public Task WaitForExitAsync(CancellationToken token) => _nativeExit.WaitAsync(token);

    public bool StopAndWait()
    {
        var timer = Stopwatch.StartNew();
        try
        {
            _socket.Shutdown(SocketShutdown.Send);
        }
        catch (SocketException) { }
        return _cleaned.Wait(5000) && _cleaned.Result &&
            Process.WaitForExit(Math.Max(0, 5000 - (int)timer.ElapsedMilliseconds));
    }

    public void Dispose()
    {
        _socket.Dispose();
        _control.Dispose();
    }

    internal static bool CanExecute(string path) => AccessAt(CurrentDirectory, path, ExecutePermission, EffectiveIds) == 0;

    private static int PeerPid(Socket socket)
    {
        uint length = 12;
        return GetSocketOption((int)socket.Handle, SocketLevel, PeerCredentials, out var credentials, ref length) == 0
            ? credentials.Pid : -1;
    }

    public static int Worker(string[] args)
    {
        if (args.Length < 4 || !int.TryParse(args[1], out int parent) || parent <= 0)
            return 2;
        try
        {
            using var socket = new Socket(AddressFamily.Unix, SocketType.Stream, ProtocolType.Unspecified);
            socket.Connect(new UnixDomainSocketEndPoint("\0" + args[0]));
            if (PeerPid(socket) != parent)
                return 2;
            using var control = new NetworkStream(socket);
            socket.ReceiveTimeout = 5000;
            Startup startup = CheckStartup();
            if (startup != Startup.Ready)
            {
                control.WriteByte((byte)startup);
                return 2;
            }
            using var lease = args[2] == "" ? null : new NamedLock(args[2], 0, "build_outputs_busy");
            control.WriteByte((byte)Startup.Ready);
            if (control.ReadByte() != 1)
                return 2;
            socket.ReceiveTimeout = 0;
            return RunNative(args[3..], socket, control);
        }
        catch { return 2; }
    }

    private static Startup CheckStartup()
    {
        if (CreateSession() < 0)
            return Startup.Session;
        if (SetSubreaper(ChildSubreaper, 1, 0, 0, 0) != 0)
            return Startup.Subreaper;
        if (!CanWaitForChildren())
            return Startup.Wait;
        using var probe = new SafeFileHandle(PidFdOpen(Environment.ProcessId, 0), true);
        if (probe.IsInvalid)
            return Startup.PidFdOpen;
        return PidFdSignal(probe, 0, 0, 0) == 0 ? Startup.Ready : Startup.PidFdSignal;
    }

    private static bool CanWaitForChildren()
    {
        // The worker has no children before the handshake. Bound retries in case a policy always returns EINTR.
        for (int attempt = 0; attempt < 16; attempt++)
        {
            if (WaitPid(-1, out _, 1) >= 0)
                return false;
            int error = Marshal.GetLastPInvokeError();
            if (error != Interrupted)
                return error == NoChildren;
        }
        return false;
    }

    private static int RunNative(string[] args, Socket socket, NetworkStream control)
    {
        int pid = -1;
        int? exit = null;
        Span<byte> frame = stackalloc byte[4];
        try
        {
            pid = Spawn(args);
            if (pid > 0)
            {
                while (exit == null && !Reap(pid, ref exit) && exit == null &&
                    !socket.Poll(20000, SelectMode.SelectRead))
                {
                    // The parent sends no more bytes after go. Readability means stop or EOF.
                }
            }
        }
        finally
        {
            BinaryPrimitives.WriteInt32LittleEndian(frame, exit ?? 2);
            TryWrite(control, frame);
            var complete = pid < 0 || Clean(pid, ref exit, 4000);
            TryWrite(control, complete ? [(byte)1] : [(byte)0]);
            // Hold the lease after a foreground timeout while any descendant can still write outputs.
            while (!complete)
                complete = Clean(pid, ref exit, 4000);
        }
        return exit ?? 2;
    }

    private static void TryWrite(NetworkStream control, ReadOnlySpan<byte> bytes)
    {
        try
        {
            control.Write(bytes);
        }
        catch (IOException) { }
    }

    // This worker never uses Process to launch a child. It is the only waiter
    // for native and adopted children, including children that become zombies.
    private static bool Reap(int nativePid, ref int? exit)
    {
        while (true)
        {
            int pid = WaitPid(-1, out int status, 1); // WNOHANG
            if (pid == 0)
                return false;
            if (pid < 0)
            {
                int error = Marshal.GetLastPInvokeError();
                if (error == Interrupted)
                    continue;
                return error == NoChildren;
            }
            if (pid == nativePid)
            {
                int signal = status & 127;
                exit = signal == 0 ? (status >> 8) & 255 : 128 + signal;
            }
        }
    }

    private static bool Clean(int nativePid, ref int? exit, int milliseconds)
    {
        var timer = Stopwatch.StartNew();
        do
        {
            if (Reap(nativePid, ref exit))
                return true;
            try
            {
                // Between the scan and pidfd_open this thread does not reap.
                // A direct child that exits therefore keeps its PID as a zombie.
                foreach (string thread in Directory.EnumerateDirectories("/proc/self/task"))
                {
                    string children;
                    try
                    {
                        children = File.ReadAllText(Path.Combine(thread, "children"));
                    }
                    catch (FileNotFoundException) { continue; }
                    catch (DirectoryNotFoundException) { continue; }
                    foreach (string entry in children.Split(' ', StringSplitOptions.RemoveEmptyEntries))
                    {
                        if (!int.TryParse(entry, out int child) || child <= 0)
                            continue;
                        using var handle = new SafeFileHandle(PidFdOpen(child, 0), true);
                        if (!handle.IsInvalid && PidFdSignal(handle, KillSignal, 0, 0) != 0 &&
                            Marshal.GetLastPInvokeError() != NoSuchProcess)
                            break;
                    }
                }
            }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
            Thread.Sleep(20);
        } while (timer.ElapsedMilliseconds < milliseconds);
        return false;
    }

    private static int Spawn(string[] args)
    {
        string[] environment = Environment.GetEnvironmentVariables().Cast<DictionaryEntry>()
            .Select(pair => $"{pair.Key}={pair.Value}").ToArray();
        return WithUtf8Vector(args, argv => WithUtf8Vector(environment, envp =>
            PosixSpawn(out int pid, args[0], 0, 0, argv, envp) == 0 ? pid : -1));
    }

    private static int WithUtf8Vector(string[] values, Func<nint, int> invoke)
    {
        var entries = new nint[values.Length + 1];
        nint vector = Marshal.AllocHGlobal(entries.Length * IntPtr.Size);
        try
        {
            for (int i = 0; i < values.Length; i++)
                entries[i] = Marshal.StringToCoTaskMemUTF8(values[i]);
            Marshal.Copy(entries, 0, vector, entries.Length);
            return invoke(vector);
        }
        finally
        {
            foreach (nint entry in entries)
                Marshal.FreeCoTaskMem(entry);
            Marshal.FreeHGlobal(vector);
        }
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct Credentials
    {
        public int Pid; public uint Uid, Gid;
    }

    [LibraryImport(Libc, EntryPoint = "getsockopt")]
    private static partial int GetSocketOption(int socket, int level, int name, out Credentials value, ref uint size);
    [LibraryImport(Libc, EntryPoint = "setsid")]
    private static partial int CreateSession();
    [LibraryImport(Libc, EntryPoint = "faccessat", StringMarshalling = StringMarshalling.Utf8)]
    private static partial int AccessAt(int directory, string path, int mode, int flags);
    [LibraryImport(Libc, EntryPoint = "prctl")]
    private static partial int SetSubreaper(int option, nuint arg, nuint arg3, nuint arg4, nuint arg5);
    [LibraryImport(Libc, EntryPoint = "pidfd_open", SetLastError = true)]
    private static partial int PidFdOpen(int pid, uint flags);
    [LibraryImport(Libc, EntryPoint = "pidfd_send_signal", SetLastError = true)]
    private static partial int PidFdSignal(SafeFileHandle fd, int signal, nint info, uint flags);
    [LibraryImport(Libc, EntryPoint = "waitpid", SetLastError = true)]
    private static partial int WaitPid(int pid, out int status, int flags);
    [LibraryImport(Libc, EntryPoint = "posix_spawn", StringMarshalling = StringMarshalling.Utf8)]
    private static partial int PosixSpawn(out int pid, string path, nint fileActions, nint attributes, nint argv, nint envp);
}
