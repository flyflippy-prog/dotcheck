using System.Runtime.InteropServices;

namespace Dotcheck;

internal static partial class FilePaths
{
    public static StringComparer Comparer => OperatingSystem.IsWindows() ? StringComparer.OrdinalIgnoreCase : StringComparer.Ordinal;

    public static bool IsForeignJournalPath(string path) => OperatingSystem.IsLinux() &&
        (path.StartsWith(@"\\", StringComparison.Ordinal) ||
            path.Length >= 3 && char.IsAsciiLetter(path[0]) && path[1] == ':' && path[2] is '\\' or '/');

    public static string LockPath(string path)
    {
        string full = Path.GetFullPath(path);
        if (!OperatingSystem.IsLinux())
            return full;
        if (Resolve(full) is { } existing)
            return existing;
        // A new journal can be addressed through a symlink to its existing parent.
        string? parent = Path.GetDirectoryName(full);
        return parent != null && Resolve(parent) is { } directory
            ? Path.Combine(directory, Path.GetFileName(full)) : full;
    }

    private static string? Resolve(string path)
    {
        nint resolved = RealPath(path, 0);
        if (resolved == 0)
            return null;
        try
        {
            return Marshal.PtrToStringUTF8(resolved);
        }
        finally { Free(resolved); }
    }

    [LibraryImport("libc", EntryPoint = "realpath", StringMarshalling = StringMarshalling.Utf8)]
    private static partial nint RealPath(string path, nint buffer);
    [LibraryImport("libc", EntryPoint = "free")]
    private static partial void Free(nint pointer);
}
