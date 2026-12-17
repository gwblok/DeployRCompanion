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
    public async Task<int> RunAsync(AutomationJob job, bool verify, string identity,
        Func<string, Action<string>, IAutomationBackend> createBackend, CancellationToken token)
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
            try { lease = new FileStream(Path.Combine(store.Root, "execution.lock"), FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None); }
            catch (IOException exception) when ((exception.HResult & 0xFFFF) is 32 or 33)
            {
                run.Outcome = "Busy";
                run.Error = "Another DeployR Companion job is running. This run made no server changes.";
                Log(run.Error);
                return 3;
            }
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
                store.SaveRun(run);
                if (lease is not null)
                {
                    try { store.Prune(job, DateTimeOffset.UtcNow); }
                    catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
                    {
                        run.Error += $"{Environment.NewLine}Retention cleanup failed: {exception.Message}";
                        store.SaveRun(run);
                        Log(run.Error);
                    }
                }
            }
            finally { lease?.Dispose(); }
        }
    }
}
