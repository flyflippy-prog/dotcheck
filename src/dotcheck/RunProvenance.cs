using System.Diagnostics;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace Dotcheck;

internal static partial class RunProvenance
{
    private const int ProbeCharacters = 16384;

    private static string? ProjectHash(string project)
    {
        try
        {
            using var file = new FileStream(project, FileMode.Open, FileAccess.Read, FileShare.Read);
            return file.Length <= 4 * 1024 * 1024 ? Convert.ToHexString(SHA256.HashData(file)) : null;
        }
        catch (IOException) { return null; }
        catch (UnauthorizedAccessException) { return null; }
    }

    private static (string? Head, bool? Dirty) GitSnapshot(string directory, string? cleanupLease, CancellationToken cancellation)
    {
        try
        {
            string? git = OwnedProcess.FindOnPath(OperatingSystem.IsLinux() ? "git" : "git.exe");
            if (git == null)
            {
                return (null, null);
            }
            var psi = new ProcessStartInfo(git) { WorkingDirectory = directory };
            foreach (string key in psi.Environment.Keys.Where(k => k.StartsWith("GIT_", StringComparison.OrdinalIgnoreCase)).ToArray())
            {
                psi.Environment.Remove(key);
            }
            string? output = Probe(psi, cleanupLease, cancellation, "--no-optional-locks", "-c", "core.fsmonitor=false", "status",
                "--porcelain=v2", "--branch", "--untracked-files=normal", "--ignore-submodules=none");
            if (output == null)
            {
                return (null, null);
            }
            string[] lines = output.Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
            const string oid = "# branch.oid ";
            string? head = lines.FirstOrDefault(line => line.StartsWith(oid, StringComparison.Ordinal))?[oid.Length..];
            return (head != null && HexId().IsMatch(head) ? head : null, lines.Any(line => !line.StartsWith('#')));
        }
        catch { return (null, null); }
    }

    private static async Task<string?> ReadBounded(StreamReader reader, CancellationToken token)
    {
        var buffer = new char[2048];
        var text = new StringBuilder();
        int count;
        while ((count = await reader.ReadAsync(buffer.AsMemory(), token)) != 0)
        {
            if (text.Length + count > ProbeCharacters)
            {
                return null;
            }
            text.Append(buffer, 0, count);
        }
        return text.ToString();
    }

    private static string? Probe(ProcessStartInfo source, string? cleanupLease, CancellationToken cancellation, params string[] arguments)
    {
        try
        {
            var psi = new ProcessStartInfo(source.FileName) { WorkingDirectory = source.WorkingDirectory };
            psi.Environment.Clear();
            foreach (var (key, value) in source.Environment)
                psi.Environment[key] = value;
            foreach (string argument in arguments)
                psi.ArgumentList.Add(argument);
            using var deadline = CancellationTokenSource.CreateLinkedTokenSource(cancellation);
            deadline.CancelAfter(2000);
            using var owned = new OwnedProcess(psi, cleanupLease, deadline.Token);
            var output = ReadBounded(owned.Process.StandardOutput, deadline.Token);
            var error = ReadBounded(owned.Process.StandardError, deadline.Token);
            try
            {
                owned.WaitForExitAsync(deadline.Token).GetAwaiter().GetResult();
                Task.WhenAll(output, error).GetAwaiter().GetResult();
                return owned.ExitCode == 0 && error.Result != null ? output.Result : null;
            }
            finally
            {
                deadline.Cancel();
                owned.StopAndWait();
                try
                {
                    Task.WaitAll([output, error], 250);
                }
                catch { }
            }
        }
        catch { return null; }
    }

    public static Dictionary<string, object?> Snapshot(string project, string? cleanupLease = null, CancellationToken cancellation = default)
    {
        var (head, dirty) = GitSnapshot(Directory.Exists(project) ? project : Path.GetDirectoryName(project)!, cleanupLease, cancellation);
        return new()
        {
            ["projectSha256"] = ProjectHash(project),
            ["gitHead"] = head,
            ["gitDirty"] = dirty
        };
    }

    public static string? SdkVersion(ProcessStartInfo psi, string? cleanupLease = null, CancellationToken cancellation = default)
    {
        string? value = Probe(psi, cleanupLease, cancellation, "--version")?.Trim();
        return value is { Length: <= 100 } && SdkId().IsMatch(value) ? value : null;
    }

    public static Dictionary<string, object?> Reuse(JsonNode start, JsonNode? saved)
    {
        string project = String(start, "project") ?? "";
        var known = saved is JsonObject && saved["provenance"] is JsonObject provenance ? provenance : null;
        Dictionary<string, object?> current = Path.IsPathFullyQualified(project) ? Snapshot(project) : [];
        var matches = new Dictionary<string, object?>();
        foreach (string key in new[] { "projectSha256", "gitHead", "gitDirty" })
        {
            object? actual = current.GetValueOrDefault(key);
            JsonNode? prior = known?[key];
            matches[key] = actual == null || prior == null ? "unknown" :
                string.Equals(actual.ToString(), prior.ToString(), StringComparison.OrdinalIgnoreCase) ? "matched" : "mismatch";
        }
        return new()
        {
            ["knownInputs"] = matches,
            ["noBuild"] = "unknown",
            ["noRestore"] = "unknown",
            ["reason"] = "resolved_dependencies_and_build_outputs_not_verified"
        };
    }

    public static string? String(JsonNode node, string key) =>
        node[key] is JsonValue value && value.TryGetValue<string>(out string? text) ? text : null;

    [GeneratedRegex(@"\A(?:[a-f0-9]{40}|[a-f0-9]{64})\z", RegexOptions.CultureInvariant | RegexOptions.IgnoreCase, 100)]
    private static partial Regex HexId();

    [GeneratedRegex(@"\A\d+\.\d+\.\d+(?:[-+][\w.+-]+)?\z", RegexOptions.CultureInvariant, 100)]
    private static partial Regex SdkId();
}
