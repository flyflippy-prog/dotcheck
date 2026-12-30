using Dotcheck;
using System.Text.Json;

string root = Path.Combine(Path.GetTempPath(), "dotcheck-behavior-" + Guid.NewGuid().ToString("N"));
Directory.CreateDirectory(root);
string fixture = Path.GetFullPath(args.Length > 0 ? args[0] : "tests/fixtures");
int checks = 0;
void Check(bool condition, string name) { if (!condition) { throw new Exception("FAIL " + name); } checks++; }
var sweepRoot = Directory.CreateDirectory(Path.Combine(root, "sweep"));
var sweepDirs = new List<DirectoryInfo>();
foreach (string name in new[] { "dotcheck-mtp-a", "dotcheck-mtp-b" })
{
    var directory = sweepRoot.CreateSubdirectory(name);
    sweepDirs.Add(directory);
    var path = Path.Combine(directory.FullName, "test.trx");
    File.WriteAllText(path, "fixture");
    var digest = Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(File.ReadAllBytes(path)));
    TemporaryReports.Complete(directory.FullName, [path], [new Report { Path = path, Sha256 = digest }]);
}
TemporaryReports.Sweep(sweepRoot, "", DateTime.UtcNow.AddDays(1), default, () => true);
Check(!Directory.Exists(sweepDirs[0].FullName) && Directory.Exists(sweepDirs[1].FullName), "MTP finishes one file despite elapsed budget");
TemporaryReports.Sweep(sweepRoot, "", DateTime.UtcNow.AddDays(1), default);
Check(!Directory.Exists(sweepDirs[1].FullName), "MTP resumes after elapsed budget");
var queueRoot = Directory.CreateDirectory(Path.Combine(root, "cursor-queue"));
for (int index = 0; index < 33; index++)
{
    var directory = queueRoot.CreateSubdirectory($"dotcheck-mtp-{index:D3}");
    var reportPath = Path.Combine(directory.FullName, "test.trx");
    File.WriteAllText(reportPath, "fixture");
    var hash = Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(File.ReadAllBytes(reportPath)));
    TemporaryReports.Complete(directory.FullName, [reportPath], [new Report { Path = reportPath, Sha256 = hash }]);
    if (index < 32)
        File.WriteAllText(Path.Combine(directory.FullName, "foreign.log"), "keep");
}
string cursorDir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "dotcheck", "mtp-cleanup");
Directory.CreateDirectory(cursorDir);
string cursorPath = Path.Combine(cursorDir, NamedLock.Key(queueRoot.FullName) + ".cursor");
try
{
    foreach (string invalid in new[] { "", "bad", new string('x', 129) })
    {
        File.WriteAllText(cursorPath, invalid);
        TemporaryReports.Sweep(queueRoot, "", DateTime.UtcNow.AddDays(1), default, () => false);
        Check(Directory.Exists(Path.Combine(queueRoot.FullName, "dotcheck-mtp-032")), "MTP first sweep with corrupt cursor");
        TemporaryReports.Sweep(queueRoot, "", DateTime.UtcNow.AddDays(1), default, () => false);
        Check(!Directory.Exists(Path.Combine(queueRoot.FullName, "dotcheck-mtp-032")), "MTP advances after corrupt cursor");
        var repeat = queueRoot.CreateSubdirectory("dotcheck-mtp-032");
        var path = Path.Combine(repeat.FullName, "test.trx");
        File.WriteAllText(path, "fixture");
        var hash = Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(File.ReadAllBytes(path)));
        TemporaryReports.Complete(repeat.FullName, [path], [new Report { Path = path, Sha256 = hash }]);
    }
}
finally { File.Delete(cursorPath); }
using (var cancelled = new CancellationTokenSource())
using (var input = new MemoryStream(new byte[16384]))
{
    cancelled.Cancel();
    bool interrupted = false;
    try
    {
        TemporaryReports.Matches(input, "", cancelled.Token);
    }
    catch (OperationCanceledException) { interrupted = true; }
    Check(interrupted && input.Position < input.Length, "MTP hash observes cancellation while reading");
}
if (OperatingSystem.IsLinux())
{
    var raceRoot = Directory.CreateDirectory(Path.Combine(root, "race"));
    string racePath = Path.Combine(raceRoot.FullName, "test.trx");
    File.WriteAllText(racePath, "owned");
    string originalHash = Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(File.ReadAllBytes(racePath)));
    bool deleted = TemporaryReports.DeleteVerified(new FileInfo(racePath), originalHash, default, ".dotcheck-pending-test",
        () => File.WriteAllText(racePath, "other"));
    Check(!deleted && File.ReadAllText(racePath) == "other", "MTP retains replacement between checks");
    File.WriteAllText(racePath, "owned");
    using var cancellation = new CancellationTokenSource();
    bool observed = false;
    try
    {
        TemporaryReports.DeleteVerified(new FileInfo(racePath), originalHash, cancellation.Token, ".dotcheck-pending-test",
            () => cancellation.Cancel());
    }
    catch (OperationCanceledException) { observed = true; }
    Check(observed && File.ReadAllText(racePath) == "owned", "MTP cancellation retains original before move");
    using var afterCancellation = new CancellationTokenSource();
    observed = false;
    try
    {
        TemporaryReports.DeleteVerified(new FileInfo(racePath), originalHash, afterCancellation.Token,
            ".dotcheck-pending-test", afterMove: () => afterCancellation.Cancel());
    }
    catch (OperationCanceledException) { observed = true; }
    Check(observed && File.ReadAllText(racePath) == "owned" &&
        !Directory.Exists(Path.Combine(raceRoot.FullName, ".dotcheck-pending-test")), "MTP cancellation restores report after move");
    File.WriteAllText(racePath, "owned");
    try
    {
        TemporaryReports.DeleteVerified(new FileInfo(racePath), originalHash, default, ".dotcheck-pending-test",
            afterMove: () => { File.WriteAllText(racePath, "foreign"); throw new OperationCanceledException(); });
    }
    catch (IOException) { }
    catch (OperationCanceledException) { }
    Check(File.ReadAllText(racePath) == "foreign" &&
        File.ReadAllText(Path.Combine(raceRoot.FullName, ".dotcheck-pending-test", "test.trx")) == "owned",
        "MTP restore conflict preserves both reports");
}
void Invalid(string code, Action action, string name)
{
    try
    {
        action();
        throw new Exception("Expected rejection " + name);
    }
    catch (CliError e) { Check(e.Message == code, name); }
}
Options Opt(params string[] a) { var o = Options.Parse(a); o.Validate(); return o; }
var posix = Opt("--run", "--project", "app.csproj", "--no-build", "--max-log-mib", "2",
    "--dotnet-args", "-p:Example=true", "--max-output-bytes", "4096", "--json");
