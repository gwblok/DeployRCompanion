using System.Globalization;
using System.Text.RegularExpressions;
using Microsoft.Win32;

namespace DeployRCompanion;

/// <summary>A deployment log ZIP that DeployR saved as yyyyMMdd_HHmmss_COMPUTERNAME.zip.</summary>
public sealed record DeploymentLogEntry(string FileName, string FullPath, string ComputerName, DateTime Collected, long SizeBytes)
{
    public string Title => Path.GetFileNameWithoutExtension(FileName);
    public string CollectedText => Collected.ToString("yyyy-MM-dd HH:mm:ss", CultureInfo.InvariantCulture);
    public string SizeText => SizeBytes switch
    {
        < 1024 => $"{SizeBytes} bytes",
        < 1024 * 1024 => $"{SizeBytes / 1024.0:0.#} KB",
        _ => $"{SizeBytes / (1024.0 * 1024):0.#} MB"
    };
    public string Details => $"{CollectedText} | {SizeText}";
}

public static partial class DeploymentLogCatalog
{
    private const string SettingsPath = @"SOFTWARE\2Pint Software\DeployR\GeneralSettings";
    // Lets the native UI tests list a fixture folder without a DeployR installation; honored only with the test settings key.
    internal const string TestFolderVariable = "DEPLOYRCOMPANION_TEST_DEPLOYMENT_LOGS";

    [GeneratedRegex(@"^(?<stamp>\d{8}_\d{6})_(?<computer>[^\\/]+)\.zip$", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex FileNamePattern();

    /// <summary>Returns the local DeployR content library's Logs folder, or null when DeployR is not installed on this computer.</summary>
    public static string? FindLogsFolder()
    {
        if (!string.IsNullOrEmpty(Environment.GetEnvironmentVariable(SettingsStore.TestKeyVariable)))
        {
            var testFolder = Environment.GetEnvironmentVariable(TestFolderVariable);
            if (!string.IsNullOrEmpty(testFolder)) return testFolder;
        }
        using var machine = RegistryKey.OpenBaseKey(RegistryHive.LocalMachine, RegistryView.Registry64);
        using var settings = machine.OpenSubKey(SettingsPath, writable: false);
        if (settings is null) return null;
        return Path.Combine(ContentRoot(settings.GetValue("ContentLocation") as string), "Logs");
    }

    internal static string ContentRoot(string? configured)
    {
        var path = string.IsNullOrWhiteSpace(configured)
            ? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "2Pint Software", "DeployR")
            : Environment.ExpandEnvironmentVariables(configured.Trim());
        if (!Path.IsPathFullyQualified(path)) throw new InvalidDataException($"DeployR ContentLocation is not an absolute path: {path}");
        return Path.GetFullPath(path);
    }

    public static bool TryParse(string fileName, out string computerName, out DateTime collected)
    {
        computerName = "";
        collected = default;
        var match = FileNamePattern().Match(fileName);
        if (!match.Success || !DateTime.TryParseExact(match.Groups["stamp"].Value, "yyyyMMdd_HHmmss", CultureInfo.InvariantCulture,
                DateTimeStyles.None, out collected))
            return false;
        computerName = match.Groups["computer"].Value;
        return true;
    }

    /// <summary>Lists deployment log ZIPs in the folder, newest first; other files such as Sync.log are ignored.</summary>
    public static IReadOnlyList<DeploymentLogEntry> List(string folder)
    {
        var entries = new List<DeploymentLogEntry>();
        foreach (var file in new DirectoryInfo(folder).EnumerateFiles("*.zip", SearchOption.TopDirectoryOnly))
        {
            if (TryParse(file.Name, out var computer, out var collected))
                entries.Add(new DeploymentLogEntry(file.Name, file.FullName, computer, collected, file.Length));
        }
        return entries.OrderByDescending(entry => entry.Collected)
            .ThenBy(entry => entry.ComputerName, StringComparer.OrdinalIgnoreCase).ToList();
    }
}
