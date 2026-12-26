using System.ComponentModel;
using System.Globalization;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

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
    public OsdHistorySettings OsdHistory { get; set; } = new();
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

    internal static readonly TimeSpan NewWindow = TimeSpan.FromDays(14);

    internal static DateTimeOffset? LatestAddition(IEnumerable<CompanionDefinition> definitions, DateTimeOffset now) =>
        definitions.Where(item => item.AddedAt <= now && item.AddedAt > now - NewWindow).Max(item => item.AddedAt);

    internal static List<CompanionDefinition> Sort(IEnumerable<CompanionDefinition> definitions, bool byName)
    {
        var names = StringComparer.CurrentCultureIgnoreCase;
        var ordered = byName ? definitions.OrderBy(item => item.Name, names)
            : definitions.OrderByDescending(item => item.AddedAt).ThenBy(item => item.Name, names);
        return ordered.ThenBy(item => item.Id, StringComparer.OrdinalIgnoreCase).ToList();
    }
}

public sealed class CompanionDefinition
{
    public string Id { get; set; } = "";
    public string Name { get; set; } = "";
    public string? Description { get; set; }
    public DateTimeOffset? AddedAt { get; set; }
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
    public string Purpose { get; set; } = "";
    public string Summary { get; set; } = "";
    public string Details { get; set; } = "";
    public Dictionary<string, JsonElement> Metadata { get; set; } = [];
    public List<BootContentReference> References { get; set; } = [];
    public List<ContentEditTarget> Versions { get; set; } = [];
    [System.Text.Json.Serialization.JsonIgnore]
    public ContentUsage? Usage { get; set; }
    public string RowSummary => Usage is null ? Summary : $"{Summary} | {Usage.RowText}";
    public override string ToString() => Name;
}

public sealed class ContentEditTarget
{
    public string ContentId { get; set; } = "";
    public string Name { get; set; } = "";
    public string Purpose { get; set; } = "";
    public int? VersionNo { get; set; }
    public string Status { get; set; } = "";
    public List<string> Tags { get; set; } = [];
    public Dictionary<string, JsonElement> Metadata { get; set; } = [];
    public bool IsInitiallyExpanded { get; set; }
    public string Key => $"{ContentId}/{VersionNo?.ToString() ?? "item"}";
    public string Title => VersionNo is null ? $"{Name} - item tags" : $"{Name} - v{VersionNo}";
    public string Summary => $"{(VersionNo is null ? "Content item" : Status)} | Tags: {(Tags.Count == 0 ? "None" : string.Join(", ", Tags))}";
    public bool IsActive => Status.Equals("Active", StringComparison.OrdinalIgnoreCase) || Status == "0";
    public bool CanActivate => VersionNo is not null && !IsActive;
    public string AutomationId => $"ContentVersion_{VersionNo}";
    public string ExpanderAutomationId => $"ContentVersionExpander_{VersionNo}";
    public string DetailsAutomationId => $"ContentVersionDetails_{VersionNo}";
    public string MetadataDetails => ContentMetadataFormatter.Format(Metadata, false);
    public override string ToString() => Title;
}

public static class ContentPurpose
{
    public static bool Matches(string purpose, string filter) => filter switch
    {
        "All" => true,
        "Application" => purpose.Equals("Application", StringComparison.OrdinalIgnoreCase) || purpose == "1",
        "OperatingSystem" => purpose.Equals("OperatingSystem", StringComparison.OrdinalIgnoreCase) || purpose == "0",
        "DriverPack" => purpose.Equals("DriverPack", StringComparison.OrdinalIgnoreCase) ||
            purpose.Equals("Drivers", StringComparison.OrdinalIgnoreCase) || purpose == "2",
        "Other" => purpose.Equals("Other", StringComparison.OrdinalIgnoreCase) || purpose == "3",
        _ => throw new InvalidDataException($"Unsupported content purpose filter: {filter}.")
    };
}

public sealed class ContentEditSelection(ContentEditTarget target) : INotifyPropertyChanged
{
    private bool selected;
    public ContentEditTarget Target { get; } = target;
    public bool Selected
    {
        get => selected;
        set
        {
            if (selected == value) return;
            selected = value;
            PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(Selected)));
        }
    }
    public string AutomationId => Target.VersionNo is null
        ? $"ContentEditItem_{Target.ContentId}"
        : $"ContentEditVersion_{Target.ContentId}_{Target.VersionNo}";
    public event PropertyChangedEventHandler? PropertyChanged;
}

public sealed class ContentEditGroup : INotifyPropertyChanged
{
    public ContentEditGroup(ContentEditTarget item, IEnumerable<ContentEditTarget> versions)
    {
        Item = new ContentEditSelection(item);
        Versions = versions.Select(version => new ContentEditSelection(version)).ToList();
        foreach (var selection in Selections) selection.PropertyChanged += Selection_PropertyChanged;
    }

