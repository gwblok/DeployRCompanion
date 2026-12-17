using System.Security.AccessControl;
using System.Security.Cryptography;
using System.Security.Principal;
using System.Text;
using System.Text.Json;
using Microsoft.Win32;

namespace DeployRCompanion;

public sealed class SettingsStore
{
    public const string MachineKeyPath = @"SOFTWARE\2Pint Community\DeployRCompanion";
    // UI tests point the app at a per-user key; only keys beneath TestKeyPrefix are accepted.
    public const string TestKeyVariable = "DEPLOYRCOMPANION_TEST_SETTINGS_KEY";
    public const string TestKeyPrefix = @"Software\2Pint Community\DeployRCompanionTests\";
    private const string SettingsValueName = "Settings";
    private static readonly SecurityIdentifier Administrators = new(WellKnownSidType.BuiltinAdministratorsSid, null);
    private static readonly SecurityIdentifier LocalSystem = new(WellKnownSidType.LocalSystemSid, null);
    private readonly RegistryHive hive;
    private readonly string keyPath;

    public string DataRoot { get; }
    // Settings written by versions before 2026-12-17 and by the archived PowerShell edition; imported once.
    public string LegacySettingsPath => Path.Combine(DataRoot, "settings.json");
    public string SettingsLocation => $@"{(hive == RegistryHive.LocalMachine ? "HKLM" : "HKCU")}\{keyPath}";
    public string CatalogPath => Path.Combine(DataRoot, "StepDefinitions.json");

    public SettingsStore(string dataRoot, RegistryHive hive, string keyPath)
    {
        if (hive is not (RegistryHive.LocalMachine or RegistryHive.CurrentUser)) throw new ArgumentOutOfRangeException(nameof(hive));
        if (string.IsNullOrWhiteSpace(keyPath) || keyPath.StartsWith('\\') || keyPath.EndsWith('\\') || keyPath.Contains(@"\\"))
            throw new ArgumentException("Enter a registry key path relative to its hive.", nameof(keyPath));
        DataRoot = dataRoot;
        this.hive = hive;
        this.keyPath = keyPath;
        Directory.CreateDirectory(DataRoot);
    }

    public static SettingsStore ForApplication(string dataRoot)
    {
        var testKey = Environment.GetEnvironmentVariable(TestKeyVariable);
        if (string.IsNullOrEmpty(testKey)) return new SettingsStore(dataRoot, RegistryHive.LocalMachine, MachineKeyPath);
        if (!testKey.StartsWith(TestKeyPrefix, StringComparison.OrdinalIgnoreCase) || testKey.Length == TestKeyPrefix.Length)
            throw new InvalidDataException($@"{TestKeyVariable} must name a key beneath HKCU\{TestKeyPrefix}");
        return new SettingsStore(dataRoot, RegistryHive.CurrentUser, testKey);
    }