Check(posix.Flag("NoBuild") && posix.Get("Project") == "app.csproj" && posix.MaxLogBytes == 2097152 &&
    posix.MaxOutputBytes == 4096 && posix.Flag("Json") &&
    posix.Array("DotnetArgs").SequenceEqual(["-p:Example=true"]), "POSIX aliases and native argument boundary");
Check(Opt("--path", "a.trx", "-Path", "b.trx", "--max-file-mib", "2").Array("Path")
    .SequenceEqual(["a.trx", "b.trx"]), "POSIX and legacy path arrays combine");
Check(Opt("--run", "--dotnet-args", "-p:Example=true", "--no-build", "--no-restore", "--results-directory", "owned")
    .Array("DotnetArgs").SequenceEqual(["-p:Example=true", "--no-build", "--no-restore", "--results-directory", "owned"]),
    "native overrides remain subject to native argument validation");
Invalid("invalid_arguments", () => Opt("--version", "--max-output-bytes", "4096", "-MaxOutputBytes", "4096"), "mixed scalar duplicate");
Invalid("invalid_arguments", () => Opt("--version", "--max--output-bytes", "4096"), "misspelled POSIX alias");
Check(Opt("-Run", "-Json", "-Compact").Flag("Compact"), "compact run opt-in");
Check(Opt("-Run").CompactRunOutput && !Opt("-Run", "-Full").CompactRunOutput &&
    !Opt("-Run", "-Json").CompactRunOutput && !Opt("-Run", "-Mode", "Errors").CompactRunOutput,
    "compact text default and detailed output selection");
Invalid("invalid_arguments", () => Opt("-Run", "-Json", "-Full"), "full switch selects text");
Invalid("invalid_arguments", () => Opt("-Run", "-Compact"), "compact requires JSON");
Invalid("invalid_arguments", () => Opt("-Run", "-Json", "-Compact", "-Mode", "Failed"), "compact requires summary");
var compactSource = new Dictionary<string, object?>
{
    ["phase"] = "TEST",
    ["status"] = "fail",
    ["outcome"] = "build_failed",
    ["exit"] = 1,
    ["items"] = new List<Dictionary<string, object?>> { new()
    {
        ["code"] = "CS1525", ["location"] = Path.GetFullPath(@"synthetic\Test.cs(5,2)"), ["message"] = "invalid expression"
    } },
    ["journalRecorded"] = true,
    ["runId"] = "synthetic-run",
    ["errorDiagnostics"] = 1,
    ["provenance"] = "synthetic"
};
var compactResult = Output.CompactRun(compactSource);
Check(Equals(compactResult["exit"], 1) && Equals(compactResult["code"], "CS1525") &&
    Equals(compactResult["location"], @"synthetic\Test.cs(5,2)") && Equals(compactResult["runId"], "synthetic-run") &&
    !compactResult.ContainsKey("provenance") && compactSource.ContainsKey("provenance"), "compact compiler evidence and projection isolation");
Check(Output.CompactText(compactResult).StartsWith("FAIL build_failed exit=1 ", StringComparison.Ordinal) &&
    Output.CompactText(compactResult).Contains(@"code=CS1525 location=synthetic\Test.cs(5,2)", StringComparison.Ordinal),
    "compact text renders the same diagnostic");
var compactSuccess = new Dictionary<string, object?> { ["outcome"] = "passed", ["warningDiagnostics"] = 1 };
Check(Equals(Output.CompactRun(compactSuccess)["warningDiagnostics"], 1), "compact success retains warnings");
compactSuccess["warningDiagnostics"] = 0;
Check(!Output.CompactRun(compactSuccess).ContainsKey("warningDiagnostics"), "compact success omits zero warnings");
string evidenceLog = Path.Combine(root, "owned.log");
File.WriteAllText(evidenceLog, "synthetic");
var missingReport = Path.Combine(root, "absent.trx");
var evidenceSource = new Dictionary<string, object?>
{
    ["outcome"] = "tests_failed",
    ["reports"] = new[] { evidenceLog, missingReport },
    ["log"] = evidenceLog
};
var evidenceProjection = Output.CompactRun(evidenceSource, missingReport);
Check(!evidenceProjection.ContainsKey("report") && Equals(evidenceProjection["log"], evidenceLog),
    "compact uses existing log when exact report is missing");
