using System.Text.Json;

namespace DeployRCompanion;

public sealed class AutomationStore(string root)
{
    public string Root { get; } = Path.GetFullPath(root);
    public string JobsDirectory => Path.Combine(Root, "Jobs");
    public string RunsDirectory => Path.Combine(Root, "Runs");
    public string JobPath(string id) => Path.Combine(JobsDirectory, ValidateId(id) + ".json");
    public string RunDirectory(AutomationRun run) => Path.Combine(RunsDirectory, ValidateId(run.JobId), ValidateId(run.Id));

    public static string ValidateId(string id) => Guid.TryParseExact(id, "N", out _) ? id
        : throw new InvalidDataException("An automation ID must be a GUID without separators.");

    public List<AutomationJob> LoadJobs(List<string>? warnings = null)
    {
        if (!Directory.Exists(JobsDirectory)) return [];
        var jobs = new List<AutomationJob>();
        foreach (var path in Directory.GetFiles(JobsDirectory, "*.json"))
        {
            // One unreadable job must not hide the others or disable management.
            try { jobs.Add(LoadJob(Path.GetFileNameWithoutExtension(path))); }
            catch (Exception exception) when (IsUnreadable(exception))
            {
                warnings?.Add($"Skipped unreadable job file {path}: {exception.Message}");
            }
        }
        return jobs.OrderBy(job => job.Name, StringComparer.CurrentCultureIgnoreCase).ToList();
    }

    private static bool IsUnreadable(Exception exception) =>
        exception is IOException or UnauthorizedAccessException or InvalidDataException or JsonException or
            NotSupportedException or ArgumentException;

    public AutomationJob LoadJob(string id)
    {
        var job = Read<AutomationJob>(JobPath(id));
        job.Validate();
        if (job.Id != id) throw new InvalidDataException("The job ID does not match its file.");
        return job;
    }

    public void SaveJob(AutomationJob job)
    {
        ValidateJobName(job);
        InvalidateVerification(job);
    }

    internal void InvalidateVerification(AutomationJob job)
    {
        job.Validate();
        job.Revision = Guid.NewGuid().ToString("N");
        Write(JobPath(job.Id), job);
    }

    /// <summary>Writes a previously saved job back unchanged, keeping its revision and verification.</summary>
    public void RestoreJob(AutomationJob job)
    {
        job.Validate();
        Write(JobPath(job.Id), job);
    }

    public void ValidateJobName(AutomationJob job)
    {
        job.ValidateTaskName();
        if (LoadJobs().Any(existing => existing.Id != job.Id &&
            string.Equals(existing.Name, job.Name, StringComparison.OrdinalIgnoreCase)))
            throw new InvalidDataException($"Another job is already named '{job.Name}'. Choose a unique job name.");
    }

    public void SaveRun(AutomationRun run) => Write(Path.Combine(RunDirectory(run), "report.json"), run);

    public List<AutomationRun> LoadRuns(string? jobId = null, List<string>? warnings = null)
    {
        var directory = jobId is null ? RunsDirectory : Path.Combine(RunsDirectory, ValidateId(jobId));
        if (!Directory.Exists(directory)) return [];
        var jobs = jobId is null ? Directory.GetDirectories(directory) : [directory];
        var runs = new List<AutomationRun>();
        foreach (var jobDirectory in jobs)
        {
            if (!Guid.TryParseExact(Path.GetFileName(jobDirectory), "N", out _))
            {
                warnings?.Add($"Skipped unrecognized run folder: {jobDirectory}");
                continue;
            }
            var expectedJob = Path.GetFileName(jobDirectory);
            string[] runDirectories;
            try { runDirectories = Directory.GetDirectories(jobDirectory); }
            catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
            {
                warnings?.Add($"Skipped unreadable run folder {jobDirectory}: {exception.Message}");
                continue;
            }
            foreach (var runDirectory in runDirectories)
            {
                var path = Path.Combine(runDirectory, "report.json");
                if (!Guid.TryParseExact(Path.GetFileName(runDirectory), "N", out _))
                {
                    warnings?.Add($"Skipped unrecognized run folder: {runDirectory}");
                    continue;
                }
                if (!File.Exists(path)) continue;
                AutomationRun run;
                try { run = Read<AutomationRun>(path); }
                catch (IOException exception) when ((exception is FileNotFoundException or DirectoryNotFoundException) &&
                    !Directory.Exists(runDirectory)) { continue; }
                catch (Exception exception) when (IsUnreadable(exception))
                {
                    warnings?.Add($"Skipped unreadable automation report {path}: {exception.Message}");
                    continue;
                }
                // A mismatched report could otherwise redirect retention to another job's run folder.
                if (run.Id != Path.GetFileName(runDirectory) || run.JobId != expectedJob)
                {
                    warnings?.Add($"Skipped automation report whose ID does not match its directory: {path}");
                    continue;
                }
                if (run.Applications is null || run.Applications.Any(app => app is null) || run.Kind is null || run.Outcome is null)
                {
                    warnings?.Add($"Skipped incomplete automation report: {path}");
                    continue;
                }
                run.JobName ??= "";
                run.ConfigurationHash ??= "";
                run.Identity ??= "";
                run.Error ??= "";
                runs.Add(run);
            }
        }
        return runs.OrderByDescending(run => run.Started).ToList();
    }