    public CompanionSettings Load()
    {
        var json = ReadSettingsJson();
        var migrating = json is null && File.Exists(LegacySettingsPath);
        if (migrating) json = ReadLegacySettings();
        var settings = json is not null
            ? JsonSerializer.Deserialize<CompanionSettings>(json, CompanionJson.Options)
                ?? throw new InvalidDataException("The saved settings contain no settings.")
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
        // The validated file is copied unchanged, so the archived edition's settings.json is never modified.
        if (migrating) WriteSettingsJson(json!);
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

    private void WriteSettings(CompanionSettings settings) =>
        WriteSettingsJson(JsonSerializer.Serialize(settings, CompanionJson.Options));

    internal string? ReadSettingsJson()
    {
        using var key = OpenSettingsKey(writable: false);
        return key?.GetValue(SettingsValueName, null, RegistryValueOptions.DoNotExpandEnvironmentNames) switch
        {
            null => null,
            string text => text,
            _ => throw new InvalidDataException($@"{SettingsLocation}\{SettingsValueName} must be a text (REG_SZ) value.")
        };
    }

    // A single registry value is replaced atomically, so a failed save never leaves partly written settings.
    internal void WriteSettingsJson(string json)
    {
        using var key = OpenSettingsKey(writable: true)!;
        key.SetValue(SettingsValueName, json, RegistryValueKind.String);
    }

    private RegistryKey? OpenSettingsKey(bool writable)
    {
        using var hiveKey = RegistryKey.OpenBaseKey(hive, RegistryView.Registry64);
        if (hive == RegistryHive.CurrentUser)
            return writable ? hiveKey.CreateSubKey(keyPath, writable: true) : hiveKey.OpenSubKey(keyPath, writable: false);
        RegistryKey? key;
        if (writable)
        {
            hiveKey.CreateSubKey(keyPath, writable: true).Dispose();
            key = hiveKey.OpenSubKey(keyPath, RegistryKeyPermissionCheck.ReadWriteSubTree,
                RegistryRights.ReadKey | RegistryRights.WriteKey | RegistryRights.ChangePermissions | RegistryRights.TakeOwnership);
        }
        else key = hiveKey.OpenSubKey(keyPath, writable: false);
        if (key is null) return null;
        try
        {
            RequireProtectedKey(key, writable);
            return key;
        }
        catch
        {
            key.Dispose();
            throw;
        }
    }

    // The elevated app imports ModulePath and runs from the saved folders, so only administrators may change these settings.
    private void RequireProtectedKey(RegistryKey key, bool lockKey)
    {
        var security = key.GetAccessControl(AccessControlSections.Owner | AccessControlSections.Access);
        var owner = security.GetOwner(typeof(SecurityIdentifier)) as SecurityIdentifier;
        var writers = security.GetAccessRules(true, true, typeof(SecurityIdentifier)).Cast<RegistryAccessRule>()
            .Where(rule => rule.AccessControlType == AccessControlType.Allow && (rule.PropagationFlags & PropagationFlags.InheritOnly) == 0 &&
                ((rule.RegistryRights & (RegistryRights.SetValue | RegistryRights.CreateSubKey | RegistryRights.CreateLink |
                    RegistryRights.Delete | RegistryRights.ChangePermissions | RegistryRights.TakeOwnership)) != 0 ||
                    ((int)rule.RegistryRights & (0x40000000 | 0x10000000)) != 0) &&
                !DataRootProtection.IsTrustedAccount(rule.IdentityReference as SecurityIdentifier))
            .Select(rule => DataRootProtection.AccountName(rule.IdentityReference as SecurityIdentifier)).ToArray();
        if (!DataRootProtection.IsTrustedAccount(owner) || writers.Length > 0)
            throw new CompanionSecurityException($"DeployR Companion stopped because its settings could have been changed by someone who is not an administrator.\n\n" +
                $"Key: {SettingsLocation}\nOwner: {DataRootProtection.AccountName(owner)}" +
                (writers.Length > 0 ? $"\nCan be changed by: {string.Join(", ", writers)}" : "") +
                "\n\nAn administrator should check the key's Settings value, then delete the key or make Administrators its owner " +
                "and remove the other write permissions. Start DeployR Companion again afterwards.");
        if (lockKey && !(security.AreAccessRulesProtected && owner == Administrators && writers.Length == 0 &&
                security.GetAccessRules(true, true, typeof(SecurityIdentifier)).Count == 2))
            key.SetAccessControl(KeySecurity());
    }

    private static RegistrySecurity KeySecurity()
    {
        var security = new RegistrySecurity();
        security.SetAccessRuleProtection(isProtected: true, preserveInheritance: false);
        foreach (var sid in new[] { LocalSystem, Administrators })
            security.AddAccessRule(new RegistryAccessRule(sid, RegistryRights.FullControl, InheritanceFlags.ContainerInherit,
                PropagationFlags.None, AccessControlType.Allow));
        security.SetOwner(Administrators);
        return security;
    }

    private string ReadLegacySettings()
    {
        // The data folder is locked before settings load, but this check also protects a folder that could not be locked yet.
        var file = new FileInfo(LegacySettingsPath);
        if (file.LinkTarget is not null)
            throw new CompanionSecurityException($"{file.FullName} is a link and was not imported. An administrator should delete it.");
        using var stream = new FileStream(file.FullName, FileMode.Open, FileAccess.Read, FileShare.Read);
        var owner = stream.GetAccessControl().GetOwner(typeof(SecurityIdentifier)) as SecurityIdentifier;
        if (!DataRootProtection.IsTrustedAccount(owner))
            throw new CompanionSecurityException($"{file.FullName} is owned by {DataRootProtection.AccountName(owner)}, " +
                "who is not an administrator, so it was not imported. An administrator should check it, then delete it or take ownership of it.");
        using var reader = new StreamReader(stream, Encoding.UTF8, detectEncodingFromByteOrderMarks: true);
        return reader.ReadToEnd();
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
