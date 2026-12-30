using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace Dotcheck;

internal static partial class Runner
{
    private static string LockRoot(string project)
    {
        var dir = new DirectoryInfo(Directory.Exists(project) ? project : Path.GetDirectoryName(project)!);
        string fallback = dir.FullName;
        while (dir != null)
        {
            if (Directory.Exists(Path.Combine(dir.FullName, ".git")) || File.Exists(Path.Combine(dir.FullName, ".git")))
            {
                return dir.FullName;
            }

            dir = dir.Parent;
        }
        return fallback;
    }

    private static string SelectRunner(Options o)
    {
        string runner = o.Get("Runner", "Auto");
        if (!new[] { "Auto", "VSTest", "MTP" }.Contains(runner, StringComparer.OrdinalIgnoreCase))
        {
            throw new CliError("invalid_arguments");
        }

        if (!runner.Equals("Auto", StringComparison.OrdinalIgnoreCase))
        {
            return runner.Equals("MTP", StringComparison.OrdinalIgnoreCase) ? "MTP" : "VSTest";
        }

        for (var dir = new DirectoryInfo(Environment.CurrentDirectory); dir != null; dir = dir.Parent)
        {
            string config = Path.Combine(dir.FullName, "global.json");
            if (!File.Exists(config))
            {
                continue;
            }

            if (new FileInfo(config).Length > 1048576)
            {
                throw new CliError("invalid_arguments");
            }

            var node = JsonNode.Parse(File.ReadAllText(config), documentOptions: new()
            {
                CommentHandling = System.Text.Json.JsonCommentHandling.Skip,
                AllowTrailingCommas = true
            });
            return node?["test"]?["runner"]?.ToString() == "Microsoft.Testing.Platform" ? "MTP" : "VSTest";
        }
        return "VSTest";
    }
    public static (Dictionary<string, object?>, int) Run(Options o, out string? reportEvidence)
    {
        foreach (var a in o.Array("DotnetArgs"))
        {
            // Positional projects, response files and MSBuild property overrides can bypass managed ownership.
            if (a == "--" || a.StartsWith('@') || ManagedOption().IsMatch(a) || ManagedProperty().IsMatch(a))
            {
                throw new CliError("managed_argument_override");
            }
        }
        string project = Path.GetFullPath(o.Get("Project", "."));
        if (!File.Exists(project) && !Directory.Exists(project))
        {
            throw new CliError("invalid_arguments");
        }

        string runner = SelectRunner(o), verb = o.Flag("Build") ? "build" : "test";
        string id = Guid.NewGuid().ToString("D");
        var started = DateTimeOffset.UtcNow;
        var timer = Stopwatch.StartNew();
        int timeout = o.Number("TimeoutSeconds", 600, 1, 86400);
        int nativeExit = 2;
        string condition = "";
        var secondaryConditions = new List<string>();
        bool? tree = null;
        bool journalStarted = false;
        int? childExit = null;
        double? nativeSeconds = null;
        Dictionary<string, object?>? provenance = null;
        string? resultsRoot = o.Get("ResultsDirectory") != "" ? Path.GetFullPath(o.Get("ResultsDirectory")) : null;
        bool temporaryReports = false;
        Stopwatch? nativeTimer = null;
        StreamWriter? log = null;
        OwnedProcess? owned = null;
        NativeCapture? capture = null;
        Task[] readers = [];
        using var cancellation = new CancellationTokenSource();
        using var stopRequested = new CancellationTokenSource();
        ConsoleCancelEventHandler cancel = (_, e) => { e.Cancel = true; stopRequested.Cancel(); };
        using var terminate = OperatingSystem.IsLinux() ? PosixSignalRegistration.Create(PosixSignal.SIGTERM,
            context => { context.Cancel = true; stopRequested.Cancel(); }) : null;
        Console.CancelKeyPress += cancel;
        Dictionary<string, object?> Entry(string ev) => new()
        {
            ["schemaVersion"] = 1,
            ["toolVersion"] = ToolIdentity.Version,
            ["toolBuildId"] = ToolIdentity.BuildId,
            ["toolRuntimeId"] = ToolIdentity.RuntimeId,
            ["toolBuildMode"] = ToolIdentity.BuildMode,
            ["runId"] = id,
            ["event"] = ev,
            ["startedUtc"] = started.ToString("o"),
            ["project"] = project,
            ["reason"] = Output.Safe(o.Get("Reason"), o.MaxChars),
            ["filter"] = Output.Safe(o.Get("Filter"), o.MaxChars),
            ["configuration"] = Output.Safe(o.Get("Configuration", "Debug"), o.MaxChars),
            ["framework"] = Output.Safe(o.Get("Framework"), o.MaxChars),
            ["noBuild"] = o.Flag("NoBuild"),
            ["noRestore"] = o.Flag("NoRestore"),
            ["runner"] = runner,
            ["timeoutSeconds"] = o.Number("TimeoutSeconds", 600, 1, 86400),
            ["verb"] = verb,
            ["dotnetArgumentCount"] = o.Array("DotnetArgs").Length
        };
        NamedLock? workLock = null;
        try
        {
            if (o.Get("JournalPath") != "")
            {
                if (!Directory.Exists(Path.GetDirectoryName(Path.GetFullPath(o.Get("JournalPath")))))
                {
                    throw new CliError("journal_parent_missing");
                }

                Journal.Append(o.Get("JournalPath"), Entry("started"));
                journalStarted = true;
            }
            string workLockName = "dotcheck-" + NamedLock.Key(o.Get("LockRoot", LockRoot(FilePaths.LockPath(project))));
            workLock = new NamedLock(workLockName, 0, "build_outputs_busy");
            string? cleanupLease = OperatingSystem.IsLinux() ? workLockName + "-cleanup" : null;
            if (cleanupLease != null)
            {
                // A surviving worker keeps this lease until its descendants are gone.
                using var previousCleanup = new NamedLock(cleanupLease, 0, "build_outputs_busy");
            }
            string dotnet = OwnedProcess.FindOnPath(OperatingSystem.IsLinux() ? "dotnet" : "dotnet.exe")
                ?? throw new CliError("cannot_run_dotnet");
            var psi = new ProcessStartInfo(dotnet) { UseShellExecute = false, WorkingDirectory = Environment.CurrentDirectory };
            void Add(params string[] a)
            {
                foreach (string s in a)
                {
                    psi.ArgumentList.Add(s);
                }
            }
            Add(verb);
            if (verb == "test" && runner == "MTP")
            {
                if (Directory.Exists(project))
                {
                    throw new CliError("mtp_requires_explicit_project");
                }

                Add(Path.GetExtension(project) is ".sln" or ".slnx" ? "--solution" : "--project");
            }
            Add(project, "--configuration", o.Get("Configuration", "Debug"), "--verbosity", "quiet");
            if (o.Get("Framework") != "")
            {
                Add("--framework", o.Get("Framework"));
            }

            if (o.Flag("NoRestore"))
            {
                Add("--no-restore");
            }

            if (o.Flag("NoBuild"))
            {
                Add("--no-build");
            }

            if (verb == "build" || runner == "VSTest")
            {
                Add("-m:1", "/nodeReuse:false", "--tl:off");
            }

            if (verb == "test")
            {
                if (resultsRoot == null && runner == "MTP")
                {
                    // Separate runs must not overwrite each other's default MTP report names.
                    try
                    {
                        resultsRoot = TemporaryReports.Create(stopRequested.Token);
                        temporaryReports = true;
                    }
                    catch (Exception e) when (e is IOException or UnauthorizedAccessException)
                    {
                        throw new CliError("results_directory_unavailable");
                    }
                }
                if (resultsRoot != null)
                {
                    Add("--results-directory", resultsRoot);
                }

                if (runner == "VSTest")
                {
                    Add("--logger", "trx", "--logger", "console;verbosity=minimal");
                    if (o.Get("Filter") != "")
                    {
                        Add("--filter", o.Get("Filter"));
                    }
                }
            }
            Add(o.Array("DotnetArgs"));
            if (verb == "test" && runner == "MTP")
            {
                Add("--", "--report-trx");
                if (o.Get("Filter") != "")
                {
                    Add("--filter", o.Get("Filter"));
                }
            }
            psi.Environment["DOTNET_CLI_UI_LANGUAGE"] = "en";
            psi.Environment["DOTNET_NOLOGO"] = "1";
            psi.Environment["DOTNET_CLI_USE_MSBUILD_SERVER"] = "0";
            psi.Environment["MSBUILDDISABLENODEREUSE"] = "1";
            if (journalStarted)
            {
                provenance = RunProvenance.Snapshot(project, cleanupLease, stopRequested.Token);
                provenance["sdkVersion"] = RunProvenance.SdkVersion(psi, cleanupLease, stopRequested.Token);
                provenance["sdkEvidence"] = provenance["sdkVersion"] == null ? "unknown" : "dotnet_version_probe";
            }
            if (o.Get("LogPath") != "")
            {
                log = new StreamWriter(new FileStream(Path.GetFullPath(o.Get("LogPath")), FileMode.CreateNew, FileAccess.Write, FileShare.Read), new System.Text.UTF8Encoding(false));
            }

            capture = new(o, log, runner);
            nativeTimer = Stopwatch.StartNew();
            owned = new(psi, cleanupLease, stopRequested.Token);
            readers = [capture.Read(owned.Process.StandardOutput, cancellation.Token), capture.Read(owned.Process.StandardError, cancellation.Token, announcements: false)];
            int heartbeat = o.Number("HeartbeatSeconds", 0, 0, 86400);
            double next = heartbeat;
            while (!owned.WaitForExit(25))
            {
                if (stopRequested.IsCancellationRequested)
                {
                    condition = "cancelled";
                    nativeExit = 130;
                    break;
                }
                if (capture.Limit)
                {
                    condition = capture.LimitCondition;
                    nativeExit = 125;
                    break;
                }
                if (capture.Failed)
                {
                    condition = "capture_failed";
                    nativeExit = 2;
                    break;
                }
                if (nativeTimer.Elapsed.TotalSeconds >= timeout)
                {
                    condition = "timeout";
                    nativeExit = 124;
                    break;
                }
                if (heartbeat > 0 && timer.Elapsed.TotalSeconds >= next)
                {
                    Console.Error.WriteLine($"RUNNING elapsed={(int)timer.Elapsed.TotalSeconds}s");
                    next = timer.Elapsed.TotalSeconds + heartbeat;
                }
            }
            if (condition == "")
            {
                nativeExit = owned.ExitCode;
                childExit = nativeExit;
            }
        }
        catch (OperationCanceledException) when (stopRequested.IsCancellationRequested)
        {
            condition = "cancelled";
            nativeExit = 130;
        }
        catch (Exception e) { condition = e is CliError ? e.Message : "cannot_run_dotnet"; nativeExit = 2; }
        finally
        {
            if (nativeTimer != null)
            {
                nativeSeconds = Math.Round(nativeTimer.Elapsed.TotalSeconds, 3);
            }
            if (owned != null)
            {
                tree = owned.StopAndWait();
                // Stop descendants before draining: they can keep pipes open after native parent exit.
                try
                {
                    if (!Task.WaitAll(readers, 2000))
                    {
                        cancellation.Cancel();
                        if (condition == "")
                        {
                            condition = "pipe_drain_unfinished";
                        }
                    }
                }
                catch
                {
                    if (condition == "")
                    {
                        condition = "capture_failed";
                    }
                }
                cancellation.Cancel();
                try
                {
                    Task.WaitAll(readers, 1000);
                }
                catch { }
                owned.Dispose();
            }
            try
            {
                log?.Dispose();
            }
            catch
            {
                if (condition == "")
                    condition = "log_write_failed";
                else
                    secondaryConditions.Add("log_write_failed");
            }
            Console.CancelKeyPress -= cancel;
        }
        // Keep the worktree lock through report inspection and journal finalization.
        using var heldLock = workLock;
        timer.Stop();
        capture ??= new(o, null, runner);
        if (capture.Limit && condition == "")
        {
            condition = capture.LimitCondition;
            nativeExit = 125;
        }
        else if (capture.Limit && condition != capture.LimitCondition)
        {
            secondaryConditions.Add(capture.LimitCondition);
        }
        if (capture.Failed && condition == "")
        {
            condition = "capture_failed";
        }
        else if (capture.Failed && condition != "capture_failed")
        {
            secondaryConditions.Add("capture_failed");
        }
        if (tree is false)
        {
            if (condition == "")
                condition = "process_tree_unfinished";
            else
                secondaryConditions.Add("process_tree_unfinished");
        }

        if (condition != "" && nativeExit == 0)
        {
            nativeExit = 2;
        }

        ReportResult? reports = null;
        string[] paths = [];
        var reportErrors = new List<string>();
        List<Dictionary<string, object?>>? reportIssues = null;
        int reportExit = 0;
        string? setFailure = null;
        if (verb == "test")
        {
            try
            {
                // Only reports announced by this run are evidence; no directory is scanned for candidates.
                paths = capture.Reports.ToArray();
                bool outside = resultsRoot != null && paths.Any(path => !ReportSet.Contains(resultsRoot, path));
                if (outside)
                {
                    paths = paths.Where(path => ReportSet.Contains(resultsRoot!, path)).ToArray();
                }
                if (paths.Length > o.MaxFiles)
                {
                    reportErrors.Add("too_many_reports");
                    paths = [];
                    reportExit = 2;
                }
                var existing = paths.Where(File.Exists).ToArray();
                // Set errors are kept apart from file errors so that they never replace a native failure.
                string? setError = outside || capture.Runner.Unverified ? ReportSet.Unverified : null;
                if (setError != null)
                {
                    reportErrors.Add(setError);
                }
                if (existing.Length != paths.Length || paths.Length == 0 && setError == null)
                {
                    reportErrors.Add("missing_trx");
                    reportExit = 2;
                }
                var links = new ReportLinks();
                if (existing.Length > 0)
                {
                    string mode = o.Mode.ToLowerInvariant() is "summary" or "errors" or "warnings" ? "Failed" : o.Mode;
                    string filter = o.Get("Filter");
                    bool allowPartial = runner == "VSTest" && filter.Length > 0 && existing.Length > 1;
                    bool AcceptFilteredEmpty(Report report, string warning)
                    {
                        string prefix = $"No test matches the given testcase filter `{filter}` in ";
                        if (!warning.StartsWith(prefix, StringComparison.Ordinal))
                            return false;
                        string module = warning[prefix.Length..];
                        return capture.Runner.Executions(module) == 1 && links.FilteredModules.Add(module);
                    }
                    reports = new ReportReader(o.Copy(mode, existing, started), true, journalStarted || temporaryReports, links: links,
                        acceptFilteredEmpty: allowPartial ? AcceptFilteredEmpty : null).Read();
                    reportExit = Math.Max(reportExit, reports.Exit);
                    if (reports.Payload.GetValueOrDefault("errors") is List<Dictionary<string, object?>> errors)
                    {
                        reportIssues = errors;
                        reportErrors.AddRange(errors.Select(e => e["error"]!.ToString()!));
                    }
                }
                // File errors keep their specific codes; the set is compared only when every report is healthy.
                if (setError == null && reportExit != 2 && condition == "")
                {
                    var counts = new ReportCounts(reports!.Reports.Sum(r => r.Total), reports.Reports.Sum(r => r.Passed),
                        reports.Reports.Sum(r => r.Failed), reports.Reports.Sum(r => r.Skipped), reports.Reports.Sum(r => r.Other));
                    setError = ReportSet.Verify(capture.Runner, links, runner == "MTP", counts, nativeExit == 0);
                    if (setError != null)
                    {
                        reportErrors.Add(setError);
                    }
                }
                // A native failure stays the primary cause.
                if (setError != null && nativeExit == 0)
                {
                    reportExit = 2;
                    setFailure = setError;
                }
            }
            catch { reportExit = 2; reportErrors.Add("unreadable_report"); }
        }
        int exit = nativeExit != 0 ? nativeExit : reportExit;
        if (exit == 0 && capture.ErrorCount > 0)
        {
            exit = 1;
        }

        int warningThreshold = o.Number("MaxWarningDiagnostics", -1, -1, int.MaxValue);
        bool warningExceeded = warningThreshold >= 0 && capture.WarningCount > warningThreshold;
        if (exit == 0 && warningExceeded)
        {
            exit = 1;
        }

        var validReports = reports?.Reports.Where(r => !r.Invalid).ToArray() ?? [];
        bool runFailed = validReports.Any(r => r.RunErrors > 0 || r is { BadRun: true, Failed: 0 });
        bool testsFailed = validReports.Any(r => r.Failed > 0 || r.Other > 0);
        bool unexplainedNative = nativeExit != 0 && condition == "" && capture.ErrorCount == 0 && !runFailed && !testsFailed;
        var causes = new List<string>();
        if (condition != "")
            causes.Add(condition == "timeout" ? "timeout" : "runner_failed");
        if (capture.ErrorCount > 0)
            causes.Add("build_failed");
        if (reports?.Reports.Any(r => r.Outcome.Equals("Aborted", StringComparison.OrdinalIgnoreCase)) == true)
            causes.Add("aborted");
        if (reportExit == 2)
            causes.Add("report_invalid");
        if (runFailed || unexplainedNative && verb == "test" && reportExit != 2)
            causes.Add("test_run_failed");
        if (testsFailed)
            causes.Add("tests_failed");
        if (unexplainedNative && verb == "build")
            causes.Add("build_failed");
        if (o.Flag("FailOnSkipped") && validReports.Any(r => r.Skipped > 0))
            causes.Add("skipped_disallowed");
        if (warningExceeded)
            causes.Add("diagnostics_exceeded");
        string outcome = causes.FirstOrDefault() ?? "passed";
        var firstFailure = validReports.FirstOrDefault(r => !string.IsNullOrEmpty(r.FirstFailure));
        var firstRunError = validReports.FirstOrDefault(r => !string.IsNullOrEmpty(r.FirstRunError));
        reportEvidence = outcome switch
        {
            "tests_failed" => firstFailure?.Path,
            "test_run_failed" or "aborted" => firstRunError?.Path,
            "skipped_disallowed" => validReports.FirstOrDefault(r => r.Skipped > 0)?.Path,
            _ => null
        };
        if (reportEvidence == null && reportExit == 2)
            reportEvidence = reports?.FirstErrorPath ?? (setFailure != null ? validReports.FirstOrDefault()?.Path : null);
        var p = new Dictionary<string, object?>
        {
            ["phase"] = verb == "test" ? "TEST" : "BUILD",
            ["status"] = nativeExit == 0 && reportExit == 2 ? "invalid" : exit == 0 ? "pass" : "fail",
            ["exit"] = exit,
            ["nativeExit"] = nativeExit,
            ["seconds"] = Math.Round(timer.Elapsed.TotalSeconds, 3),
            ["outcome"] = outcome,
            ["runId"] = id,
            ["processTreeCompleted"] = tree,
            ["warningDiagnostics"] = capture.WarningCount,
            ["childExit"] = childExit
        };
        if (nativeSeconds != null)
            p["nativeSeconds"] = nativeSeconds.Value;
        if (provenance != null)
            p["provenance"] = provenance;
        if (verb == "test")
        {
            p["reports"] = paths;
            p["total"] = reports?.Reports.Sum(r => r.Total) ?? 0;
            p["passed"] = reports?.Reports.Sum(r => r.Passed) ?? 0;
            p["failed"] = reports?.Reports.Sum(r => r.Failed) ?? 0;
            p["skipped"] = reports?.Reports.Sum(r => r.Skipped) ?? 0;
            p["other"] = reports?.Reports.Sum(r => r.Other) ?? 0;
            if (journalStarted && reports != null)
            {
                var identities = new List<Dictionary<string, object?>>();
                foreach (var report in reports.Reports.Where(r => r.Sha256 != null))
                {
                    int index = Array.FindIndex(paths, path => FilePaths.Comparer.Equals(path, report.Path));
                    var identity = new Dictionary<string, object?> { ["reportIndex"] = index, ["sha256"] = report.Sha256 };
                    if (report.Id != null)
                        identity["id"] = report.Id;
                    identities.Add(identity);
                }
                p["reportIdentities"] = identities;
            }
        }
        if (capture.ErrorCount > 0)
        {
            p["errorDiagnostics"] = capture.ErrorCount;
        }

        if (warningExceeded)
        {
            p["maxWarningDiagnostics"] = warningThreshold;
        }

        if (condition != "")
        {
            p["condition"] = condition;
            if (secondaryConditions.Count > 0)
                p["secondaryConditions"] = secondaryConditions.ToArray();
        }

        if (reportErrors.Count > 0)
        {
            p["reportErrors"] = reportErrors.Distinct().ToArray();
        }
        if (reportIssues is { Count: > 0 })
        {
            p["reportIssues"] = reportIssues;
            p["reportIssuesOmitted"] = (long)reports!.Payload["invalid"]! - reportIssues.Count;
        }
        if (causes.Count > 0)
        {
            p["causes"] = causes.ToArray();
        }

        if (o.Get("LogPath") != "")
        {
            p["log"] = Path.GetFullPath(o.Get("LogPath"));
        }

        List<Dictionary<string, object?>> items = [];
        if (o.Mode.Equals("Warnings", StringComparison.OrdinalIgnoreCase) || o.Mode.Equals("Summary", StringComparison.OrdinalIgnoreCase) && outcome == "diagnostics_exceeded")
        {
            items = capture.Warnings;
            p["omitted"] = capture.WarningCount - items.Count;
        }
        else if (o.Mode.Equals("Errors", StringComparison.OrdinalIgnoreCase) || exit != 0 && capture.ErrorCount > 0)
        {
            items = capture.Errors;
            p["omitted"] = capture.ErrorCount - items.Count;
        }
        else if (reports != null && (!o.Mode.Equals("Summary", StringComparison.OrdinalIgnoreCase) || exit != 0))
        {
            items = reports.Items;
            p["omitted"] = reports.Payload.GetValueOrDefault("omitted", 0);
            if (reports.Payload.TryGetValue("unranked", out var value))
            {
                p["unranked"] = value;
            }
        }
        if (items.Count > 0)
        {
            p["items"] = items;
        }

        if (exit != 0 && items.Count == 0)
        {
            p["diagnostics"] = capture.Tail.ToArray();
        }

        if (exit != 0)
        {
            string? fact = outcome switch
            {
                "report_invalid" => setFailure == ReportSet.NoTests && o.Get("Filter") != "" ? "no_tests: a module ran zero tests; check -Filter" :
                    reportIssues?.Count > 0 ? Output.ReportFact(reportIssues[0]) : reportErrors.FirstOrDefault(),
                "timeout" => $"timeoutSeconds={timeout}",
                "runner_failed" => condition == "results_directory_unavailable" ? "results_directory_unavailable: pass a writable -ResultsDirectory" : condition,
                "skipped_disallowed" => $"FailOnSkipped rejected {p["skipped"]} skipped result(s)",
                "build_failed" => capture.Errors.FirstOrDefault()?.GetValueOrDefault("message") as string,
                "diagnostics_exceeded" => $"warningDiagnostics={capture.WarningCount} threshold={warningThreshold}",
                "tests_failed" => firstFailure?.FirstFailure ?? $"failed={p["failed"]} other={p["other"]}",
                "test_run_failed" or "aborted" => firstRunError?.FirstRunError,
                _ => null
            };
            p["fact"] = fact ?? $"nativeExit={nativeExit}";
        }

        if (journalStarted)
        {
            var entry = Entry("finished");
            entry["finishedUtc"] = DateTimeOffset.UtcNow.ToString("o");
            var saved = new Dictionary<string, object?>(p);
            if (capture.Errors.Count > 0 && !ReferenceEquals(items, capture.Errors))
                saved["errorItems"] = capture.Errors;
            if (capture.Warnings.Count > 0 && !ReferenceEquals(items, capture.Warnings))
                saved["warningItems"] = capture.Warnings;
            entry["result"] = saved;
            try
            {
                Journal.Append(o.Get("JournalPath"), entry);
                p["journalRecorded"] = true;
                string? replayMode = outcome switch
                {
                    "diagnostics_exceeded" => "Warnings",
                    "build_failed" when capture.Errors.Count > 0 => "Errors",
                    "tests_failed" when paths.Length > 0 => "Failed",
                    "skipped_disallowed" => "Skipped",
                    "test_run_failed" or "aborted" when paths.Length > 0 => "RunErrors",
                    _ when exit != 0 => "Summary",
                    _ => null
                };
                if (replayMode != null && Output.ReplayCommand(o.Get("JournalPath"), id, replayMode, o.Top,
                    validReports.Select(r => r.FirstFailureTest).FirstOrDefault(name => name != null)) is { } command)
                {
                    p["nextCommand"] = command;
                }
            }
            catch
            {
                if (reportEvidence == null && outcome == "passed" && validReports.Length == 1)
                    reportEvidence = validReports[0].Path;
                exit = 2;
                p["exit"] = exit;
                p["status"] = "fail";
                p["outcome"] = "runner_failed";
                p["condition"] = "journal_write_failed";
                p["fact"] = "journal_write_failed";
            }
        }
        if (temporaryReports && tree == true)
            TemporaryReports.Complete(resultsRoot!, paths, reports?.Reports);
        return (p, exit);
    }

    [GeneratedRegex(@"^(?:-l|--logger|--results-directory|--report-trx(?:-filename)?|--project|--solution|--no-build|--no-restore|--filter|--configuration|-c|--framework|-f)(?:$|[:=])", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant, 250)]
    private static partial Regex ManagedOption();

    [GeneratedRegex(@"^[/\-](?:p|property):.*\b(?:Configuration|TargetFramework\w*|VSTest\w*|TestRunner\w*|OutputPath|BaseOutputPath|MSBuildProjectExtensionsPath)\s*=", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant, 250)]
    private static partial Regex ManagedProperty();
}
