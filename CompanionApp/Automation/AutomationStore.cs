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

    public List<AutomationJob> LoadJobs() => !Directory.Exists(JobsDirectory) ? [] :
        Directory.GetFiles(JobsDirectory, "*.json").Select(path => LoadJob(Path.GetFileNameWithoutExtension(path)))
            .OrderBy(job => job.Name, StringComparer.CurrentCultureIgnoreCase).ToList();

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

    public void ValidateJobName(AutomationJob job)
    {
        job.ValidateTaskName();
        if (LoadJobs().Any(existing => existing.Id != job.Id &&
            string.Equals(existing.Name, job.Name, StringComparison.OrdinalIgnoreCase)))
            throw new InvalidDataException($"Another job is already named '{job.Name}'. Choose a unique job name.");
    }

    public void SaveRun(AutomationRun run) => Write(Path.Combine(RunDirectory(run), "report.json"), run);

    public List<AutomationRun> LoadRuns(string? jobId = null)
    {
        var directory = jobId is null ? RunsDirectory : Path.Combine(RunsDirectory, ValidateId(jobId));
        if (!Directory.Exists(directory)) return [];
        var jobs = jobId is null ? Directory.GetDirectories(directory) : [directory];
        var runs = new List<AutomationRun>();
        foreach (var jobDirectory in jobs)
        {
            var expectedJob = ValidateId(Path.GetFileName(jobDirectory));
            foreach (var runDirectory in Directory.GetDirectories(jobDirectory))
            {
                var expectedRun = ValidateId(Path.GetFileName(runDirectory));
                var path = Path.Combine(runDirectory, "report.json");
                if (!File.Exists(path)) continue;
                AutomationRun run;
                try { run = Read<AutomationRun>(path); }
                catch (IOException exception) when ((exception is FileNotFoundException or DirectoryNotFoundException) &&
                    !Directory.Exists(runDirectory)) { continue; }
                if (run.Id != expectedRun || run.JobId != expectedJob)
                    throw new InvalidDataException($"The automation report ID does not match its directory: {path}");
                runs.Add(run);
            }
        }
        return runs.OrderByDescending(run => run.Started).ToList();
    }

    public bool IsVerified(AutomationJob job) => LoadRuns(job.Id).FirstOrDefault(run =>
        run.Kind == "Verification" && run.ConfigurationHash == job.Fingerprint) is
        { Outcome: "Succeeded", Finished: not null, Identity: "S-1-5-18" };

    public void Prune(AutomationJob job, DateTimeOffset now)
    {
        var runs = LoadRuns(job.Id);
        var verification = runs.FirstOrDefault(run => run.Kind == "Verification" && run.ConfigurationHash == job.Fingerprint);
        foreach (var run in runs.Where(run => run.Id != verification?.Id && run.Finished is not null &&
                     run.Finished < now.AddDays(-job.RetentionDays)))
        {
            var path = RunDirectory(run);
            EnsureNoLinks(path, recursive: true);
            Directory.Delete(path, recursive: true);
        }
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
            File.WriteAllText(temporary, JsonSerializer.Serialize(value, CompanionJson.Options));
            File.Move(temporary, path, overwrite: true);
        }
        finally { if (File.Exists(temporary)) File.Delete(temporary); }
    }
}
