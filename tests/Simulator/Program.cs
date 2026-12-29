using System.Diagnostics;

string mode = Environment.GetEnvironmentVariable("DOTCHECK_SIM_CASE") ?? "quick";
if (args is ["--version"]) return 0;
if (Environment.GetEnvironmentVariable("DOTCHECK_SIM_LAUNCH_FILE") is { Length: > 0 } launches)
    File.AppendAllText(launches, "launch\n");
string pidFile = Environment.GetEnvironmentVariable("DOTCHECK_SIM_PIDFILE") ?? "";
void Save(string file, string text) { File.WriteAllText(file + ".tmp", text); File.Move(file + ".tmp", file, true); }
if (args.Contains("--leaf")) { Thread.Sleep(120000); return 0; }
if (args.Contains("--grandchild"))
{
    using var child = Process.Start(new ProcessStartInfo(Environment.ProcessPath!, "--leaf") { UseShellExecute = false, CreateNoWindow = true })!;
    Save(pidFile + ".leaf", child.Id.ToString());
    Thread.Sleep(120000);
    return 0;
}
if (mode is "early" or "parentkill" or "pipes" or "delayed")
{
    if (mode == "delayed")
        Thread.Sleep(300);
    using var child = Process.Start(new ProcessStartInfo(Environment.ProcessPath!, "--grandchild") { UseShellExecute = false, CreateNoWindow = true })!;
    Save(pidFile, $"{Environment.ProcessId},{child.Id}");
    if (mode == "pipes")
    {
        var sw = Stopwatch.StartNew();
        while (!File.Exists(pidFile + ".leaf") && sw.ElapsedMilliseconds < 5000)
            Thread.Sleep(10);
        return 0;
    }
    Thread.Sleep(120000);
    return 0;
}
if (mode == "flood")
{
    var a = Task.Run(() => { for (int i = 0; i < 20000; i++) Console.Out.Write(new string('a', 4096)); });
    var b = Task.Run(() => { for (int i = 0; i < 20000; i++) Console.Error.Write(new string('b', 4096)); });
    Task.WaitAll(a, b);
    return 0;
}
if (mode == "longline") { Console.Write(new string('x', 500000) + " password=synthetic-private\n"); return 0; }
if (mode == "diagnosticflood")
{
    for (int i = 0; i < 70000; i++)
        Console.WriteLine($"file.cs: warning CS0001: distinct diagnostic {i}");
    return 0;
}
if (mode == "signed") return -7;
if (mode == "timeout") { Thread.Sleep(30000); return 0; }
if (mode == "finishjournalfailure")
{
    string journal = Environment.GetEnvironmentVariable("DOTCHECK_SIM_FINISH_JOURNAL")!;
    File.SetAttributes(journal, File.GetAttributes(journal) | FileAttributes.ReadOnly);
    mode = "trxpass";
}
if (mode == "compactcompiler")
{
    Console.OutputEncoding = System.Text.Encoding.UTF8;
    Console.WriteLine($"src/services/Options.cs(15,2): error CS1525: {new string('界', 1200)}");
    Console.WriteLine("src/infrastructure/Options.cs(15,2): warning CS0001: synthetic warning");
    mode = "counterconflict";
}
if (mode == "warning") { Console.WriteLine("file.cs(1,2): warning CS0001: password=synthetic-private warning"); return 0; }
if (mode == "manywarnings")
{
    Console.OutputEncoding = System.Text.Encoding.UTF8;
    for (int i = 0; i < 40; i++)
        Console.WriteLine($"файл.cs(1,2): warning CS0001: {i} password=synthetic-private {new string('界', 128)}");
    mode = "trxpass";
}
if (mode == "compilerzero") { Console.WriteLine("file.cs(1,2): error CS0001: synthetic compiler failure with zero exit"); return 0; }
if (mode == "argv") { File.WriteAllText(pidFile + ".args", System.Text.Json.JsonSerializer.Serialize(args)); return 0; }
if (mode == "missing") return 0;
bool mtp = args.Contains("--report-trx");
string Module(string name) => Path.Combine(Environment.CurrentDirectory, "sim", name, name + ".dll");
// Shape the TRX like the real loggers: results link to definitions, storage is lower-cased.
static string Trx(string time, string module, string testName, string outcome, string detail, string summary, string counters)
{
    var id = Guid.NewGuid();
    return $"<TestRun><Times start='{time}' finish='{time}'/><Results><UnitTestResult testId='{id}' testName='{testName}' outcome='{outcome}'>{detail}</UnitTestResult></Results>" +
        $"<TestDefinitions><UnitTest name='{testName}' storage='{module.ToLowerInvariant()}' id='{id}'/></TestDefinitions><ResultSummary outcome='{summary}'><Counters {counters}/></ResultSummary></TestRun>";
}
void Announce(int total, (string Module, string Report)[] runs, int failed = 0, int skipped = 0)
{
    if (!mtp)
    {
        foreach (var (module, report) in runs)
        {
            Console.WriteLine($"Test run for {module} (.NETCoreApp,Version=v11.0)");
            Console.WriteLine("Results File: " + report);
        }
        return;
    }
    foreach (var (module, _) in runs)
        Console.WriteLine($"Running tests from {module} (net11.0|x64)");
    Console.WriteLine("\n  In process file artifacts produced:");
    foreach (var (_, report) in runs)
        Console.WriteLine("    - " + report);
    Console.WriteLine($"\nTest run summary: {(failed > 0 ? "Failed" : "Passed")}!\n  total: {total}\n  failed: {failed}\n  succeeded: {total - failed - skipped}\n  skipped: {skipped}\n  duration: 1ms");
}
// Table-driven runner traces: @trx <file>|<module>[,<module>][|<outcome>] writes a report, @exit sets the code,
// other lines go to stdout. {dir} is the results directory and {cwd} the working directory.
if (mode == "script")
{
    int at = Array.IndexOf(args, "--results-directory");
    string dir = at >= 0 ? args[at + 1] : Path.Combine(Environment.CurrentDirectory, "TestResults");
    Directory.CreateDirectory(dir);
    int code = 0;
    foreach (string raw in File.ReadAllLines(Environment.GetEnvironmentVariable("DOTCHECK_SIM_SCRIPT")!))
    {
        string line = raw.Replace("{dir}", dir).Replace("{cwd}", Environment.CurrentDirectory);
        if (line.StartsWith("@exit ", StringComparison.Ordinal))
        {
            code = int.Parse(line[6..]);
        }
        else if (line.StartsWith("@trx ", StringComparison.Ordinal))
        {
            string[] parts = line[5..].Split('|');
            string report = Path.GetFullPath(parts[0], dir);
            string[] modules = parts[1].Split(',');
            var ids = modules.Select(_ => Guid.NewGuid()).ToArray();
            var time = DateTimeOffset.UtcNow.ToString("o");
            string result = parts.Length > 2 ? parts[2] : "Passed";
            Directory.CreateDirectory(Path.GetDirectoryName(report)!);
            File.WriteAllText(report, $"<TestRun><Times start='{time}' finish='{time}'/><Results>" +
                string.Concat(ids.Select((id, i) => $"<UnitTestResult testId='{id}' testName='Test{i}' outcome='{result}'/>")) + "</Results><TestDefinitions>" +
                string.Concat(ids.Select((id, i) => $"<UnitTest name='Test{i}' storage='{modules[i].ToLowerInvariant()}' id='{id}'/>")) +
                $"</TestDefinitions><ResultSummary outcome='Completed'><Counters total='{ids.Length}' passed='{(result == "Passed" ? ids.Length : 0)}' failed='0' notExecuted='{(result == "Passed" ? 0 : ids.Length)}'/></ResultSummary></TestRun>");
        }
        else
        {
            Console.WriteLine(line);
        }
    }
    return code;
}
if (mode is "same-name-reports" or "case-reports")
{
    int index = Array.IndexOf(args, "--results-directory");
    string root = args[index + 1];
    var runs = new List<(string, string)>();
    foreach (string project in new[] { "a-passing", "z-failing" })
    {
        bool failed = project == "z-failing";
        string directory = mode == "case-reports" ? root : Path.Combine(root, project);
        Directory.CreateDirectory(directory);
        string report = Path.Combine(directory, mode == "case-reports" ? (failed ? "a.trx" : "A.trx") : "shared.trx");
        string outcome = failed ? "Failed" : "Passed";
        string detail = failed ? "<Output><ErrorInfo><Message>Synthetic failure</Message></ErrorInfo></Output>" : "";
        var time = DateTimeOffset.UtcNow.ToString("o");
        File.WriteAllText(report, Trx(time, Module(project), "Synthetic.Native", outcome, detail, failed ? "Failed" : "Completed",
            $"total='1' passed='{(failed ? 0 : 1)}' failed='{(failed ? 1 : 0)}' notExecuted='0'"));
        runs.Add((Module(project), report));
    }
    Announce(2, runs.ToArray(), failed: 1);
    return 1;
}
if (mode is "stale" or "invalid" or "invalidnonzero" or "trxpass" or "warnpass" or "nonzero" or "skip" or "testfail" or "counterconflict")
{
    string? directory = null;
    int index = Array.IndexOf(args, "--results-directory");
    if (index >= 0)
        directory = args[index + 1];
    directory ??= Path.Combine(Environment.CurrentDirectory, "TestResults");
    Directory.CreateDirectory(directory);
    string path = Path.Combine(directory, Guid.NewGuid() + ".trx");
    string time = (mode == "stale" ? DateTimeOffset.UtcNow.AddDays(-1) : DateTimeOffset.UtcNow).ToString("o");
    if (mode == "counterconflict")
    {
        string fixture = File.ReadAllText(Environment.GetEnvironmentVariable("DOTCHECK_SIM_TRX_FIXTURE")!);
        File.WriteAllText(path, fixture.Replace("<TestRun>", $"<TestRun><Times start='{time}' finish='{time}'/>"));
        Announce(1, [(Module("Synthetic"), path)]);
        return 0;
    }
    string outcome = mode == "skip" ? "NotExecuted" : mode == "testfail" ? "Failed" : "Passed";
    string detail = mode == "testfail" ? "<Output><ErrorInfo><Message>Synthetic assertion&#10;界 password=synthetic-private</Message><StackTrace>at Synthetic.Native()</StackTrace></ErrorInfo></Output>" : "";
    File.WriteAllText(path, mode is "invalid" or "invalidnonzero" ? "<broken>" : Trx(time, Module("Synthetic"), "Synthetic.Native", outcome, detail, "Completed",
        $"total='1' passed='{(outcome == "Passed" ? 1 : 0)}' failed='{(mode == "testfail" ? 1 : 0)}' notExecuted='{(mode == "skip" ? 1 : 0)}'"));
    if (mode is "warnpass" or "invalidnonzero")
        Console.WriteLine("file.cs(1,2): warning CS0001: password=synthetic-private warning");
    Announce(1, [(Module("Synthetic"), path)], mode == "testfail" ? 1 : 0, mode == "skip" ? 1 : 0);
    return mode is "nonzero" or "invalidnonzero" ? 7 : mode == "testfail" ? 1 : 0;
}
return 0;
