using System.Security.Cryptography;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;

namespace Dotcheck;

internal sealed partial class NativeCapture(Options o, StreamWriter? log, string runner = "VSTest")
{
    private const int MaxDistinctDiagnostics = 65536;
    private readonly long _maxBytes = o.MaxLogBytes;
    private readonly int _top = o.Top, _maxChars = o.MaxChars;
    private readonly Lock _sync = new Lock();
    private readonly HashSet<DiagnosticKey> _seen = [];
    public readonly List<Dictionary<string, object?>> Errors = [], Warnings = [];
    public readonly Queue<string> Tail = new();
    public readonly RunnerOutput Runner = new(runner, o.MaxFiles);
    public IReadOnlyCollection<string> Reports => Runner.Reports;
    public int ErrorCount, WarningCount;
    private long _bytes;
    public volatile bool Limit;
    public volatile bool Failed;
    public string LimitCondition { get; private set; } = "log_limit";

    // Full SHA-256 keys avoid retaining secret-bearing raw diagnostic strings.
    // Fixed-width values and a hard cardinality limit bound deduplication memory.
    private readonly record struct DiagnosticKey(ulong A, ulong B, ulong C, ulong D);

    private void SetLimit(string condition)
    {
        if (Limit)
        {
            return;
        }

        LimitCondition = condition;
        Limit = true;
    }
    // Only standard output carries runner announcements; standard error is still drained and diagnosed.
    public Task Read(StreamReader reader, CancellationToken token, bool announcements = true) => Task.Run(async () =>
    {
        char[] buffer = new char[4096];
        var line = new StringBuilder();
        bool clipped = false;
        try
        {
            int n;
            while ((n = await reader.ReadAsync(buffer.AsMemory(), token)) > 0)
            {
                lock (_sync)
                {
                    token.ThrowIfCancellationRequested();
                    // UTF8 worst case per UTF16 code unit bounds both captured streams even for split surrogates.
                    _bytes += Encoding.UTF8.GetByteCount(buffer, 0, n);
                    if (_bytes > _maxBytes)
                    {
                        SetLimit("log_limit");
                        return;
                    }
                    log?.Write(buffer, 0, n);
                    for (int i = 0; i < n; i++)
                    {
                        if (buffer[i] == '\n')
                        {
                            Line(line.ToString(), clipped, announcements);
                            if (Limit)
                            {
                                return;
                            }

                            line.Clear();
                            clipped = false;
                        }
                        else if (line.Length < 8192)
                        {
                            line.Append(buffer[i]);
                        }
                        else
                        {
                            clipped = true;
                        }
                    }
                }
            }
            lock (_sync)
            {
                token.ThrowIfCancellationRequested();
                if (line.Length > 0)
                {
                    Line(line.ToString(), clipped, announcements);
                }
            }
        }
        catch (OperationCanceledException) { }
        catch (ObjectDisposedException) { }
        catch { Failed = true; }
    });

    private void Line(string line, bool clipped, bool announcements)
    {
        // Blank lines are meaningful to the runner grammar.
        if (announcements)
        {
            Runner.Line(line, clipped);
            if (Runner.TooManyReports)
            {
                SetLimit("log_limit");
                return;
            }
        }

        if (string.IsNullOrWhiteSpace(line))
        {
            return;
        }

        // A truncated raw line may cut a credential key in half. Never emit that prefix.
        if (clipped)
        {
            Tail.Enqueue("[native line omitted: exceeds 8192 characters]");
            if (Tail.Count > _top)
            {
                Tail.Dequeue();
            }

            return;
        }
        Tail.Enqueue(Output.Safe(line, _maxChars));
        if (Tail.Count > _top)
        {
            Tail.Dequeue();
        }

        var match = CompilerDiagnostic().Match(line);
        if (!match.Success)
        {
            return;
        }

        Span<byte> hash = stackalloc byte[32];
        SHA256.HashData(Encoding.UTF8.GetBytes(line), hash);
        var key = MemoryMarshal.Read<DiagnosticKey>(hash);
        if (_seen.Contains(key))
        {
            return;
        }

        if (_seen.Count >= MaxDistinctDiagnostics)
        {
            SetLimit("diagnostic_limit");
            return;
        }
        _seen.Add(key);
        bool error = match.Groups["level"].Value.Equals("error", StringComparison.OrdinalIgnoreCase);
        if (error)
        {
            ErrorCount++;
        }
        else
        {
            WarningCount++;
        }

        var rows = error ? Errors : Warnings;
        if (rows.Count < _top)
        {
            rows.Add(new()
            {
                ["level"] = error ? "error" : "warning",
                ["code"] = Output.Safe(match.Groups["code"].Value, _maxChars),
                ["location"] = Output.Safe(match.Groups["where"].Value, _maxChars),
                ["message"] = Output.Safe(match.Groups["message"].Value, _maxChars)
            });
        }
    }

    [GeneratedRegex(@"^\s*(?:(?<where>.*?)\s*:\s*)?(?<level>error|warning)\s+(?<code>[A-Za-z]+\d+)\s*:\s*(?<message>.*)$", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant, 250)]
    private static partial Regex CompilerDiagnostic();
}
