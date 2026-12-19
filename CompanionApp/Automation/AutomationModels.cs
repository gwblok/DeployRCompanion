using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace DeployRCompanion;

public sealed class AutomationApplication
{
    public string AppId { get; set; } = "";
    public string ContentId { get; set; } = "";
    public string Architecture { get; set; } = "x64";
    public string Language { get; set; } = "";
    [JsonIgnore] public string Name => ApplicationPackage.Catalog.Single(app => app.Id == AppId).Name;
    [JsonIgnore] public string Summary => $"{Name} ({Architecture}{(Language.Length == 0 ? "" : $", {Language}")})";
}

public sealed class AutomationJob
{
    public const int MaxNameLength = 120;
    public string Id { get; set; } = Guid.NewGuid().ToString("N");
    public string Revision { get; set; } = Guid.NewGuid().ToString("N");
    public string Name { get; set; } = "";
    public string Server { get; set; } = "";
    public string SourceRepo { get; set; } = "";
    public string RunnerPath { get; set; } = "";
    public string Frequency { get; set; } = "Daily";
    public int DayOfWeek { get; set; } = 1;
    public int Hour { get; set; } = 2;
    public int Minute { get; set; }
    public int RetentionDays { get; set; } = 30;
    public string VersionMode { get; set; } = "Append";
    public string VersionStatus { get; set; } = "In Development";
    public List<AutomationApplication> Applications { get; set; } = [];
    [JsonIgnore] public string Schedule => $"{Frequency}{(Frequency == "Weekly" ? $" ({(System.DayOfWeek)DayOfWeek})" : "")} at {Hour:00}:{Minute:00} server local time";
    [JsonIgnore] public string ApplicationSummary => string.Join(", ", Applications.Select(app => app.Summary));
    [JsonIgnore] public string VersionHandling => (VersionMode == "Overwrite"
        ? "Overwrite the only content version; append if multiple versions exist. Existing references to an overwritten version use the new content."
        : "Append a new content version; existing versions and their references are preserved.") +
        $" Uploaded versions are set to {VersionStatus}." +
        (VersionStatus == "Active" ? " Active content may be used immediately by deployments." : "");
    [JsonIgnore] public string Fingerprint
    {
        get
        {
            var configuration = JsonSerializer.SerializeToNode(
                new { Id, Revision, Name, Server, SourceRepo, RunnerPath, Frequency, DayOfWeek, Hour, Minute, RetentionDays, Applications },
                CompanionJson.Options) ?? throw new InvalidOperationException("Could not serialize the automation configuration.");
            // Existing append-only jobs retain their verified fingerprints.
            if (VersionMode != "Append") configuration["versionMode"] = VersionMode;
            if (VersionStatus != "In Development") configuration["versionStatus"] = VersionStatus;
            return Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(configuration.ToJsonString(CompanionJson.Options))));
        }
    }

    /// <summary>
    /// True when <paramref name="configurationHash"/> was recorded for this configuration. The first scheduling build
    /// (2026-12-14) hashed jobs without SourceRepo, version handling or status, so its verification still applies
    /// while those settings keep the values that build implied: blank SourceRepo, Append and In Development.
    /// </summary>
    public bool MatchesFingerprint(string configurationHash)
    {
        if (configurationHash == Fingerprint) return true;
        if (configurationHash.Length == 0 || SourceRepo.Length > 0 || VersionMode != "Append" || VersionStatus != "In Development") return false;
        var legacy = JsonSerializer.Serialize(
            new { Id, Revision, Name, Server, RunnerPath, Frequency, DayOfWeek, Hour, Minute, RetentionDays, Applications },
            CompanionJson.Options);
        return configurationHash == Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(legacy)));
    }

    public void Validate(bool requireRunner = true)
    {
        AutomationStore.ValidateId(Id);
        AutomationStore.ValidateId(Revision);
        if (SourceRepo is null || (SourceRepo.Length > 0 && !Path.IsPathFullyQualified(SourceRepo)))
            throw new InvalidDataException("SourceRepo must be an absolute path or blank for ProgramData.");
        if (string.IsNullOrWhiteSpace(Name) || Name.Length > MaxNameLength)
            throw new InvalidDataException($"Enter a job name of 1 to {MaxNameLength} characters.");
        if (!Uri.TryCreate(Server, UriKind.Absolute, out var uri) || uri.Scheme != "https" ||
            uri.UserInfo.Length > 0 || uri.AbsolutePath != "/" || uri.Query.Length > 0 || uri.Fragment.Length > 0)
            throw new InvalidDataException("The local DeployR server must have an HTTPS root URL.");
        if (requireRunner && (!Path.IsPathFullyQualified(RunnerPath) ||
            Path.GetFileName(RunnerPath) is not (AutomationEnvironment.RunnerFileName or AutomationEnvironment.LegacyRunnerFileName)))
            throw new InvalidDataException("The installed automation runner is missing.");
        if (Frequency is not ("Daily" or "Weekly") || DayOfWeek is < 0 or > 6 ||
            Hour is < 0 or > 23 || Minute is < 0 or > 59 || RetentionDays is < 1 or > 365)
            throw new InvalidDataException("Choose a daily/weekly schedule and log retention from 1 to 365 days.");
        if (VersionMode is not ("Append" or "Overwrite"))
            throw new InvalidDataException("Choose Append or Overwrite for content version handling.");
        if (VersionStatus is not ("In Development" or "Active"))
            throw new InvalidDataException("Choose In Development or Active for uploaded version status.");
        if (Applications is null || Applications.Count < 1 || Applications.Count > ApplicationPackage.Catalog.Length)
            throw new InvalidDataException("Select at least one supported application.");
        foreach (var binding in Applications)
        {
            if (binding is null) throw new InvalidDataException("An application binding is missing.");
            var app = ApplicationPackage.Catalog.SingleOrDefault(app => app.Id == binding.AppId)
                ?? throw new InvalidDataException("The job contains an unsupported application.");
            if (!Guid.TryParse(binding.ContentId, out var guid) || (requireRunner && guid == Guid.Empty) ||
                !app.Architectures.Contains(binding.Architecture) ||
                (app.Localized ? binding.Language is not ("en-US" or "de" or "fr" or "es-ES") : binding.Language != ""))
                throw new InvalidDataException($"Invalid content ID, architecture, or language for {app.Name}.");
        }
        if (Applications.Select(app => app.ContentId).Distinct(StringComparer.OrdinalIgnoreCase).Count() != Applications.Count ||
            Applications.Select(app => app.AppId).Distinct().Count() != Applications.Count)
            throw new InvalidDataException("Select each application/content item only once per job.");
    }

    public void ValidateTaskName()
    {
        if (string.IsNullOrWhiteSpace(Name) || Name.Length > MaxNameLength)
            throw new InvalidDataException($"Enter a job name of 1 to {MaxNameLength} characters.");
        if (Name != Name.Trim() || Name.EndsWith('.') || Name.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0)
            throw new InvalidDataException("The job name cannot contain \\ / : * ? \" < > | or control characters, start/end with whitespace, or end with a period.");
    }
}

