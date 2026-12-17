using System.Reflection;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;

namespace Dotcheck;

internal static class ToolIdentity
{
    private static readonly string InformationalVersion = typeof(ToolIdentity).Assembly
        .GetCustomAttribute<AssemblyInformationalVersionAttribute>()!.InformationalVersion;
    public static string Version => InformationalVersion.Split('+', 2)[0];
    public static string BuildId => InformationalVersion.Contains('+') ? InformationalVersion.Split('+', 2)[1] : "";
    public static string RuntimeId => RuntimeInformation.RuntimeIdentifier;
    public static string BuildMode => RuntimeFeature.IsDynamicCodeSupported ? "managed" : "nativeAot";

    public static Dictionary<string, object?> Describe() => new()
    {
        ["toolVersion"] = Version,
        ["buildId"] = BuildId == "" ? null : BuildId,
        ["runtimeId"] = RuntimeId,
        ["buildMode"] = BuildMode,
        ["capabilities"] = new[] { "trxCounterDifferences", "journalReplay", "maxOutputBytes", "runProvenance", "checkReuse", "compactRun" }
    };
}