    public ContentEditSelection Item { get; }
    public List<ContentEditSelection> Versions { get; }
    public IEnumerable<ContentEditSelection> Selections => new[] { Item }.Concat(Versions);
    public bool HasVersions => Versions.Count > 0;
    public bool AllVersionsSelected
    {
        get => HasVersions && Versions.All(version => version.Selected);
        set => SelectAllVersions(value);
    }
    public string AllVersionsLabel
    {
        get
        {
            var selected = Versions.Count(version => version.Selected);
            return selected > 0 && selected < Versions.Count
                ? $"Select all versions ({selected} of {Versions.Count} selected)"
                : $"Select all versions ({Versions.Count})";
        }
    }
    public string AutomationId => $"ContentEditGroup_{Item.Target.ContentId}";
    public string AllVersionsAutomationId => $"ContentEditAllVersions_{Item.Target.ContentId}";
    public event PropertyChangedEventHandler? PropertyChanged;
    public event EventHandler? SelectionChanged;

    public void SelectAllVersions(bool selected)
    {
        foreach (var version in Versions) version.Selected = selected;
    }

    private void Selection_PropertyChanged(object? sender, PropertyChangedEventArgs args)
    {
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(AllVersionsSelected)));
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(AllVersionsLabel)));
        SelectionChanged?.Invoke(this, EventArgs.Empty);
    }
}

public static class ContentMetadataFormatter
{
    public static string Format(IReadOnlyDictionary<string, JsonElement> metadata, bool item) =>
        string.Join("\n", metadata
            .Where(field => !IsRedundant(field.Key, item))
            .Select(field => $"{Label(field.Key, item)}: {FormatValue(field.Key, field.Value)}"));

    private static bool IsRedundant(string key, bool item) =>
        key.Equals("readOnly", StringComparison.OrdinalIgnoreCase) ||
        key.Equals("flags", StringComparison.OrdinalIgnoreCase) ||
        (item && key.Equals("name", StringComparison.OrdinalIgnoreCase)) ||
        (!item && (key.Equals("contentItemId", StringComparison.OrdinalIgnoreCase) ||
            key.Equals("versionNo", StringComparison.OrdinalIgnoreCase) ||
            key.Equals("status", StringComparison.OrdinalIgnoreCase) ||
            key.Equals("tags", StringComparison.OrdinalIgnoreCase)));

    private static string Label(string key, bool item) => key switch
    {
        "id" => "ID",
        "contentItemId" => "Content item ID",
        "versionNo" => "Version",
        "createdDate" => "Date created",
        "lastModifiedDate" => "Date modified",
        "contentItemType" => "Content type",
        "contentItemPurpose" => "Purpose",
        "externalURL" => "External URL",
        "tags" when item => "Content item tags",
        _ => Regex.Replace(Regex.Replace(key, @"([a-z0-9])([A-Z])", "$1 $2"), @"^.", match => match.Value.ToUpperInvariant())
    };

    private static string FormatValue(string key, JsonElement value)
    {
        if (value.ValueKind is JsonValueKind.Null or JsonValueKind.Undefined) return key == "tags" ? "None" : "N/A";
        if (key is "createdDate" or "lastModifiedDate")
        {
            var raw = value.ToString();
            DateTimeOffset date;
            if (value.ValueKind == JsonValueKind.Number && value.TryGetInt64(out var seconds))
            {
                try { date = DateTimeOffset.FromUnixTimeSeconds(seconds); }
                catch (ArgumentOutOfRangeException) { return raw; }
                return $"{date.ToLocalTime():G} ({raw})";
            }
            if (value.ValueKind == JsonValueKind.String &&
                DateTimeOffset.TryParse(raw, CultureInfo.InvariantCulture, DateTimeStyles.RoundtripKind, out date))
                return $"{date.ToLocalTime():G} ({raw})";
        }
        if (key == "contentSize" && value.ValueKind == JsonValueKind.Number && value.TryGetInt64(out var bytes) && bytes >= 0)
        {
            if (bytes >= 1024L * 1024 * 1024) return $"{bytes / (1024d * 1024 * 1024):0.##} GB ({bytes} B)";
            if (bytes >= 1024L * 1024) return $"{bytes / (1024d * 1024):0.##} MB ({bytes} B)";
            if (bytes >= 1024) return $"{bytes / 1024d:0.##} KB ({bytes} B)";
            return $"{bytes} B";
        }
        if (value.ValueKind == JsonValueKind.String)
            return value.GetString() is { Length: > 0 } text ? text : "N/A";
        if (value.ValueKind == JsonValueKind.Array)
        {
            var entries = value.EnumerateArray().ToArray();
            if (entries.Length == 0) return "None";
            if (entries.All(entry => entry.ValueKind == JsonValueKind.String))
                return string.Join(", ", entries.Select(entry => entry.GetString()));
        }
        return value.ValueKind is JsonValueKind.Object or JsonValueKind.Array
            ? JsonSerializer.Serialize(value, CompanionJson.Options)
            : value.ToString();
    }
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
