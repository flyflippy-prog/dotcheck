using System.Text;
using System.Security.Cryptography;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace Dotcheck;

// Only completed, automatically allocated MTP directories are eligible.
// The marker is evidence for comparison, never a source of deletion paths.
internal static partial class TemporaryReports
{
    private const string Prefix = "dotcheck-mtp-";
    private const string Marker = ".dotcheck-completed-v3";
    private const int MaxMarkerBytes = 1024 * 1024;
    private static readonly TimeSpan Retention = TimeSpan.FromDays(7);

    public static string Create(CancellationToken cancellation)
    {
        var current = Directory.CreateTempSubdirectory(Prefix);
        try
        {
            var parent = current.Parent!;
            for (var ancestor = parent; ancestor != null; ancestor = ancestor.Parent)
            {
                if (IsLink(ancestor))
                    return current.FullName;
            }

            using var sweep = new NamedLock("dotcheck-expire-" + NamedLock.Key(parent.FullName), 0, "cleanup_busy");
            Sweep(parent, current.Name, DateTime.UtcNow - Retention, cancellation);
        }
        catch (Exception e) when (Unavailable(e))
        {
            // A busy or inaccessible temp directory must not change the test result.
        }
        return current.FullName;
    }

    internal static void Sweep(DirectoryInfo parent, string current, DateTime cutoff, CancellationToken cancellation, Func<bool>? deadline = null)
    {
        var timer = System.Diagnostics.Stopwatch.StartNew();
        bool Expired() => deadline?.Invoke() ?? timer.Elapsed >= TimeSpan.FromSeconds(2);
        FileInfo? cursor = null;
        string after = "";
        try
        {
            string local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            if (Path.IsPathFullyQualified(local))
            {
                var state = new DirectoryInfo(Path.Combine(local, "dotcheck", "mtp-cleanup"));
                for (var item = state; item != null; item = item.Parent)
                    if (item.Exists && IsLink(item))
                        throw new IOException();
                if (OperatingSystem.IsLinux())
                    Directory.CreateDirectory(state.FullName, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
                else
                    state.Create();
                var candidate = new FileInfo(Path.Combine(state.FullName, NamedLock.Key(parent.FullName) + ".cursor"));
                if (candidate.Exists)
                {
                    if (IsLink(candidate))
                        throw new IOException();
                    using var input = OpenRegular(candidate);
                    Span<byte> bytes = stackalloc byte[129];
                    int length = input.ReadAtLeast(bytes, bytes.Length, false);
                    if (length <= 128)
                    {
                        string value = Encoding.UTF8.GetString(bytes[..length]);
                        if (value.StartsWith(Prefix, StringComparison.Ordinal) && value.Length > Prefix.Length &&
                            Path.GetFileName(value) == value && !value.Any(char.IsControl))
                            after = value;
                    }
                }
                cursor = candidate;
            }
        }
        catch (Exception e) when (Unavailable(e)) { }
        var directories = parent.EnumerateDirectories(Prefix + "*")
    .Where(d => !cancellation.IsCancellationRequested && d.Name != current)
    .OrderBy(d => d.Name, StringComparer.Ordinal).ToArray();
        int start = Array.FindIndex(directories, d => string.CompareOrdinal(d.Name, after) > 0);
        if (start < 0)
            start = 0;
        if (cursor == null && directories.Length != 0)
            start = (int)(DateTime.UtcNow.Ticks / TimeSpan.TicksPerMinute * 32 % directories.Length);
        int attempts = 0;
        string? last = null;
        for (int i = 0; i < directories.Length; i++)
        {
            if (cancellation.IsCancellationRequested || attempts > 0 && Expired())
                break;
            var directory = directories[(start + i) % directories.Length];
            if (TryExpire(directory, cutoff, cancellation, Expired))
                attempts++;
            last = directory.Name;
            if (attempts == 32)
                break;
        }
        if (cursor == null || last == null)
            return;
        if (attempts < 32 && !Expired() && !cancellation.IsCancellationRequested)
        {
            if (cursor.Exists)
                cursor.Delete();
            return;
        }
        string staging = Path.Combine(cursor.DirectoryName!, Path.GetRandomFileName());
        using var output = new FileStream(staging, FileMode.CreateNew, FileAccess.Write, FileShare.None);
        try
        {
            output.Write(Encoding.UTF8.GetBytes(last));
            output.Dispose();
            File.Move(staging, cursor.FullName, overwrite: cursor.Exists);
        }
        finally
        {
            output.Dispose();
            File.Delete(staging);
        }
    }
    public static void Complete(string directory, string[] paths, List<Report>? identities)
    {
        try
        {
            var root = new DirectoryInfo(directory);
            if (IsLink(root))
                return;
            if (paths.Length == 0)
            {
                root.Delete(recursive: false);
                return;
            }
            if (identities == null || identities.Count != paths.Length)
                return;
            var hashes = new Dictionary<string, string>(FilePaths.Comparer);
            foreach (var report in identities)
            {
                if (report.Sha256 == null || !hashes.TryAdd(report.Path, report.Sha256))
                    return;
            }
            var reports = new List<FileInfo>(paths.Length);
            foreach (string path in paths)
            {
                var file = new FileInfo(path);
                if (!FilePaths.Comparer.Equals(file.DirectoryName, root.FullName) || !Eligible(file) || !hashes.ContainsKey(file.FullName))
                    return;
                reports.Add(file);
            }
            var text = new StringBuilder().Append(root.Name).Append((char)10).Append(Guid.NewGuid().ToString("N")).Append((char)10);
            foreach (var file in reports)
            {
                text.Append(Description(file)).Append(hashes[file.FullName]).Append((char)10);
                if (text.Length > MaxMarkerBytes)
                    return;
            }
            byte[] snapshot = Encoding.UTF8.GetBytes(text.ToString());
            if (snapshot.Length > MaxMarkerBytes)
                return;
            string staging = Path.Combine(directory, Marker + ".pending");
            using (var stream = new FileStream(staging, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                stream.Write(snapshot);
            File.Move(staging, Path.Combine(directory, Marker));
        }
        catch (Exception e) when (Unavailable(e))
        {
            // Leave unmarked or incomplete evidence for the user.
        }
    }

    private static bool TryExpire(DirectoryInfo directory, DateTime cutoff, CancellationToken cancellation, Func<bool> expired)
    {
        try
        {
            if (IsLink(directory))
                return false;
            var marker = new FileInfo(Path.Combine(directory.FullName, Marker));
            if (!marker.Exists || IsLink(marker) || marker.LastWriteTimeUtc > cutoff)
                return false;
            Expire(directory, marker, cutoff, cancellation, expired);
        }
        catch (Exception e) when (Unavailable(e))
        {
            // Count inaccessible candidates too, so they cannot stall the sweep.
        }
        return true;
    }

    private static void Expire(DirectoryInfo directory, FileInfo marker, DateTime cutoff, CancellationToken cancellation, Func<bool> expired)
    {
        try
        {
            using (var stream = OpenRegular(marker))
            {
                if (stream.Length > MaxMarkerBytes)
                    return;
                var recorded = new byte[(int)stream.Length];
                stream.ReadExactly(recorded);

                if (marker.LastWriteTimeUtc > cutoff)
                    return;
                var lines = Encoding.UTF8.GetString(recorded).Split((char)10);
                if (lines.Length < 4 || lines.Length > 10003 || lines[0] != directory.Name || lines[^1] != "")
                    return;
                var expected = new Dictionary<string, string>(StringComparer.Ordinal);
                if (!Guid.TryParseExact(lines[1], "N", out var id))
                    return;
                string pending = ".dotcheck-pending-" + id.ToString("N");
                foreach (string line in lines[2..^1])
                {
                    if (line.Length <= 64 || line[^65] != (char)9 || !line[^64..].All(char.IsAsciiHexDigit) ||
                        !expected.TryAdd(line[..^64], line[^64..]))
                        return;
                }

                var reports = new List<FileInfo>();
                foreach (var entry in directory.EnumerateFileSystemInfos())
                {
                    if (entry.Name == Marker || OperatingSystem.IsLinux() && entry.Name == pending && entry is DirectoryInfo)
                        continue;
                    if (entry is not FileInfo file || !Eligible(file) || reports.Count == 10000)
                        return;
                    reports.Add(file);
                }
                if (reports.Any(file => !expected.ContainsKey(Description(file))))
                    return;
                if (OperatingSystem.IsLinux() && !Recover(directory, pending, expected, reports, cancellation))
                    return;
                bool started = false;
                foreach (var file in reports)
                {
                    if (started && expired())
                        return;
                    cancellation.ThrowIfCancellationRequested();
                    started = true;
                    if (!DeleteVerified(file, expected[Description(file)], cancellation, pending))
                        return;
                }
            }
            marker.Delete();
            directory.Delete(recursive: false);
        }
        catch (Exception e) when (Unavailable(e))
        {
            // Another process may be inspecting or removing this directory.
        }
    }

    internal static bool DeleteVerified(FileInfo file, string hash, CancellationToken cancellation, string pending, Action? beforeMove = null, Action? afterMove = null)
    {
        if (OperatingSystem.IsWindows())
        {
            const uint readAndDelete = 0x80010000;
            const uint openExisting = 3, openReparsePoint = 0x00200000;
            using var handle = CreateFile(file.FullName, readAndDelete, 0, IntPtr.Zero, openExisting, openReparsePoint, IntPtr.Zero);
            if (handle.IsInvalid)
                return false;
            using var input = new FileStream(handle, FileAccess.Read);
            if (!Matches(input, hash, cancellation))
                return false;
            // FileDispositionInfo targets the same exclusively opened object.
            cancellation.ThrowIfCancellationRequested();
            int delete = 1;
            return SetFileInformationByHandle(handle, 4, ref delete, sizeof(int));
        }
        if (!OperatingSystem.IsLinux())
            return false;

        // A Linux descriptor does not pin the directory entry. Move the file
        // into a fresh private directory before verifying the object to unlink.
        using (var original = OpenRegular(file))
        {
            if (!Matches(original, hash, cancellation))
                return false;
        }
        beforeMove?.Invoke();
        string staging = Path.Combine(file.DirectoryName!, pending);
        if (Mkdir(staging, 448) != 0)
            return false;
        string owner = Path.Combine(staging, ".owner");
        using (var proof = new FileStream(owner, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            proof.Write(Encoding.ASCII.GetBytes(pending));
        string moved = Path.Combine(staging, file.Name);
        try
        {
            cancellation.ThrowIfCancellationRequested();
            File.Move(file.FullName, moved);
            afterMove?.Invoke();
            var candidate = new FileInfo(moved);
            if (!Eligible(candidate))
                return false;
            using var input = OpenRegular(candidate);
            if (!Matches(input, hash, cancellation))
                return false;
            cancellation.ThrowIfCancellationRequested();
            File.Delete(moved);
            return true;
        }
        finally
        {
            if (File.Exists(moved) || new FileInfo(moved).LinkTarget != null)
                File.Move(moved, file.FullName);
            File.Delete(owner);
            Directory.Delete(staging, recursive: false);
        }
    }

    [LibraryImport("libc", EntryPoint = "mkdir", StringMarshalling = StringMarshalling.Utf8)]
    private static partial int Mkdir(string path, uint mode);

    private static bool Recover(DirectoryInfo directory, string name, Dictionary<string, string> expected,
        List<FileInfo> reports, CancellationToken cancellation)
    {
        var pending = new DirectoryInfo(Path.Combine(directory.FullName, name));
        if (!pending.Exists)
            return true;
        if (!OperatingSystem.IsLinux() || IsLink(pending) || File.GetUnixFileMode(pending.FullName) != (UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute))
            return false;
        var owner = new FileInfo(Path.Combine(pending.FullName, ".owner"));
        if (!owner.Exists || IsLink(owner) || owner.Length != name.Length)
            return false;
        using (var input = OpenRegular(owner))
        {
            Span<byte> proof = stackalloc byte[name.Length];
            input.ReadExactly(proof);
            if (!proof.SequenceEqual(Encoding.ASCII.GetBytes(name)))
                return false;
        }
        var entries = pending.EnumerateFileSystemInfos().Where(f => f.Name != ".owner").Take(2).ToArray();
        if (entries.Length == 1 && entries[0] is FileInfo file && Eligible(file) &&
            expected.TryGetValue(Description(file), out string? hash))
        {
            using var input = OpenRegular(file);
            if (!Matches(input, hash, cancellation))
                return false;
            string original = Path.Combine(directory.FullName, file.Name);
            File.Move(file.FullName, original);
            reports.Add(new FileInfo(original));
        }
        else if (entries.Length != 0)
            return false;
        owner.Delete();
        pending.Delete(recursive: false);
        return true;
    }

    internal static bool Matches(Stream input, string hash, CancellationToken cancellation)
    {
        using var sha = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        Span<byte> buffer = stackalloc byte[8192];
        int count;
        long remaining = input.Length;
        while (remaining > 0 && (count = input.Read(buffer[..(int)Math.Min(remaining, buffer.Length)])) > 0)
        {
            cancellation.ThrowIfCancellationRequested();
            sha.AppendData(buffer[..count]);
            remaining -= count;
        }
        return remaining == 0 && input.ReadByte() == -1 && Convert.ToHexString(sha.GetHashAndReset()) == hash;
    }

    private static FileStream OpenRegular(FileInfo file)
    {
        if (!OperatingSystem.IsLinux())
            return new FileStream(file.FullName, FileMode.Open, FileAccess.Read, FileShare.None);

        // Linux open with O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC. Check the
        // opened object with statx before reading any bytes.
        int fd = Open(file.FullName, 0xA0800);
        if (fd < 0)
            throw new IOException();
        var handle = new SafeFileHandle(fd, true);
        try
        {
            if (Statx(fd, "", 0x1000, 1, out var info) != 0 || (info.Mode & 0xF000) != 0x8000 ||
                Flock(fd, 6) != 0)
                throw new IOException();
            return new FileStream(handle, FileAccess.Read);
        }
        catch
        {
            handle.Dispose();
            throw;
        }
    }

    [StructLayout(LayoutKind.Explicit, Size = 256)]
    private struct StatxInfo
    {
        [FieldOffset(28)] public ushort Mode;
    }

    [LibraryImport("libc", EntryPoint = "open", StringMarshalling = StringMarshalling.Utf8)]
    private static partial int Open(string path, int flags);

    [LibraryImport("libc", EntryPoint = "statx", StringMarshalling = StringMarshalling.Utf8)]
    private static partial int Statx(int fd, string path, int flags, uint mask, out StatxInfo info);

    [LibraryImport("libc", EntryPoint = "flock")]
    private static partial int Flock(int fd, int operation);

    [LibraryImport("kernel32.dll", EntryPoint = "CreateFileW", StringMarshalling = StringMarshalling.Utf16)]
    private static partial SafeFileHandle CreateFile(string path, uint access, uint share, IntPtr security,
        uint disposition, uint flags, IntPtr template);

    [LibraryImport("kernel32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool SetFileInformationByHandle(SafeFileHandle handle, int kind, ref int value, uint size);

    private static bool IsLink(FileSystemInfo entry) => (entry.Attributes & FileAttributes.ReparsePoint) != 0;

    private static bool Eligible(FileInfo file) => file.Exists && !IsLink(file) &&
        FilePaths.Comparer.Equals(file.Extension, ".trx") && !file.Name.Contains('\n') && !file.Name.Contains('\t');

    private static string Description(FileInfo file) =>
        FormattableString.Invariant($"{file.Name}\t{file.Length}\t{file.LastWriteTimeUtc.Ticks}\t");

    private static bool Unavailable(Exception e) => e is IOException or UnauthorizedAccessException or NotSupportedException or CliError or OperationCanceledException;
}
