using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace DeployRCompanion;

public sealed class SettingsStore
{
    public string DataRoot { get; }
    public string SettingsPath => Path.Combine(DataRoot, "settings.json");
    public string CatalogPath => Path.Combine(DataRoot, "StepDefinitions.json");

    public SettingsStore(string dataRoot)
    {
        DataRoot = dataRoot;
        Directory.CreateDirectory(DataRoot);
    }

    public CompanionSettings Load()
    {
        var settings = File.Exists(SettingsPath)
            ? JsonSerializer.Deserialize<CompanionSettings>(File.ReadAllText(SettingsPath), CompanionJson.Options)
                ?? throw new InvalidDataException("The settings file contains no settings.")
            : new CompanionSettings { DownloadPath = Path.Combine(DataRoot, "Downloads") };
        if (settings.Server is null || settings.DashboardUrl is null || settings.DownloadPath is null || settings.OfficePath is null || settings.ModulePath is null ||
            settings.Theme is null || settings.ProtectedPasscode is null || HasNullOfficeValues(settings.Office) ||
            settings.OfficeVariants is null || settings.OfficeVariants.Any(HasNullOfficeValues) ||
            settings.Applications is null || settings.Applications.Values.Any(app => app is null || app.Architecture is null ||
                app.Language is null || app.ItemTags is null || app.VersionTags is null ||
                app.TagsServer is null || app.TagsContentItemId is null))
            throw new InvalidDataException("Settings text values cannot be null.");
        if (settings.OfficeVariants.Count != 3 || settings.SelectedOfficeProfile is < 0 or > 3)
            throw new InvalidDataException("Office settings must contain three variants and a selected profile from 0 to 3.");
        if (settings.OfficePath.Length == 0) settings.OfficePath = Path.Combine(DataRoot, "Office");
        if (settings.Office.Name == "Microsoft 365 Apps") settings.Office.Name = "Microsoft Office 365";
        return settings;
    }

    public void Save(CompanionSettings settings, string passcode)
    {
        if (string.IsNullOrWhiteSpace(settings.DownloadPath) || !Path.IsPathFullyQualified(settings.DownloadPath))
            throw new InvalidDataException("Download folder must be an absolute path.");
        if (string.IsNullOrWhiteSpace(settings.OfficePath) || !Path.IsPathFullyQualified(settings.OfficePath))
            throw new InvalidDataException("Office working folder must be an absolute path.");
        if (string.IsNullOrWhiteSpace(settings.ModulePath))
            throw new InvalidDataException("Enter the DeployR.Utility module path.");
        settings.AutoConnect = settings.AutoConnect && settings.SavePasscode && passcode.Length > 0 &&
            !string.IsNullOrWhiteSpace(settings.Server);
        settings.ProtectedPasscode = settings.SavePasscode && passcode.Length > 0 ? Protect(passcode) : "";
        WriteSettings(settings);
    }

    private static bool HasNullOfficeValues(OfficeSettings? office) =>
        office is null || office.Name is null || office.NameSuffix is null || office.ItemTags is null || office.VersionTags is null ||
        office.XmlPath is null || office.Product is null ||
        office.Visio is null || office.Project is null || office.Architecture is null || office.Channel is null ||
        office.Language is null || office.AdditionalLanguages is null || office.ExcludedApps is null || office.Company is null;

    public void SaveOffice(OfficeSettings office, int profile = 0)
    {
        if (profile is < 0 or > 3) throw new ArgumentOutOfRangeException(nameof(profile));
        if (HasNullOfficeValues(office)) throw new InvalidDataException("Office settings text values cannot be null.");
        var current = Load();
        if (profile == 0) current.Office = office;
        else current.OfficeVariants[profile - 1] = office;
        current.SelectedOfficeProfile = profile;
        WriteSettings(current);
    }

    public void SaveApplication(string id, ApplicationSettings application)
    {
        if (!ApplicationPackage.Catalog.Any(app => app.Id == id)) throw new InvalidDataException("Unknown application.");
        var current = Load();
        current.Applications[id] = application;
        WriteSettings(current);
    }
    private void WriteSettings(CompanionSettings settings)
    {
        var temporary = SettingsPath + ".tmp";
        File.WriteAllText(temporary, JsonSerializer.Serialize(settings, CompanionJson.Options), new UTF8Encoding(false));
        File.Move(temporary, SettingsPath, overwrite: true);
    }

    public string RestorePasscode(CompanionSettings settings)
    {
        if (!settings.SavePasscode || settings.ProtectedPasscode.Length == 0) return "";
        var encrypted = Convert.FromHexString(settings.ProtectedPasscode);
        var bytes = ProtectedData.Unprotect(encrypted, null, DataProtectionScope.CurrentUser);
        try { return Encoding.Unicode.GetString(bytes); }
        finally { CryptographicOperations.ZeroMemory(bytes); }
    }

    private static string Protect(string passcode)
    {
        // PowerShell's ConvertFrom-SecureString uses this same DPAPI/UTF-16 hex format.
        var bytes = Encoding.Unicode.GetBytes(passcode);
        try { return Convert.ToHexString(ProtectedData.Protect(bytes, null, DataProtectionScope.CurrentUser)).ToLowerInvariant(); }
        finally { CryptographicOperations.ZeroMemory(bytes); }
    }
}
