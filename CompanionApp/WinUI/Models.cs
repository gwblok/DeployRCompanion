using System.Text.Json;
using System.Text.Json.Nodes;

namespace DeployRCompanion;

public static class CompanionJson
{
    public static readonly JsonSerializerOptions Options = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        PropertyNameCaseInsensitive = true,
        WriteIndented = true
    };
}

public sealed class CompanionSettings
{
    public string Server { get; set; } = "";
    public string DashboardUrl { get; set; } = "";
    public string DownloadPath { get; set; } = "";
    public string OfficePath { get; set; } = "";
    public string BackupPath { get; set; } = "";
    public string ModulePath { get; set; } = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),
        @"2Pint Software\DeployR\Client\PSModules\DeployR.Utility");
    public string Theme { get; set; } = "System";
    public bool AlwaysOverwrite { get; set; }
    public bool SavePasscode { get; set; }
    public bool AutoConnect { get; set; }
    public string ProtectedPasscode { get; set; } = "";
    public List<ServerProfile> ServerProfiles { get; set; } = [];
    public string DefaultServerProfileId { get; set; } = "";
    public string SelectedServerProfileId { get; set; } = "";
    public OfficeSettings Office { get; set; } = new();
    public List<OfficeSettings> OfficeVariants { get; set; } =
    [
        new() { NameSuffix = "variant 1" }, new() { NameSuffix = "variant 2" }, new() { NameSuffix = "variant 3" }
    ];
    public int SelectedOfficeProfile { get; set; }
}

public sealed class ServerProfile
{
    public string Id { get; set; } = Guid.NewGuid().ToString("N");
    public string Name { get; set; } = "DeployR";
    public string Server { get; set; } = "";
    public string DashboardUrl { get; set; } = "";
    public string SourceRepo { get; set; } = "";
    public bool SavePasscode { get; set; }
    public bool AutoConnect { get; set; }
    public string ProtectedPasscode { get; set; } = "";
}

public sealed class ApplicationSettings
{
    public string Architecture { get; set; } = "x64";
    public string Language { get; set; } = "en-US";
    public string ItemTags { get; set; } = "";
    public string VersionTags { get; set; } = "";
    public string TagsServer { get; set; } = "";
    public string TagsContentItemId { get; set; } = "";
    public bool TagsInitialized { get; set; }
    public bool Selected { get; set; }
    public bool CreateNewVersion { get; set; }
}

public sealed class OfficeSettings
{
    public string Name { get; set; } = "Microsoft Office 365";
    public string NameSuffix { get; set; } = "";
    public string ItemTags { get; set; } = "";
    public string VersionTags { get; set; } = "";
    public string ApplicationName(int profile)
    {
        if (profile is < 0 or > 3) throw new ArgumentOutOfRangeException(nameof(profile));
        return profile == 0 ? "Microsoft Office 365"
            : $"Microsoft Office 365 {(string.IsNullOrWhiteSpace(NameSuffix) ? $"variant {profile}" : NameSuffix.Trim())}";
    }
    public string XmlPath { get; set; } = "";
    public string Product { get; set; } = "O365ProPlusRetail";
    public string Visio { get; set; } = "";
    public string Project { get; set; } = "";
    public bool AccessRuntime { get; set; }
    public string Architecture { get; set; } = "64";
    public string Channel { get; set; } = "Current";
    public string Language { get; set; } = "en-US";
    public string AdditionalLanguages { get; set; } = "";
    public List<string> ExcludedApps { get; set; } = [];
    public string Company { get; set; } = "";
    public bool RemoveMsi { get; set; }
    public bool ShowUi { get; set; } = true;
    public bool AcceptEula { get; set; } = true;
    public bool CreateNewVersion { get; set; }
}

public sealed class CompanionCatalog
{
    public List<CompanionDefinition> StepDefinitions { get; set; } = [];
}

public sealed class CompanionDefinition
{
    public string Id { get; set; } = "";
    public string Name { get; set; } = "";
    public string? Description { get; set; }
    public string JsonFile { get; set; } = "";
    public List<CompanionReference> ReferencedContentItems { get; set; } = [];
    public string ReferenceSummary => ReferencedContentItems.Count == 0
        ? "No referenced content"
        : string.Join(", ", ReferencedContentItems.Select(item => item.Name).Distinct());
    // List rows use ToString as their accessible name; without this, screen readers announce the type name.
    public override string ToString() => Name;
}

public sealed class CompanionReference
{
    public string Id { get; set; } = "";
    public string Name { get; set; } = "";
}

public sealed class ServerInventory
{
    public string Section { get; set; } = "";
    public List<ServerInventoryItem> Items { get; set; } = [];
}

public sealed class ServerInventoryItem
{
    public string Id { get; set; } = "";
    public string Name { get; set; } = "";
    public string Summary { get; set; } = "";
    public string Details { get; set; } = "";
    public List<BootContentReference> References { get; set; } = [];
    public List<ContentEditTarget> Versions { get; set; } = [];
    public override string ToString() => Name;
}

public sealed class ContentEditTarget
{
    public string ContentId { get; set; } = "";
    public string Name { get; set; } = "";
    public int? VersionNo { get; set; }
    public string Status { get; set; } = "";
    public List<string> Tags { get; set; } = [];
    public string Key => $"{ContentId}/{VersionNo?.ToString() ?? "item"}";
    public string Title => VersionNo is null ? $"{Name} - item tags" : $"{Name} - v{VersionNo}";
    public string Summary => $"{(VersionNo is null ? "Content item" : Status)} | Tags: {(Tags.Count == 0 ? "None" : string.Join(", ", Tags))}";
    public bool CanActivate => VersionNo is not null && Status != "Active";
    public string AutomationId => $"ContentVersion_{VersionNo}";
    public override string ToString() => Title;
}

public sealed class ContentEditInventory
{
    public List<ContentEditTarget> Targets { get; set; } = [];
}

public sealed class ContentEditResult
{
    public int Updated { get; set; }
    public int Failed { get; set; }
    public int Unchanged { get; set; }
    public List<ContentEditOutcome> Results { get; set; } = [];
}

public sealed class ContentEditOutcome
{
    public string Key { get; set; } = "";
    public string Outcome { get; set; } = "";
    public string Error { get; set; } = "";
}

public sealed class BootContentReference
{
    public string Label { get; set; } = "";
    public string Id { get; set; } = "";
    public string Name { get; set; } = "";
    public string Version { get; set; } = "";
    public string DisplayText => string.IsNullOrEmpty(Version) ? Name : $"{Name}  |  v{Version}";
    public bool IsAssigned => !string.IsNullOrEmpty(Id);
}

public sealed class ImportPlan
{
    public string PlanId { get; set; } = "";
    public List<ImportPlanItem> Items { get; set; } = [];
}

public sealed class ImportPlanItem
{
    public string Key { get; set; } = "";
    public string Type { get; set; } = "";
    public string Id { get; set; } = "";
    public string Name { get; set; } = "";
    public string Action { get; set; } = "";
    public string ExistingName { get; set; } = "";
    public List<CompanionReference> NameMatches { get; set; } = [];
    public List<string> References { get; set; } = [];
}

public sealed record ImportDecision(string Key, string Action, string[] ApprovedNameIds);
public sealed record ServerConnection(string Server, string CheckedAt);
public sealed record WorkerCompletion(bool Success, string? ErrorMessage, string? ErrorKind, ServerConnection? Connection);
public sealed record WorkerResult(string RunDirectory, WorkerCompletion Completion, JsonObject? Result);
