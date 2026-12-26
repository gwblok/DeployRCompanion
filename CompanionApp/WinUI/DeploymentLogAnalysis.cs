using System.Globalization;
using System.IO.Compression;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace DeployRCompanion;

public sealed class DeploymentStepResults
{
    public string? RunId { get; set; }
    public string? TaskSequenceName { get; set; }
    public string? ComputerName { get; set; }
    public string? Status { get; set; }
    public List<DeploymentStep>? Steps { get; set; }
}

public sealed class DeploymentStep
{
    public string? StepName { get; set; }
    public string? State { get; set; }
    public string? TaskSequencePhase { get; set; }
    public DateTimeOffset? StartTime { get; set; }
    public DateTimeOffset? EndTime { get; set; }
    public int? ReturnCode { get; set; }
    public string? ErrorMessage { get; set; }
    public double ContentDownloadSeconds { get; set; }

    /// <summary>Set for steps read from DeployR.log, which knows its groups; step results leave it to be inferred.</summary>
    [JsonIgnore] public bool? IsGroup { get; set; }
    [JsonIgnore] public bool RestartRequested { get; set; }
    [JsonIgnore] public DeployRLogStep? Log { get; set; }
}

/// <summary>A file in the deployment's log ZIP or folder.</summary>
public sealed record DeploymentLogFile(string Name, string RelativePath, long Size);

public sealed class DeploymentDownloadStats
{
    public string? RunId { get; set; }
    public string? TaskSequenceName { get; set; }
    public string? ComputerName { get; set; }
    public List<DeploymentDownload>? Contents { get; set; }
}

public sealed class DeploymentDownload
{
    public string? ContentName { get; set; }
    public string? StepName { get; set; }
    public DateTimeOffset? StartTime { get; set; }
    public DateTimeOffset? EndTime { get; set; }
    public double ElapsedSeconds { get; set; }
    public double SpeedMbps { get; set; }
    public long TotalBytes { get; set; }
    public long SourceBytes { get; set; }
    public long CacheBytes { get; set; }
    public long PeerBytes { get; set; }
    public int Retries { get; set; }

    public string Name => string.IsNullOrWhiteSpace(ContentName) ? "Unnamed content" : ContentName;
    /// <summary>Percentage of the bytes that did not come from the DeployR server.</summary>
    public double SavedPercent => DeploymentLogAnalysis.Percent((double)CacheBytes + PeerBytes, TotalBytes);
}

public enum DeploymentFindingSeverity { Problem, Warning, Info }

/// <param name="ImpactSeconds">Time involved, used only to order findings of equal severity.</param>
public sealed record DeploymentFinding(DeploymentFindingSeverity Severity, string Title, string Detail, string Advice, double ImpactSeconds = 0);

public sealed record DeploymentInterval(DateTimeOffset Start, DateTimeOffset End)
{
    public double Seconds => (End - Start).TotalSeconds;
}

/// <summary>A step, a group of steps, or (when <see cref="Step"/> is null) time between steps.</summary>
public sealed record DeploymentActivity(string Name, DateTimeOffset Start, DateTimeOffset End, DeploymentStep? Step, bool IsGroup,
    IReadOnlyList<DeploymentInterval> Downloads, double DownloadSeconds, int Depth = 0)
{
    public double Seconds => (End - Start).TotalSeconds;
    public string State => Step?.State ?? "";
    public bool Ran => Step?.Log?.Ran ?? !string.Equals(State, "Skipped", StringComparison.OrdinalIgnoreCase);
}

/// <summary>Reads the step results and download statistics that DeployR writes for one deployment, and finds what slowed it down.</summary>
public sealed class DeploymentLogAnalysis
{
    public const string StepResultsFile = "DeployR-StepResults.json";
    public const string DownloadStatsFile = "DeployR-DownloadStats.json";
    private const long MaximumFileBytes = 32 * 1024 * 1024;
    private const long MaximumLogBytes = 128 * 1024 * 1024;
    private const int MaximumNamesListed = 8;

    // Downloads below this size are over too quickly for their speed or source to matter.
    public const long SignificantBytes = 10_000_000;
    private const double SignificantDownloadSeconds = 20;
    private static readonly int[] RestartCodes = [3010, 1641];

