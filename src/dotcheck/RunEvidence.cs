using System.Globalization;
using System.Text.RegularExpressions;

namespace Dotcheck;

// Observations announced by the current native run. Process output is not authenticated;
// it is only used to reject report sets that contradict or cannot support it.
internal sealed partial class RunnerOutput(string runner, int maxFiles)
{
    private const int MaxModules = 4096;
    private const int MaxModuleCharacters = 1 << 20;
    private enum State
    {
        Idle, Artifacts, Summary
    }
    private enum Header
    {
        Passed, ZeroTests, Failed
    }

    private readonly bool _mtp = runner == "MTP";
    private HashSet<string> _reports = new(FilePaths.Comparer);
    private HashSet<string> _pending = new(FilePaths.Comparer);
    // VSTest counts the announced executions of each module; MTP only records the module.
    private readonly Dictionary<string, int> _modules = new(FilePaths.Comparer);
    private readonly HashSet<string> _zero = new(FilePaths.Comparer);
    private int _moduleCharacters;
    private State _state;
    private Header _header;
    private long? _total, _failed, _succeeded, _skipped;
    private bool _openBlock, _summary, _complete, _malformed, _damaged;

    public bool TooManyReports
    {
        get; private set;
    }
    public IReadOnlyCollection<string> Reports => _openBlock ? [] : _reports;
    public IReadOnlyCollection<string> Modules => _modules.Keys;
    public IReadOnlyCollection<string> ZeroModules => _zero;
    public long? Total => _openBlock || _malformed || !_complete ? null : _total;
    public bool Unverified => _damaged || _openBlock || _summary && (_malformed || !_complete);

    public int Executions(string module) => _modules.GetValueOrDefault(module);

    // Compares the completed MTP summary with the counters of the announced reports.
    public bool Contradicts(ReportCounts reports, bool nativeSuccess) =>
        // A module error also ends with 'Failed!' and no failed test, together with a nonzero exit.
        _header == Header.Failed && nativeSuccess ||
        _header != Header.Failed && _failed != 0 ||
        _header == Header.ZeroTests && _succeeded != 0 ||
        _total != reports.Total ||
        // Other outcomes have no summary counter; such a report is not healthy anyway.
        reports.Other == 0 && (_succeeded != reports.Passed || _failed != reports.Failed || _skipped != reports.Skipped);

    public void Line(string line, bool clipped)
    {
        if (line.Contains('\u001b'))
        {
            line = Ansi().Replace(line, "");
        }
        line = line.TrimEnd('\r');
        if (_mtp)
        {
            MtpLine(line, clipped);
        }
        else
        {
            VsTestLine(line, clipped);
        }
    }

    private void VsTestLine(string line, bool clipped)
    {
        // VSTest writes its own lines from column 0; indented copies come from test messages.
        if (line.StartsWith("Results File:", StringComparison.Ordinal))
        {
            if (clipped)
            {
                _damaged = true;
                return;
            }
            string value = line[(line.IndexOf(':') + 1)..].Trim();
            if (value.EndsWith(".trx", StringComparison.OrdinalIgnoreCase) && Normalize(value) is { } path)
            {
                Add(_reports, path);
            }
        }
        else if (line.StartsWith("Test run for ", StringComparison.Ordinal))
        {
            var match = VsTestModule().Match(line);
            if (clipped || !match.Success)
            {
                _damaged = true;
            }
            else if (Module(match.Groups["path"].Value) is { } module)
            {
                _modules[module]++;
            }
        }
        else if (line.StartsWith("No test is available in ", StringComparison.Ordinal))
        {
            var match = VsTestEmpty().Match(line);
            if (match.Success && Normalize(match.Groups["path"].Value) is { } path && _modules.ContainsKey(path))
            {
                _zero.Add(path);
            }
        }
    }

