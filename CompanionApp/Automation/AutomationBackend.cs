using System.Text.Json.Nodes;
using System.Security.Principal;

namespace DeployRCompanion;

public sealed class AutomationBackend : IAutomationBackend
{
    private readonly WorkerSession worker;
    private readonly DeployRRegistryConnection connection;
    private readonly Action<string> log;
    private readonly bool requireSystem;
    private readonly string sourceRepo;
    private readonly bool createNewVersion;
    private readonly string versionStatus;
    private bool reset = true;

    public AutomationBackend(AutomationJob job, string runDirectory, Action<string> log, bool requireSystem = true)
    {
        connection = AutomationEnvironment.RequireServer();
        if (!string.Equals(connection.Server.TrimEnd('/'), job.Server.TrimEnd('/'), StringComparison.OrdinalIgnoreCase))
            throw new InvalidOperationException("The local registry server URL changed. Edit and re-verify this job.");
        AutomationEnvironment.RequireTrustedPath(AutomationEnvironment.ModulePath);
        foreach (var file in Directory.GetFiles(AutomationEnvironment.ModulePath, "*", SearchOption.AllDirectories))
            AutomationEnvironment.RequireTrustedPath(file);
        this.log = text => log(text.Replace(connection.Passcode, "[redacted]", StringComparison.Ordinal));
        this.requireSystem = requireSystem;
        sourceRepo = job.SourceRepo;
        createNewVersion = job.VersionMode == "Append";
        versionStatus = job.VersionStatus;
        worker = new WorkerSession(Path.Combine(Path.GetDirectoryName(job.RunnerPath)!, "Worker", "CompanionWorker.ps1"), runDirectory,
            containProcessTree: true);
    }

    public async Task VerifyEnvironmentAsync(CancellationToken token)
    {
        if (requireSystem && !WindowsIdentity.GetCurrent().IsSystem)
            throw new UnauthorizedAccessException("The automation runner must execute as Local SYSTEM through Task Scheduler.");
        await RunAsync("Connect", new { server = connection.Server, modulePath = AutomationEnvironment.ModulePath }, token);
    }

    public async Task<string> ResolveAsync(string name, CancellationToken token)
    {
        var result = await RunAsync("ApplicationCheck",
            new { server = connection.Server, modulePath = AutomationEnvironment.ModulePath, name }, token);
        var id = result["id"]?.GetValue<string>() ?? "";
        if (!Guid.TryParse(id, out var guid))
            throw new InvalidDataException($"Create '{name}' in DeployR manually before scheduling its updates.");
        return guid.ToString();
    }

    public async Task<AutomationInventory> CheckAsync(AutomationApplication app, CancellationToken token)
    {
        var result = await RunAsync("ApplicationCheck", new
        {
            server = connection.Server, modulePath = AutomationEnvironment.ModulePath, name = app.Name,
            existingId = app.ContentId, scheduled = true, architecture = app.Architecture, language = app.Language
        }, token);
        return new AutomationInventory(result["uploadedBuild"]?.GetValue<string>()
            ?? throw new InvalidDataException($"No completed build was found for {app.Name}."));
    }

    public Task<ApplicationRelease> GetReleaseAsync(AutomationApplication app, CancellationToken token) =>
        ApplicationPackage.GetReleaseAsync(ApplicationPackage.Catalog.Single(item => item.Id == app.AppId),
            new ApplicationSettings { Architecture = app.Architecture, Language = app.Language }, token);

    public Task<PreparedApplication> PrepareAsync(AutomationApplication app, ApplicationRelease release, string root, CancellationToken token) =>
        ApplicationPackage.PrepareAsync(ApplicationPackage.Catalog.Single(item => item.Id == app.AppId), release,
            ContentStorage.Resolve(sourceRepo, true, "Applications", Path.Combine(root, "Applications"), log), new InlineProgress(log), token,
            AutomationEnvironment.PowerShellPath);

    public async Task<AutomationUpload> UploadAsync(AutomationApplication app, ApplicationRelease release, PreparedApplication package, CancellationToken token)
    {
        var result = await RunAsync("ApplicationUpload", new
        {
            server = connection.Server, modulePath = AutomationEnvironment.ModulePath, name = app.Name, existingId = app.ContentId,
            scheduled = true, architecture = app.Architecture, language = app.Language, createNewVersion, versionStatus,
            contentFolder = package.Folder, installerFile = package.InstallerFile,
            installationCommand = package.InstallationCommand, applicationVersion = release.Version
        }, token);
        var skipped = result["skipped"]?.GetValue<bool>() == true;
        var status = result["status"]?.GetValue<string>();
        if (!skipped && status != versionStatus)
            throw new InvalidDataException("The upload did not confirm the requested content version status.");
        return new AutomationUpload(skipped, result["version"]?.GetValue<int>(), status ?? versionStatus);
    }

    private async Task<JsonObject> RunAsync(string action, object request, CancellationToken token)
    {
        var previous = "";
        var outcome = await worker.RunAsync(action, request, connection.Passcode, reset, new InlineProgress(text =>
        {
            if (text == previous) return;
            var added = NewProgressLines(previous, text);
            if (added.Length > 0) log(added);
            previous = text;
        }), token);
        reset = false;
        if (!outcome.Completion.Success)
            throw new InvalidOperationException((outcome.Completion.ErrorMessage
                ?? throw new InvalidDataException("The worker failed without error details.")).Replace(connection.Passcode, "[redacted]", StringComparison.Ordinal));
        return outcome.Result!;
    }

    /// <summary>
    /// Returns the lines in <paramref name="current"/> that were not in <paramref name="previous"/>. Worker progress is
    /// the activity log followed by worker output, and both grow, so a prefix comparison would re-log everything.
    /// </summary>
    internal static string NewProgressLines(string previous, string current)
    {
        static IEnumerable<string> Lines(string text) =>
            text.Split(['\r', '\n'], StringSplitOptions.RemoveEmptyEntries).Where(line => !string.IsNullOrWhiteSpace(line));
        var seen = new Dictionary<string, int>(StringComparer.Ordinal);
        foreach (var line in Lines(previous)) seen[line] = seen.GetValueOrDefault(line) + 1;
        var added = new List<string>();
        foreach (var line in Lines(current))
        {
            if (seen.TryGetValue(line, out var count) && count > 0) seen[line] = count - 1;
            else added.Add(line);
        }
        return string.Join(Environment.NewLine, added);
    }

    public void Dispose() => worker.Dispose();
}