    public string ComputerName { get; private init; } = "";
    public string TaskSequenceName { get; private init; } = "";
    public string Status { get; private init; } = "";
    public DateTimeOffset Start { get; private init; }
    public DateTimeOffset End { get; private init; }
    public double TotalSeconds => (End - Start).TotalSeconds;
    public bool HasSteps { get; private init; }
    public bool HasDownloads { get; private init; }
    /// <summary>Steps and groups in the order of the file.</summary>
    public IReadOnlyList<DeploymentActivity> Steps { get; private init; } = [];
    /// <summary>Steps without groups, plus the time between them, in run order.</summary>
    public IReadOnlyList<DeploymentActivity> Timeline { get; private init; } = [];
    public IReadOnlyList<DeploymentDownload> Downloads { get; private init; } = [];
    public IReadOnlyList<DeploymentFinding> Findings { get; private set; } = [];
    public double DownloadSeconds { get; private init; }
    public long TotalBytes => Downloads.Sum(item => item.TotalBytes);
    public long SourceBytes => Downloads.Sum(item => item.SourceBytes);
    public long PeerBytes => Downloads.Sum(item => item.PeerBytes);
    public long CacheBytes => Downloads.Sum(item => item.CacheBytes);
    public double SavedPercent => Percent((double)PeerBytes + CacheBytes, TotalBytes);
    public int FailedCount => FailedSteps.Count();
    public int SkippedCount => Steps.Count(item => HasState(item, "Skipped"));
    /// <summary>The parsed DeployR.log, when the ZIP or folder had one.</summary>
    public DeployRLog? Log { get; private init; }
    /// <summary>Everything in the log ZIP or folder, for opening in a viewer.</summary>
    public IReadOnlyList<DeploymentLogFile> Files { get; private init; } = [];
    /// <summary>The ZIP or folder the files are in.</summary>
    public string? Source { get; private init; }
    /// <summary>The device's time zone from the TIMEZONE variable, or this PC's when the log does not say.</summary>
    public TimeZoneInfo DisplayZone { get; private init; } = TimeZoneInfo.Local;
    public bool IsDeviceZone { get; private init; }
    public DateTimeOffset ToDisplay(DateTimeOffset value) => TimeZoneInfo.ConvertTime(value, DisplayZone);

    /// <summary>Reads a DeployR log ZIP, DeployR.log, or either JSON file, together with the other files in its folder.</summary>
    public static DeploymentLogAnalysis Load(string path)
    {
        string? steps, downloads, log;
        List<DeploymentLogFile> files;
        string source;
        if (Path.GetExtension(path).Equals(".zip", StringComparison.OrdinalIgnoreCase))
        {
            using var zip = ZipFile.OpenRead(path);
            steps = ReadEntry(zip, StepResultsFile);
            downloads = ReadEntry(zip, DownloadStatsFile);
            log = ReadLogEntry(zip);
            files = zip.Entries.Where(item => item.Name.Length > 0)
                .Select(item => new DeploymentLogFile(item.Name, item.FullName, item.Length)).OrderBy(item => item.Name, StringComparer.OrdinalIgnoreCase).ToList();
            source = path;
        }
        else
        {
            var name = Path.GetFileName(path);
            bool Is(string file) => name.Equals(file, StringComparison.OrdinalIgnoreCase);
            if (!Is(StepResultsFile) && !Is(DownloadStatsFile) && !Is(DeployRLog.FileName))
                throw new InvalidDataException($"Select a DeployR log ZIP, {DeployRLog.FileName}, {StepResultsFile}, or {DownloadStatsFile}.");
            var folder = Path.GetDirectoryName(Path.GetFullPath(path))!;
            var selected = ReadFile(path, Is(DeployRLog.FileName) ? MaximumLogBytes : MaximumFileBytes);
            steps = Is(StepResultsFile) ? selected : ReadOptionalFile(Path.Combine(folder, StepResultsFile), MaximumFileBytes);
            downloads = Is(DownloadStatsFile) ? selected : ReadOptionalFile(Path.Combine(folder, DownloadStatsFile), MaximumFileBytes);
            log = Is(DeployRLog.FileName) ? selected : ReadOptionalFile(Path.Combine(folder, DeployRLog.FileName), MaximumLogBytes);
            files = new DirectoryInfo(folder).EnumerateFiles().Select(item => new DeploymentLogFile(item.Name, item.Name, item.Length))
                .OrderBy(item => item.Name, StringComparer.OrdinalIgnoreCase).ToList();
            source = folder;
        }
        return Parse(steps, downloads, log, files, source);
    }

