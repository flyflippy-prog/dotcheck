using Dotcheck;

if (args.Length > 0 && args[0] == "--internal-worker")
{
    return OwnedProcess.Worker(args[1..]);
}
if (args.Length > 0 && args[0] == "--internal-linux-worker")
{
    return OperatingSystem.IsLinux() ? LinuxOwnedProcess.Worker(args[1..]) : 2;
}

Options? options = null;
Console.OutputEncoding = new System.Text.UTF8Encoding(false);
try
{
    options = Options.Parse(args);
    options.Validate();
    (Dictionary<string, object?> Payload, int Exit) result;
    string? reportEvidence = null;
    if (options.Flag("Version"))
    {
        result = (ToolIdentity.Describe(), 0);
    }
    else if (options.Flag("Help"))
    {
        result = (new()
        {
            ["help"] = new[] {
        $"dotcheck {ToolIdentity.Version} ({ToolIdentity.RuntimeId}); no PowerShell runtime dependency.",
        "dotcheck --version [-Json]; -MaxOutputBytes <UTF-8 bytes> (minimum 1024).",
        "Long options also use --kebab-case, e.g. --max-output-bytes. Put dotcheck options before --dotnet-args.",
        "-Run uses compact Summary text by default; -Full restores detailed text.",
        "-Run -Json -Compact selects concise JSON summary diagnostics.",
        "dotcheck -Path <file.trx|directory> [-Recurse] [-NotBefore <ISO-date>] [-FailOnSkipped]",
        "dotcheck -Build|-Run -Project <project> [-Configuration Debug] [-Framework <TFM>] [-Filter <expression>]",
        "-Mode Summary|Failed|Skipped|Slow|Detail|RunErrors|Errors|Warnings; Detail requires -Test <literal>.",
        "-Top 5 (1..100); -MaxChars 350 (32..4096); -StackLines 0 (0..20, Detail only); -Json.",
        "-TimeoutSeconds 600; -MaxLogMiB 64; -HeartbeatSeconds 0 (stderr elapsed only).",
        "-NoBuild/-NoRestore require matching outputs/dependencies; -DotnetArgs takes separate argv tokens.",
        "-ResultsDirectory is relative to caller; later default MTP runs may remove temporary reports after 7 days.",
        "-JournalPath <private.jsonl> -Reason <reason>; -LastRun|-RunId <GUID|legacy-start> never launches dotnet.",
        "-CheckReuse with journal inspection compares recorded inputs and reports reuse confidence.",
        "-Clean -ResultsDirectory <owned-directory> [-KeepReports 10]; 0 deletes all eligible top-level TRX.",
        "-Install|-Uninstall: Windows User PATH registration only; explicit action, no file replacement.",
        "Exit 0 healthy, 1 failure, 2 invalid; native nonzero preserved; timeout 124, output limit 125.",
        "Runner Auto|VSTest|MTP; MTP requires its TRX extension and a separate runtime gate. See README.md." }
        }, 0);
    }
    else if (options.Flag("LastRun") || options.Get("RunId") != "")
    {
        result = Journal.Inspect(options);
    }
    else if (options.Flag("Build") || options.Flag("Run"))
    {
        result = Runner.Run(options, out reportEvidence);
    }
    else if (options.Flag("Clean"))
    {
        result = Setup.Clean(options);
    }
    else if (options.Flag("Install") || options.Flag("Uninstall"))
    {
        result = Setup.Register(options);
    }
    else
    {
        var r = new ReportReader(options).Read();
        result = (r.Payload, r.Exit);
    }
    Output.Emit(result.Payload, options, reportEvidence);
    return result.Exit;
}
catch (Exception e)
{
    var payload = new Dictionary<string, object?> { ["status"] = "invalid", ["error"] = e is CliError ? e.Message : "processing_error" };
    if (e is CliError { Diagnostic: not null } ce)
    {
        payload["diagnostic"] = ce.Diagnostic;
    }

    Output.Emit(payload, options ?? Options.Parse(Options.WantsJson(args) ? ["-Json"] : []));
    return 2;
}
