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
    public string Id { get; set; } = Guid.NewGuid().ToString("N");
    public string Revision { get; set; } = Guid.NewGuid().ToString("N");
    public string Name { get; set; } = "";
    public string Server { get; set; } = "";
    public string RunnerPath { get; set; } = "";
    public string Frequency { get; set; } = "Daily";
    public int DayOfWeek { get; set; } = 1;
    public int Hour { get; set; } = 2;
    public int Minute { get; set; }
    public int RetentionDays { get; set; } = 30;
    public List<AutomationApplication> Applications { get; set; } = [];
    [JsonIgnore] public string Schedule => $"{Frequency}{(Frequency == "Weekly" ? $" ({(System.DayOfWeek)DayOfWeek})" : "")} at {Hour:00}:{Minute:00} server local time";
    [JsonIgnore] public string ApplicationSummary => string.Join(", ", Applications.Select(app => app.Summary));
    [JsonIgnore] public string Fingerprint => Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(JsonSerializer.Serialize(
        new { Id, Revision, Name, Server, RunnerPath, Frequency, DayOfWeek, Hour, Minute, RetentionDays, Applications },
        CompanionJson.Options))));

    public void Validate(bool requireRunner = true)
    {
        AutomationStore.ValidateId(Id);
        AutomationStore.ValidateId(Revision);
        if (string.IsNullOrWhiteSpace(Name) || Name.Length > 120)
            throw new InvalidDataException("Enter a job name of 1 to 120 characters.");
        if (!Uri.TryCreate(Server, UriKind.Absolute, out var uri) || uri.Scheme != "https" ||
            uri.UserInfo.Length > 0 || uri.AbsolutePath != "/" || uri.Query.Length > 0 || uri.Fragment.Length > 0)
            throw new InvalidDataException("The local DeployR server must have an HTTPS root URL.");
        if (requireRunner && (!Path.IsPathFullyQualified(RunnerPath) || Path.GetFileName(RunnerPath) != "DeployRMarket.Runner.exe"))
            throw new InvalidDataException("The installed automation runner is missing.");
        if (Frequency is not ("Daily" or "Weekly") || DayOfWeek is < 0 or > 6 ||
            Hour is < 0 or > 23 || Minute is < 0 or > 59 || RetentionDays is < 1 or > 365)
            throw new InvalidDataException("Choose a daily/weekly schedule and log retention from 1 to 365 days.");
        if (Applications is null || Applications.Count is < 1 or > 9)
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
}

public sealed class AutomationApplicationResult
{
    public string Name { get; set; } = "";
    public string ContentId { get; set; } = "";
    public string PreviousVersion { get; set; } = "";
    public string AvailableVersion { get; set; } = "";
    public int? ContentVersion { get; set; }
    public string Outcome { get; set; } = "Pending";
    public string Error { get; set; } = "";
    [JsonIgnore] public string Summary => $"{Name}: {Outcome}" +
        (AvailableVersion.Length == 0 ? "" : $" | {PreviousVersion} -> {AvailableVersion}") +
        (ContentVersion is null ? "" : $" | DeployR v{ContentVersion} (In Development)") +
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
