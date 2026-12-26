using System.Globalization;
using System.IO.Compression;
using System.Text.Json;

namespace DeployRCompanion;

/// <summary>What the history report shows for one deployment; saved next to its log copy.</summary>
public sealed class OsdRecord
{
    public string Name { get; set; } = "";
    public string ComputerName { get; set; } = "";
    public DateTime Collected { get; set; }
    public string TaskSequence { get; set; } = "";
    public string Status { get; set; } = "";
    public double Seconds { get; set; }
    public bool HasDownloads { get; set; }
    public long TotalBytes { get; set; }
    public long SourceBytes { get; set; }
    public long PeerBytes { get; set; }
    public long CacheBytes { get; set; }
    public string StartedBy { get; set; } = "";
    public string Model { get; set; } = "";
    public int? Restarts { get; set; }
    public string FailedStep { get; set; } = "";

    [System.Text.Json.Serialization.JsonIgnore] public string LogPath { get; set; } = "";
    public bool Succeeded => Status.Equals("Success", StringComparison.OrdinalIgnoreCase);
    public bool Failed => Status.Equals("Failed", StringComparison.OrdinalIgnoreCase);

    internal static OsdRecord From(DeploymentLogEntry entry, DeploymentLogAnalysis run)
    {
        var log = run.Log;
        string Variable(string name) => log?.Variable(name)?.Trim() ?? "";
        // Download statistics list every download; without them, DeployR.log has only the totals.
        var total = run.HasDownloads ? run.TotalBytes : log?.DownloadTotalBytes ?? 0;
        var peer = run.HasDownloads ? run.PeerBytes : log?.DownloadPeerBytes ?? 0;
        var cache = run.HasDownloads ? run.CacheBytes : log?.DownloadCacheBytes ?? 0;
        return new OsdRecord
        {
            Name = entry.Title, ComputerName = entry.ComputerName, Collected = entry.Collected,
            TaskSequence = run.TaskSequenceName, Status = run.Status, Seconds = log?.TotalSeconds ?? run.TotalSeconds,
            HasDownloads = run.HasDownloads || log?.DownloadTotalBytes is not null,
            TotalBytes = total, PeerBytes = peer, CacheBytes = cache,
            SourceBytes = run.HasDownloads ? run.SourceBytes : Math.Max(0, total - peer - cache),
            StartedBy = Variable("DEPLOYRUSER"), Model = $"{Variable("MAKE")} {Variable("MODEL")}".Trim(),
            Restarts = log?.Restarts,
            FailedStep = run.Steps.LastOrDefault(step => !step.IsGroup && step.State.Equals("Failed", StringComparison.OrdinalIgnoreCase))?.Name ?? ""
        };
    }
}

public sealed record OsdHistoryColumn(string Key, string Header, double Width, Func<OsdRecord, string> Value)
{
    private static string Bytes(OsdRecord record, long value) => record.HasDownloads ? DeploymentLogAnalysis.Size(value) : "";

    public static IReadOnlyList<OsdHistoryColumn> All { get; } =
    [
        new("Computer", "Computer", 1.3, record => record.ComputerName),
        new("Date", "Date", 1.3, record => record.Collected.ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture)),
        new("TaskSequence", "Task sequence", 2, record => record.TaskSequence),
        new("Result", "Result", 0.9, record => record.Status),
        new("RunTime", "Run time", 0.9, record => DeploymentLogAnalysis.Duration(record.Seconds)),
        new("Downloaded", "Downloaded", 1, record => Bytes(record, record.TotalBytes)),
        new("Peers", "From peers", 1, record => Bytes(record, record.PeerBytes)),
        new("Source", "From server", 1, record => Bytes(record, record.SourceBytes)),
        new("StartedBy", "Started by", 1.4, record => record.StartedBy),
        new("Cache", "From cache", 1, record => Bytes(record, record.CacheBytes)),
        new("Model", "Model", 1.6, record => record.Model),
        new("Restarts", "Restarts", 0.7, record => record.Restarts?.ToString(CultureInfo.CurrentCulture) ?? ""),
        new("FailedStep", "Failed step", 1.8, record => record.FailedStep)
    ];
}