    public bool IsVerified(AutomationJob job) => LoadRuns(job.Id).FirstOrDefault(run =>
        run.Kind == "Verification" && job.MatchesFingerprint(run.ConfigurationHash)) is
        { Outcome: "Succeeded", Finished: not null, Identity: "S-1-5-18" };

    public void Prune(AutomationJob job, DateTimeOffset now)
    {
        var runs = LoadRuns(job.Id);
        var verification = runs.FirstOrDefault(run => run.Kind == "Verification" && job.MatchesFingerprint(run.ConfigurationHash));
        var failures = new List<string>();
        foreach (var run in runs.Where(run => run.Id != verification?.Id && run.Finished is not null &&
                     run.Finished < now.AddDays(-job.RetentionDays)))
        {
            var path = RunDirectory(run);
            try
            {
                EnsureNoLinks(path, recursive: true);
                // Delete report.json last so a run with a locked file stays listed and is pruned again later.
                foreach (var item in new DirectoryInfo(path).EnumerateFileSystemInfos())
                {
                    if (string.Equals(item.Name, "report.json", StringComparison.OrdinalIgnoreCase)) continue;
                    if (item is DirectoryInfo directory) directory.Delete(recursive: true);
                    else item.Delete();
                }
                File.Delete(Path.Combine(path, "report.json"));
                Directory.Delete(path);
            }
            catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
            {
                failures.Add($"{path}: {exception.Message}");
            }
        }
        if (failures.Count > 0) throw new IOException(string.Join(Environment.NewLine, failures));
    }

    /// <summary>
    /// Marks this job's unfinished runs (other than <paramref name="currentRunId"/>) that started more than
    /// <paramref name="limit"/> ago as Interrupted. Task Scheduler stops every run at its execution limit, so
    /// such a run can no longer be active; younger runs may still be waiting for the execution lock.
    /// </summary>
    public int MarkInterrupted(AutomationJob job, string currentRunId, DateTimeOffset now, TimeSpan limit)
    {
        var marked = 0;
        foreach (var run in LoadRuns(job.Id).Where(run => run.Finished is null && run.Id != currentRunId && run.Started < now - limit))
        {
            run.Outcome = "Interrupted";
            run.Finished = run.Started + limit;
            run.Error = (run.Error.Length == 0 ? "" : run.Error + Environment.NewLine) +
                $"No completion was recorded (stopped, timed out, rebooted, or lost power). It ended no later than {run.Finished.Value.ToLocalTime():g}.";
            SaveRun(run);
            marked++;
        }
        return marked;
    }

    internal static void EnsureNoLinks(string path, bool recursive = false)
    {
        var current = new DirectoryInfo(path);
        for (FileSystemInfo? item = current; item is not null; item = (item as DirectoryInfo)?.Parent)
            if (item.Attributes != (FileAttributes)(-1) && (item.Attributes & FileAttributes.ReparsePoint) != 0)
                throw new IOException($"Automation paths cannot contain links or junctions: {item.FullName}");
        if (recursive && current.Exists)
            foreach (var child in current.EnumerateFileSystemInfos())
            {
                if ((child.Attributes & FileAttributes.ReparsePoint) != 0)
                    throw new IOException($"Automation paths cannot contain links or junctions: {child.FullName}");
                if (child is DirectoryInfo directory) EnsureNoLinks(directory.FullName, recursive: true);
            }
    }

    private static T Read<T>(string path)
    {
        using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        return JsonSerializer.Deserialize<T>(stream, CompanionJson.Options)
            ?? throw new InvalidDataException($"Empty automation file: {path}");
    }

    private static void Write<T>(string path, T value)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        var temporary = path + $".{Guid.NewGuid():N}.tmp";
        try
        {
            // Flush to disk before the rename so power loss cannot leave an empty report or job file.
            using (var stream = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write, FileShare.None, 4096, FileOptions.WriteThrough))
            {
                JsonSerializer.Serialize(stream, value, CompanionJson.Options);
                stream.Flush(flushToDisk: true);
            }
            // Readers (the UI polls reports) briefly hold the target open, which makes the replace fail.
            for (var attempt = 1; ; attempt++)
            {
                try
                {
                    File.Move(temporary, path, overwrite: true);
                    break;
                }
                catch (Exception exception) when (attempt < ReplaceAttempts &&
                    (exception is UnauthorizedAccessException || (exception.HResult & 0xFFFF) is 32 or 33))
                {
                    Thread.Sleep(ReplaceDelay);
                }
            }
        }
        finally { if (File.Exists(temporary)) File.Delete(temporary); }
    }

    private const int ReplaceAttempts = 20;
    private static readonly TimeSpan ReplaceDelay = TimeSpan.FromMilliseconds(50);
}
