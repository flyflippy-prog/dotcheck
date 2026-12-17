using System.Globalization;
using System.Text.Json;

namespace Dotcheck;

internal sealed class CliError(string code, object? diagnostic = null) : Exception(code)
{
    public object? Diagnostic { get; } = diagnostic;
}

internal sealed class Options
{
    private readonly Dictionary<string, List<string>> _values = new(StringComparer.OrdinalIgnoreCase);
    private static readonly HashSet<string> Switches =
    [
        with(StringComparer.OrdinalIgnoreCase),
        .. "Json Compact Full Recurse FailOnSkipped Help Version Install Uninstall Build Run Clean NoRestore NoBuild LastRun CheckReuse"
            .Split(' ')
    ];
    private static readonly HashSet<string> Names =
    [
        with(StringComparer.OrdinalIgnoreCase),
        ..
        "Path Mode Test Top MaxChars StackLines Project Configuration Framework Filter Runner DotnetArgs TimeoutSeconds ResultsDirectory LogPath JournalPath RunId HeartbeatSeconds Reason LockRoot MaxWarningDiagnostics KeepReports MaxLogMiB NotBefore MaxFiles MaxFileMiB MaxOutputBytes"
            .Split(' ').Concat(Switches)
    ];

    private static readonly Dictionary<string, string> KebabNames = Names
        .Where(name => !name.Equals(JsonNamingPolicy.KebabCaseLower.ConvertName(name), StringComparison.OrdinalIgnoreCase))
        .ToDictionary(name => JsonNamingPolicy.KebabCaseLower.ConvertName(name).Replace("-mi-b", "-mib"), StringComparer.OrdinalIgnoreCase);
    public string Get(string key, string fallback = "") => _values.TryGetValue(key, out var v) ? v.Last() : fallback;
    private bool Has(string key) => _values.ContainsKey(key);
    public bool Flag(string key) => bool.TryParse(Get(key), out var b) && b;
    public static bool WantsJson(string[] args)
    {
        bool json = false;
        foreach (var a in args)
        {
            var parts = a.TrimStart('-').Split(':', 2);
            if (a.StartsWith('-') && parts[0].Equals("Json", StringComparison.OrdinalIgnoreCase))
            {
                json = parts.Length == 1 || parts[1].TrimStart('$').Equals("true", StringComparison.OrdinalIgnoreCase);
            }
        }
        return json;
    }
    public string[] Array(string key) => _values.TryGetValue(key, out var v) ? v.ToArray() : [];
    public int Number(string key, int fallback, int min, int max)
    {
        if (!int.TryParse(Get(key, fallback.ToString(CultureInfo.InvariantCulture)), NumberStyles.Integer, CultureInfo.InvariantCulture, out int n))
        {
            throw new CliError("invalid_arguments");
        }

        if (n < min || n > max)
        {
            throw new CliError("invalid_arguments", new Dictionary<string, object?> { ["message"] = $"{key}={n} must be between {min} and {max} (inclusive).", ["argument"] = key, ["value"] = n, ["minimum"] = min, ["maximum"] = max });
        }

        return n;
    }
    public int Top => Number("Top", 5, 1, 100);
    public int MaxChars => Number("MaxChars", 350, 32, 4096);
    public int MaxOutputBytes => Number("MaxOutputBytes", int.MaxValue, 1024, int.MaxValue);
    public int StackLines => Number("StackLines", 0, 0, 20);
    public int MaxFiles => Number("MaxFiles", 100, 1, 10000);
    public long MaxFileBytes => (long)Number("MaxFileMiB", 128, 1, 1024) * 1048576;
    public long MaxLogBytes => (long)Number("MaxLogMiB", 64, 1, 1024) * 1048576;
    public string Mode => Get("Mode", "Summary");
    public bool CompactRunOutput => Flag("Run") && Mode.Equals("Summary", StringComparison.OrdinalIgnoreCase) &&
        (Flag("Json") ? Flag("Compact") : !Flag("Full"));
    public DateTimeOffset? NotBefore => Has("NotBefore") ? ParseDate(Get("NotBefore")) : null;
    public static DateTimeOffset ParseDate(string s) => DateTimeOffset.TryParse(s, CultureInfo.InvariantCulture, DateTimeStyles.AllowWhiteSpaces, out var d) || DateTimeOffset.TryParse(s, CultureInfo.CurrentCulture, DateTimeStyles.AllowWhiteSpaces, out d) ? d : throw new CliError("invalid_arguments");
    public Options Copy(string? mode = null, string[]? paths = null, DateTimeOffset? notBefore = null)
    {
        var o = new Options();
        foreach (var kv in _values)
        {
            o._values[kv.Key] = new(kv.Value);
        }

        if (mode != null)
        {
            o._values["Mode"] = [mode];
        }

        if (paths != null)
        {
            o._values["Path"] = new(paths);
        }

        if (notBefore != null)
        {
            o._values["NotBefore"] = [notBefore.Value.ToString("o")];
        }

        return o;
    }
    public static Options Parse(string[] args)
    {
        var o = new Options();
        for (int i = 0; i < args.Length; i++)
        {
            if (!args[i].StartsWith('-'))
            {
                throw new CliError("invalid_arguments");
            }

            var parts = args[i].TrimStart('-').Split(':', 2);
            string key = parts[0].ToLowerInvariant() switch
            {
                "p" => "Path",
                "h" or "?" => "Help",
                _ => parts[0]
            };
            if (args[i].StartsWith("--", StringComparison.Ordinal) && KebabNames.TryGetValue(key, out var canonical))
            {
                key = canonical;
            }
            if (!Names.Contains(key))
            {
                throw new CliError("invalid_arguments");
            }

            if (Switches.Contains(key))
            {
                var s = parts.Length == 1 ? "true" : parts[1].TrimStart('$');
                if (!bool.TryParse(s, out _))
                {
                    throw new CliError("invalid_arguments");
                }

                o._values[key] = [s];
                continue;
            }
            var list = new List<string>();
            if (parts.Length == 2)
            {
                list.Add(parts[1]);
            }
            else if (++i < args.Length)
            {
                list.Add(args[i]);
            }
            else
            {
                throw new CliError("invalid_arguments");
            }

            if (key.Equals("Path", StringComparison.OrdinalIgnoreCase) || key.Equals("DotnetArgs", StringComparison.OrdinalIgnoreCase))
            {
                // Native arrays are separate argv tokens. DotnetArgs consumes until a known CLI option.
                while (i + 1 < args.Length && !IsOption(args[i + 1], key))
                {
                    list.Add(args[++i]);
                }

                if (o._values.TryGetValue(key, out var prior))
                {
                    prior.AddRange(list);
                }
                else
                {
                    o._values[key] = list;
                }
            }
            else
            {
                if (o.Has(key))
                {
                    throw new CliError("invalid_arguments");
                }

                o._values[key] = list;
            }
        }
        return o;
    }

