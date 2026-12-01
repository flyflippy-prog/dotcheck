using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace Dotcheck;

internal static partial class Output
{
    const int MaxDiagnosticCharacters = 32768;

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

    static string Redact(string s)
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
        static string Quote(string value) => $"'{value.Replace("'", "''")}'";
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
    public static void Emit(Dictionary<string, object?> p, Options o)
    {
        var full = p;
        bool compactRun = o.CompactRunOutput && p.ContainsKey("phase") && p.ContainsKey("outcome");
        if (compactRun)
        {
            p = CompactRun(p);
        }
        bool json = o.Flag("Json");
        string Render(Dictionary<string, object?> result)
        {
            if (json)
            {
                return Json(result) + Environment.NewLine;
            }

            if (compactRun && !result.ContainsKey("outputTruncated"))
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
            var compact = new Dictionary<string, object?>
            {
                ["status"] = p.GetValueOrDefault("status") ?? "pass",
                ["reason"] = Safe(reason?.ToString() ?? "output_limit", 48),
                ["outputTruncated"] = true,
                ["hiddenRecords"] = CountRecords(full)
            };
            foreach (string key in new[] { "runId", "exit", "nativeExit", "outcome", "error", "condition", "reportVerification" })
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

            rendered = Render(compact);
            var optionalKeys = compactRun
                ? new[] { "code", "location", "fact", "message", "nextCommand" }
                : new[] { "fact", "nextCommand" };
            foreach (string key in optionalKeys)
            {
                object? value = p.GetValueOrDefault(key);
                if (key == "fact" && value == null && p.GetValueOrDefault("errors") is List<Dictionary<string, object?>> { Count: > 0 } rows)
                {
                    value = ReportFact(rows[0]);
                }
                if (value != null)
                {
                    compact[key] = value;
                    string candidate = Render(compact);
                    if (Encoding.UTF8.GetByteCount(candidate) <= limit)
                    {
                        rendered = candidate;
                    }
                    else
                    {
                        compact.Remove(key);
                    }
                }
            }
        }
        Console.Write(rendered);
    }

    internal static string CompactText(Dictionary<string, object?> result)
    {
        string status = result["status"]?.ToString()?.ToUpperInvariant() ?? "";
        var parts = new List<string> { status, result["outcome"]?.ToString() ?? "" };
        foreach (var (key, value) in result)
        {
            if (key is "status" or "outcome" || value is null)
                continue;
            string formatted = value switch
            {
                string[] entries => string.Join(',', entries),
                bool flag => flag ? "true" : "false",
                _ => value.ToString() ?? ""
            };
            parts.Add($"{key}={formatted}");
        }
        return string.Join(' ', parts);
    }

    internal static Dictionary<string, object?> CompactRun(Dictionary<string, object?> full)
    {
        var result = new Dictionary<string, object?>();
        void Copy(params string[] keys)
        {
            foreach (string key in keys)
                if (full.TryGetValue(key, out var value))
                    result[key] = value;
        }

        Copy("status", "outcome", "exit");
        if (full.GetValueOrDefault("outcome") is not string outcome)
            return full;
        if (full.GetValueOrDefault("causes") is string[] { Length: > 1 })
            Copy("causes");
        if (outcome != "timeout" && full.GetValueOrDefault("processTreeCompleted") is false)
            Copy("processTreeCompleted");
        Copy("secondaryConditions");
        if (outcome != "passed" && full.GetValueOrDefault("journalRecorded") is true)
            Copy("runId");

        switch (outcome)
        {
            case "passed":
                Copy("total", "passed", "failed", "skipped", "other");
                if (full.GetValueOrDefault("warningDiagnostics") is int warnings && warnings > 0)
                    Copy("warningDiagnostics");
                break;
            case "skipped_disallowed":
                Copy("skipped");
                break;
            case "timeout":
                Copy("processTreeCompleted", "fact");
                break;
            case "report_invalid":
                if (full.GetValueOrDefault("reportIssues") is List<Dictionary<string, object?>> { Count: > 0 } issues)
                {
                    var issue = issues[0];
                    result["error"] = issue["error"];
                    if (issue.GetValueOrDefault("counterDifferences") is List<Dictionary<string, object?>> { Count: > 0 } counters)
                    {
                        var counter = counters[0];
                        result["counter"] = counter["counter"];
                        result["summary"] = counter["summary"];
                        result["rows"] = counter["rows"];
                    }
                }
                else
                {
                    Copy("fact");
                }
                break;
            default:
                Copy("failed", "warningDiagnostics", "maxWarningDiagnostics", "errorDiagnostics", "condition");
                if (full.GetValueOrDefault("items") is List<Dictionary<string, object?>> { Count: > 0 } items &&
                    (outcome is "build_failed" or "diagnostics_exceeded") && items[0].ContainsKey("code"))
                {
                    var item = items[0];
                    result["code"] = item["code"];
                    if (item.GetValueOrDefault("location") is string location)
                        result["location"] = location[(Math.Max(location.LastIndexOf('/'), location.LastIndexOf('\\')) + 1)..];
                    if (outcome == "build_failed")
                        result["message"] = item["message"];
                }
                else
                {
                    Copy("fact");
                }
                break;
        }
        return result;
    }

    static long CountRecords(Dictionary<string, object?> p)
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

    static void Text(Dictionary<string, object?> p, Options o, Action<string> write)
    {
        if (p.ContainsKey("outputTruncated"))
        {
            write(p["status"]!.ToString()!.ToUpperInvariant() + " " + Fields(p, "reason", "runId", "exit", "nativeExit", "condition", "reportVerification", "outputTruncated", "hiddenRecords", "code", "location"));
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
        if (p.ContainsKey("error"))
        {
            write($"INVALID {p["error"]}");
            if (p.TryGetValue("diagnostic", out var d))
            {
                write(Json(d!));
            }

            return;
        }
        string status = p.GetValueOrDefault("status")?.ToString()?.ToUpperInvariant() ?? "";
        if (p.ContainsKey("deleted"))
        {
            write($"CLEAN deleted={p["deleted"]} skipped={p["skipped"]}");
            return;
        }
        if (p.ContainsKey("reportVerification"))
        {
            write($"RUN {status} id={p["runId"]} outcome={p["outcome"]} " + Fields(p, "reportVerification", "reportIdentityVerification", "exit", "condition"));
        }
        else if (p.ContainsKey("phase"))
        {
            string native = Equals(p.GetValueOrDefault("nativeExit"), p.GetValueOrDefault("exit")) ? "" : $" nativeExit={p["nativeExit"]}";
            string id = p.GetValueOrDefault("journalRecorded") is true ? $" runId={p["runId"]}" : "";
            write($"{p["phase"]} {status} outcome={p["outcome"]} treeCompleted={p["processTreeCompleted"]} " + Fields(p, "total", "passed", "failed", "skipped", "warningDiagnostics", "maxWarningDiagnostics", "seconds", "exit", "condition") + native + id);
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
    static string Fields(Dictionary<string, object?> p, params string[] keys) => string.Join(' ', keys.Where(p.ContainsKey).Select(k => $"{k}={p[k]}"));
    static void Rows(Dictionary<string, object?> p, string key, Action<string> write)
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