public sealed class AutomationApplicationResult
{
    public string Name { get; set; } = "";
    public string ContentId { get; set; } = "";
    public string PreviousVersion { get; set; } = "";
    public string AvailableVersion { get; set; } = "";
    public int? ContentVersion { get; set; }
    public string ContentStatus { get; set; } = "In Development";
    public string Outcome { get; set; } = "Pending";
    public string Error { get; set; } = "";
    [JsonIgnore] public string Summary => $"{Name}: {Outcome}" +
        (AvailableVersion.Length == 0 ? "" : $" | {PreviousVersion} -> {AvailableVersion}") +
        (ContentVersion is null ? "" : $" | DeployR v{ContentVersion} ({ContentStatus})") +
        (Error.Length == 0 ? "" : $" | {Error}");
}

public sealed class AutomationRun
{
    public string Id { get; set; } = Guid.NewGuid().ToString("N");
    public string JobId { get; set; } = "";
    public string JobName { get; set; } = "";
    public string ConfigurationHash { get; set; } = "";
    public string Kind { get; set; } = "Update";
    public string Identity { get; set; } = "";
    public DateTimeOffset Started { get; set; } = DateTimeOffset.UtcNow;
    public DateTimeOffset? Finished { get; set; }
    public string Outcome { get; set; } = "Running";
    public string Error { get; set; } = "";
    public List<AutomationApplicationResult> Applications { get; set; } = [];
    [JsonIgnore] public string Summary => $"{Started.ToLocalTime():g} | {JobName} | {Kind}: {Outcome} | " +
        $"{Applications.Count(app => app.Outcome == "Updated")} updated, {Applications.Count(app => app.Outcome == "Up to date")} current, " +
        $"{Applications.Count(app => app.Outcome == "Failed")} failed";
}