public sealed record OsdHistorySummary(int Total, int Succeeded, int Failed, int Other, double AverageSeconds, long TotalBytes, long PeerBytes)
{
    public static OsdHistorySummary Of(IReadOnlyCollection<OsdRecord> records)
    {
        var succeeded = records.Where(record => record.Succeeded).ToList();
        var failed = records.Count(record => record.Failed);
        return new(records.Count, succeeded.Count, failed, records.Count - succeeded.Count - failed,
            succeeded.Count == 0 ? 0 : succeeded.Average(record => record.Seconds), records.Sum(record => record.TotalBytes), records.Sum(record => record.PeerBytes));
    }
}

public sealed record OsdCollection(int Added, int Removed, IReadOnlyList<string> Problems);

/// <summary>Copies of the logs of finished deployments, with a summary of each, and the cleanup that limits them.</summary>
public sealed class OsdHistory(string folder)
{
    private static readonly string[] KeptFiles = [DeployRLog.FileName, DeploymentLogAnalysis.StepResultsFile, DeploymentLogAnalysis.DownloadStatsFile];
    private string StatePath => Path.Combine(folder, "retention.state");
    private sealed record RetentionState(int Megabytes, DateTime RemovedThrough);

    public string Folder => folder;

    /// <summary>Saves the logs that are not in the history yet, then removes what the retention setting no longer allows.</summary>
    public OsdCollection Collect(string logsFolder, OsdHistorySettings settings, DateTime now, CancellationToken token)
    {
        settings.Validate();
        Directory.CreateDirectory(folder);
        var problems = new List<string>();
        var known = Load(problems).Select(record => record.Name).ToHashSet(StringComparer.OrdinalIgnoreCase);
        var oldest = OldestAllowed(settings, now);
        var added = 0;
        foreach (var entry in DeploymentLogCatalog.List(logsFolder))
        {
            token.ThrowIfCancellationRequested();
            if (known.Contains(entry.Title) || entry.Collected <= oldest) continue;
            try
            {
                Save(entry);
                added++;
            }
            // One damaged or still uploading log must not stop the others; it is tried again next time.
            catch (Exception exception) when (exception is IOException or InvalidDataException or UnauthorizedAccessException or JsonException)
            {
                problems.Add($"{entry.FileName}: {exception.Message}");
            }
        }
        return new OsdCollection(added, ApplyRetention(settings, now), problems);
    }

    /// <summary>Lists the saved deployments, newest first.</summary>
    public IReadOnlyList<OsdRecord> Load(List<string>? problems = null) => ReadRecords(problems).Where(record =>
    {
        // Without its log copy a deployment cannot be opened. Collecting copies the log again if DeployR still has it.
        if (File.Exists(record.LogPath)) return true;
        problems?.Add($"{Path.GetFileName(record.LogPath)}: The log copy is missing.");
        return false;
    }).ToList();

    private List<OsdRecord> ReadRecords(List<string>? problems = null)
    {
        var records = new List<OsdRecord>();
        if (!Directory.Exists(folder)) return records;
        foreach (var path in Directory.EnumerateFiles(folder, "*.json"))
        {
            var name = Path.GetFileNameWithoutExtension(path);
            if (!DeploymentLogCatalog.TryParse(name + ".zip", out _, out var collected)) continue;
            try
            {
                var record = JsonSerializer.Deserialize<OsdRecord>(File.ReadAllText(path), CompanionJson.Options);
                if (record is null || record.Name != name || record.Collected != collected || record.ComputerName is null || record.TaskSequence is null ||
                    record.Status is null || record.StartedBy is null || record.Model is null || record.FailedStep is null || !double.IsFinite(record.Seconds))
                    throw new InvalidDataException("The saved summary is invalid.");
                record.LogPath = Path.Combine(folder, name + ".zip");
                records.Add(record);
            }
            catch (Exception exception) when (exception is IOException or InvalidDataException or UnauthorizedAccessException or JsonException)
            {
                // Collecting saves it again if DeployR still has the log.
                problems?.Add($"{Path.GetFileName(path)}: {exception.Message}");
            }
        }
        return records.OrderByDescending(record => record.Collected).ThenBy(record => record.ComputerName, StringComparer.OrdinalIgnoreCase).ToList();
    }