    private static bool IsOption(string s, string key)
    {
        if (!s.StartsWith('-'))
        {
            return false;
        }

        string name = s.TrimStart('-').Split(':', 2)[0];
        if (key.Equals("Path", StringComparison.OrdinalIgnoreCase) || Names.Contains(name) || s is "-p" or "-h" or "-?")
        {
            return true;
        }

        // Keep native overrides in DotnetArgs so Runner still rejects them.
        return s.StartsWith("--", StringComparison.Ordinal) &&
            KebabNames.TryGetValue(name, out var canonical) &&
            canonical is not ("NoBuild" or "NoRestore" or "ResultsDirectory");
    }
    public void Validate()
    {
        _ = MaxOutputBytes;
        if (Flag("Version"))
        {
            if (_values.Keys.Any(k => !new[] { "Version", "Json", "MaxOutputBytes" }.Contains(k, StringComparer.OrdinalIgnoreCase)))
            {
                throw new CliError("invalid_arguments");
            }
            return;
        }

        if (new[] { "Build", "Run", "Clean", "Install", "Uninstall", "LastRun" }.Count(Flag) + (Get("RunId") != "" ? 1 : 0) > 1)
        {
            throw new CliError("invalid_arguments", new Dictionary<string, object?> { ["message"] = "Choose only one action: Install, Uninstall, Build, Run, Clean, LastRun or RunId." });
        }

        if (Flag("Compact") && (!Flag("Json") || !Flag("Run") || Flag("Help") ||
            !Mode.Equals("Summary", StringComparison.OrdinalIgnoreCase)))
        {
            throw new CliError("invalid_arguments");
        }
        if (Flag("Full") && (!Flag("Run") || Flag("Json") || Flag("Help")))
        {
            throw new CliError("invalid_arguments");
        }

        if (Flag("Help"))
        {
            return;
        }

        _ = Top;
        _ = MaxChars;
        _ = StackLines;
        _ = MaxFiles;
        _ = MaxFileBytes;
        _ = MaxLogBytes;
        _ = NotBefore;
        _ = Number("HeartbeatSeconds", 0, 0, 86400);
        _ = Number("TimeoutSeconds", 600, 1, 86400);
        _ = Number("MaxWarningDiagnostics", -1, -1, int.MaxValue);
        if (!new[] { "Summary", "Failed", "Skipped", "Slow", "Detail", "RunErrors", "Errors", "Warnings" }.Contains(Mode, StringComparer.OrdinalIgnoreCase))
        {
            throw new CliError("invalid_arguments");
        }

        if (StackLines > 0 && !Mode.Equals("Detail", StringComparison.OrdinalIgnoreCase))
        {
            throw new CliError("invalid_arguments");
        }

        if (Mode.Equals("Detail", StringComparison.OrdinalIgnoreCase) && Get("Test") == "")
        {
            throw new CliError("invalid_arguments");
        }

        if (Get("Test") != "" && new[] { "Summary", "RunErrors", "Errors", "Warnings" }.Contains(Mode, StringComparer.OrdinalIgnoreCase))
        {
            throw new CliError("invalid_arguments");
        }

        bool runner = Flag("Build") || Flag("Run"), journal = Flag("LastRun") || Get("RunId") != "";
        if (Flag("CheckReuse") && !journal)
        {
            throw new CliError("invalid_arguments");
        }
        if (runner && (Array("Path").Length > 0 || Get("JournalPath") != "" && string.IsNullOrWhiteSpace(Get("Reason"))))
        {
            throw new CliError("invalid_arguments");
        }

        if (!runner && Number("HeartbeatSeconds", 0, 0, 86400) != 0)
        {
            throw new CliError("invalid_arguments");
        }

        if (Flag("Build") && (Flag("NoBuild") || Get("Filter") != "" || Get("Test") != "" || Get("ResultsDirectory") != "" || !new[] { "Summary", "Errors", "Warnings" }.Contains(Mode, StringComparer.OrdinalIgnoreCase)))
        {
            throw new CliError("invalid_arguments");
        }

        if (journal && (Get("JournalPath") == "" || new[] { "Path", "NotBefore", "Recurse", "Reason", "LogPath", "ResultsDirectory", "NoBuild", "NoRestore", "Filter", "LockRoot", "DotnetArgs" }.Any(Has)))
        {
            throw new CliError("invalid_arguments");
        }

        if (!runner && !journal && !Flag("Help") && !Flag("Clean") && !Flag("Install") && !Flag("Uninstall") && (Array("Path").Length == 0 || new[] { "Errors", "Warnings" }.Contains(Mode, StringComparer.OrdinalIgnoreCase)))
        {
            throw new CliError("invalid_arguments");
        }

        if ((Flag("Install") || Flag("Uninstall")) && new[] { "Path", "Test", "Mode" }.Any(Has))
        {
            throw new CliError("invalid_arguments");
        }
    }
}