foreach (string outcome in new[] { "skipped_disallowed", "timeout", "report_invalid" })
{
    var failure = new Dictionary<string, object?>
    {
        ["outcome"] = outcome,
        ["journalRecorded"] = true,
        ["runId"] = "synthetic-run"
    };
    Check(Equals(Output.CompactRun(failure)["runId"], "synthetic-run"), $"compact replay ID for {outcome}");
    failure["journalRecorded"] = false;
    Check(!Output.CompactRun(failure).ContainsKey("runId"), $"compact skips unsaved ID for {outcome}");
}
((List<Dictionary<string, object?>>)compactSource["items"]!)[0]["message"] = new string('界', 1200);
compactSource["causes"] = new[] { "build_failed", "report_invalid", "diagnostics_exceeded" };
compactSource["secondaryConditions"] = new[] { "process_tree_unfinished" };
compactSource["processTreeCompleted"] = false;
compactSource["warningDiagnostics"] = 2;
compactSource["maxWarningDiagnostics"] = 0;
compactSource["reportIssues"] = new List<Dictionary<string, object?>>() { new()
{
    ["error"] = "counter_result_mismatch",
    ["counterDifferences"] = new List<Dictionary<string, object?>>() { new()
    {
        ["counter"] = "notExecuted", ["summary"] = 0, ["rows"] = 1
    } }
} };
foreach (var (options, json) in new[]
{
    (Opt("-Run", "-MaxOutputBytes", "1024"), false),
    (Opt("-Run", "-Json", "-Compact", "-MaxOutputBytes", "1024"), true)
})
{
    using var captured = new StringWriter();
    var stdout = Console.Out;
    try
    {
        Console.SetOut(captured);
        Output.Emit(compactSource, options);
    }
    finally
    {
        Console.SetOut(stdout);
    }
    string response = captured.ToString();
    Check(System.Text.Encoding.UTF8.GetByteCount(response) <= 1024, "compact compiler UTF-8 output limit");
    if (json)
    {
        using var document = JsonDocument.Parse(response);
        var fields = document.RootElement;
        Check(fields.GetProperty("outputTruncated").GetBoolean() && fields.GetProperty("exit").GetInt32() == 1 &&
            fields.GetProperty("code").GetString() == "CS1525" && fields.GetProperty("location").GetString() == @"synthetic\Test.cs(5,2)" &&
            !fields.TryGetProperty("message", out _), "capped compact JSON retains compiler code and location");
        Check(fields.GetProperty("hiddenRecords").GetInt64() == 2 && !fields.GetProperty("processTreeCompleted").GetBoolean() &&
            fields.GetProperty("causes").GetArrayLength() == 3 && fields.GetProperty("secondaryConditions").GetArrayLength() == 1 &&
            fields.GetProperty("warningDiagnostics").GetInt32() == 2 && fields.GetProperty("maxWarningDiagnostics").GetInt32() == 0 &&
            fields.GetProperty("counter").GetString() == "notExecuted" && fields.GetProperty("summary").GetInt32() == 0 &&
            fields.GetProperty("rows").GetInt32() == 1, "capped compact JSON retains short facts");
    }
    else
    {
        Check(response.Contains("exit=1", StringComparison.Ordinal) &&
            response.Contains("outputTruncated=true", StringComparison.Ordinal) &&
            response.Contains(@"location=synthetic\Test.cs(5,2)", StringComparison.Ordinal) &&
            response.Contains("code=CS1525", StringComparison.Ordinal) &&
            !response.Contains("message=", StringComparison.Ordinal), "capped compact text retains compiler code and location");
        Check(response.Contains("hiddenRecords=2", StringComparison.Ordinal) &&
            response.Contains("processTreeCompleted=false", StringComparison.Ordinal) &&
            response.Contains("causes=build_failed,report_invalid,diagnostics_exceeded", StringComparison.Ordinal) &&
            response.Contains("secondaryConditions=process_tree_unfinished", StringComparison.Ordinal) &&
            response.Contains("warningDiagnostics=2 maxWarningDiagnostics=0", StringComparison.Ordinal) &&
            response.Contains("counter=notExecuted summary=0 rows=1", StringComparison.Ordinal), "capped compact text retains short facts");
    }
}
ReportResult Read(string file, params string[] extra) => new ReportReader(Opt(new[] { "-Path", Path.Combine(fixture, file) }.Concat(extra).ToArray())).Read();
foreach (var (file, exit) in new[] { ("passed.trx", 0), ("failed.trx", 1), ("skipped.trx", 0), ("aborted.trx", 1), ("mismatch.trx", 2), ("hierarchy.trx", 2), ("xxe.trx", 2), ("empty.trx", 2) })
{
    Check(Read(file).Exit == exit, file);
}

