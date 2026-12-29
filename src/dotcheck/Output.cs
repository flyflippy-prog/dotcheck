using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace Dotcheck;

internal static partial class Output
{
    private const int MaxDiagnosticCharacters = 32768;

    public static string Safe(string? value, int limit = 350)
    {
        ArgumentOutOfRangeException.ThrowIfLessThan(limit, 3);
        string s = value ?? "";
        // Never regex or display a prefix of an oversized untrusted XML/JSON value.
        if (s.Length > MaxDiagnosticCharacters)
        {
            s = "[diagnostic omitted: oversized input]";
        }

        s = Whitespace().Replace(Redact(s), " ").Trim();
        return s.Length > limit ? s[..(limit - 3)] + "..." : s;
    }

    private static string Redact(string s)
    {
        s = Authorization().Replace(s, "$1 [redacted]");
        s = Jwt().Replace(s, "[redacted]");
        s = Secret().Replace(s, "$1=[redacted]");
        s = UrlCredentials().Replace(s, "$1[redacted]@");
        return UrlQuery().Replace(s, "$1?[redacted]");
    }
    public static string Json(object payload) => JsonSerializer.Serialize(payload, JsonOutputContext.Default.Object);

    public static string? ReplayCommand(string journal, string id, string mode, int top, string? test)
    {
        string path = Path.GetFullPath(journal);
        static bool CanQuote(string value) =>
            value.Length <= 4096 && !value.Any(c => char.IsControl(c) || c is '\u2018' or '\u2019') && Redact(value) == value;
        static string Quote(string value) => $"'{value.Replace("'", OperatingSystem.IsLinux() ? "'\\''" : "''")}'";
        if (!CanQuote(path))
        {
            return null;
        }

        string prefix = $"dotcheck -RunId {id} -JournalPath {Quote(path)}";
        return mode == "Failed" && test != null && CanQuote(test)
            ? $"{prefix} -Mode Detail -Test {Quote(test)} -Top {top} -StackLines 3"
            : $"{prefix} -Mode {mode} -Top {top}";
    }

    public static string ReportFact(Dictionary<string, object?> row)
    {
        string fact = $"{row["error"]} report={row["report"]}";
        if (row.GetValueOrDefault("counterDifferences") is List<Dictionary<string, object?>> { Count: > 0 } differences)
        {
            var d = differences[0];
            fact += $" {d["counter"]} summary={d["summary"]} rows={d["rows"]}";
        }
        return fact;
    }

    [GeneratedRegex(@"\b(Bearer|Basic)\s+[A-Za-z0-9._~+/=-]+", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant, 250)]
    private static partial Regex Authorization();

    [GeneratedRegex(@"\beyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\b", RegexOptions.CultureInvariant, 250)]
    private static partial Regex Jwt();

    [GeneratedRegex("\\b(password|pwd|secret|token|api[-_]?key|access[-_]?key|authorization|connection[-_]?string)[\"']?\\s*[:=]\\s*(?:\"[^\"]*\"|'[^']*'|[^\\s,;]+)", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant, 250)]
    private static partial Regex Secret();

    [GeneratedRegex(@"(https?://)[^\s/@]+:[^\s/@]+@", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant, 250)]
    private static partial Regex UrlCredentials();

    [GeneratedRegex(@"(https?://[^\s?#]+)\?[^\s#]+", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant, 250)]
    private static partial Regex UrlQuery();

