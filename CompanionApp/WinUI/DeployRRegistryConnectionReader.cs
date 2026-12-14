using Microsoft.Win32;

namespace DeployRCompanion;

public sealed record DeployRRegistryConnection(string Server, string Passcode, string? DashboardUrl);

public static class DeployRRegistryConnectionReader
{
    private const string RegistryPath = @"SOFTWARE\2Pint Software\DeployR\GeneralSettings";

    public static DeployRRegistryConnection? ReadLocalMachine()
    {
        using var machine = RegistryKey.OpenBaseKey(RegistryHive.LocalMachine, RegistryView.Registry64);
        using var settings = machine.OpenSubKey(RegistryPath, writable: false);
        return Read(settings);
    }

    internal static DeployRRegistryConnection? Read(RegistryKey? settings)
    {
        if (settings is null) return null;

        var server = settings.GetValue("ClientURL") as string;
        var passcode = settings.GetValue("ClientPasscode") as string;
        var dashboardUrl = settings.GetValue("StifleRServerApiUrl") as string;
        if (string.IsNullOrWhiteSpace(server) || string.IsNullOrEmpty(passcode))
            throw new InvalidDataException("The DeployR server registry settings require both ClientURL and ClientPasscode.");

        server = ValidateUrl(server, "ClientURL");
        if (!string.IsNullOrWhiteSpace(dashboardUrl))
            dashboardUrl = ValidateUrl(dashboardUrl, "StifleRServerApiUrl");
        else
            dashboardUrl = null;

        return new DeployRRegistryConnection(server, passcode, dashboardUrl);
    }

    private static string ValidateUrl(string value, string name)
    {
        value = value.Trim();
        if (!Uri.TryCreate(value, UriKind.Absolute, out var uri) ||
            (uri.Scheme != Uri.UriSchemeHttp && uri.Scheme != Uri.UriSchemeHttps))
            throw new InvalidDataException($"The DeployR server registry {name} must be an absolute HTTP or HTTPS URL.");
        return value;
    }
}
