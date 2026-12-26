namespace DeployRCompanion;

public sealed class OsdHistorySettings
{
    public bool CollectAtStartup { get; set; }
    /// <summary>"Months", "Size", or "All".</summary>
    public string Retention { get; set; } = "Months";
    public int RetentionMonths { get; set; } = 12;
    public int RetentionMegabytes { get; set; } = 1024;
    /// <summary>Keys of the report columns to show; see OsdHistoryColumn.</summary>
    public List<string> Columns { get; set; } = ["Computer", "Date", "TaskSequence", "Result", "RunTime", "Downloaded", "Peers", "Source", "StartedBy"];

    public void Validate()
    {
        if (Retention is not ("Months" or "Size" or "All") || Columns is null)
            throw new InvalidDataException("The OSD history settings are invalid.");
        if (RetentionMonths is < 1 or > 1200) throw new InvalidDataException("Keep OSD history for 1 to 1200 months.");
        if (RetentionMegabytes is < 1 or > 10_000_000) throw new InvalidDataException("Keep 1 to 10000000 MB of OSD history.");
    }
}