    [GeneratedRegex(@"[\p{Cc}\p{Cf}\s]+", RegexOptions.CultureInvariant, 250)]
    private static partial Regex Whitespace();
    public static void Emit(Dictionary<string, object?> p, Options o, string? reportEvidence = null)
    {
        var full = p;
        bool compactRun = o.CompactRunOutput && p.ContainsKey("phase") && p.ContainsKey("outcome");
        if (compactRun)
        {
            p = CompactRun(p, reportEvidence);
        }
        bool json = o.Flag("Json");
        string Render(Dictionary<string, object?> result)
        {
            if (json)
            {
                return Json(result) + Environment.NewLine;
            }

            if (compactRun)
                return CompactText(result) + Environment.NewLine;

            using var writer = new StringWriter();
            Text(result, o, writer.WriteLine);
            return writer.ToString();
        }

        string rendered = Render(p);
        if (int.TryParse(o.Get("MaxOutputBytes"), out int limit) && limit >= 1024 && Encoding.UTF8.GetByteCount(rendered) > limit)
        {
            var reason = p.GetValueOrDefault("outcome") ?? p.GetValueOrDefault("error");
            if (reason == null && p.GetValueOrDefault("errors") is List<Dictionary<string, object?>> { Count: > 0 } errors)
            {
                reason = errors[0]["error"];
            }
            var compact = new Dictionary<string, object?>();
            if (p.GetValueOrDefault("status") is { } status)
                compact["status"] = status;
            compact["reason"] = Safe(reason?.ToString() ?? "output_limit", 48);
            compact["outputTruncated"] = true;
            compact["hiddenRecords"] = CountRecords(full);
            // Replay that failed revalidation explains itself with the report error, not the recorded outcome.
            if (p.GetValueOrDefault("reportVerification") as string == "failed" &&
                p.GetValueOrDefault("inspection") is Dictionary<string, object?> inspection &&
                inspection.GetValueOrDefault("errors") is List<Dictionary<string, object?>> { Count: > 0 } replayErrors)
            {
                compact["error"] = Safe(replayErrors[0]["error"]?.ToString(), 32);
            }
            foreach (string key in new[] { "runId", "exit", "nativeExit", "outcome", "error", "condition", "reportVerification", "reportIdentityVerification" })
            {
                if (p.TryGetValue(key, out var value))
                {
                    if (key is "exit" or "nativeExit")
                    {
                        if (long.TryParse(value?.ToString(), out long number))
                            compact[key] = number;
                    }
                    else
                    {
                        compact[key] = Safe(value?.ToString(), 32);
                        if (key == "runId")
                            compact[key] = Safe(value?.ToString(), 36);
                    }
                }
            }

            // Trust information survives any budget; a bare true is only context.
            if (p.TryGetValue("processTreeCompleted", out var tree) && Flag(tree) != true)
                compact["processTreeCompleted"] = Flag(tree);
            if (p.GetValueOrDefault("outcome")?.ToString() == "report_invalid" && p.GetValueOrDefault("fact")?.ToString() is { } primary)
                compact["fact"] = Safe(primary.Split(' ', ':')[0], 32);

            rendered = Render(compact);
            if (Encoding.UTF8.GetByteCount(rendered) > limit)
            {
                foreach (string key in new[] { "fact", "error", "condition", "reason", "runId", "nativeExit" })
                    compact.Remove(key);
                rendered = Render(compact);
            }
            bool TryAdd(string[] keys, object? replacement = null)
            {
                if (!keys.Any(p.ContainsKey))
                    return true;
                var previous = new Dictionary<string, object?>(compact);
                foreach (string key in keys)
                    if (p.TryGetValue(key, out var value))
                        compact[key] = replacement ?? value;
                string candidate = Render(compact);
                if (Encoding.UTF8.GetByteCount(candidate) <= limit)
                {
                    rendered = candidate;
                    return true;
                }
                compact = previous;
                return false;
            }

            if (!compactRun)
            {
                TryAdd(["causes"]);
                TryAdd(["secondaryConditions"]);
            }
            else
            {
                foreach (string key in new[] { "processTreeCompleted", "causes", "secondaryConditions", "warningDiagnostics",
                    "maxWarningDiagnostics", "errorDiagnostics", "total", "passed", "failed", "skipped", "other", "code" })
                    TryAdd([key]);
                TryAdd(["counter", "summary", "rows"]);
                if (!TryAdd(["location"]) && p.GetValueOrDefault("location") is string location)
                    TryAdd(["location"], location[(Math.Max(location.LastIndexOf('/'), location.LastIndexOf('\\')) + 1)..]);
                TryAdd(["report", "log"]);
                TryAdd(["message"]);
            }

            if (p.GetValueOrDefault("fact") == null && p.GetValueOrDefault("errors") is List<Dictionary<string, object?>> { Count: > 0 } rows)
            {
                p = new(p)
                {
                    ["fact"] = ReportFact(rows[0])
                };
            }
            if (p.GetValueOrDefault("fact") != null)
                TryAdd(["fact"]);
            if (p.GetValueOrDefault("nextCommand") != null)
                TryAdd(["nextCommand"]);
        }
        Console.Write(rendered);
    }