Check(Read("skipped.trx", "-FailOnSkipped").Exit == 1, "skip policy");
Check(Read("agent/consistent-skip.trx").Exit == 0 && Read("agent/consistent-skip.trx", "-FailOnSkipped").Exit == 1, "consistent skip fixture");
var conflict = Read("agent/counter-conflict.trx", Path.Combine(fixture, "agent/consistent-skip.trx"));
using (var document = JsonDocument.Parse(Output.Json(conflict.Payload)))
{
    var error = document.RootElement.GetProperty("errors")[0];
    var difference = error.GetProperty("counterDifferences")[0];
    Check(conflict.Exit == 2 && conflict.Reports.Count == 2 && error.GetProperty("report").GetString()!.EndsWith("counter-conflict.trx") &&
        difference.GetProperty("counter").GetString() == "notExecuted" && difference.GetProperty("summary").GetInt64() == 0 &&
        difference.GetProperty("rows").GetInt64() == 1, "mixed TRX and bounded counter evidence");
}
foreach (string mode in new[] { "Failed", "Skipped", "Slow", "Detail", "RunErrors" })
{
    var result = Read("failed.trx", "-Mode", mode, "-Test", mode == "RunErrors" ? "" : "Synthetic");
    Check(result.Exit == 1, "filter cannot clear health " + mode);
    string json = Output.Json(result.Payload);
    Check(!json.Contains("synthetic-secret") && !json.Contains("private-stdout") && !json.Contains("private-stderr"), "private diagnostics " + mode);
}
Check(Read("passed.trx", "-NotBefore", "2099-01-01T00:00:00Z").Exit == 2, "freshness");
Check(Read("skipped.trx", "-Mode", "Slow").Payload.ContainsKey("unranked"), "unranked duration");
Check(Read("passed.trx", "-Mode", "Detail", "-Test", "absent").Exit == 2, "no detail match");
Invalid("invalid_arguments", () => Opt("-Path", "x", "-Top", "0"), "top min");
Invalid("invalid_arguments", () => Opt("-Path", "x", "-MaxChars", "4500"), "max chars");
Invalid("invalid_arguments", () => Opt("-Path", "x", "-StackLines", "2"), "stack opt in");
Invalid("invalid_arguments", () => Opt("-Build", "-Run"), "actions conflict");
Invalid("invalid_arguments", () => Opt("-LastRun", "-JournalPath", "x", "-NoRestore"), "inspection inert");
Invalid("invalid_arguments", () => Opt("-Path", "x", "-Mode", "Detail"), "detail needs filter");
Check(Opt("--p", "a", "b", "-Json:$false").Array("Path").Length == 2, "native array and switch false");
Check(!Opt("-Path", "a", "-Json:false").Flag("Json"), "false switch");
Check(Options.WantsJson(["--Json:$true", "-invalid"]) && !Options.WantsJson(["-Json", "-Json:false"]), "JSON parse error envelope");
Check(Opt("-Path", "a", "-NotBefore", "2026-10-20T14:00:00+02:00").NotBefore!.Value.UtcDateTime.Hour == 12, "timezone");
string many = Path.Combine(root, "many");
Directory.CreateDirectory(many);
File.Copy(Path.Combine(fixture, "passed.trx"), Path.Combine(many, "a.trx"));
File.Copy(Path.Combine(fixture, "passed.trx"), Path.Combine(many, "b.trx"));
Invalid("too_many_reports", () => new ReportReader(Opt("-Path", many, "-MaxFiles", "1")).Read(), "file limit");
Directory.CreateDirectory(Path.Combine(many, "nested"));
File.Copy(Path.Combine(fixture, "passed.trx"), Path.Combine(many, "nested/c.trx"));
Check(new ReportReader(Opt("-Path", many)).Read().Reports.Count == 2, "nonrecursive");
Check(new ReportReader(Opt("-Path", many, "-Recurse")).Read().Reports.Count == 3, "recursive");
string large = Path.Combine(root, "large.trx");
File.WriteAllText(large, new string('x', 1048577));
Check(new ReportReader(Opt("-Path", large, "-MaxFileMiB", "1")).Read().Exit == 2, "size bound");
string duplicate = Path.Combine(root, "duplicate.trx");
File.WriteAllText(duplicate, File.ReadAllText(Path.Combine(fixture, "passed.trx")).Replace("</TestRun>", "<ResultSummary outcome='Completed'/></TestRun>"));
Check(new ReportReader(Opt("-Path", duplicate)).Read().Exit == 2, "duplicate summary");
Check(Output.Safe("password=abc Bearer XYZ https://a:b@example.test/path?q=secret").Contains("[redacted]") && !Output.Safe("password=abc").Contains("abc"), "redaction");
Check(Output.Safe(new string('x', 40000) + "password=synthetic-private") == "[diagnostic omitted: oversized input]", "oversized diagnostics are omitted without exposing a prefix");
var jsonPayload = new Dictionary<string, object?>
{
    ["null"] = null,
    ["signed"] = -7,
    ["count"] = 123L,
    ["seconds"] = 1.25,
    ["tree"] = false,
    ["reports"] = new[] { "Unicode отчёт.trx" },
    ["items"] = new List<Dictionary<string, object?>> { new() { ["message"] = "safe" } }
};
using (var generatedJson = JsonDocument.Parse(Output.Json(jsonPayload)))
{
    Check(generatedJson.RootElement.GetProperty("null").ValueKind == JsonValueKind.Null &&
        generatedJson.RootElement.GetProperty("signed").GetInt32() == -7 &&
        !generatedJson.RootElement.GetProperty("tree").GetBoolean() &&
        generatedJson.RootElement.GetProperty("reports")[0].GetString() == "Unicode отчёт.trx", "source-generated JSON preserves value types and nulls");
}
var capture = new NativeCapture(Opt("-Build", "-MaxFiles", "1"), null);
using (var nativeText = new StreamReader(new MemoryStream(System.Text.Encoding.UTF8.GetBytes(
    "Results File: same.trx\nResults File: same.trx\nfile.cs: warning CS0001: repeated\nfile.cs: warning CS0001: repeated\n"))))
{
    capture.Read(nativeText, CancellationToken.None).GetAwaiter().GetResult();
}
Check(!capture.Limit && capture.Reports.Count == 1 && capture.WarningCount == 1, "duplicate report announcements and diagnostics do not consume distinct limits");

string linkPath = Path.Combine(root, "links.trx");
ReportLinks Links(string results, string definitions, int tests, bool definitionsFirst = false, ReportLinks? links = null)
{
    links ??= new();
    string first = $"<Results>{results}</Results>", second = $"<TestDefinitions>{definitions}</TestDefinitions>";
    File.WriteAllText(linkPath, $"<TestRun>{(definitionsFirst ? second + first : first + second)}<ResultSummary outcome='Completed'><Counters total='{tests}' passed='{tests}' failed='0' notExecuted='0'/></ResultSummary></TestRun>");
    var read = new ReportReader(Opt("-Path", linkPath), links: links).Read();
    Check(read.Exit == 0, "linked report stays healthy " + Output.Json(read.Payload));
    return links;
}
static string Row(string id) => $"<UnitTestResult testId='{id}' testName='T' outcome='Passed'/>";
static string Definition(string id, string storage) => $"<UnitTest id='{id}' name='T' storage='{storage}'/>";
string one = Guid.NewGuid().ToString("D"), two = Guid.NewGuid().ToString("D");
foreach (bool definitionsFirst in new[] { false, true })
{
    var linked = Links(Row(one) + Row(one), Definition(one, "a.dll") + Definition(two, "unused.dll"), 2, definitionsFirst);
    Check(!linked.Unverified && linked.Modules.Single() is { Key: "a.dll", Value: 1 }, "data rows link once, unused definitions do not count");
}
Check(Links(Row(one), Definition(two, "a.dll"), 1).Unverified, "result without definition");
Check(Links("<UnitTestResult testName='T' outcome='Passed'/>", Definition(one, "a.dll"), 1).Unverified, "result without test id");
Check(Links(Row(one), Definition(one, "a.dll") + Definition(one, "b.dll"), 1).Unverified, "conflicting definitions");
Check(Links(Row("legacy-id"), Definition("legacy-id", "a.dll"), 1) is { Unverified: false, Modules.Count: 1 }, "non-GUID ids");
Check(!Links(Row(one) + Row(two), Definition(one, "a.dll") + Definition(two, "a.dll"), 2, links: new() { MaxTests = 2 }).Unverified, "test limit boundary");
Check(Links(Row(one) + Row(two), Definition(one, "a.dll") + Definition(two, "a.dll"), 2, links: new() { MaxTests = 1 }).Unverified, "test limit exceeded");
Check(!Links(Row("abcd"), Definition("abcd", "a.dll"), 1, links: new() { MaxTestCharacters = 4 }).Unverified, "id byte boundary");
Check(Links(Row("abcd"), Definition("abcd", "a.dll"), 1, links: new() { MaxTestCharacters = 3 }).Unverified, "id bytes exceeded");
Check(!Links(Row(one), Definition(one, "a.dll"), 1, links: new() { MaxModules = 1, MaxModuleCharacters = 5 }).Unverified, "module limit boundary");
Check(Links(Row(one) + Row(two), Definition(one, "a.dll") + Definition(two, "b.dll"), 2, links: new() { MaxModules = 1 }).Unverified, "module count exceeded");
Check(Links(Row(one), Definition(one, "a.dll"), 1, links: new() { MaxModuleCharacters = 4 }).Unverified, "module path bytes exceeded");
Check(new ReportReader(Opt("-Path", linkPath)).Read().Exit == 0, "plain inspection does not require storage");

