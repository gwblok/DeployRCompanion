namespace DeployRCompanion;

public sealed class ContentUsageScan
{
    public List<ContentUsage> Items { get; set; } = [];

    internal Dictionary<string, ContentUsage> ById()
    {
        var result = new Dictionary<string, ContentUsage>(StringComparer.OrdinalIgnoreCase);
        foreach (var item in Items ?? throw new InvalidDataException("The content usage scan is incomplete."))
            if (item is null || !Guid.TryParse(item.Id, out _) || item.Size < 0 || item.UsedBy is null || item.Reasons is null ||
                item.State is not ("Used" or "Check" or "Unused" or "BuiltIn") || !result.TryAdd(item.Id, item))
                throw new InvalidDataException("The content usage scan has missing or invalid items.");
        return result;
    }

    internal static string Summarize(IReadOnlyCollection<ContentUsage> items)
    {
        string Part(string state, string label)
        {
            var matches = items.Where(item => item.State == state).ToList();
            return $"{matches.Count} {label} ({ContentUsage.FormatSize(matches.Sum(item => item.Size))})";
        }
        return $"{Part("Unused", "not used")}, {Part("Check", "to check first")}, {items.Count(item => item.State == "Used")} used.";
    }
}

public sealed class ContentUsage
{
    public string Id { get; set; } = "";
    public string State { get; set; } = "";
    public long Size { get; set; }
    public List<string> UsedBy { get; set; } = [];
    public List<string> Reasons { get; set; } = [];

    public string Label => State switch
    {
        "Used" => "Used", "Check" => "Check first", "BuiltIn" => "Built-in", _ => "Not used"
    };

    public string RowText => $"{Label} | {FormatSize(Size)}";

    public string Details => State switch
    {
        "Used" => "Used by:\n" + string.Join("\n", UsedBy.Select(name => "- " + name)),
        "Check" => "Check first. No direct reference was found, but DeployR can still choose this item:\n" +
            string.Join("\n", Reasons.Select(reason => "- " + reason)),
        "BuiltIn" => "Built-in DeployR content." +
            (UsedBy.Count == 0 ? "" : "\nUsed by:\n" + string.Join("\n", UsedBy.Select(name => "- " + name))),
        _ => "Not used. No task sequence, step definition, boot image, or other content item on this server refers to it. " +
            "IDs supplied from outside the server or stored inside content files cannot be found."
    };

    internal static string FormatSize(long bytes)
    {
        if (bytes < 1024) return $"{bytes} bytes";
        double value = bytes;
        var unit = -1;
        do { value /= 1024; unit++; } while (value >= 1024 && unit < 3);
        return $"{value:0.#} {new[] { "KB", "MB", "GB", "TB" }[unit]}";
    }
}
