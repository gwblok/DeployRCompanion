using System.Runtime.CompilerServices;

namespace DeployRCompanion;

public sealed record AutomationInventory(string Version);
public sealed record AutomationUpload(bool Skipped, int? ContentVersion, string ContentStatus = "In Development");

public interface IAutomationBackend : IDisposable
{
    Task VerifyEnvironmentAsync(CancellationToken token);
    Task<AutomationInventory> CheckAsync(AutomationApplication app, CancellationToken token);
    Task<ApplicationRelease> GetReleaseAsync(AutomationApplication app, CancellationToken token);
    Task<PreparedApplication> PrepareAsync(AutomationApplication app, ApplicationRelease release, string root, CancellationToken token);
    Task<AutomationUpload> UploadAsync(AutomationApplication app, ApplicationRelease release, PreparedApplication package, CancellationToken token);
}

public sealed class InlineProgress(Action<string> report) : IProgress<string>
{
    public void Report(string value) => report(value);
}

public sealed class AutomationEngine(AutomationStore store)
{
    /// <summary>Task Scheduler stops every Companion run at this execution limit.</summary>
    public static readonly TimeSpan ExecutionLimit = TimeSpan.FromHours(2);

    /// <summary>How long a scheduled update waits for another job's execution lock before reporting Busy.</summary>
    public TimeSpan LockWait { get; init; } = TimeSpan.FromMinutes(30);
    public TimeSpan LockPollInterval { get; init; } = TimeSpan.FromSeconds(15);

    public async Task<int> RunAsync(AutomationJob job, bool verify, string identity,
        Func<string, Action<string>, IAutomationBackend> createBackend, CancellationToken token)
    {
        var saved = new StrongBox<bool>(true);
        var code = await ExecuteAsync(job, verify, identity, createBackend, saved, token);
        // The work finished, but its report still says "Running"; a later run marks it Interrupted.
        return code == 0 && !saved.Value ? 1 : code;
    }