    private static bool? Flag(object? value) => value switch
    {
        bool flag => flag,
        JsonElement { ValueKind: JsonValueKind.True } => true,
        JsonElement { ValueKind: JsonValueKind.False } => false,
        _ => null
    };

    internal static string CompactText(Dictionary<string, object?> result)
    {
        string status = result.GetValueOrDefault("status")?.ToString()?.ToUpperInvariant() ?? "";
        var parts = new List<string> { status };
        if (!result.ContainsKey("outputTruncated"))
            parts.Add(result["outcome"]?.ToString() ?? "");
        foreach (var (key, value) in result)
        {
            if (key is "status" or "outcome")
                continue;
            string formatted = value switch
            {
                string[] entries => string.Join(',', entries),
                bool flag => flag ? "true" : "false",
                _ => value?.ToString() ?? "null"
            };
            parts.Add($"{key}={formatted}");
        }
        return string.Join(' ', parts);
    }

    internal static Dictionary<string, object?> CompactRun(Dictionary<string, object?> full, string? reportEvidence = null)
    {
        var result = new Dictionary<string, object?>();
        void Copy(params string[] keys)
        {
            foreach (string key in keys)
                if (full.TryGetValue(key, out var value))
                    result[key] = value;
        }

        Copy("status", "outcome", "exit");
        // An unconfirmed tree of a failed execution is part of the verdict, including an unknown (null) state.
        bool unconfirmedTree = full.TryGetValue("processTreeCompleted", out var tree) &&
            (tree is false || tree == null && full.ContainsKey("condition"));
        if (full.GetValueOrDefault("outcome") is not string outcome)
            return full;
        var causes = full.GetValueOrDefault("causes") as string[] ?? [];
        bool HasCause(string reason) => outcome == reason || causes.Contains(reason);
        if (causes.Length > 1 || (causes.Length == 1 && causes[0] != outcome))
            Copy("causes");
        if (HasCause("timeout") || unconfirmedTree)
            Copy("processTreeCompleted");
        Copy("condition", "secondaryConditions");
        if (HasCause("diagnostics_exceeded"))
            Copy("warningDiagnostics", "maxWarningDiagnostics");
        if (HasCause("build_failed"))
            Copy("errorDiagnostics");
        if (HasCause("tests_failed"))
            Copy("failed", "other");
        if (HasCause("skipped_disallowed"))
            Copy("skipped");
        var issues = full.GetValueOrDefault("reportIssues") as List<Dictionary<string, object?>>;
        if (outcome != "passed" && full.GetValueOrDefault("journalRecorded") is true)
            Copy("runId");
        else if (outcome != "passed")
        {
            static bool CanShowPath(string path) => path.Length is > 0 and <= 4096 &&
                !path.Any(char.IsControl) && Redact(path) == path;
            if (reportEvidence != null && CanShowPath(reportEvidence) && File.Exists(reportEvidence))
                result["report"] = reportEvidence;
            else if (full.GetValueOrDefault("log") is string log && CanShowPath(log) &&
                full.GetValueOrDefault("condition") as string != "log_write_failed" &&
                !(full.GetValueOrDefault("secondaryConditions") is string[] secondary && secondary.Contains("log_write_failed")) &&
                File.Exists(log))
                result["log"] = log;
        }

        if (HasCause("report_invalid") && issues is { Count: > 0 })
        {
            var issue = issues[0];
            result["error"] = issue["error"];
            if (issue.GetValueOrDefault("counterDifferences") is List<Dictionary<string, object?>> { Count: > 0 } counters)
                foreach (string key in new[] { "counter", "summary", "rows" })
                    result[key] = counters[0][key];
        }

        if (outcome == "passed")
        {
            Copy("total", "passed", "failed", "skipped", "other");
            if (full.GetValueOrDefault("warningDiagnostics") is > 0)
                Copy("warningDiagnostics");
        }
        var compilerItem = (full.GetValueOrDefault("items") as List<Dictionary<string, object?>>)?.FirstOrDefault();
        bool hasCompilerItem = (HasCause("build_failed") || outcome == "diagnostics_exceeded") &&
            compilerItem?.ContainsKey("code") == true;
        if (hasCompilerItem && compilerItem != null)
        {
            result["code"] = compilerItem["code"];
            if (compilerItem.GetValueOrDefault("location") is string location)
            {
                result["location"] = location;
                if (Path.IsPathFullyQualified(location))
                {
                    try
                    {
                        result["location"] = Path.GetRelativePath(Environment.CurrentDirectory, location);
                    }
                    catch (ArgumentException) { }
                }
            }
            if (outcome == "build_failed")
                result["message"] = compilerItem["message"];
        }
        bool primaryCompilerFact = hasCompilerItem && outcome is "build_failed" or "diagnostics_exceeded";
        if (outcome is not ("passed" or "skipped_disallowed") && !primaryCompilerFact &&
            (outcome != "report_invalid" || issues is not { Count: > 0 }))
        {
            Copy("fact");
        }
        return result;
    }