    private void MtpLine(string line, bool clipped)
    {
        string trimmed = line.Trim();
        if (trimmed is "In process file artifacts produced:" or "Out of process file artifacts produced:")
        {
            if (_state != State.Artifacts)
            {
                _pending.Clear();
                _state = State.Artifacts;
            }
            _openBlock = true;
            return;
        }
        if (line.StartsWith("Test run summary:", StringComparison.Ordinal))
        {
            // Paths, result and counters are replaced together; an earlier block never completes a later one.
            _reports = _state == State.Artifacts ? _pending : new(FilePaths.Comparer);
            _pending = new(FilePaths.Comparer);
            _state = State.Summary;
            _summary = true;
            _total = _failed = _succeeded = _skipped = null;
            _complete = _malformed = _openBlock = false;
            _zero.Clear();
            SummaryHeader(line["Test run summary:".Length..].Trim(), clipped);
            return;
        }
        if (_state == State.Artifacts)
        {
            if (trimmed.Length == 0)
            {
                return;
            }
            if (line.StartsWith(' ') && trimmed.StartsWith("- ", StringComparison.Ordinal))
            {
                if (clipped)
                {
                    _damaged = true;
                }
                else if (trimmed.EndsWith(".trx", StringComparison.OrdinalIgnoreCase) && Normalize(trimmed[2..].Trim()) is { } path)
                {
                    Add(_pending, path);
                }
                return;
            }
            _pending.Clear();
            _state = State.Idle;
        }
        if (_state == State.Summary)
        {
            if (trimmed.Length == 0)
            {
                return;
            }
            if (!line.StartsWith("  ", StringComparison.Ordinal))
            {
                _state = State.Idle;
            }
            else
            {
                SummaryLine(line, clipped);
                return;
            }
        }
        var running = MtpModule().Match(line);
        if (running.Success)
        {
            if (clipped)
            {
                _damaged = true;
            }
            else
            {
                Module(running.Groups["path"].Value);
            }
        }
        else if (MtpModulePrefix().IsMatch(line))
        {
            _damaged = true;
        }
    }

    private void SummaryHeader(string result, bool clipped)
    {
        if (result == "Passed!")
        {
            _header = Header.Passed;
        }
        else if (result == "Zero tests ran")
        {
            _header = Header.ZeroTests;
        }
        else
        {
            _header = Header.Failed;
            _malformed = result != "Failed!" && !result.StartsWith("Minimum expected tests policy violation,", StringComparison.Ordinal);
        }
        _malformed |= clipped;
    }

    private void SummaryLine(string line, bool clipped)
    {
        if (clipped)
        {
            _malformed = true;
        }
        else if (line.StartsWith("  total:", StringComparison.Ordinal))
        {
            Count(ref _total, line.AsSpan("  total:".Length));
        }
        else if (line.StartsWith("  failed:", StringComparison.Ordinal))
        {
            Count(ref _failed, line.AsSpan("  failed:".Length));
        }
        else if (line.StartsWith("  succeeded:", StringComparison.Ordinal))
        {
            Count(ref _succeeded, line.AsSpan("  succeeded:".Length));
        }
        else if (line.StartsWith("  skipped:", StringComparison.Ordinal))
        {
            Count(ref _skipped, line.AsSpan("  skipped:".Length));
        }
        else if (line.StartsWith("  duration:", StringComparison.Ordinal))
        {
            // SDK 10 and 11 end the counters with the duration; without it the summary is cut.
            _complete = true;
            _malformed |= _total == null || _failed == null || _succeeded == null || _skipped == null ||
                line.AsSpan("  duration:".Length).IsWhiteSpace();
            _state = State.Idle;
        }
        else if (MtpZero().Match(line) is { Success: true } zero && Normalize(zero.Groups["path"].Value) is { } path)
        {
            _zero.Add(path);
        }
    }

    private void Count(ref long? counter, ReadOnlySpan<char> text)
    {
        if (long.TryParse(text.Trim(), NumberStyles.None, CultureInfo.InvariantCulture, out long value) &&
            (counter == null || counter == value))
        {
            counter = value;
        }
        else
        {
            _malformed = true;
        }
    }

    private bool Add(HashSet<string> reports, string path)
    {
        if (!reports.Contains(path) && reports.Count >= maxFiles)
        {
            TooManyReports = true;
            return false;
        }
        reports.Add(path);
        return true;
    }

    private string? Module(string value)
    {
        if (Normalize(value) is not { } path)
        {
            return null;
        }
        if (!_modules.ContainsKey(path))
        {
            if (_modules.Count >= MaxModules || _moduleCharacters + path.Length > MaxModuleCharacters)
            {
                _damaged = true;
                return null;
            }
            _moduleCharacters += path.Length;
            _modules.Add(path, 0);
        }
        return path;
    }

    private string? Normalize(string value)
    {
        try
        {
            return Path.GetFullPath(value);
        }
        catch
        {
            _damaged = true;
            return null;
        }
    }