    private async Task<int> ExecuteAsync(AutomationJob job, bool verify, string identity,
        Func<string, Action<string>, IAutomationBackend> createBackend, StrongBox<bool> saved, CancellationToken token)
    {
        job.Validate();
        var run = new AutomationRun
        {
            JobId = job.Id, JobName = job.Name, ConfigurationHash = job.Fingerprint,
            Kind = verify ? "Verification" : "Update", Identity = identity
        };
        store.SaveRun(run);
        var directory = store.RunDirectory(run);
        void Log(string message) => File.AppendAllText(Path.Combine(directory, "activity.log"), $"{DateTimeOffset.Now:O} {message}{Environment.NewLine}");
        FileStream? lease = null;
        try
        {
            // Scheduled updates wait for a concurrently started job; verification stays short so it fits the UI's time limit.
            var wait = verify ? TimeSpan.Zero : LockWait;
            var deadline = DateTimeOffset.UtcNow + wait;
            var waiting = false;
            while (lease is null)
            {
                try { lease = AutomationEnvironment.OpenLockFile(Path.Combine(store.Root, "execution.lock")); }
                catch (IOException exception) when ((exception.HResult & 0xFFFF) is 32 or 33)
                {
                    var remaining = deadline - DateTimeOffset.UtcNow;
                    if (remaining <= TimeSpan.Zero)
                    {
                        run.Outcome = "Busy";
                        run.Error = waiting
                            ? $"Another DeployR Companion job was still running after waiting {wait.TotalMinutes:0.#} minutes. This run made no server changes."
                            : "Another DeployR Companion job is running. This run made no server changes.";
                        Log(run.Error);
                        return 3;
                    }
                    if (!waiting)
                    {
                        Log($"Another DeployR Companion job is running. Waiting up to {wait.TotalMinutes:0.#} minutes for it to finish.");
                        waiting = true;
                    }
                    await Task.Delay(remaining < LockPollInterval ? remaining : LockPollInterval, token);
                }
            }
            if (waiting) Log("The other job finished. Starting this run.");
            if (!verify && !store.IsVerified(job))
                throw new InvalidOperationException("Verify SYSTEM access for this saved job before running updates.");
            using var backend = createBackend(directory, Log);
            await backend.VerifyEnvironmentAsync(token);
            Log(verify ? "Read-only SYSTEM check; upload write permission is verified only during an actual update."
                : $"Starting existing-item updates. {job.VersionHandling}");
            foreach (var app in job.Applications)
            {
                token.ThrowIfCancellationRequested();
                var result = new AutomationApplicationResult { Name = app.Summary, ContentId = app.ContentId, Outcome = "Checking" };
                run.Applications.Add(result);
                store.SaveRun(run);
                try
                {
                    var inventory = await backend.CheckAsync(app, token);
                    result.PreviousVersion = inventory.Version;
                    var previous = ApplicationPackage.ParseVersion(inventory.Version);
                    var release = await backend.GetReleaseAsync(app, token);
                    result.AvailableVersion = release.Version;
                    if (verify) result.Outcome = "Verified";
                    else if (ApplicationPackage.ParseVersion(release.Version) <= previous) result.Outcome = "Up to date";
                    else
                    {
                        result.Outcome = "Downloading";
                        store.SaveRun(run);
                        var package = await backend.PrepareAsync(app, release, directory, token);
                        result.Outcome = "Uploading";
                        store.SaveRun(run);
                        var uploaded = await backend.UploadAsync(app, release, package, token);
                        if (!uploaded.Skipped && uploaded.ContentVersion is not > 0)
                            throw new InvalidDataException("The upload did not return a valid DeployR content version.");
                        result.Outcome = uploaded.Skipped ? "Up to date" : "Updated";
                        result.ContentVersion = uploaded.ContentVersion;
                        result.ContentStatus = uploaded.ContentStatus;
                    }
                    Log(result.Summary);
                }
                catch (OperationCanceledException) when (token.IsCancellationRequested)
                {
                    result.Outcome = "Cancelled";
                    store.SaveRun(run);
                    throw;
                }
                catch (Exception exception)
                {
                    // An HttpClient timeout is also an OperationCanceledException; it fails this app, not the whole run.
                    result.Outcome = "Failed";
                    result.Error = exception.Message;
                    Log(result.Summary);
                }
                store.SaveRun(run);
            }
            var failed = run.Applications.Count(app => app.Outcome == "Failed");
            run.Outcome = failed == 0 ? "Succeeded" : failed == run.Applications.Count ? "Failed" : "Partial failure";
            return failed == 0 ? 0 : 1;
        }
        catch (Exception exception)
        {
            var cancelled = exception is OperationCanceledException && token.IsCancellationRequested;
            run.Outcome = cancelled ? "Cancelled" : "Failed";
            run.Error = exception.Message;
            Log($"{run.Outcome}: {run.Error}");
            return cancelled ? 2 : 1;
        }
        finally
        {
            try
            {
                run.Finished = DateTimeOffset.UtcNow;
                // A failed final save must not escape: the run would stay "Running" and the lease handling below would be skipped.
                saved.Value = TrySave();
                if (lease is not null)
                {
                    try
                    {
                        var interrupted = store.MarkInterrupted(job, run.Id, DateTimeOffset.UtcNow, ExecutionLimit);
                        if (interrupted > 0) TryLog($"Marked {interrupted} earlier run(s) without a completion record as Interrupted.");
                        store.Prune(job, DateTimeOffset.UtcNow);
                    }
                    catch (Exception exception)
                    {
                        run.Error += $"{Environment.NewLine}Retention cleanup failed: {exception.Message}";
                        TrySave();
                        TryLog(run.Error);
                    }
                }
            }
            finally { lease?.Dispose(); }
        }

        bool TrySave()
        {
            try
            {
                store.SaveRun(run);
                return true;
            }
            catch (Exception exception)
            {
                TryLog($"Could not save the run report: {exception.Message}");
                return false;
            }
        }

        void TryLog(string message)
        {
            try { Log(message); }
            catch (Exception exception) when (exception is IOException or UnauthorizedAccessException) { }
        }
    }
}