    public static DeploymentLogAnalysis Parse(string? stepResultsJson, string? downloadStatsJson) => Parse(stepResultsJson, downloadStatsJson, null);

    public static DeploymentLogAnalysis Parse(string? stepResultsJson, string? downloadStatsJson, string? deployRLog,
        IReadOnlyList<DeploymentLogFile>? files = null, string? source = null)
    {
        if (stepResultsJson is null && downloadStatsJson is null && deployRLog is null)
            throw new InvalidDataException($"Neither {DeployRLog.FileName}, {StepResultsFile}, nor {DownloadStatsFile} was found. Select the log ZIP from a DeployR deployment.");
        var results = stepResultsJson is null ? null : Deserialize<DeploymentStepResults>(stepResultsJson, StepResultsFile);
        var stats = downloadStatsJson is null ? null : Deserialize<DeploymentDownloadStats>(downloadStatsJson, DownloadStatsFile);
        var log = deployRLog is null ? null : DeployRLog.Parse(deployRLog);
        if (results?.RunId is { } run && stats?.RunId is { } other && !run.Equals(other, StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException($"{StepResultsFile} and {DownloadStatsFile} are from different deployments.");

        var downloads = (stats?.Contents ?? []).Where(item => item is not null)
            .OrderBy(item => item.StartTime ?? DateTimeOffset.MaxValue).ToList();
        if (downloads.Any(item => !double.IsFinite(item.SpeedMbps) || item.SpeedMbps < 0 ||
            !double.IsFinite(item.ElapsedSeconds) || item.ElapsedSeconds < 0 || item.ElapsedSeconds > TimeSpan.MaxValue.TotalSeconds / 2 ||
            item.TotalBytes < 0 || item.SourceBytes < 0 || item.CacheBytes < 0 || item.PeerBytes < 0 || item.Retries < 0) ||
            downloads.Sum(item => (decimal)item.TotalBytes + item.SourceBytes + item.CacheBytes + item.PeerBytes) > long.MaxValue ||
            downloads.Sum(item => item.ElapsedSeconds) > TimeSpan.MaxValue.TotalSeconds / 2)
            throw new InvalidDataException($"{DownloadStatsFile} contains invalid download metrics.");
        // DeployR.log has every step with its log lines; the step results file is only used without it.
        var logSteps = log?.Steps.Any(step => step.Ran) == true ? FromLog(log) : null;
        if (logSteps is not null)
        {
            foreach (var item in downloads) CorrectClock(item, log!);
            downloads = downloads.OrderBy(item => item.StartTime ?? DateTimeOffset.MaxValue).ToList();
        }
        var intervals = Merge(downloads.Where(item => item.StartTime < item.EndTime)
            .Select(item => new DeploymentInterval(item.StartTime!.Value, item.EndTime!.Value)));
        var steps = BuildSteps(logSteps ?? results?.Steps, stats is null ? null : intervals);
        var bounds = steps.Where(item => item.Ran).Select(item => new DeploymentInterval(item.Start, item.End)).ToList();
        if (bounds.Count == 0) bounds = intervals;
        if (bounds.Count == 0 && log is not null) bounds = [new(log.FirstEntry, log.LastEntry)];
        if (bounds.Count == 0) throw new InvalidDataException("The deployment logs contain no completed steps or downloads to analyze.");
        var start = bounds.Min(item => item.Start);
        var end = bounds.Max(item => item.End);
        var timeline = BuildTimeline(steps, log);
        var zone = DeviceZone(log?.Variable("TIMEZONE"));

        var analysis = new DeploymentLogAnalysis
        {
            ComputerName = results?.ComputerName ?? stats?.ComputerName ?? log?.Variable("COMPUTERNAME") ?? "Unknown computer",
            TaskSequenceName = results?.TaskSequenceName ?? stats?.TaskSequenceName ?? log?.TaskSequenceName ?? log?.Variable("DEPLOYRTASKSEQUENCENAME") ?? "Unknown task sequence",
            Status = logSteps is not null ? log!.Outcome : results?.Status ?? log?.Outcome ?? "Unknown",
            Start = start,
            End = end,
            HasSteps = steps.Count > 0,
            HasDownloads = stats is not null,
            Steps = steps,
            Timeline = timeline,
            Downloads = downloads,
            DownloadSeconds = stats is null
                ? Merge(timeline.Where(item => item.DownloadSeconds > 0)
                    .Select(item => new DeploymentInterval(item.Start, item.Start.AddSeconds(item.DownloadSeconds)))).Sum(item => item.Seconds)
                : intervals.Sum(item => OverlapSeconds(item, start, end)),
            Log = log,
            Files = files ?? [],
            Source = source,
            DisplayZone = zone ?? TimeZoneInfo.Local,
            IsDeviceZone = zone is not null
        };
        analysis.Findings = analysis.FindIssues().OrderBy(item => item.Severity).ThenByDescending(item => item.ImpactSeconds).ToList();
        return analysis;
    }

    /// <summary>Moves a download with the log when the device's clock was set back after it.</summary>
    private static void CorrectClock(DeploymentDownload item, DeployRLog log)
    {
        if (item.StartTime is not { } start || item.EndTime is not { } end) return;
        var corrections = log.ClockCorrections(start, end);
        if (corrections.Count == 0) return;
        // When the time occurred twice, the step that needed the content tells which one is meant.
        var correction = corrections.Count == 1 ? corrections[0] : corrections.Where(value => log.Steps.Any(step =>
            step.Name.Equals(item.StepName, StringComparison.OrdinalIgnoreCase) && (step.Start ?? step.Initialized) <= end + value && step.End >= start + value))
            .Append(corrections[0]).First();
        item.StartTime = start + correction;
        item.EndTime = end + correction;
    }

    private static TimeZoneInfo? DeviceZone(string? id)
    {
        if (string.IsNullOrWhiteSpace(id)) return null;
        try { return TimeZoneInfo.FindSystemTimeZoneById(id.Trim()); }
        catch (Exception exception) when (exception is TimeZoneNotFoundException or InvalidTimeZoneException) { return null; }
    }

    private static List<DeploymentStep> FromLog(DeployRLog log) => log.Steps.Select(step =>
    {
        var start = step.Start ?? step.Initialized;
        var end = step.End is { } stop && stop >= start ? stop : start;
        return new DeploymentStep
        {
            StepName = step.Name,
            State = step.State,
            TaskSequencePhase = step.Phase,
            StartTime = start,
            EndTime = end,
            ReturnCode = step.ReturnCode,
            ErrorMessage = step.ErrorMessage,
            // Preparing a step is mostly downloading its content.
            ContentDownloadSeconds = step.IsGroup ? 0 : step.PreparationSeconds,
            IsGroup = step.IsGroup,
            RestartRequested = step.RestartRequested,
            Log = step
        };
    }).ToList();

    private static List<DeploymentActivity> BuildSteps(List<DeploymentStep>? source, List<DeploymentInterval>? downloads)
    {
        var steps = (source ?? []).Where(step => step is not null && step.StartTime <= step.EndTime).ToList();
        var built = steps.Select((step, index) =>
        {
            var start = step.StartTime!.Value;
            var end = step.EndTime!.Value;
            // The file lists a group before its children without marking it. Steps run one at a time, so only
            // a group is still running when the next entry starts.
            var isGroup = step.IsGroup ?? (index + 1 < steps.Count && steps[index + 1].StartTime < end && steps[index + 1].EndTime <= end);
            var inside = (downloads ?? [])
                .Select(item => new DeploymentInterval(item.Start > start ? item.Start : start, item.End < end ? item.End : end))
                .Where(item => item.Start < item.End).ToList();
            // The step's own download counters miss downloads its script requests, so measured downloads win.
            if (downloads is null && (!double.IsFinite(step.ContentDownloadSeconds) || step.ContentDownloadSeconds < 0))
                throw new InvalidDataException($"{StepResultsFile} contains an invalid step download duration.");
            var seconds = downloads is null ? Math.Min(step.ContentDownloadSeconds, (end - start).TotalSeconds) : inside.Sum(item => item.Seconds);
            return new DeploymentActivity(string.IsNullOrWhiteSpace(step.StepName) ? "Unnamed step" : step.StepName, start, end, step, isGroup, inside, seconds,
                step.Log?.Depth ?? 0);
        }).ToList();
        if (built.Any(item => item.Step!.Log is not null)) return built;
        // Without the log, a step's depth is the number of groups that contain it.
        return built.Select((item, index) => item with
        {
            Depth = built.Take(index).Count(group => group.IsGroup && group.Start <= item.Start && group.End >= item.End)
        }).ToList();
    }

    private static List<DeploymentActivity> BuildTimeline(List<DeploymentActivity> steps, DeployRLog? log)
    {
        var timeline = new List<DeploymentActivity>();
        DeploymentActivity? previous = null;
        foreach (var step in steps.Where(item => !item.IsGroup && (item.Step!.Log is null || item.Ran)).OrderBy(item => item.Start))
        {
            // Sub-second gaps are DeployR moving to the next step.
            if (previous is not null && (step.Start - previous.End).TotalSeconds >= 1)
            {
                var gapStart = previous.End;
                var restart = IsRestart(previous) || log?.RestartGaps.Any(gap => gap.Start >= gapStart && gap.End <= step.Start) == true;
                timeline.Add(new DeploymentActivity(restart ? $"Restart after {previous.Name}" : $"Between {previous.Name} and {step.Name}",
                    previous.End, step.Start, null, false, [], 0));
            }
            timeline.Add(step);
            if (previous is null || step.End >= previous.End) previous = step;
        }
        return timeline;
    }

    private IEnumerable<DeploymentActivity> FailedSteps
    {
        get
        {
            var failed = Steps.Where(item => HasState(item, "Failed") || !string.IsNullOrWhiteSpace(item.Step!.ErrorMessage)).ToList();
            // A group fails because of a step inside it; report the step.
            return failed.Where(item => !item.IsGroup || !failed.Any(other => !other.IsGroup && other.Start >= item.Start && other.End <= item.End));
        }
    }

    private IEnumerable<DeploymentFinding> FindIssues()
    {
        var succeeded = Status.Equals("Success", StringComparison.OrdinalIgnoreCase);
        var stepLogs = Steps.Any(item => item.Step!.Log is not null);
        if (Status.Equals("Incomplete", StringComparison.OrdinalIgnoreCase))
            yield return new(DeploymentFindingSeverity.Warning, "The log ends before the task sequence finished",
                $"{DeployRLog.FileName} has no completion message, so the logs were collected while the task sequence was still running or after it stopped unexpectedly.",
                "Check whether the device is still deploying, then collect the logs again when it finishes.", double.MaxValue);
        else if (HasSteps && !succeeded && Status != "Unknown")
            yield return new(DeploymentFindingSeverity.Problem, $"The deployment finished with status {Status}",
                Log?.FailureMessage is { Length: > 0 } failure ? $"DeployR stopped the task sequence: {failure}" : "The task sequence did not report success.",
                stepLogs ? "Start with the failed step below, and expand it under Task sequence steps to read its log lines."
                    : "Start with the failed steps below, then review DeployR.log in the same ZIP.", double.MaxValue);
        foreach (var step in FailedSteps)
            yield return new(DeploymentFindingSeverity.Problem, $"{step.Name} failed",
                $"Return code {step.Step!.ReturnCode?.ToString(CultureInfo.InvariantCulture) ?? "not recorded"}." +
                (string.IsNullOrWhiteSpace(step.Step.ErrorMessage) ? " No error message was recorded." : $" {step.Step.ErrorMessage}") +
                (succeeded ? " The deployment still reports Success, so this is easy to miss." : ""),
                (stepLogs ? "Expand the step under Task sequence steps to read its log lines." : $"Search DeployR.log for \"{step.Name}\".") +
                " If later steps depend on it, do not let the step continue on error.", step.Seconds);

        if (Log?.Variable("DEPLOYRCLIENTVERSION") is { } client && Log.Variable("DEPLOYRSERVERVERSION") is { } server &&
            !client.Equals(server, StringComparison.OrdinalIgnoreCase))
            yield return new(DeploymentFindingSeverity.Warning, "The boot media does not match the DeployR server version",
                $"The DeployR client in the boot media is {client} and the server is {server}.",
                "Regenerate the boot media after updating the DeployR server, then update the media on 2PXE, USB drives, and other boot sources.");

        foreach (var step in Steps.Where(item => item.Step!.Log is { Interrupted: true } && !item.IsGroup))
            yield return new(DeploymentFindingSeverity.Info, $"The device restarted during {step.Name}",
                "DeployR did not ask for this restart, so something the step ran restarted the device. DeployR ran the step again after the restart.",
                "This is expected for firmware updates. Otherwise, check the step's log lines just before the restart, and suppress the restart in the command so the step can finish.",
                step.Seconds);

        foreach (var step in Steps.Where(item => item.Step!.Log is { } log && !item.IsGroup && !HasState(item, "Failed") &&
            log.Lines.Any(line => line.Level == DeployRLogLevel.Error)))
        {
            var error = step.Step!.Log!.Lines.First(line => line.Level == DeployRLogLevel.Error);
            yield return new(DeploymentFindingSeverity.Warning, $"{step.Name} logged an error but did not fail",
                FirstLine(error.Message), "Expand the step under Task sequence steps to check whether the error matters for this device.", step.Seconds);
        }

        foreach (var step in Timeline.Where(item => item.Step is not null && item.Seconds >= 120 && item.Seconds >= TotalSeconds * 0.15))
        {
            var download = Percent(step.DownloadSeconds, step.Seconds);
            var updates = step.Name.Contains("update", StringComparison.OrdinalIgnoreCase);
            yield return new(DeploymentFindingSeverity.Warning,
                $"{step.Name} took {Percent(step.Seconds, TotalSeconds):0}% of the deployment",
                $"{Duration(step.Seconds)} of {Duration(TotalSeconds)}. " +
                (!HasDownloads ? "" : step.DownloadSeconds >= 1 ? $"Tracked downloads were {Duration(step.DownloadSeconds)} ({download:0}%) of the step."
                    : "DeployR tracked no downloads during the step.") +
                (updates ? " Any restarts during the step are included." : ""),
                updates ? "If this step installs Windows updates, deploy an OS image that already includes the current cumulative update, or install updates after the device is handed over."
                : download >= 50 ? "Most of this is download time. Improve peer or local cache availability for this content, or reduce its size."
                : "Most of this is work on the device. Review what the step does, and the device's disk and CPU speed.", step.Seconds);
        }

        var large = Downloads.Where(item => item.TotalBytes >= SignificantBytes && item.ElapsedSeconds >= SignificantDownloadSeconds && item.SpeedMbps > 0).ToList();
        var fastest = large.MaxBy(item => item.SpeedMbps);
        double Excess(DeploymentDownload item) => Math.Max(0, item.ElapsedSeconds - item.TotalBytes * 8d / 1_000_000 / fastest!.SpeedMbps);

        // Bandwidth limits make time follow size. Equal times for very different sizes point to a timeout.
        var stalled = large.Select(first => large.Where(item => item.ElapsedSeconds >= first.ElapsedSeconds && item.ElapsedSeconds <= first.ElapsedSeconds * 1.1).ToList())
            .Where(group => group.Count >= 3 && group.Max(item => item.TotalBytes) / 2 >= group.Min(item => item.TotalBytes))
            .MaxBy(group => group.Count) ?? [];
        if (stalled.Count > 0)
            yield return new(DeploymentFindingSeverity.Warning,
                $"{stalled.Count} downloads each took about {Duration(stalled.Average(item => item.ElapsedSeconds))}, whatever their size",
                $"{Names(stalled)} range from {Size(stalled.Min(item => item.TotalBytes))} to {Size(stalled.Max(item => item.TotalBytes))}. " +
                "That pattern suggests a fixed wait, such as waiting for peers, rather than limited bandwidth. " +
                $"At the speed of {fastest!.Name} ({fastest.SpeedMbps:0} Mbps) they would save about {Duration(stalled.Sum(Excess))} in total.",
                "In DeployR.log, look for \"Timeout waiting for peers\" and \"Peer pipeline\" lines during these downloads. Check peer discovery between devices, and precache this content on a nearby device.",
                stalled.Sum(Excess));

        var slow = large.Except(stalled).Where(item => item.SpeedMbps < fastest!.SpeedMbps / 2).ToList();
        foreach (var item in slow)
            yield return new(DeploymentFindingSeverity.Warning, $"{item.Name} downloaded slowly",
                $"{Size(item.TotalBytes)} in {Duration(item.ElapsedSeconds)} at {item.SpeedMbps:0.#} Mbps, compared with {fastest!.SpeedMbps:0} Mbps for {fastest.Name}. " +
                $"At that speed it would save about {Duration(Excess(item))}.",
                "Check whether the peers held all of this content and whether other devices were deploying at the same time.", Excess(item));

        foreach (var item in Downloads.Where(item => item.Retries > 0))
            yield return new(DeploymentFindingSeverity.Warning, $"{item.Name} needed {item.Retries} download {(item.Retries == 1 ? "retry" : "retries")}",
                $"Downloaded during {item.StepName ?? "an unnamed step"}.", "Check the network connection and the DeployR server's event logs for that time.", item.ElapsedSeconds);

        foreach (var gap in Timeline.Where(item => item.Step is null && item.Seconds >= 60))
            yield return new(gap.Seconds >= 300 ? DeploymentFindingSeverity.Warning : DeploymentFindingSeverity.Info,
                $"{Duration(gap.Seconds)} with no step running", $"{gap.Name}. DeployR records no step for this time.",
                gap.Name.StartsWith("Restart after ", StringComparison.Ordinal)
                    ? "This is firmware startup and Windows setup. If it is long, check firmware settings, drivers, and setupact.log."
                    : "Check DeployR.log for what happened between these steps.", gap.Seconds);

        var serverHeavy = Downloads.Where(item => item.TotalBytes >= SignificantBytes && item.SavedPercent < 25).ToList();
        if (serverHeavy.Count > 0)
            yield return new(SavedPercent < 50 ? DeploymentFindingSeverity.Warning : DeploymentFindingSeverity.Info,
                $"{serverHeavy.Count} {(serverHeavy.Count == 1 ? "download" : "downloads")} came mostly from the server",
                $"{Names(serverHeavy)}: {Size(serverHeavy.Sum(item => item.SourceBytes))} from the DeployR server. Across the deployment, {SavedPercent:0}% came from peers or cache.",
                "This is normal for the first device at a site. If it repeats, make sure devices that hold this content stay online and allow peer-to-peer traffic.",
                serverHeavy.Sum(item => item.ElapsedSeconds));

        foreach (var step in Steps.Where(item => HasState(item, "Success") && item.Step!.ReturnCode is { } code && code != 0 && !RestartCodes.Contains(code)))
            yield return new(DeploymentFindingSeverity.Info, $"{step.Name} succeeded with return code {step.Step!.ReturnCode}",
                "The step treats this code as a success.", "Confirm that the code is expected.", step.Seconds);

        var skipped = Steps.Where(item => HasState(item, "Skipped")).ToList();
        if (skipped.Count > 0)
            yield return new(DeploymentFindingSeverity.Info, $"{skipped.Count} {(skipped.Count == 1 ? "step was" : "steps were")} skipped",
                string.Join(", ", skipped.Take(MaximumNamesListed).Select(item => item.Name)) +
                (skipped.Count > MaximumNamesListed ? $", and {skipped.Count - MaximumNamesListed} more." : "."),
                "Steps are normally skipped by their conditions. Check that none of these should have run.");
    }

    private static string FirstLine(string text) => text.Split('\n', 2)[0].Trim();
    private static bool HasState(DeploymentActivity item, string state) => string.Equals(item.Step?.State, state, StringComparison.OrdinalIgnoreCase);
    private static bool IsRestart(DeploymentActivity item) => item.Step is { } step && (step.RestartRequested || step.ReturnCode is { } code && RestartCodes.Contains(code));
    private static string Names(IEnumerable<DeploymentDownload> items) => string.Join(", ", items.Select(item => item.Name));

    private static double OverlapSeconds(DeploymentInterval interval, DateTimeOffset start, DateTimeOffset end) =>
        Math.Max(0, ((interval.End < end ? interval.End : end) - (interval.Start > start ? interval.Start : start)).TotalSeconds);

    private static List<DeploymentInterval> Merge(IEnumerable<DeploymentInterval> source)
    {
        var merged = new List<DeploymentInterval>();
        foreach (var item in source.OrderBy(item => item.Start))
            if (merged.Count > 0 && item.Start <= merged[^1].End)
                merged[^1] = merged[^1] with { End = item.End > merged[^1].End ? item.End : merged[^1].End };
            else merged.Add(item);
        return merged;
    }

    private static T Deserialize<T>(string json, string name) where T : class
    {
        try
        {
            return JsonSerializer.Deserialize<T>(json, CompanionJson.Options) ?? throw new InvalidDataException($"{name} is empty.");
        }
        catch (JsonException exception)
        {
            throw new InvalidDataException($"{name} is not valid DeployR JSON: {exception.Message}", exception);
        }
    }

    private static string? ReadEntry(ZipArchive zip, string name)
    {
        var entries = zip.Entries.Where(item => item.Name.Equals(name, StringComparison.OrdinalIgnoreCase)).Take(2).ToArray();
        if (entries.Length == 0) return null;
        if (entries.Length > 1)
            throw new InvalidDataException($"The ZIP contains multiple copies of {name}. Open the JSON for the deployment you want to analyze.");
        using var stream = entries[0].Open();
        return ReadLimited(stream, name, MaximumFileBytes);
    }

    // A log folder copied into the ZIP can hold older logs too; the one nearest the root is this deployment's.
    private static string? ReadLogEntry(ZipArchive zip)
    {
        var entry = zip.Entries.Where(item => item.Name.Equals(DeployRLog.FileName, StringComparison.OrdinalIgnoreCase))
            .OrderBy(item => item.FullName.Count(character => character is '/' or '\\')).FirstOrDefault();
        if (entry is null) return null;
        using var stream = entry.Open();
        return ReadLimited(stream, DeployRLog.FileName, MaximumLogBytes);
    }

    private static string? ReadOptionalFile(string path, long maximum)
    {
        try { return ReadFile(path, maximum); }
        catch (FileNotFoundException) { return null; }
    }

    private static string ReadFile(string path, long maximum)
    {
        using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        return ReadLimited(stream, Path.GetFileName(path), maximum);
    }

    // Counts the bytes actually read, because a ZIP can understate an entry's size.
    private static string ReadLimited(Stream stream, string name, long maximum)
    {
        using var content = new MemoryStream();
        var buffer = new byte[81920];
        int read;
        while ((read = stream.Read(buffer)) > 0)
        {
            if (content.Length + read > maximum) throw new InvalidDataException($"{name} is too large to be a DeployR log.");
            content.Write(buffer, 0, read);
        }
        content.Position = 0;
        using var reader = new StreamReader(content, Encoding.UTF8);
        return reader.ReadToEnd();
    }

    /// <summary>Returns a path a viewer can open: the file itself in a folder, or a copy extracted from the ZIP to a temporary folder.</summary>
    public string LocalCopy(DeploymentLogFile file)
    {
        if (Source is null) throw new InvalidOperationException("The deployment's files are not available.");
        if (!Path.GetExtension(Source).Equals(".zip", StringComparison.OrdinalIgnoreCase))
            return Path.Combine(Source, Path.GetFileName(file.RelativePath));
        // Entry names come from the ZIP, so they are flattened into safe file names inside a folder this app owns.
        static string Safe(string name) => string.Concat(name.Select(character =>
            Path.GetInvalidFileNameChars().Contains(character) || character is '/' or '\\' ? '_' : character)).TrimStart('.');
        var folder = Path.Combine(Path.GetTempPath(), "DeployRCompanion", "DeploymentLogs", Safe(Path.GetFileNameWithoutExtension(Source)));
        Directory.CreateDirectory(folder);
        var target = Path.Combine(folder, Safe(file.RelativePath) is { Length: > 0 } name ? name : "file");
        using var zip = ZipFile.OpenRead(Source);
        var entry = zip.GetEntry(file.RelativePath) ?? throw new FileNotFoundException($"{file.Name} is no longer in {Source}.");
        entry.ExtractToFile(target, overwrite: true);
        return target;
    }

    public static double Percent(double part, double whole) => whole > 0 ? part / whole * 100 : 0;

    public static string Duration(double seconds)
    {
        var time = TimeSpan.FromSeconds(Math.Round(seconds));
        return time.TotalHours >= 1 ? $"{(int)time.TotalHours}h {time.Minutes}m"
            : time.TotalMinutes >= 1 ? time.Seconds == 0 ? $"{time.Minutes}m" : $"{time.Minutes}m {time.Seconds}s"
            : $"{time.Seconds}s";
    }

    public static string Size(long bytes) => bytes switch
    {
        >= 1_000_000_000 => (bytes / 1e9).ToString("0.00", CultureInfo.InvariantCulture) + " GB",
        >= 1_000_000 => (bytes / 1e6).ToString("0", CultureInfo.InvariantCulture) + " MB",
        _ => (bytes / 1e3).ToString("0", CultureInfo.InvariantCulture) + " KB"
    };
}