    [GeneratedRegex(@"\x1B\[[0-9;]*[A-Za-z]", RegexOptions.CultureInvariant, 250)]
    private static partial Regex Ansi();

    [GeneratedRegex(@"^Test run for (?<path>.+?) \(\.NET[A-Za-z]*,Version=v[0-9.]+\)$", RegexOptions.CultureInvariant, 250)]
    private static partial Regex VsTestModule();

    [GeneratedRegex(@"^No test is available in (?<path>.+?\.(?:dll|exe))\. ", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant, 250)]
    private static partial Regex VsTestEmpty();

    private const string MtpModuleStart = @"^(?:\(try [0-9]+\) )?Running tests from ";

    [GeneratedRegex(MtpModuleStart, RegexOptions.CultureInvariant, 250)]
    private static partial Regex MtpModulePrefix();

    [GeneratedRegex(MtpModuleStart + @"(?<path>.+) \([^()|]+\|[^()|]+\)$", RegexOptions.CultureInvariant, 250)]
    private static partial Regex MtpModule();

    [GeneratedRegex(@"^  (?:\(try [0-9]+\) )?(?<path>.+?) \([^()|]+\|[^()|]+\) Zero tests ran\b", RegexOptions.CultureInvariant, 250)]
    private static partial Regex MtpZero();
}

// Counter sums of the announced reports.
internal readonly record struct ReportCounts(long Total, long Passed, long Failed, long Skipped, long Other);

// Assembly paths of executed definitions, collected while ReportReader streams each TRX.
internal sealed class ReportLinks
{
    public int MaxTests = 1_000_000, MaxTestCharacters = 16 << 20, MaxModules = 4096, MaxModuleCharacters = 1 << 20;
    // Value: the number of reports with executed tests of that assembly.
    public readonly Dictionary<string, int> Modules = new(StringComparer.Ordinal);
    public readonly HashSet<string> FilteredModules = new(FilePaths.Comparer);
    public bool Unverified, Unlinked;

    // Value: bit 0 marks an executed result, the remaining bits hold the module number plus one.
    private readonly Dictionary<Guid, int> _ids = [];
    private readonly Dictionary<string, int> _names = new(StringComparer.Ordinal);
    private readonly Dictionary<string, int> _storageIndex = new(StringComparer.Ordinal);
    private readonly List<string> _storage = [];
    private readonly HashSet<int> _executed = [];
    // _moduleCharacters bounds one file, _retainedCharacters everything kept in Modules.
    private int _characters, _moduleCharacters, _retainedCharacters;
    private bool _broken;

    public void BeginFile()
    {
        _ids.Clear();
        _names.Clear();
        _storageIndex.Clear();
        _storage.Clear();
        _executed.Clear();
        _characters = _moduleCharacters = 0;
        _broken = false;
    }

    public void Result(string? testId) => Set(testId, 1);

    public void Definition(string? id, string? storage)
    {
        if (_broken || string.IsNullOrEmpty(storage))
        {
            return;
        }
        if (!_storageIndex.TryGetValue(storage, out int module))
        {
            if (_storage.Count >= MaxModules || _moduleCharacters + storage.Length > MaxModuleCharacters)
            {
                _broken = true;
                return;
            }
            _moduleCharacters += storage.Length;
            module = _storage.Count;
            _storage.Add(storage);
            _storageIndex.Add(storage, module);
        }
        Set(id, (module + 1) << 1);
    }

    private void Set(string? id, int value)
    {
        if (_broken)
        {
            return;
        }
        if (string.IsNullOrEmpty(id))
        {
            _broken |= value == 1;
            return;
        }
        if (Guid.TryParseExact(id, "D", out var guid))
        {
            if (!_ids.TryGetValue(guid, out int current) && _ids.Count + _names.Count >= MaxTests)
            {
                _broken = true;
                return;
            }
            _ids[guid] = Merge(current, value);
        }
        else
        {
            if (!_names.TryGetValue(id, out int current))
            {
                if (_ids.Count + _names.Count >= MaxTests || _characters + id.Length > MaxTestCharacters)
                {
                    _broken = true;
                    return;
                }
                _characters += id.Length;
            }
            _names[id] = Merge(current, value);
        }
    }

    private int Merge(int current, int value)
    {
        // Two assemblies for one id make the attribution ambiguous.
        if (value > 1 && current > 1 && current >> 1 != value >> 1)
        {
            _broken = true;
            return current;
        }
        return current | value;
    }