static void Store(ReportLinks links, string storage)
{
    links.BeginFile();
    links.Result("t");
    links.Definition("t", storage);
    links.EndFile();
}
var retained = new ReportLinks { MaxModuleCharacters = 8 };
Store(retained, "aaaa");
Store(retained, "bbbb");
Store(retained, "aaaa");
Check(!retained.Unverified, "run storage limit boundary and repeats");
Store(retained, "c");
Check(retained.Unverified, "run storage limit spans files");
Store(retained, "aaaa");
Check(retained.Unverified, "run storage limit stays exceeded");
var separate = new ReportLinks { MaxModuleCharacters = 8 };
Store(separate, "cccccccc");
Check(!separate.Unverified, "run storage limit belongs to one instance");

RunnerOutput Parse(string runner, params string[] lines)
{
    var output = new RunnerOutput(runner, 2);
    foreach (string line in lines)
        output.Line(line, false);
    return output;
}
string module = Path.GetFullPath("sim/A.dll"), report = Path.GetFullPath("sim/a.trx");
var mtpOutput = Parse("MTP", $"Running tests from {module} (net11.0|x64)", "  In process file artifacts produced:", $"    - {report}", "    - ignored.coverage", "",
    "Test run summary: Passed!", "", "  total: 3", "  failed: 0", "  succeeded: 3", "  skipped: 0", "  duration: 1s", "  total: 7");
Check(!mtpOutput.Unverified && mtpOutput.Total == 3 && mtpOutput.Reports.Single() == report && mtpOutput.Modules.Single() == module, "MTP final block");
var ansi = Parse("MTP", $"\u001b[32mRunning tests from {module} (net11.0|x64)\u001b[m");
Check(ansi.Modules.Single() == module, "ANSI sequences are ignored");
Check(Parse("MTP", "Running tests from unsupported").Unverified, "unknown MTP module form");
Check(Parse("VSTest", $"Test run for {module} (.NETFramework,Version=v4.8)", $"Results File: {report}").Modules.Single() == module, "VSTest framework suffix");
Check(Parse("VSTest", "  Results File: x.trx", "Results File: not-a-report").Modules.Count == 0, "VSTest requires module lines");
Check(Parse("VSTest", "Results File: a.trx", "Results File: b.trx", "Results File: c.trx").TooManyReports, "VSTest report bound");
var lowerLinks = new ReportLinks();
lowerLinks.Modules.Add(module.ToLowerInvariant(), 1);
var single = new ReportCounts(1, 1, 0, 0, 0);
Check(ReportSet.Verify(Parse("VSTest", $"Test run for {module} (.NETCoreApp,Version=v11.0)", $"Results File: {report}"), lowerLinks, false, single) == null, "lower-cased storage matches one module");
if (OperatingSystem.IsLinux())
{
    var ambiguous = Parse("VSTest", $"Test run for {module} (.NETCoreApp,Version=v11.0)", $"Test run for {Path.GetFullPath("sim/a.dll")} (.NETCoreApp,Version=v11.0)");
    Check(ReportSet.Verify(ambiguous, lowerLinks, false, single) == ReportSet.Unverified, "case collision cannot be attributed");
}

var trust = new Dictionary<string, object?>
{
    ["status"] = "pass",
    ["outcome"] = "passed",
    ["exit"] = 0,
    ["runId"] = Guid.NewGuid().ToString("D"),
    ["reportVerification"] = "checked",
    ["reportIdentityVerification"] = "changed",
    ["processTreeCompleted"] = JsonSerializer.Deserialize<JsonElement>("false"),
    ["fact"] = new string('界', 2000)
};
foreach (int budget in new[] { 1024, 1025 })
{
    foreach (bool json in new[] { true, false })
    {
        using var captured = new StringWriter();
        var stdout = Console.Out;
        try
        {
            Console.SetOut(captured);
            Output.Emit(trust, Opt(["-LastRun", "-JournalPath", "x", "-MaxOutputBytes", budget.ToString(), .. (json ? new[] { "-Json" } : [])]));
        }
        finally { Console.SetOut(stdout); }
        string response = captured.ToString();
        Check(System.Text.Encoding.UTF8.GetByteCount(response) <= budget &&
            response.Contains(json ? "\"reportIdentityVerification\":\"changed\"" : "reportIdentityVerification=changed", StringComparison.Ordinal) &&
            response.Contains(json ? "\"processTreeCompleted\":false" : "processTreeCompleted=false", StringComparison.Ordinal),
            $"replay trust fields budget={budget} json={json}");
    }
}

