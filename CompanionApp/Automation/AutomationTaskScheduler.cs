using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Globalization;

namespace DeployRCompanion;

public sealed record AutomationTaskStatus(string Id, string State, bool Enabled, DateTime? LastRun, DateTime? NextRun, int LastResult)
{
    public bool Running => State is "Running" or "Queued";
    public string Summary => $"{State} | Last: {LastRun?.ToString("g") ?? "Never"} | Next: {NextRun?.ToString("g") ?? "None"} | Result: 0x{unchecked((uint)LastResult):X8}";
}

public sealed class AutomationTaskScheduler
{
    public const string FolderPath = @"\DeployR Companion";
    private const string LegacyFolderPath = @"\DeployRMarket";
    private const string TaskSecurity = "D:P(A;;GA;;;SY)(A;;GA;;;BA)";

    private static dynamic? OpenFolder(bool create = false, string path = FolderPath)
    {
        var type = Type.GetTypeFromProgID("Schedule.Service") ?? throw new InvalidOperationException("Windows Task Scheduler is not available.");
        dynamic service = Activator.CreateInstance(type)!;
        service.Connect();
        try { return service.GetFolder(path); }
        catch (Exception exception) when (exception is FileNotFoundException or DirectoryNotFoundException ||
            exception is COMException && (exception.HResult is unchecked((int)0x80070002) or unchecked((int)0x80070003)))
        {
            if (!create) return null;
            return service.GetFolder(@"\").CreateFolder(path.TrimStart('\\'), TaskSecurity);
        }
    }

    private static dynamic? FindTask(string name, string path)
    {
        dynamic? folder = OpenFolder(path: path);
        if (folder is null) return null;
        try { return folder.GetTask(name); }
        catch (Exception exception) when (exception is FileNotFoundException or DirectoryNotFoundException ||
            exception is COMException && (exception.HResult is unchecked((int)0x80070002) or unchecked((int)0x80070003)))
        {
            return null;
        }
    }

    internal static string GetTaskId(string name, string arguments)
    {
        var parts = arguments.Split(' ', StringSplitOptions.RemoveEmptyEntries);
        return parts.Length == 2 && parts[0] is "--run" or "--verify" && Guid.TryParseExact(parts[1], "N", out _)
            ? (parts[0] == "--verify" ? $"Verify-{parts[1]}" : parts[1]) : name;
    }

    private static string ReadTaskId(dynamic task)
    {
        dynamic actions = task.Definition.Actions;
        var arguments = (int)actions.Count == 1 && (int)actions.Item(1).Type == 0
            ? (string)actions.Item(1).Arguments : "";
        return GetTaskId((string)task.Name, arguments);
    }

    private static dynamic? FindJobTask(string id)
    {
        dynamic? found = null;
        foreach (var path in new[] { FolderPath, LegacyFolderPath })
        {
            dynamic? folder = OpenFolder(path: path);
            if (folder is null) continue;
            foreach (dynamic task in folder.GetTasks(1))
            {
                string taskId = ReadTaskId(task);
                if (!string.Equals(taskId, id, StringComparison.OrdinalIgnoreCase)) continue;
                if (found is not null)
                    throw new InvalidOperationException("Multiple tasks refer to this Companion job. Disable and remove the duplicate in Windows Task Scheduler, then refresh.");
                found = task;
            }
        }
        return found;
    }

    public List<AutomationTaskStatus> List()
    {
        var result = new List<AutomationTaskStatus>();
        foreach (var path in new[] { FolderPath, LegacyFolderPath })
        {
            dynamic? folder = OpenFolder(path: path);
            if (folder is null) continue;
            foreach (dynamic task in folder.GetTasks(1))
            {
                var state = (int)task.State;
                string id = ReadTaskId(task);
                DateTime last = task.LastRunTime;
                DateTime next = task.NextRunTime;
                result.Add(new AutomationTaskStatus(id,
                    state switch { 1 => "Disabled", 2 => "Queued", 3 => "Ready", 4 => "Running", _ => "Unknown" },
                    (bool)task.Enabled, last.Year < 2000 ? null : last, next.Year < 2000 ? null : next, (int)task.LastTaskResult));
            }
        }
        if (result.GroupBy(task => task.Id, StringComparer.OrdinalIgnoreCase).Any(group => group.Count() > 1))
            throw new InvalidOperationException("Multiple tasks refer to the same Companion job. Disable and remove duplicates in Windows Task Scheduler, then refresh.");
        return result;
    }

    /// <param name="owner">The job definition the existing task was created from; defaults to the saved job file.</param>
    public void Register(AutomationJob job, bool verification = false, AutomationJob? owner = null)
    {
        job.Validate();
        var store = new AutomationStore(AutomationEnvironment.DataRoot);
        if (!verification) store.ValidateJobName(job);
        AutomationEnvironment.RequireTrustedPath(job.RunnerPath);
        dynamic folder = OpenFolder(create: true)!;
        var name = verification ? $"Verify-{job.Id}" : job.Name;
        var id = verification ? $"Verify-{job.Id}" : job.Id;
        dynamic? previous = FindJobTask(id);
        dynamic? target = FindTask(name, FolderPath);
        if (target is not null && (previous is null ||
            !string.Equals((string)target.Path, (string)previous.Path, StringComparison.OrdinalIgnoreCase)))
            throw new InvalidOperationException($"A task named '{name}' already exists in {FolderPath}. Choose a different job name; the existing task was not changed.");
        if (previous is null)
            folder.RegisterTaskDefinition(name, CreateDefinition(job, verification), 2, "SYSTEM", null, 5, TaskSecurity);
        else
        {
            RequireOwnedTask(previous, owner ?? store.LoadJob(job.Id), verification);
            if ((int)previous.State is 2 or 4)
                throw new InvalidOperationException("Stop the running task before changing it.");
            if (target is not null)
                folder.RegisterTaskDefinition(name, CreateDefinition(job, verification), 4, "SYSTEM", null, 5, TaskSecurity);
            else
            {
                var previousPath = Path.GetDirectoryName((string)previous.Path)!;
                dynamic previousFolder = OpenFolder(path: previousPath)!;
                ReplaceTask(folder, previousFolder, (string)previous.Name, name, CreateDefinition(job, verification));
                if (previousPath == LegacyFolderPath && (int)previousFolder.GetTasks(1).Count == 0)
                    OpenFolder(path: @"\")!.DeleteFolder(LegacyFolderPath.TrimStart('\\'), 0);
            }
        }
    }

    internal static void ReplaceTask(dynamic folder, dynamic sourceFolder, string previousName, string name, object definition)
    {
        dynamic previous = sourceFolder.GetTask(previousName);
        if ((int)previous.State is 2 or 4)
            throw new InvalidOperationException("Stop the running task before renaming or moving it.");
        previous.Enabled = false;
        folder.RegisterTaskDefinition(name, definition, 2, "SYSTEM", null, 5, TaskSecurity);
        try { sourceFolder.DeleteTask(previousName, 0); }
        catch (Exception exception)
        {
            // Two tasks running the same job would make List() fail; remove the new task so the disabled original remains.
            try { folder.DeleteTask(name, 0); }
            catch (Exception rollback)
            {
                throw new InvalidOperationException($"Could not remove the original task ({exception.Message}) or the replacement task '{name}' ({rollback.Message}). Delete the duplicate in Windows Task Scheduler, then refresh.", exception);
            }
            throw;
        }
    }

    internal static string PreviewXml(AutomationJob job, bool verification = false) => (string)CreateDefinition(job, verification).XmlText;

    private static dynamic CreateDefinition(AutomationJob job, bool verification)
    {
        job.Validate();
        var type = Type.GetTypeFromProgID("Schedule.Service")!;
        dynamic service = Activator.CreateInstance(type)!;
        service.Connect();
        dynamic definition = service.NewTask(0);
        definition.RegistrationInfo.Description = $"DeployR Companion: {job.Name}. Existing applications only; upload status: {job.VersionStatus}.";
        definition.RegistrationInfo.Author = "DeployR Companion";
        definition.Principal.UserId = "SYSTEM";
        definition.Principal.LogonType = 5;
        definition.Principal.RunLevel = 1;
        definition.Settings.Enabled = verification;
        definition.Settings.StartWhenAvailable = true;
        definition.Settings.DisallowStartIfOnBatteries = false;
        definition.Settings.StopIfGoingOnBatteries = false;
        definition.Settings.MultipleInstances = 2;
        definition.Settings.ExecutionTimeLimit = "PT2H";
        if (!verification)
        {
            definition.Settings.RestartInterval = "PT15M";
            definition.Settings.RestartCount = 2;
        }
        if (!verification)
        {
            dynamic trigger = definition.Triggers.Create(job.Frequency == "Daily" ? 2 : 3);
            var start = DateTime.Today.AddHours(job.Hour).AddMinutes(job.Minute);
            if (start <= DateTime.Now) start = start.AddDays(1);
            trigger.StartBoundary = start.ToString("yyyy-MM-dd'T'HH:mm:ss", CultureInfo.InvariantCulture);
            if (job.Frequency == "Daily") trigger.DaysInterval = 1;
            else { trigger.WeeksInterval = 1; trigger.DaysOfWeek = (short)(1 << job.DayOfWeek); }
            trigger.Enabled = true;
        }
        dynamic action = definition.Actions.Create(0);
        action.Path = job.RunnerPath;
        action.Arguments = $"{(verification ? "--verify" : "--run")} {job.Id}";
        action.WorkingDirectory = Path.GetDirectoryName(job.RunnerPath);
        return definition;
    }

    private dynamic GetOwnedTask(AutomationJob job, bool verification = false)
    {
        var name = verification ? $"Verify-{job.Id}" : job.Id;
        dynamic task = FindJobTask(name)
            ?? throw new InvalidOperationException($"The DeployR Companion task '{name}' does not exist. Save the job again to recreate it.");
        RequireOwnedTask(task, job, verification);
        return task;
    }

    private static void RequireOwnedTask(dynamic task, AutomationJob job, bool verification)
    {
        dynamic definition = task.Definition;
        if ((int)definition.Actions.Count != 1 || (int)definition.Actions.Item(1).Type != 0 ||
            !string.Equals((string)definition.Actions.Item(1).Path, job.RunnerPath, StringComparison.OrdinalIgnoreCase) ||
            (string)definition.Actions.Item(1).Arguments != $"{(verification ? "--verify" : "--run")} {job.Id}" ||
            ((string)definition.Principal.UserId is not ("SYSTEM" or "S-1-5-18") &&
                !string.Equals((string)definition.Principal.UserId, @"NT AUTHORITY\SYSTEM", StringComparison.OrdinalIgnoreCase)))
            throw new InvalidOperationException("This task was changed outside Companion. Save and verify the job again before managing it.");
    }

    public void SetEnabled(AutomationJob job, bool enabled)
    {
        if (enabled && !new AutomationStore(AutomationEnvironment.DataRoot).IsVerified(job))
            throw new InvalidOperationException("Verify SYSTEM access for this saved job before enabling it.");
        GetOwnedTask(job).Enabled = enabled;
    }

    public void Run(AutomationJob job, bool verification = false)
    {
        dynamic task = GetOwnedTask(job, verification);
        if (!(bool)task.Enabled) throw new InvalidOperationException("Enable the task before running it.");
        task.Run(null);
    }

    public void Stop(AutomationJob job) => GetOwnedTask(job).Stop(0);

    public void Delete(AutomationJob job, bool verification = false)
    {
        dynamic task = GetOwnedTask(job, verification);
        if ((int)task.State is 2 or 4) throw new InvalidOperationException("Stop the running task before deleting it.");
        OpenFolder(path: Path.GetDirectoryName((string)task.Path)!)!.DeleteTask((string)task.Name, 0);
    }

    public async Task<AutomationRun> VerifyAsync(AutomationJob job, AutomationStore store, CancellationToken token)
    {
        dynamic savedTask = GetOwnedTask(job);
        if ((int)savedTask.State is 2 or 4) throw new InvalidOperationException("Wait for this job to finish before verifying it.");
        savedTask.Enabled = false;
        var start = DateTimeOffset.UtcNow;
        var limit = TimeSpan.FromMinutes(8);
        AutomationRun? FindReport(bool finished) => store.LoadRuns(job.Id).FirstOrDefault(run => run.Kind == "Verification" &&
            run.Started >= start && run.ConfigurationHash == job.Fingerprint && (!finished || run.Finished is not null));
        Register(job, verification: true);
        var succeeded = false;
        try
        {
            Run(job, verification: true);
            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(token);
            timeout.CancelAfter(limit);
            while (true)
            {
                if (token.IsCancellationRequested) throw new OperationCanceledException("SYSTEM verification was cancelled and stopped.", token);
                if (timeout.IsCancellationRequested)
                    throw new TimeoutException($"SYSTEM verification did not finish within {limit.TotalMinutes:0} minutes and was stopped.");
                // Read the task state before the report so a runner that exits in between is still matched to its report.
                var status = List().Single(task => task.Id == $"Verify-{job.Id}");
                var report = FindReport(finished: true);
                if (!status.Running && report is not null)
                {
                    succeeded = true;
                    return report;
                }
                if (!status.Running && status.LastRun is not null && status.LastRun.Value.ToUniversalTime() >= start.UtcDateTime.AddSeconds(-1) &&
                    status.LastResult != 0)
                    throw new InvalidOperationException($"SYSTEM verification exited with 0x{unchecked((uint)status.LastResult):X8}. Review ProgramData logs and Task Scheduler history.");
                try { await Task.Delay(500, timeout.Token); }
                catch (OperationCanceledException) when (timeout.IsCancellationRequested) { }
            }
        }
        catch (Exception exception)
        {
            // Stop the runner first so its report can be completed without racing it; never hide the original error.
            var stopped = false;
            try { stopped = await StopVerificationAsync(job); }
            catch (Exception) { }
            try
            {
                var report = FindReport(finished: false);
                if (report is null)
                {
                    var failure = new AutomationRun
                    {
                        JobId = job.Id, JobName = job.Name, Kind = "Verification", ConfigurationHash = job.Fingerprint,
                        Started = start, Finished = DateTimeOffset.UtcNow, Outcome = "Failed",
                        Error = $"No SYSTEM report was produced: {exception.Message}"
                    };
                    store.SaveRun(failure);
                    File.WriteAllText(Path.Combine(store.RunDirectory(failure), "activity.log"), failure.Error);
                }
                else if (report.Finished is null && stopped)
                {
                    report.Outcome = "Interrupted";
                    report.Finished = DateTimeOffset.UtcNow;
                    report.Error = (report.Error.Length == 0 ? "" : report.Error + Environment.NewLine) + exception.Message;
                    store.SaveRun(report);
                }
            }
            catch (Exception) { /* Recording the failure is best effort; the original error is rethrown. */ }
            throw;
        }
        finally
        {
            try
            {
                if (!await StopVerificationAsync(job)) throw new InvalidOperationException("The SYSTEM verification task did not stop.");
                Delete(job, verification: true);
            }
            catch (Exception) when (!succeeded) { }
        }
    }

    private async Task<bool> StopVerificationAsync(AutomationJob job)
    {
        dynamic task = GetOwnedTask(job, verification: true);
        if ((int)task.State is 2 or 4) task.Stop(0);
        for (var i = 0; i < 50 && (int)task.State is 2 or 4; i++) await Task.Delay(100, CancellationToken.None);
        return (int)task.State is not (2 or 4);
    }

    public string InstallRunner(string source)
    {
        if (List().Any(task => task.Running)) throw new InvalidOperationException("Wait for running DeployR Companion tasks to finish before installing or saving a job.");
        if (!File.Exists(Path.Combine(source, AutomationEnvironment.RunnerFileName)))
            throw new FileNotFoundException("The portable Runner folder is missing. Extract the complete release.");
        AutomationStore.EnsureNoLinks(source, recursive: true);
        // Extracting an update over an older build leaves its DeployRMarket.Runner files behind; they are not part of this runner.
        var legacyPrefix = Path.GetFileNameWithoutExtension(AutomationEnvironment.LegacyRunnerFileName) + ".";
        var files = Directory.GetFiles(source, "*", SearchOption.AllDirectories)
            .Where(file => !Path.GetFileName(file).StartsWith(legacyPrefix, StringComparison.OrdinalIgnoreCase))
            .Order(StringComparer.OrdinalIgnoreCase).ToArray();
        using var fingerprint = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        foreach (var file in files)
        {
            fingerprint.AppendData(Encoding.UTF8.GetBytes(Path.GetRelativePath(source, file)));
            using var stream = File.OpenRead(file);
            fingerprint.AppendData(SHA256.HashData(stream));
        }
        var destination = Path.Combine(AutomationEnvironment.InstallRoot, Convert.ToHexString(fingerprint.GetHashAndReset())[..24]);
        AutomationEnvironment.SecureDirectory(AutomationEnvironment.InstallRoot);
        if (!Directory.Exists(destination))
        {
            var temporary = Path.Combine(AutomationEnvironment.InstallRoot, $".install-{Guid.NewGuid():N}");
            Directory.CreateDirectory(temporary);
            try
            {
                foreach (var file in files)
                {
                    var target = Path.Combine(temporary, Path.GetRelativePath(source, file));
                    Directory.CreateDirectory(Path.GetDirectoryName(target)!);
                    File.Copy(file, target);
                }
                Directory.Move(temporary, destination);
            }
            finally { if (Directory.Exists(temporary)) Directory.Delete(temporary, recursive: true); }
        }
        foreach (var file in files)
        {
            var installed = Path.Combine(destination, Path.GetRelativePath(source, file));
            using var original = File.OpenRead(file);
            using var copy = File.OpenRead(installed);
            if (!SHA256.HashData(original).SequenceEqual(SHA256.HashData(copy)))
                throw new IOException("The installed automation runner does not match the portable release.");
        }
        var executable = Path.Combine(destination, AutomationEnvironment.RunnerFileName);
        AutomationEnvironment.RequireTrustedPath(executable);
        return executable;
    }
}