    private static long CountRecords(Dictionary<string, object?> p)
    {
        long Count(string key) => p.GetValueOrDefault(key) switch
        {
            System.Collections.ICollection items => items.Count,
            _ => 0
        };
        long Number(string key) => p.TryGetValue(key, out var value) && long.TryParse(value?.ToString(), out long n) ? n : 0;
        return Count("items") + Number("omitted") + Math.Max(Count("errors"), Number("invalid")) +
            Count("reportIssues") + Number("reportIssuesOmitted") + Count("diagnostics") +
            Count("recordedDiagnostics") + Count("reports") + Count("reportErrors") +
            (p.GetValueOrDefault("help") is string[] help ? help.Length : 0) +
            (p.GetValueOrDefault("inspection") is Dictionary<string, object?> inspection ? CountRecords(inspection) : 0);
    }

    private static void Text(Dictionary<string, object?> p, Options o, Action<string> write)
    {
        if (p.ContainsKey("outputTruncated"))
        {
            string trust = p.TryGetValue("processTreeCompleted", out var tree) ? $" processTreeCompleted={Display(tree)}" : "";
            foreach (string key in new[] { "causes", "secondaryConditions" })
                if (p.GetValueOrDefault(key) is { } list)
                    trust += $" {key}={Display(list)}";
            write((p.GetValueOrDefault("status")?.ToString()?.ToUpperInvariant() ?? "OUTPUT") + " " + Fields(p, "reason", "runId", "exit", "nativeExit", "error", "condition", "reportVerification", "reportIdentityVerification", "outputTruncated", "hiddenRecords", "code", "location") + trust);
            if (p.TryGetValue("fact", out var fact))
                write($"fact={fact}");
            if (p.TryGetValue("message", out var message))
                write($"message={message}");
            if (p.TryGetValue("nextCommand", out var next))
                write($"Read attempt: {next}");
            return;
        }
        if (p.ContainsKey("buildMode"))
        {
            write($"dotcheck {p["toolVersion"]} " + Fields(p, "buildId", "runtimeId", "buildMode"));
            return;
        }
        if (p.TryGetValue("help", out var help))
        {
            foreach (var line in (string[])help!)
            {
                write(line);
            }

            return;
        }
        if (p.TryGetValue("error", out var value))
        {
            write($"INVALID {value}");
            if (p.TryGetValue("diagnostic", out var d))
            {
                write(Json(d!));
            }

            return;
        }
        string status = p.GetValueOrDefault("status")?.ToString()?.ToUpperInvariant() ?? "";
        if (p.TryGetValue("deleted", out var value1))
        {
            write($"CLEAN deleted={value1} skipped={p["skipped"]}");
            return;
        }
        if (p.ContainsKey("reportVerification"))
        {
            string tree = p.TryGetValue("processTreeCompleted", out var state) && Flag(state) != true
                ? $" processTreeCompleted={Display(state)}" : "";
            write($"RUN {status} id={p["runId"]} outcome={p["outcome"]} " + Fields(p, "reportVerification", "reportIdentityVerification", "exit", "condition") + tree);
        }
        else if (p.TryGetValue("phase", out var value2))
        {
            string native = Equals(p.GetValueOrDefault("nativeExit"), p.GetValueOrDefault("exit")) ? "" : $" nativeExit={p["nativeExit"]}";
            string id = p.GetValueOrDefault("journalRecorded") is true ? $" runId={p["runId"]}" : "";
            write($"{value2} {status} outcome={p["outcome"]} treeCompleted={p["processTreeCompleted"]} " + Fields(p, "total", "passed", "failed", "skipped", "warningDiagnostics", "maxWarningDiagnostics", "seconds", "exit", "condition") + native + id);
        }
        else if (o.Mode.Equals("Summary", StringComparison.OrdinalIgnoreCase))
        {
            write(status + " " + Fields(p, "reports", "total", "passed", "failed", "skipped", "other", "runErrors", "invalid", "sumReportSeconds"));
        }
        else
        {
            write(status + " " + Fields(p, "matched", "omitted", "unranked"));
        }

        if (p.TryGetValue("fact", out var diagnostic))
            write($"fact={diagnostic}");
        if (p.TryGetValue("nextCommand", out var command))
            write($"Read attempt: {command}");
        if (p.GetValueOrDefault("reuse") is Dictionary<string, object?> reuse)
        {
            write("Reuse " + Fields(reuse, "noBuild", "noRestore", "reason"));
            if (reuse.GetValueOrDefault("knownInputs") is Dictionary<string, object?> inputs)
            {
                write("Known inputs " + Fields(inputs, "projectSha256", "gitHead", "gitDirty"));
            }
        }
        Rows(p, "reportIssues", write);
        Rows(p, "items", write);
        Rows(p, "recordedDiagnostics", write);
        Rows(p, "errors", write);
        if (p.TryGetValue("diagnostics", out var diagnostics) && diagnostics is IEnumerable<string> lines)
        {
            foreach (var line in lines)
            {
                write(line);
            }
        }

        if (p.TryGetValue("inspection", out var inspection) && inspection is Dictionary<string, object?> ip)
        {
            Rows(ip, "items", write);
            Rows(ip, "errors", write);
        }

        if (p.GetValueOrDefault("diagnosticsAvailable") is false)
        {
            write("No matching compiler diagnostics retained; this does not establish zero warnings/errors.");
        }
    }

    private static string Display(object? value) => Flag(value) switch
    {
        true => "true",
        false => "false",
        _ => value is string[] entries ? string.Join(',', entries) : value?.ToString() is { Length: > 0 } text ? text : "null"
    };

    private static string Fields(Dictionary<string, object?> p, params string[] keys) => string.Join(' ', keys.Where(p.ContainsKey).Select(k => $"{k}={p[k]}"));

    private static void Rows(Dictionary<string, object?> p, string key, Action<string> write)
    {
        if (p.GetValueOrDefault(key) is IEnumerable<Dictionary<string, object?>> rows)
        {
            foreach (var r in rows)
            {
                write(string.Join(" | ", r.Where(k => k.Key != "counterDifferences" && (k.Key != "report" || key is "errors" or "reportIssues")).Select(k => $"{k.Key}={k.Value}")));
                if (r.GetValueOrDefault("counterDifferences") is List<Dictionary<string, object?>> differences)
                {
                    foreach (var d in differences)
                    {
                        write($"  {d["counter"]} summary={d["summary"]} rows={d["rows"]}");
                    }
                }
            }
        }
    }
}