string readerPath = Path.Combine(root, "reader.trx");
ReportResult InspectRows(string rows, string counters, params string[] args)
{
    File.WriteAllText(readerPath, $"<TestRun><Results>{rows}</Results><ResultSummary outcome='Completed'><Counters {counters}/></ResultSummary></TestRun>");
    return new ReportReader(Opt(["-Path", readerPath, .. args])).Read();
}

const string onePass = "total='1' passed='1' failed='0' notExecuted='0'";
const string passStart = "<UnitTestResult testName='Case' outcome='pAsSeD' duration='00:00:01'";
foreach (string mode in new[] { "Summary", "Detail", "Slow" })
{
    string[] options = mode == "Detail" ? ["-Mode", mode, "-Test", "Case"] : ["-Mode", mode];
    var empty = InspectRows(passStart + "/>", onePass, options);
    var expanded = InspectRows(passStart + "></UnitTestResult>", onePass, options);
    Check(empty.Exit == 0 && Output.Json(empty.Payload) == Output.Json(expanded.Payload), "empty result equivalence " + mode);
}
string alternating = string.Concat(Enumerable.Range(1, 4).Select(i =>
    $"<UnitTestResult testName='Case{i}' outcome='Passed'" +
    (i % 2 == 1 ? "/>" : "><Output><StdOut>hidden-output</StdOut></Output></UnitTestResult>")));
var sequence = InspectRows(alternating, "total='4' passed='4' failed='0' notExecuted='0'", "-Mode", "Detail", "-Test", "Case");
Check(sequence.Exit == 0 && sequence.Items.Select(row => (string)row["test"]!).SequenceEqual(["Case1", "Case2", "Case3", "Case4"]) &&
    !Output.Json(sequence.Payload).Contains("hidden-output"), "alternating empty and expanded results");
var nested = InspectRows(passStart + "/>" + passStart + "><InnerResults/></UnitTestResult>",
    "total='2' passed='2' failed='0' notExecuted='0'", "-Top", "1");
Check(nested.Exit == 2 && Output.Json(nested.Payload).Contains("unsupported_hierarchy"), "hierarchy after empty result");

string durations = string.Concat(new[] { "00:00:01.250", null, "invalid", "-00:00:01", "00:00:00" }.Select((time, i) =>
    $"<UnitTestResult testName='Duration{i}' outcome='Passed'" + (time == null ? "/>" : $" duration='{time}'/>")));
const string fivePass = "total='5' passed='5' failed='0' notExecuted='0'";
Check(InspectRows(durations, fivePass).Exit == 0, "invalid durations do not affect summary");
var timed = InspectRows(durations, fivePass, "-Mode", "Slow");
Check(timed.Exit == 0 && (long)timed.Payload["unranked"]! == 3 && (long)timed.Payload["omitted"]! == 0 &&
    timed.Items.Select(row => (double)row["seconds"]!).SequenceEqual([1.25, 0.0]), "invalid and zero durations");
var filtered = InspectRows(durations.Replace("Duration3", "Other"), fivePass, "-Mode", "Slow", "-Test", "Duration", "-Top", "1");
Check(filtered.Exit == 0 && (long)filtered.Payload["unranked"]! == 2 && (long)filtered.Payload["omitted"]! == 1 &&
    Equals(filtered.Items.Single()["test"], "Duration0"), "filtered slow counts");

const string oneFailure = "total='1' passed='0' failed='1' notExecuted='0'";
foreach (string outcome in new[] { "FAILED", "error", "TIMEOUT", "aborted" })
{
    var failure = InspectRows($"<UnitTestResult testName='Example' outcome='{outcome}'/>", oneFailure, "-Mode", "Failed");
    Check(failure.Exit == 1 && failure.Items.Count == 1, "failure classification " + outcome);
}
foreach (string outcome in new[] { "SKIPPED", "notexecuted" })
{
    var skip = InspectRows($"<UnitTestResult testName='Example' outcome='{outcome}'/>",
        "total='1' passed='0' failed='0' notExecuted='1'", "-Mode", "Skipped");
    Check(skip.Exit == 0 && skip.Items.Count == 1, "skip classification " + outcome);
}
Check(InspectRows("<UnitTestResult outcome='Unknown'/>", "total='1' passed='0' failed='0' notExecuted='0'").Exit == 1, "unknown outcome fails");

Dictionary<string, object?> InspectMessage(string message, int stackLines)
{
    var detail = InspectRows($"<UnitTestResult testName='Example' outcome='Failed'><Output><ErrorInfo><Message>{message}</Message>" +
        "<StackTrace>First\n\nSecond\nThird</StackTrace></ErrorInfo></Output></UnitTestResult>",
        oneFailure, "-Mode", "Detail", "-Test", "Example", "-StackLines", stackLines.ToString());
    Check(detail.Exit == 1, "message preserves failure");
    return detail.Items.Single();
}
var plain = InspectMessage("First line\nSecond line\n\nThird line", 0);
Check(Equals(plain["message"], "First line Second line Third line") && !plain.ContainsKey("stack") && !plain.ContainsKey("truncated"), "plain message");
var limited = InspectMessage("Assertion failed", 2);
Check(Equals(limited["stack"], "First | Second") && Equals(limited["truncated"], true), "stack line limit");
var complete = InspectMessage("Привет 世界 🚀\npassword=synthetic-secret", 3);
Check(Equals(complete["stack"], "First | Second | Third") && !complete.ContainsKey("truncated") &&
    Equals(complete["message"], "Привет 世界 🚀 password=[redacted]"), "unicode redaction and complete stack");
var oversized = InspectMessage(new string('A', 20000) + " password=synthetic-secret", 0);
Check(Equals(oversized["message"], "[diagnostic omitted: oversized input]") && Equals(oversized["truncated"], true), "oversized message");

string ranked = Path.Combine(root, "ranked.trx");
File.WriteAllText(ranked, "<TestRun><Results>" + string.Concat(new[] { 1, 4, 4, 2, 3 }.Select((seconds, index) =>
    $"<UnitTestResult testName='Rank{index}' outcome='Passed' duration='00:00:0{seconds}'/>")) +
    "</Results><ResultSummary outcome='Completed'><Counters total='5' passed='5' failed='0' notExecuted='0'/></ResultSummary></TestRun>");