    public int ApplyRetention(OsdHistorySettings settings, DateTime now)
    {
        settings.Validate();
        // Includes summaries without a log copy, so they are cleaned up too.
        var records = ReadRecords();
        List<OsdRecord> remove = [];
        if (settings.Retention == "Months")
        {
            var oldest = now.AddMonths(-settings.RetentionMonths);
            remove = records.Where(record => record.Collected <= oldest).ToList();
        }
        else if (settings.Retention == "Size")
        {
            var limit = settings.RetentionMegabytes * 1024L * 1024;
            long used = 0;
            foreach (var record in records)
            {
                used += Paths(record.Name).Where(File.Exists).Sum(path => new FileInfo(path).Length);
                // The newest deployment is always kept, even when it is larger than the limit.
                if (used > limit && record != records[0]) remove.Add(record);
            }
            // Remembered so logs that DeployR still has are not collected and removed again every time.
            if (remove.Count > 0)
                WriteAtomically(StatePath, path => File.WriteAllText(path, JsonSerializer.Serialize(new RetentionState(settings.RetentionMegabytes, remove.Max(record => record.Collected)))));
        }
        foreach (var record in remove)
            foreach (var path in Paths(record.Name)) File.Delete(path);
        return remove.Count;
    }

    private DateTime OldestAllowed(OsdHistorySettings settings, DateTime now)
    {
        if (settings.Retention == "Months") return now.AddMonths(-settings.RetentionMonths);
        if (settings.Retention != "Size" || !File.Exists(StatePath)) return DateTime.MinValue;
        try
        {
            var state = JsonSerializer.Deserialize<RetentionState>(File.ReadAllText(StatePath));
            // A different limit may have room for logs that were removed before.
            return state?.Megabytes == settings.RetentionMegabytes ? state.RemovedThrough : DateTime.MinValue;
        }
        catch (JsonException) { return DateTime.MinValue; }
    }

    // The log is deleted before its summary, so an interrupted cleanup is finished next time.
    private string[] Paths(string name) => [Path.Combine(folder, name + ".zip"), Path.Combine(folder, name + ".json")];

    private void Save(DeploymentLogEntry entry)
    {
        var record = OsdRecord.From(entry, DeploymentLogAnalysis.Load(entry.FullPath));
        var paths = Paths(entry.Title);
        WriteAtomically(paths[0], path =>
        {
            using var source = ZipFile.OpenRead(entry.FullPath);
            using var target = ZipFile.Open(path, ZipArchiveMode.Create);
            foreach (var name in KeptFiles)
            {
                // The analysis reads the same entries, so the copy opens exactly like the original.
                foreach (var file in source.Entries.Where(item => item.Name.Equals(name, StringComparison.OrdinalIgnoreCase)))
                {
                    using var input = file.Open();
                    using var output = target.CreateEntry(file.FullName, CompressionLevel.Optimal).Open();
                    input.CopyTo(output);
                }
            }
        });
        // The summary is written last: a log without one is collected again.
        WriteAtomically(paths[1], path => File.WriteAllText(path, JsonSerializer.Serialize(record, CompanionJson.Options)));
    }

    private static void WriteAtomically(string path, Action<string> write)
    {
        var temporary = $"{path}.{Guid.NewGuid():N}.tmp";
        try
        {
            write(temporary);
            File.Move(temporary, path, overwrite: true);
        }
        finally { File.Delete(temporary); }
    }
}
