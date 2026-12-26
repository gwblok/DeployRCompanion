using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;

namespace DeployRCompanion;

/// <summary>Reads redirected PowerShell output as plain text.</summary>
internal static partial class WorkerOutput
{
    [DllImport("kernel32.dll")]
    private static extern uint GetOEMCP();

    [GeneratedRegex(@"\x1B(?:\[[0-?]*[ -/]*[@-~]|\][^\x07\x1B]*(?:\x07|\x1B\\)|[@-Z\\^_])")]
    private static partial Regex Escapes();

    /// <summary>PowerShell writes redirected output in its console's code page. This app has no console, so .NET would read it as UTF-8.</summary>
    internal static Encoding ConsoleEncoding => CodePagesEncodingProvider.Instance.GetEncoding((int)GetOEMCP()) ?? new UTF8Encoding(false);

    /// <summary>Removes the terminal color codes that PowerShell adds to warnings and errors.</summary>
    internal static string Plain(string line) => Escapes().Replace(line, "");
}