var ranking = new ReportReader(Opt("-Path", ranked, "-Mode", "Slow", "-Top", "2")).Read();
Check(ranking.Exit == 0 && (long)ranking.Payload["matched"]! == 5 && (long)ranking.Payload["omitted"]! == 3 &&
    ranking.Items.Select(item => (string)item["test"]!).SequenceEqual(new[] { "Rank1", "Rank2" }), "slow ranking retains stable ties and counts omitted rows");
if (OperatingSystem.IsWindows())
{
    Check(new RegistrationEnvironment().Owned(Path.GetFullPath("src/dotcheck/bin/Release/net11.0/dotcheck.exe")), "native ownership metadata");
}
foreach (var (key, min, max) in new[] { ("Top", 1, 100), ("MaxChars", 32, 4096), ("StackLines", 0, 20), ("MaxFiles", 1, 10000), ("MaxFileMiB", 1, 1024), ("MaxLogMiB", 1, 1024), ("TimeoutSeconds", 1, 86400), ("HeartbeatSeconds", 0, 86400), ("KeepReports", 0, 10000) })
{
    var options = Options.Parse(["-" + key, min.ToString()]);
    Check(options.Number(key, 99, min, max) == min, key + " minimum");
    options = Options.Parse(["-" + key, max.ToString()]);
    Check(options.Number(key, 99, min, max) == max, key + " maximum");
    Invalid("invalid_arguments", () => Options.Parse(["-" + key, (min - 1).ToString()]).Number(key, 99, min, max), key + " below range");
    Invalid("invalid_arguments", () => Options.Parse(["-" + key, (max + 1).ToString()]).Number(key, 99, min, max), key + " above range");
}
string modified = Path.Combine(root, "modified.trx");
string valid = File.ReadAllText(Path.Combine(fixture, "passed.trx"));
foreach (var (text, expected, name) in new[] {
    (valid.Replace("<Counters", "<Counters total='-1' unused='x'/><Counters"), 2, "malformed counters"),
    (valid.Replace("<Counters", "<Counters total='1' passed='1' failed='0' notExecuted='0'/><Counters"), 2, "duplicate counters"),
    (valid.Replace("<Counters total=\"1\" passed=\"1\" failed=\"0\" notExecuted=\"0\"/>", ""), 2, "missing counters"),
    (valid.Replace("</ResultSummary>", "<Output><ErrorInfo><Message>token=synthetic-run-secret Host failure</Message></ErrorInfo></Output></ResultSummary>"), 1, "run ErrorInfo"),
    (valid.Replace("outcome=\"Passed\"", "outcome=\"FutureOutcome\"").Replace("passed=\"1\"", "passed=\"0\""), 1, "unknown leaf fails"),
    (valid.Replace("outcome=\"Passed\"", "outcome=\"Timeout\"").Replace("passed=\"1\" failed=\"0\"", "passed=\"0\" failed=\"0\" timeout=\"1\""), 1, "timeout counter"),
    (valid.Replace("</UnitTestResult>", "</UnitTestResult>") + "<trailing>", 2, "trailing malformed XML") })
{
    File.WriteAllText(modified, text);
    var result = new ReportReader(Opt("-Path", modified, "-Mode", "RunErrors")).Read();
    Check(result.Exit == expected && !Output.Json(result.Payload).Contains("synthetic-run-secret"), name);
}
var aggregate = new ReportReader(Opt("-Path", Path.Combine(fixture, "passed.trx"), Path.Combine(fixture, "failed.trx"))).Read();
Check(Convert.ToInt64(aggregate.Payload["total"]) == 2 && Convert.ToDouble(aggregate.Payload["sumReportSeconds"]) == 2 && aggregate.Exit == 1, "attempt aggregation and summed report wall time");

string journal = Path.Combine(root, "j.jsonl");
string id = Guid.NewGuid().ToString("D");
void WriteJournal(object start, object finish) => File.WriteAllText(journal, JsonSerializer.Serialize(start) + "\n" + JsonSerializer.Serialize(finish) + "\n");
var startEntry = new { schemaVersion = 1, @event = "started", runId = id, startedUtc = "2026-10-19T00:00:00Z", verb = "test" };
var saved = new Dictionary<string, object?> { ["exit"] = -7, ["status"] = "fail", ["outcome"] = "tests_failed", ["reports"] = new[] { Path.Combine(fixture, "passed.trx") } };
WriteJournal(startEntry, new { schemaVersion = 1, @event = "finished", runId = id, startedUtc = startEntry.startedUtc, result = saved });
Check(Journal.Inspect(Opt("-LastRun", "-JournalPath", journal)).Item2 == -7, "historical signed failure");
saved["exit"] = 0;
saved["status"] = "pass";
saved["outcome"] = "passed";
saved["reports"] = new[] { Path.Combine(fixture, "failed.trx") };
WriteJournal(startEntry, new { @event = "finished", runId = id, startedUtc = startEntry.startedUtc, result = saved });
Check(Journal.Inspect(Opt("-LastRun", "-JournalPath", journal)).Item2 == 1, "revalidation failure");
saved["outcome"] = "aborted";
WriteJournal(startEntry, new { @event = "finished", runId = id, startedUtc = startEntry.startedUtc, result = saved });
Invalid("invalid_journal", () => Journal.Inspect(Opt("-LastRun", "-JournalPath", journal)), "contradictory PASS outcome");
saved["outcome"] = "passed";
saved["nativeExit"] = -7;
WriteJournal(startEntry, new { @event = "finished", runId = id, startedUtc = startEntry.startedUtc, result = saved });
Invalid("invalid_journal", () => Journal.Inspect(Opt("-LastRun", "-JournalPath", journal)), "contradictory PASS native exit");
saved["nativeExit"] = 0;
saved["errorDiagnostics"] = 1;
WriteJournal(startEntry, new { @event = "finished", runId = id, startedUtc = startEntry.startedUtc, result = saved });
Invalid("invalid_journal", () => Journal.Inspect(Opt("-LastRun", "-JournalPath", journal)), "contradictory PASS compiler errors");
saved["errorDiagnostics"] = 0;
saved["total"] = 10;
saved["passed"] = 1;
saved["failed"] = 0;
saved["skipped"] = 0;
saved["other"] = 0;
WriteJournal(startEntry, new { @event = "finished", runId = id, startedUtc = startEntry.startedUtc, result = saved });
Invalid("invalid_journal", () => Journal.Inspect(Opt("-LastRun", "-JournalPath", journal)), "inconsistent saved counters");
saved["total"] = 1;
saved["reports"] = new[] { Path.Combine(fixture, "passed.trx") };
WriteJournal(startEntry, new { @event = "finished", runId = id, startedUtc = startEntry.startedUtc, result = saved });
Check(Journal.Inspect(Opt("-LastRun", "-JournalPath", journal)).Item2 == 0, "consistent saved counters remain readable");
File.AppendAllText(journal, "{\"event\":\"started\",\"event\":\"started\",\"startedUtc\":\"2026-10-20T00:00:00Z\"}\n");
Invalid("invalid_journal", () => Journal.Inspect(Opt("-LastRun", "-JournalPath", journal)), "duplicate JSON keys");

