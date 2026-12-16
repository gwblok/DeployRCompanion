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
        if (settings.Server is null || settings.DashboardUrl is null || settings.DownloadPath is null || settings.OfficePath is null || settings.BackupPath is null || settings.ModulePath is null ||
            settings.Theme is null || settings.ProtectedPasscode is null || HasNullOfficeValues(settings.Office) ||
            settings.OfficeVariants is null || settings.OfficeVariants.Any(HasNullOfficeValues))
            throw new InvalidDataException("Settings text values cannot be null.");
        if (settings.OfficeVariants.Count != 3 || settings.SelectedOfficeProfile is < 0 or > 3)
            throw new InvalidDataException("Office settings must contain three variants and a selected profile from 0 to 3.");
        if (settings.OfficePath.Length == 0) settings.OfficePath = Path.Combine(DataRoot, "Office");
        if (settings.BackupPath.Length == 0) settings.BackupPath = Path.Combine(DataRoot, "Backups");
        if (settings.Office.Name == "Microsoft 365 Apps") settings.Office.Name = "Microsoft Office 365";
        EnsureServerProfiles(settings);
        return settings;
    }

    public void Save(CompanionSettings settings, string passcode)
    {
        UpdateDraft(settings, passcode);
        WriteSettings(settings);
    }

    public void UpdateDraft(CompanionSettings settings, string passcode)
    {
        EnsureServerProfiles(settings);
        if (string.IsNullOrWhiteSpace(settings.DownloadPath) || !Path.IsPathFullyQualified(settings.DownloadPath))
            throw new InvalidDataException("Download folder must be an absolute path.");
        if (string.IsNullOrWhiteSpace(settings.OfficePath) || !Path.IsPathFullyQualified(settings.OfficePath))
            throw new InvalidDataException("Office working folder must be an absolute path.");
        if (string.IsNullOrWhiteSpace(settings.BackupPath) || !Path.IsPathFullyQualified(settings.BackupPath))
            throw new InvalidDataException("Backup folder must be an absolute path.");
        if (string.IsNullOrWhiteSpace(settings.ModulePath))
            throw new InvalidDataException("Enter the DeployR.Utility module path.");
        settings.AutoConnect = settings.AutoConnect && settings.SavePasscode && passcode.Length > 0 &&
            !string.IsNullOrWhiteSpace(settings.Server);
        settings.ProtectedPasscode = settings.SavePasscode && passcode.Length > 0 ? Protect(passcode) : "";
        var profile = settings.ServerProfiles.Single(profile => profile.Id == settings.SelectedServerProfileId);
        profile.Server = settings.Server;
        profile.DashboardUrl = settings.DashboardUrl;
        profile.SavePasscode = settings.SavePasscode;
        profile.AutoConnect = settings.AutoConnect;
        profile.ProtectedPasscode = settings.ProtectedPasscode;
    }

    private static void EnsureServerProfiles(CompanionSettings settings)
    {
        if (settings.ServerProfiles is null || settings.DefaultServerProfileId is null || settings.SelectedServerProfileId is null)
            throw new InvalidDataException("Server profiles and their selections cannot be null.");
        if (settings.ServerProfiles.Count == 0)
        {
            var legacy = new ServerProfile
            {
                Name = string.IsNullOrWhiteSpace(settings.Server) ? "DeployR" : settings.Server,
                Server = settings.Server, DashboardUrl = settings.DashboardUrl,
                SavePasscode = settings.SavePasscode, AutoConnect = settings.AutoConnect,
                ProtectedPasscode = settings.ProtectedPasscode
            };
            settings.ServerProfiles.Add(legacy);
            settings.DefaultServerProfileId = settings.SelectedServerProfileId = legacy.Id;
        }
        if (settings.ServerProfiles.Any(profile => profile is null || string.IsNullOrWhiteSpace(profile.Id) ||
                string.IsNullOrWhiteSpace(profile.Name) || profile.Server is null || profile.DashboardUrl is null ||
                profile.ProtectedPasscode is null || profile.SourceRepo is null) ||
            settings.ServerProfiles.Select(profile => profile.Id).Distinct().Count() != settings.ServerProfiles.Count ||
            !settings.ServerProfiles.Any(profile => profile.Id == settings.DefaultServerProfileId) ||
            !settings.ServerProfiles.Any(profile => profile.Id == settings.SelectedServerProfileId))
            throw new InvalidDataException("Server profiles require unique IDs, names, and valid default and selected profiles.");
        if (settings.ServerProfiles.Any(profile => profile.SourceRepo.Length > 0 && !Path.IsPathFullyQualified(profile.SourceRepo)))
            throw new InvalidDataException("SourceRepo must be an absolute local or UNC path, or blank for ProgramData.");
    }

    public static void SelectServerProfile(CompanionSettings settings, string id)
    {
        var profile = settings.ServerProfiles.SingleOrDefault(profile => profile.Id == id)
            ?? throw new InvalidDataException("The selected server profile no longer exists.");
        settings.SelectedServerProfileId = profile.Id;
        settings.Server = profile.Server;
        settings.DashboardUrl = profile.DashboardUrl;
        settings.SavePasscode = profile.SavePasscode;
        settings.AutoConnect = profile.AutoConnect;
        settings.ProtectedPasscode = profile.ProtectedPasscode;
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

    public static string StifleRConfigServer(string server)
    {
        if (!Uri.TryCreate(server.Trim(), UriKind.Absolute, out var uri) ||
            uri.Scheme != Uri.UriSchemeHttps || uri.UserInfo.Length > 0 ||
            uri.Query.Length > 0 || uri.Fragment.Length > 0 || uri.AbsolutePath != "/")
            throw new InvalidDataException("Enter a valid DeployR HTTPS server URL in Settings before saving a StifleR config.");
        return uri.GetLeftPart(UriPartial.Authority).ToLowerInvariant();
    }

    public string StifleRConfigPath(string server)
    {
        var key = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(StifleRConfigServer(server)))).ToLowerInvariant();
        return Path.Combine(DataRoot, "StifleR", "ClientSettings", key + ".2psImport");
    }

    public static int ValidateStifleRSettings(string content)
    {
        if (string.IsNullOrWhiteSpace(content)) throw new InvalidDataException("Load a settings file or paste its JSON.");
        if (Encoding.UTF8.GetByteCount(content) > 1048576) throw new InvalidDataException("The settings JSON is larger than 1 MB.");
        using var document = JsonDocument.Parse(content);
        if (document.RootElement.ValueKind != JsonValueKind.Object ||
            !document.RootElement.TryGetProperty("SettingsOptions", out var options) || options.ValueKind != JsonValueKind.Object)
            throw new InvalidDataException("Settings JSON must contain a SettingsOptions object.");
        var properties = options.EnumerateObject().ToArray();
        if (properties.Length == 0 || properties.Any(property => property.Value.ValueKind != JsonValueKind.String))
            throw new InvalidDataException("SettingsOptions must contain one or more text-valued settings, as exported in a .2psImport file.");
        return properties.Length;
    }

    public string? LoadStifleRConfig(string server)
    {
        string content;
        try { content = File.ReadAllText(StifleRConfigPath(server)); }
        catch (FileNotFoundException) { return null; }
        catch (DirectoryNotFoundException) { return null; }
        ValidateStifleRSettings(content);
        return content;
    }

    public string SaveStifleRConfig(string server, string content)
    {
        ValidateStifleRSettings(content);
        var path = StifleRConfigPath(server);
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        var temporary = path + $".{Guid.NewGuid():N}.tmp";
        try
        {
            File.WriteAllText(temporary, content, new UTF8Encoding(false));
            File.Move(temporary, path, overwrite: true);
        }
        finally { if (File.Exists(temporary)) File.Delete(temporary); }
        return path;
    }

    private void WriteSettings(CompanionSettings settings)
    {
        var temporary = SettingsPath + ".tmp";
        File.WriteAllText(temporary, JsonSerializer.Serialize(settings, CompanionJson.Options), new UTF8Encoding(false));
        File.Move(temporary, SettingsPath, overwrite: true);
    }

    public string RestorePasscode(CompanionSettings settings) =>
        RestorePasscode(settings.SavePasscode, settings.ProtectedPasscode);

    public string RestorePasscode(ServerProfile profile) =>
        RestorePasscode(profile.SavePasscode, profile.ProtectedPasscode);

    private static string RestorePasscode(bool savePasscode, string protectedPasscode)
    {
        if (!savePasscode || protectedPasscode.Length == 0) return "";
        var encrypted = Convert.FromHexString(protectedPasscode);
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