    public void EndFile()
    {
        foreach (int value in _broken ? [] : _ids.Values.Concat(_names.Values))
        {
            if ((value & 1) == 0)
            {
                continue;
            }
            if (value == 1)
            {
                _broken = true;
            }
            else
            {
                _executed.Add((value >> 1) - 1);
            }
        }
        foreach (int module in _executed)
        {
            string storage = _storage[module];
            if (Modules.TryGetValue(storage, out int reports))
            {
                Modules[storage] = reports + 1;
            }
            else if (Modules.Count >= MaxModules || storage.Length > MaxModuleCharacters - _retainedCharacters)
            {
                _broken = true;
                break;
            }
            else
            {
                _retainedCharacters += storage.Length;
                Modules.Add(storage, 1);
            }
        }
        Unlinked |= _executed.Count == 0;
        Unverified |= _broken;
        BeginFile();
    }
}

internal static class ReportSet
{
    public const string Incomplete = "report_set_incomplete", Unverified = "report_set_unverified", NoTests = "no_tests";

    public static string? Verify(RunnerOutput output, ReportLinks links, bool mtp, ReportCounts counts, bool nativeSuccess = true)
    {
        if (output.Unverified || links.Unverified || output.Modules.Count == 0 || links.Modules.Count == 0 || mtp && output.Total == null)
        {
            return Unverified;
        }
        var observed = new HashSet<string>(output.Modules, FilePaths.Comparer);
        // Observed module to the number of reports containing its tests.
        var covered = new Dictionary<string, int>(FilePaths.Comparer);
        ILookup<string, string>? lowered = null;
        foreach (var (storage, reports) in links.Modules)
        {
            string path;
            try
            {
                path = Path.GetFullPath(storage);
            }
            catch
            {
                return Unverified;
            }
            // The VSTest TRX logger lower-cases storage, including on case-sensitive file systems.
            // Such a value can belong to any observed path with the same lower-case form.
            lowered ??= observed.ToLookup(p => p.ToLowerInvariant(), StringComparer.Ordinal);
            var candidates = lowered[path].ToArray();
            if (candidates.Length < 2 && observed.TryGetValue(path, out var exact))
            {
                Cover(exact, reports);
                continue;
            }
            if (path != path.ToLowerInvariant() && observed.TryGetValue(path, out var preserved))
            {
                Cover(preserved, reports);
                continue;
            }
            if (candidates.Length != 1)
            {
                return candidates.Length == 0 ? Incomplete : Unverified;
            }
            Cover(candidates[0], reports);
        }
        foreach (string module in links.FilteredModules)
        {
            if (!observed.Contains(module) || output.Executions(module) != 1 || !covered.TryAdd(module, 1))
                return Unverified;
        }
        var zero = output.ZeroModules;
        // Fewer reports than announced VSTest executions of a module means an execution was overwritten.
        if (observed.Any(p => !zero.Contains(p) && (!covered.TryGetValue(p, out int reports) || reports < output.Executions(p))) ||
            mtp && output.Contradicts(counts, nativeSuccess))
        {
            return Incomplete;
        }
        // More VSTest reports than executions cannot be attributed to this run.
        if (!mtp && (links.Unlinked || covered.Any(m => m.Value > output.Executions(m.Key))))
        {
            return Unverified;
        }
        return zero.Count > 0 ? NoTests : null;

        void Cover(string module, int reports) => covered[module] = covered.GetValueOrDefault(module) + reports;
    }

    // True when the path stays below the root without crossing a link inside it.
    public static bool Contains(string root, string path) => Below(root, path) ||
        // The runner may announce the physical location of a linked root.
        Directory.Exists(root) && Directory.ResolveLinkTarget(root, returnFinalTarget: true) is { } target && Below(target.FullName, path);

    private static bool Below(string root, string path)
    {
        string relative = Path.GetRelativePath(root, path);
        if (Path.IsPathRooted(relative) || relative == "." || relative.Split(Path.DirectorySeparatorChar)[0] == "..")
        {
            return false;
        }
        // GetRelativePath ignores case on Windows only, matching the file system there.
        string current = root;
        foreach (string part in relative.Split(Path.DirectorySeparatorChar))
        {
            current = Path.Combine(current, part);
            var info = new FileInfo(current);
            if (info.LinkTarget != null)
            {
                return false;
            }
        }
        return true;
    }
}
