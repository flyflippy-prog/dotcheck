using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using System.Xml;

namespace Dotcheck;

internal sealed record ReportResult(Dictionary<string, object?> Payload, int Exit, List<Report> Reports, List<Dictionary<string, object?>> Items, string? FirstErrorPath);
internal sealed class Report
{
    public string Path = "", Outcome = "";
    public long Total, Passed, Failed, Skipped, Other, RunErrors;
    public bool BadRun, Invalid;
    public double? Seconds;
    public string? FirstRunError, FirstFailure, FirstFailureTest, Sha256, Id;
}
internal sealed class ReportReader(Options o, bool includeFailureMessages = false, bool identify = false, bool journalPaths = false,
    ReportLinks? links = null, Func<Report, string, bool>? acceptFilteredEmpty = null)
{
    private readonly string _mode = o.Mode.ToLowerInvariant(), _test = o.Get("Test");
    private readonly int _top = o.Top, _maxChars = o.MaxChars, _stackLines = o.StackLines;
    private readonly DateTimeOffset? _notBefore = o.NotBefore;
    private readonly List<Dictionary<string, object?>> _rows = [], _errors = [];
    private long _matched, _unranked, _invalid;
    private string? _firstErrorPath;
    private string Mode => _mode;

    private void Error(string report, string code, List<Dictionary<string, object?>>? differences = null, string? reportPath = null)
    {
        if (_invalid == 0)
            _firstErrorPath = reportPath;
        _invalid++;
        if (_errors.Count < _top)
        {
            _errors.Add(new()
            {
                ["report"] = Output.Safe(report, _maxChars),
                ["error"] = code
            });
            if (differences != null)
            {
                _errors[^1]["counterDifferences"] = differences;
                _errors[^1]["reportPath"] = Output.Safe(reportPath, _maxChars);
            }
        }
    }

    private void Row(Dictionary<string, object?> row)
    {
        _matched++;
        if (Mode == "slow")
        {
            int index = _rows.FindIndex(r => Convert.ToDouble(r["seconds"]) < Convert.ToDouble(row["seconds"]));
            if (index < 0)
            {
                index = _rows.Count;
            }

            if (index < _top)
            {
                _rows.Insert(index, row);
            }

            if (_rows.Count > _top)
            {
                _rows.RemoveAt(_top);
            }
        }
        else if (_rows.Count < _top)
        {
            _rows.Add(row);
        }
    }
    public ReportResult Read()
    {
        var files = new SortedSet<string>(FilePaths.Comparer);
        bool Add(string path)
        {
            if (_notBefore is { } n && File.GetLastWriteTimeUtc(path) < n.UtcDateTime)
            {
                return false;
            }

            files.Add(System.IO.Path.GetFullPath(path));
            if (files.Count > o.MaxFiles)
            {
                throw new CliError("too_many_reports");
            }

            return true;
        }
        foreach (string entry in o.Array("Path"))
        {
            if (journalPaths && FilePaths.IsForeignJournalPath(entry))
            {
                Error(entry, "path_unavailable");
                continue;
            }
            try
            {
                int candidates = 0, accepted = 0;
                // Recorded and announced reports are files; a directory must not expand into other evidence.
                if ((journalPaths || links != null) && Directory.Exists(entry))
                {
                    Error(System.IO.Path.GetFileName(entry), "path_unavailable");
                    continue;
                }
                if (Directory.Exists(entry))
                {
                    var enumeration = new EnumerationOptions { RecurseSubdirectories = o.Flag("Recurse"), IgnoreInaccessible = false, AttributesToSkip = FileAttributes.ReparsePoint, MatchCasing = MatchCasing.CaseInsensitive };
                    foreach (var path in Directory.EnumerateFiles(entry, "*.trx", enumeration))
                    {
                        candidates++;
                        if (Add(path))
                        {
                            accepted++;
                        }
                    }
                }
                else if (File.Exists(entry))
                {
                    if (!System.IO.Path.GetExtension(entry).Equals(".trx", StringComparison.OrdinalIgnoreCase))
                    {
                        Error(System.IO.Path.GetFileName(entry), "not_trx_path");
                        continue;
                    }
                    candidates++;
                    if (Add(entry))
                    {
                        accepted++;
                    }
                }
                else
                {
                    Error(System.IO.Path.GetFileName(entry), "path_unavailable");
                    continue;
                }
                if (candidates == 0)
                {
                    Error(System.IO.Path.GetFileName(entry), "no_reports");
                }
                else if (accepted == 0)
                {
                    Error(System.IO.Path.GetFileName(entry), "no_fresh_reports");
                }
            }
            catch (CliError) { throw; }
            catch { Error(System.IO.Path.GetFileName(entry), "path_unavailable"); }
        }
        // PowerShell Sort-Object FullName uses the current culture, not ordinal ordering.
        var reports = (OperatingSystem.IsWindows() ? files.OrderBy(p => p, StringComparer.CurrentCultureIgnoreCase) : files.AsEnumerable())
            .Select(ReadFile).ToList();
        if (reports.Count == 0 && _invalid == 0)
        {
            Error("", "no_reports");
        }
        if (acceptFilteredEmpty != null && _invalid == 0 && reports.All(r => r.Total == 0))
        {
            Error("", "no_tests");
        }

        if (Mode == "detail" && _matched == 0 && _invalid == 0)
        {
            Error("", "test_not_found");
        }

        int exit = reports.Any(r => r.BadRun || r.Failed > 0 || r.Other > 0 || o.Flag("FailOnSkipped") && r.Skipped > 0) ? 1 : 0;
        if (_invalid > 0)
        {
            exit = 2;
        }

        var p = new Dictionary<string, object?> { ["status"] = exit == 2 ? "invalid" : exit == 1 ? "fail" : "pass", ["reports"] = reports.Count };
        if (Mode == "summary")
        {
            p["total"] = reports.Sum(r => r.Total);
            p["passed"] = reports.Sum(r => r.Passed);
            p["failed"] = reports.Sum(r => r.Failed);
            p["skipped"] = reports.Sum(r => r.Skipped);
            p["other"] = reports.Sum(r => r.Other);
            p["runErrors"] = reports.Sum(r => r.RunErrors);
            if (reports.Any(r => r.Seconds != null))
            {
                p["sumReportSeconds"] = Math.Round(reports.Sum(r => r.Seconds ?? 0), 3);
            }
        }
        else
        {
            if (Mode == "slow")
            {
                foreach (var row in _rows)
                {
                    row["seconds"] = Math.Round(Convert.ToDouble(row["seconds"]), 3);
                }
            }

            p["matched"] = _matched;
            p["omitted"] = _matched - _rows.Count;
            p["items"] = _rows;
            if (_unranked > 0)
            {
                p["unranked"] = _unranked;
            }
        }
        if (_invalid > 0)
        {
            p["invalid"] = _invalid;
            p["errors"] = _errors;
        }
        return new(p, exit, reports, _rows, _firstErrorPath);
    }

    private static bool Is(string? value, params ReadOnlySpan<string> values)
    {
        foreach (string candidate in values)
        {
            if (string.Equals(value, candidate, StringComparison.OrdinalIgnoreCase))
                return true;
        }
        return false;
    }

    private static long Counter(XmlReader x, string key, bool optional = false)
    {
        var a = x.GetAttribute(key);
        if (optional && a == null)
        {
            return 0;
        }

        return long.TryParse(a, out var n) && n >= 0 ? n : throw new CliError("invalid_counters");
    }

    private Report ReadFile(string path)
    {
        var r = new Report { Path = path };
        string file = Output.Safe(System.IO.Path.GetFileName(path), _maxChars);
        bool summary = false, counters = false, start = false;
        string? filterWarning = null;
        int warnings = 0;
        long total = 0, passed = 0, failed = 0, skipped = 0, other = 0;
        try
        {
            using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read);
            if (stream.Length > o.MaxFileBytes)
            {
                throw new CliError("file_too_large");
            }

            using var hash = identify ? SHA256.Create() : null;
            using var hashing = hash != null ? new CryptoStream(stream, hash, CryptoStreamMode.Read, leaveOpen: true) : null;
            using var x = XmlReader.Create(hashing ?? (Stream)stream, new()
            {
                DtdProcessing = DtdProcessing.Prohibit,
                XmlResolver = null,
                IgnoreComments = true,
                IgnoreProcessingInstructions = true,
                MaxCharactersInDocument = o.MaxFileBytes
            });
            x.MoveToContent();
            if (x.LocalName != "TestRun" || x.Depth != 0)
            {
                throw new CliError("not_trx");
            }
            if (identify && Guid.TryParse(x.GetAttribute("id"), out var id))
            {
                r.Id = id.ToString("D");
            }

            string section = "";
            links?.BeginFile();
            while (x.Read())
            {
                if (x.NodeType != XmlNodeType.Element)
                {
                    continue;
                }

                if (x.Depth == 1)
                {
                    section = x.LocalName;
                }

                if (section == "Times" && x.Depth == 1)
                {
                    if (DateTimeOffset.TryParse(x.GetAttribute("start"), out var a) && DateTimeOffset.TryParse(x.GetAttribute("finish"), out var b) && b >= a)
                    {
                        start = true;
                        r.Seconds = Math.Round((b - a).TotalSeconds, 3);
                        if (_notBefore is { } n && a < n)
                        {
                            throw new CliError("stale_run");
                        }
                    }
                }
                else if (section == "Results" && x is { LocalName: "UnitTestResult", Depth: 2 })
                {
                    string name = x.GetAttribute("testName") ?? "", outcome = x.GetAttribute("outcome") ?? "";
                    links?.Result(x.GetAttribute("testId"));
                    total++;
                    if (Is(outcome, "Passed"))
                    {
                        passed++;
                    }
                    else if (Is(outcome, "Failed", "Error", "Timeout", "Aborted"))
                    {
                        failed++;
                    }
                    else if (Is(outcome, "NotExecuted", "Skipped"))
                    {
                        skipped++;
                    }
                    else
                    {
                        other++;
                    }

                    bool matches = name.Contains(_test, StringComparison.OrdinalIgnoreCase);
                    TimeSpan duration = default;
                    bool hasDuration = Mode == "slow" && matches &&
                        TimeSpan.TryParse(x.GetAttribute("duration"), CultureInfo.InvariantCulture, out duration) && duration >= TimeSpan.Zero;
                    if (Mode == "slow" && matches && !hasDuration)
                    {
                        _unranked++;
                    }

                    bool wanted = matches && (Mode == "detail" || Mode == "slow" && hasDuration || Mode == "failed" && Is(outcome, "Failed", "Error", "Timeout", "Aborted") || Mode == "skipped" && Is(outcome, "NotExecuted", "Skipped"));
                    bool retain = wanted && (_rows.Count < _top || Mode == "slow" && duration.TotalSeconds > Convert.ToDouble(_rows[^1]["seconds"]));
                    bool captureFailure = includeFailureMessages && r.FirstFailure == null && Is(outcome, "Failed", "Error", "Timeout", "Aborted");
                    var failure = captureFailure ? new Dictionary<string, object?> { ["test"] = Output.Safe(name, _maxChars) } : null;
                    Dictionary<string, object?>? row = null;
                    if (retain)
                    {
                        row = new()
                        {
                            ["report"] = file,
                            ["test"] = Output.Safe(name, _maxChars)
                        };
                        if (Mode is "detail" or "slow" || !Is(outcome, "Failed", "NotExecuted", "Skipped"))
                        {
                            row["outcome"] = Output.Safe(outcome, _maxChars);
                        }

                        if (name.Length > _maxChars)
                        {
                            row["truncated"] = true;
                        }

                        if (Mode == "slow")
                        {
                            row["seconds"] = duration.TotalSeconds;
                        }
                    }
                    bool displayDetails = retain && (Mode == "detail" || Mode == "failed" && includeFailureMessages);
                    var diagnostic = displayDetails ? row : failure;
                    if (!x.IsEmptyElement)
                    {
                        Details(x, diagnostic, diagnostic != null);
                    }
                    if (captureFailure)
                    {
                        if (Equals(failure!["test"], name) && name.Length > 0)
                            r.FirstFailureTest = name;
                        r.FirstFailure = diagnostic is not null && diagnostic.TryGetValue("message", out var message)
                            ? Output.Safe($"{failure!["test"]}: {message}", _maxChars) : failure!["test"] as string;
                    }
                    if (wanted)
                    {
                        if (row != null)
                        {
                            Row(row);
                        }
                        else
                        {
                            _matched++;
                        }
                    }
                }
                else if (section == "ResultSummary" && x.Depth == 1)
                {
                    if (summary)
                    {
                        throw new CliError("duplicate_summary");
                    }

                    summary = true;
                    r.Outcome = x.GetAttribute("outcome") ?? "";
                    if (!Is(r.Outcome, "Completed", "Passed"))
                    {
                        r.BadRun = true;
                        if (Mode == "runerrors")
                        {
                            Row(new()
                            {
                                ["report"] = file,
                                ["level"] = "outcome",
                                ["message"] = Output.Safe(r.Outcome, _maxChars)
                            });
                        }
                    }
                }
                else if (section == "ResultSummary" && x is { Depth: 2, LocalName: "Counters" })
                {
                    if (counters)
                    {
                        throw new CliError("duplicate_counters");
                    }

                    counters = true;
                    r.Total = Counter(x, "total");
                    r.Passed = Counter(x, "passed");
                    r.Failed = checked(Counter(x, "failed") + Counter(x, "error", true) + Counter(x, "timeout", true) + Counter(x, "aborted", true));
                    r.Skipped = Counter(x, "notExecuted");
                    r.Other = checked(r.Total - r.Passed - r.Failed - r.Skipped);
                    if (r.Other < 0)
                    {
                        throw new CliError("invalid_counters");
                    }
                }
                else if (section == "ResultSummary" && x.LocalName == "RunInfo")
                {
                    string level = x.GetAttribute("outcome") ?? "";
                    if (Is(level, "Error", "Failed", "Timeout", "Aborted"))
                    {
                        r.RunErrors++;
                        r.BadRun = true;
                    }
                    var text = Text(x);
                    if (acceptFilteredEmpty != null && Is(level, "Warning"))
                    {
                        warnings++;
                        if (!text.Cut && text.Value.AsSpan().TrimStart().StartsWith("No test matches the given testcase filter `", StringComparison.Ordinal))
                            filterWarning = text.Value.Trim();
                    }
                    if (Is(level, "Error", "Failed", "Timeout", "Aborted"))
                    {
                        r.FirstRunError ??= SafeText(text);
                    }
                    if (Mode == "runerrors")
                    {
                        Row(new()
                        {
                            ["report"] = file,
                            ["level"] = Output.Safe(level, _maxChars),
                            ["message"] = SafeText(text),
                            ["truncated"] = text.Cut || text.Value.Length > _maxChars
                        });
                    }
                }
                else if (section == "ResultSummary" && x.LocalName == "ErrorInfo")
                {
                    r.RunErrors++;
                    r.BadRun = true;
                    using var sub = x.ReadSubtree();
                    while (sub.Read())
                    {
                        if (sub is { NodeType: XmlNodeType.Element, LocalName: "Message" })
                        {
                            var text = Text(sub);
                            r.FirstRunError ??= SafeText(text);
                            if (Mode == "runerrors")
                            {
                                Row(new()
                                {
                                    ["report"] = file,
                                    ["level"] = "error",
                                    ["message"] = SafeText(text),
                                    ["truncated"] = text.Cut || text.Value.Length > _maxChars
                                });
                            }
                        }
                    }
                }
                else if (links != null && section == "TestDefinitions" && x is { LocalName: "UnitTest", Depth: 2 })
                {
                    links.Definition(x.GetAttribute("id"), x.GetAttribute("storage"));
                }
                else if (x.LocalName is "StdOut" or "StdErr" || x.Depth == 1 && section is not ("Times" or "Results" or "ResultSummary") && (links == null || section != "TestDefinitions"))
                {
                    using var sub = x.ReadSubtree();
                }
            }
            if (hashing != null)
            {
                hashing.CopyTo(Stream.Null);
                r.Sha256 = Convert.ToHexString(hash!.Hash!);
            }
            if (!summary || !counters)
            {
                throw new CliError("missing_summary");
            }

            if (_notBefore != null && !start)
            {
                throw new CliError("missing_run_time");
            }

            if (r.Total == 0 && total == 0 && !r.BadRun && warnings == 1 && filterWarning != null &&
                acceptFilteredEmpty?.Invoke(r, filterWarning) == true)
            {
                return r;
            }
            if (r.Total == 0)
            {
                throw new CliError("no_tests");
            }

            if (r.Total != total || r.Passed != passed || r.Failed != failed || r.Skipped != skipped || r.Other != other)
            {
                r.Invalid = true;
                var differences = new List<Dictionary<string, object?>>();
                foreach (var (counter, value, count) in new[]
                {
                    ("total", r.Total, total), ("passed", r.Passed, passed),
                    ("failed", r.Failed, failed), ("notExecuted", r.Skipped, skipped), ("other", r.Other, other)
                })
                {
                    if (value != count)
                    {
                        differences.Add(new()
                        {
                            ["counter"] = counter,
                            ["summary"] = value,
                            ["rows"] = count
                        });
                    }
                }
                Error(file, "counter_result_mismatch", differences, path);
            }
            else
            {
                links?.EndFile();
            }
        }
        catch (Exception e) { r.Invalid = true; Error(file, e is CliError ? e.Message : "unreadable_or_invalid_xml", reportPath: path); }
        return r;
    }

    private void Details(XmlReader x, Dictionary<string, object?>? row, bool include)
    {
        using var sub = x.ReadSubtree();
        while (sub.Read())
        {
            if (sub.NodeType != XmlNodeType.Element)
            {
                continue;
            }

            if (sub.LocalName == "InnerResults" || sub is { LocalName: "UnitTestResult", Depth: > 0 })
            {
                throw new CliError("unsupported_hierarchy");
            }

            if (sub.LocalName is "StdOut" or "StdErr" or "ResultFiles" or "CollectorDataEntries" || sub.LocalName == "ErrorInfo" && !include)
            {
                using var skip = sub.ReadSubtree();
            }
            else if (sub.Depth == 3 && include && (sub.LocalName == "Message" || sub.LocalName == "StackTrace" && _stackLines > 0))
            {
                bool stack = sub.LocalName == "StackTrace";
                var text = Text(sub);
                string value = text.Value;
                bool stackTruncated = false;
                if (stack)
                {
                    string[] lines = value.Split('\n').Where(line => !string.IsNullOrWhiteSpace(line)).ToArray();
                    value = string.Join(" | ", lines.Take(_stackLines));
                    stackTruncated = lines.Length > _stackLines;
                }
                string safe = SafeText((value, text.Cut));
                if (safe != "")
                {
                    row![stack ? "stack" : "message"] = safe;
                }

                if (text.Cut || value.Length > _maxChars || stackTruncated)
                {
                    row!["truncated"] = true;
                }
            }
        }
    }

    private string SafeText((string Value, bool Cut) text) => text.Cut ? "[diagnostic omitted: oversized input]" : Output.Safe(text.Value, _maxChars);

    private (string Value, bool Cut) Text(XmlReader x)
    {
        using var sub = x.ReadSubtree();
        int max = Math.Max(8192, _maxChars * 4);
        var b = new StringBuilder();
        char[] buffer = new char[256];
        bool cut = false;
        while (sub.Read())
        {
            if (sub.NodeType is not (XmlNodeType.Text or XmlNodeType.CDATA or XmlNodeType.Whitespace or XmlNodeType.SignificantWhitespace))
            {
                continue;
            }

            int n;
            while ((n = sub.ReadValueChunk(buffer, 0, buffer.Length)) > 0)
            {
                int take = Math.Min(n, max - b.Length);
                if (take > 0)
                {
                    b.Append(buffer, 0, take);
                }

                if (take < n)
                {
                    cut = true;
                    break;
                }
            }
            if (cut)
            {
                break;
            }
        }
        return (b.ToString(), cut);
    }
}