string clean = Path.Combine(root, "clean");
Directory.CreateDirectory(clean);
File.WriteAllText(Path.Combine(clean, "a.trx"), "owned");
File.WriteAllText(Path.Combine(clean, "b.trx"), "owned");
File.WriteAllText(Path.Combine(clean, "retain.log"), "retain");
Directory.CreateDirectory(Path.Combine(clean, "attachments"));
File.WriteAllText(Path.Combine(clean, "attachments/retain.trx"), "retain");
using (var locked = new FileStream(Path.Combine(clean, "a.trx"), FileMode.Open, FileAccess.ReadWrite, FileShare.None))
{
    var result = Setup.Clean(Opt("-Clean", "-ResultsDirectory", clean, "-KeepReports", "0"));
    Check(result.Item2 == 1 && (int)result.Item1["deleted"]! == 1, "cleanup locked file");
}
Check(File.Exists(Path.Combine(clean, "retain.log")) && File.Exists(Path.Combine(clean, "attachments/retain.trx")), "cleanup scope");
Check(Setup.Clean(Opt("-Clean", "-ResultsDirectory", clean, "-KeepReports", "0")).Item2 == 0 && !File.Exists(Path.Combine(clean, "a.trx")), "cleanup zero retention");

if (OperatingSystem.IsWindows())
{
    string current = Path.GetFullPath(Path.Combine(root, "new/dotcheck.exe")), previous = Path.GetFullPath(Path.Combine(root, "old/dotcheck.exe"));
    var env = new FakeEnvironment();
    env.OwnedFiles.UnionWith([current, previous]);
    env.Set("PATH", Path.GetDirectoryName(previous) + ";C:\\foreign", EnvironmentVariableTarget.User);
    env.Set("DOTCHECK_TOOL_FILE", previous, EnvironmentVariableTarget.User);
    env.Set("PATH", "C:\\foreign", EnvironmentVariableTarget.Process);
    var original = new Dictionary<(string, EnvironmentVariableTarget), string?>(env.Values);
    Setup.Register(Opt("-Install"), env, current);
    Check(env.Get("PATH", EnvironmentVariableTarget.User) == Path.GetDirectoryName(current) + ";C:\\foreign", "install repair");
    Check(Setup.Register(Opt("-Install"), env, current).Item1["changed"] is false, "install idempotence");
    Setup.Register(Opt("-Uninstall"), env, current);
    Check(env.Get("PATH", EnvironmentVariableTarget.User) == "C:\\foreign" && env.Get("DOTCHECK_TOOL_FILE", EnvironmentVariableTarget.User) == null, "uninstall scope");
    env.Values.Clear();
    foreach (var p in original)
    {
        env.Values[p.Key] = p.Value;
    }

    env.FailOnce = ("PATH", EnvironmentVariableTarget.User);
    Invalid("path_install_failed", () => Setup.Register(Opt("-Install"), env, current), "transaction rollback");
    Check(original.All(p => env.Get(p.Key.Item1, p.Key.Item2) == p.Value) && env.Get("DOTCHECK_TOOL_FILE", EnvironmentVariableTarget.Process) == null, "rollback state");
    env.Set("DOTCHECK_TOOL_FILE", "C:\\foreign\\dotcheck.exe", EnvironmentVariableTarget.User);
    Setup.Register(Opt("-Uninstall"), env, current);
    Check(env.Get("DOTCHECK_TOOL_FILE", EnvironmentVariableTarget.User) == "C:\\foreign\\dotcheck.exe", "foreign registration preserved");
}
else
{
    Invalid("path_action_windows_only", () => Setup.Register(Opt("-Install")), "unsupported PATH registration");
}

Console.WriteLine($"PASS checks={checks} evidence={root}");
File.WriteAllText(Path.Combine(root, "result.json"), JsonSerializer.Serialize(new { checks, status = "passed", utc = DateTimeOffset.UtcNow }));
return 0;

sealed class FakeEnvironment : IRegistrationEnvironment
{
    public readonly Dictionary<(string, EnvironmentVariableTarget), string?> Values = new();
    public readonly HashSet<string> OwnedFiles = new(StringComparer.OrdinalIgnoreCase);
    public (string, EnvironmentVariableTarget)? FailOnce;
    public string? Get(string n, EnvironmentVariableTarget t) => Values.GetValueOrDefault((n, t));
    public void Set(string n, string? v, EnvironmentVariableTarget t)
    {
        if (FailOnce == (n, t))
        {
            FailOnce = null;
            throw new IOException("synthetic failure");
        }
        Values[(n, t)] = v;
    }
    public bool Owned(string path) => OwnedFiles.Contains(path);
}
