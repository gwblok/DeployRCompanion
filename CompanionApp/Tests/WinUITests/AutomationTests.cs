using System.Xml.Linq;
using System.Diagnostics;
using System.Security.AccessControl;
using System.Security.Principal;
using DeployRCompanion;

internal static class AutomationTests
{
    public static async Task RunAsync(string root)
    {
        static void Check(bool success, string message) { if (!success) throw new InvalidOperationException(message); }
        static void ValidateTaskXml(XDocument xml)
        {
            dynamic service = Activator.CreateInstance(Type.GetTypeFromProgID("Schedule.Service")!)!;
            service.Connect();
            // TASK_VALIDATE_ONLY checks Windows' schema without registering or running a task.
            service.GetFolder(@"\").RegisterTask($"DeployRCompanion-Validation-{Guid.NewGuid():N}",
                xml.ToString(), 1, "SYSTEM", null, 5, null);
        }
        if (AutomationEnvironment.IsAdministrator)
        {
            var shared = Path.Combine(root, "shared-data");
            AutomationEnvironment.SecureDirectory(shared, readableByUsers: true);
            var current = Path.Combine(shared, "DeployRCompanion", "Automation");
            AutomationEnvironment.SecureDirectory(current, readableByUsers: true);
            Directory.CreateDirectory(Path.Combine(current, "Jobs"));
            Directory.CreateDirectory(Path.Combine(current, "Runs"));
            var jobFile = Path.Combine(current, "Jobs", "fixture.json");
            var logFile = Path.Combine(current, "Runs", "activity.log");
            File.WriteAllText(jobFile, "saved job fixture");
            File.WriteAllText(logFile, "existing log fixture");
            var user = WindowsIdentity.GetCurrent().User!;
            foreach (var item in new FileSystemInfo[] { new DirectoryInfo(current),
                new FileInfo(Path.Combine(current, "Jobs", "fixture.json")), new FileInfo(Path.Combine(current, "Runs", "activity.log")) })
            {
                var acl = item is DirectoryInfo directory ? (FileSystemSecurity)directory.GetAccessControl() : ((FileInfo)item).GetAccessControl();
                var rules = acl.GetAccessRules(true, true, typeof(SecurityIdentifier)).Cast<FileSystemAccessRule>().ToArray();
                var read = rules.Single(rule => rule.IdentityReference.Value == "S-1-5-32-545");
                Check((read.FileSystemRights & FileSystemRights.ReadAndExecute) == FileSystemRights.ReadAndExecute &&
                    (read.FileSystemRights & (FileSystemRights.Write | FileSystemRights.Delete | FileSystemRights.DeleteSubdirectoriesAndFiles |
                        FileSystemRights.ChangePermissions | FileSystemRights.TakeOwnership)) == 0 &&
                    !rules.Any(rule => rule.IdentityReference == user),
                    $"Shared data did not grant Users read-only access or retained the accidental Full Control rule: {item.FullName}");
            }
            AutomationEnvironment.SecureDirectory(current, readableByUsers: true);
            var changed = new DirectoryInfo(current).GetAccessControl();
            changed.AddAccessRule(new FileSystemAccessRule(user, FileSystemRights.FullControl, AccessControlType.Allow));
            new DirectoryInfo(current).SetAccessControl(changed);
            var denied = false;
            try { AutomationEnvironment.SecureDirectory(current, readableByUsers: true); }
            catch (UnauthorizedAccessException) { denied = true; }
            Check(denied, "Public read access allowed untrusted write access to bypass the automation protection.");
            Console.WriteLine("PASS: fresh automation data grants inherited Users read-only access and rejects unsafe writes without preparation");
        }
        else Console.WriteLine("SKIP: shared-data filesystem ACL checks require an elevated test process.");
        var store = new AutomationStore(Path.Combine(root, "automation"));
        var legacyArchitectures = new AutomationJob
        {
            Name = "Legacy architectures", Server = "https://example.test:7281",
            RunnerPath = @"C:\Program Files\DeployRCompanionAutomation\fixture\DeployRCompanion.Runner.exe",
            Applications = [
                new AutomationApplication { AppId = "firefox", ContentId = Guid.NewGuid().ToString(), Architecture = "x86", Language = "en-US" },
                new AutomationApplication { AppId = "vscode", ContentId = Guid.NewGuid().ToString(), Architecture = "arm64" }
            ]
        };
        var legacyStore = new AutomationStore(Path.Combine(root, "legacy-automation"));
        legacyStore.SaveJob(legacyArchitectures);
        Check(legacyStore.LoadJob(legacyArchitectures.Id).Applications.Select(app => app.Architecture).SequenceEqual(["x86", "arm64"]),
            "An existing non-x64 job could not be saved and loaded.");
        var allApplications = new AutomationJob
        {
            Name = "All applications", Server = "https://example.test:7281",
            RunnerPath = legacyArchitectures.RunnerPath,
            Applications = ApplicationPackage.Catalog.Select(app => new AutomationApplication
            {
                AppId = app.Id, ContentId = Guid.NewGuid().ToString(), Language = app.Localized ? "en-US" : ""
            }).ToList()
        };
        allApplications.Validate();
        var job = new AutomationJob
        {
            Name = "Nightly apps", Server = "https://example.test:7281",
            RunnerPath = @"C:\Program Files\DeployRCompanionAutomation\fixture\DeployRCompanion.Runner.exe",
            Applications = new[] { "vlc", "jiffshot", "7zip" }.Select(id =>
                new AutomationApplication { AppId = id, ContentId = Guid.NewGuid().ToString() }).ToList()
        };
        // Jobs saved before the runner rename keep loading; any other executable is still refused.
        var currentRunner = job.RunnerPath;
        job.RunnerPath = Path.Combine(Path.GetDirectoryName(currentRunner)!, AutomationEnvironment.LegacyRunnerFileName);
        store.SaveJob(job);
        Check(store.LoadJob(job.Id).RunnerPath == job.RunnerPath, "A job saved with the previous runner name no longer loads.");
        job.RunnerPath = Path.Combine(Path.GetDirectoryName(currentRunner)!, "other.exe");
        var otherRunner = false;
        try { store.SaveJob(job); }
        catch (InvalidDataException) { otherRunner = true; }
        Check(otherRunner, "A job accepted an executable other than the automation runner.");
        job.RunnerPath = currentRunner;
        Console.WriteLine("PASS: jobs saved with the previous DeployRMarket runner name still load, and other executables are refused");
        store.SaveJob(job);
        var saved = File.ReadAllText(store.JobPath(job.Id));
        var legacyConfiguration = System.Text.Json.Nodes.JsonNode.Parse(saved)!.AsObject();
        legacyConfiguration.Remove("versionMode");
        legacyConfiguration.Remove("versionStatus");
        File.WriteAllText(store.JobPath(job.Id), legacyConfiguration.ToJsonString(CompanionJson.Options));
        Check(store.LoadJob(job.Id).VersionMode == "Append", "An older job did not retain append-only behavior.");
        Check(store.LoadJob(job.Id).VersionStatus == "In Development", "An older job did not retain In Development status.");
        var legacyFingerprint = Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(System.Text.Encoding.UTF8.GetBytes(
            System.Text.Json.JsonSerializer.Serialize(new
            {
                job.Id, job.Revision, job.Name, job.Server, job.SourceRepo, job.RunnerPath, job.Frequency,
                job.DayOfWeek, job.Hour, job.Minute, job.RetentionDays, job.Applications
            }, CompanionJson.Options))));
        Check(job.Fingerprint == legacyFingerprint, "Existing append-only SYSTEM verification fingerprints changed.");
        job.VersionMode = "Overwrite";
        Check(job.Fingerprint != legacyFingerprint, "Changing version handling did not change the verification fingerprint.");
        store.SaveJob(job);
        Check(store.LoadJob(job.Id).VersionMode == "Overwrite", "Overwrite mode did not survive saving and loading a job.");
        job.VersionMode = "invalid";
        var invalidMode = false;
        try { store.SaveJob(job); }
        catch (InvalidDataException) { invalidMode = true; }
        Check(invalidMode && store.LoadJob(job.Id).VersionMode == "Overwrite", "Invalid version handling was saved.");
        job.VersionMode = "Overwrite";
        var overwriteFingerprint = job.Fingerprint;
        job.VersionStatus = "Active";
        Check(job.Fingerprint != overwriteFingerprint, "Changing the uploaded status did not change its verification fingerprint.");
        store.SaveJob(job);
        Check(store.LoadJob(job.Id).VersionStatus == "Active", "Active status did not survive saving and loading.");
        job.VersionStatus = "Deprecated";
        var invalidStatus = false;
        try { store.SaveJob(job); }
        catch (InvalidDataException) { invalidStatus = true; }
        Check(invalidStatus && store.LoadJob(job.Id).VersionStatus == "Active", "An unsupported upload status was saved.");
        job.VersionStatus = "In Development";
        job.VersionMode = "Append";
        store.SaveJob(job);
        Check(store.LoadJob(job.Id).Applications.Count == 3 && !store.IsVerified(job), "New job was verified implicitly.");
        var engine = new AutomationEngine(store);
        var state = new FakeState();
        IAutomationBackend Backend(string directory, Action<string> log) => new FakeBackend(state, job.VersionStatus);
        Check(await engine.RunAsync(job, false, "S-1-5-18", Backend, CancellationToken.None) == 1 && state.Checks == 0,
            "An unverified job performed work.");
        Check(await engine.RunAsync(job, true, "S-1-5-18", Backend, CancellationToken.None) == 0 && store.IsVerified(job) &&
            state.Downloads == 0 && state.Uploads == 0, "SYSTEM verification wrote application content or failed to persist.");
        job.VersionMode = "Overwrite";
        Check(!store.IsVerified(job), "Changing to overwrite reused append-mode SYSTEM verification.");
        job.VersionMode = "Append";
        Check(store.IsVerified(job), "Restoring the unchanged append configuration lost its verification.");
        job.VersionStatus = "Active";
        Check(!store.IsVerified(job), "Changing to Active reused In Development SYSTEM verification.");
        job.VersionStatus = "In Development";
        Check(store.IsVerified(job), "Restoring the unchanged upload status lost its verification.");
        store.SaveJob(job);
        saved = File.ReadAllText(store.JobPath(job.Id));
        Check(!store.IsVerified(job), "Saving a job did not require a fresh SYSTEM check.");
        await engine.RunAsync(job, true, "S-1-5-18", Backend, CancellationToken.None);
        state.FailVlc = true;
        Check(await engine.RunAsync(job, false, "S-1-5-18", Backend, CancellationToken.None) == 1, "A partial failure returned success.");
        var report = store.LoadRuns(job.Id).First();
        Check(report.Outcome == "Partial failure" && report.Applications[0].Outcome == "Failed" &&
            report.Applications[1].Outcome == "Updated" && report.Applications[1].ContentVersion == 4 &&
            report.Applications[2].Outcome == "Up to date" && state.Downloads == 1 && state.Uploads == 1,
            "Failure isolation, version skipping, or upload reporting was incorrect.");
        Check(File.Exists(Path.Combine(store.RunDirectory(report), "activity.log")) &&
            File.ReadAllText(store.JobPath(job.Id)) == saved, "A run omitted its log or changed the saved job.");
        state.FailVlc = false;
        Check(await engine.RunAsync(job, false, "S-1-5-18", Backend, CancellationToken.None) == 0 &&
            state.Uploads == 1 && state.Downloads == 1, "Rerunning created a duplicate upload/download.");
        using (var lease = AutomationEnvironment.OpenLockFile(Path.Combine(store.Root, "execution.lock")))
            Check(await new AutomationEngine(store) { LockWait = TimeSpan.Zero }.RunAsync(job, false, "S-1-5-18", Backend, CancellationToken.None) == 3 &&
                store.LoadRuns(job.Id).First().Outcome == "Busy", "Overlapping jobs were allowed.");
        state.UnknownBuild = true;
        var downloads = state.Downloads;
        Check(await engine.RunAsync(job, false, "S-1-5-18", Backend, CancellationToken.None) == 1 && state.Downloads == downloads,
            "An unrecognized installed build triggered a download or update.");
        state.UnknownBuild = false;
        state.FailVlc = true;
        Check(await engine.RunAsync(job, true, "S-1-5-18", Backend, CancellationToken.None) == 1 && !store.IsVerified(job),
            "A failed verification left an earlier successful check usable.");
        state.FailVlc = false;
        Check(await engine.RunAsync(job, true, "S-1-5-21", Backend, CancellationToken.None) == 0 && !store.IsVerified(job),
            "A non-SYSTEM check enabled unattended updates.");
        await engine.RunAsync(job, true, "S-1-5-18", Backend, CancellationToken.None);
        job.Hour++;
        Check(!store.IsVerified(job), "Editing a job did not invalidate SYSTEM verification.");
        var checks = state.Checks;
        Check(await engine.RunAsync(job, false, "S-1-5-18", Backend, CancellationToken.None) == 1 && state.Checks == checks,
            "A changed job performed work without verification.");
        state.Updated = false;
        job.VersionStatus = "Active";
        store.SaveJob(job);
        await engine.RunAsync(job, true, "S-1-5-18", Backend, CancellationToken.None);
        Check(await engine.RunAsync(job, false, "S-1-5-18", Backend, CancellationToken.None) == 0,
            "An Active-status update failed.");
        var activeReport = store.LoadRuns(job.Id).First();
        job.VersionStatus = "In Development";
        Check(activeReport.Applications.Single(app => app.Outcome == "Updated") is { ContentStatus: "Active" } active &&
            active.Summary.Contains("(Active)") &&
            store.LoadRuns(job.Id).First().Applications.Single(app => app.Outcome == "Updated").ContentStatus == "Active",
            "Run history lost the confirmed upload status when the job status changed.");

        // An HTTP timeout surfaces as TaskCanceledException; it must fail one app, not cancel the run or skip the others.
        job.VersionStatus = "Active";
        await engine.RunAsync(job, true, "S-1-5-18", Backend, CancellationToken.None);
        state.TimeoutVlc = true;
        var timeoutCode = await engine.RunAsync(job, false, "S-1-5-18", Backend, CancellationToken.None);
        state.TimeoutVlc = false;
        var timeoutReport = store.LoadRuns(job.Id).First();
        Check(timeoutCode == 1 && timeoutReport.Outcome == "Partial failure" && timeoutReport.Applications.Count == 3 &&
            timeoutReport.Applications.Count(app => app.Outcome == "Failed") == 1 && timeoutReport.Applications.All(app => app.Outcome != "Cancelled"),
            "A request timeout was treated as a user cancellation.");
        job.VersionStatus = "In Development";

        var old = new AutomationRun { JobId = job.Id, Started = DateTimeOffset.UtcNow.AddDays(-40),
            Finished = DateTimeOffset.UtcNow.AddDays(-40), Outcome = "Succeeded" };
        var incomplete = new AutomationRun { JobId = job.Id, Started = DateTimeOffset.UtcNow.AddDays(-40) };
        store.SaveRun(old);
        store.SaveRun(incomplete);
        var nested = Path.Combine(store.RunDirectory(incomplete), "Applications", "payload", "report.json");
        Directory.CreateDirectory(Path.GetDirectoryName(nested)!);
        File.WriteAllText(nested, "This payload file is not an automation report.");
        var oldVerification = new AutomationRun { JobId = job.Id, Kind = "Verification", ConfigurationHash = job.Fingerprint,
            Identity = "S-1-5-18", Outcome = "Succeeded", Started = DateTimeOffset.UtcNow.AddDays(-40),
            Finished = DateTimeOffset.UtcNow.AddDays(-40) };
        store.SaveRun(oldVerification);
        store.Prune(job, DateTimeOffset.UtcNow);
        Check(!Directory.Exists(store.RunDirectory(old)) && Directory.Exists(store.RunDirectory(incomplete)) && store.IsVerified(job),
            "Retention removed an unfinished run or current SYSTEM verification, or kept expired completed payloads.");
        // The first scheduling build hashed jobs without SourceRepo or version settings; its SYSTEM checks still count.
        var firstBuildJob = new AutomationJob { Name = job.Name, Server = job.Server, RunnerPath = job.RunnerPath, Applications = job.Applications };
        var firstBuildHash = Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(System.Text.Encoding.UTF8.GetBytes(
            System.Text.Json.JsonSerializer.Serialize(new
            {
                firstBuildJob.Id, firstBuildJob.Revision, firstBuildJob.Name, firstBuildJob.Server, firstBuildJob.RunnerPath,
                firstBuildJob.Frequency, firstBuildJob.DayOfWeek, firstBuildJob.Hour, firstBuildJob.Minute,
                firstBuildJob.RetentionDays, firstBuildJob.Applications
            }, CompanionJson.Options))));
        Check(firstBuildHash != firstBuildJob.Fingerprint, "The first-build fixture hash matches the current fingerprint.");
        store.SaveRun(new AutomationRun { JobId = firstBuildJob.Id, Kind = "Verification", ConfigurationHash = firstBuildHash,
            Identity = "S-1-5-18", Outcome = "Succeeded", Started = DateTimeOffset.UtcNow.AddDays(-40),
            Finished = DateTimeOffset.UtcNow.AddDays(-40) });
        store.Prune(firstBuildJob, DateTimeOffset.UtcNow);
        Check(store.IsVerified(firstBuildJob), "Retention removed, or a migrated job ignored, a first-build SYSTEM verification.");
        firstBuildJob.SourceRepo = "https://example.test/repository";
        Check(!store.IsVerified(firstBuildJob), "Adding a source repository reused a first-build SYSTEM verification.");
        firstBuildJob.SourceRepo = "";
        firstBuildJob.VersionMode = "Overwrite";
        Check(!store.IsVerified(firstBuildJob), "Changing to overwrite reused a first-build SYSTEM verification.");
        Console.WriteLine("PASS: first-build SYSTEM verifications stay valid until the job changes");
        var rejected = false;
        try { store.LoadJob(@"..\outside"); }
        catch (InvalidDataException) { rejected = true; }
        Check(rejected, "Job IDs allowed path traversal.");
        var mismatched = new AutomationRun { JobId = job.Id };
        store.SaveRun(mismatched);
        var mismatchedPath = Path.Combine(store.RunDirectory(mismatched), "report.json");
        File.WriteAllText(mismatchedPath, System.Text.Json.JsonSerializer.Serialize(new AutomationRun
            { Id = mismatched.Id, JobId = Guid.NewGuid().ToString("N") }, CompanionJson.Options));
        var warnings = new List<string>();
        Check(!store.LoadRuns(job.Id, warnings).Any(run => run.Id == mismatched.Id) && warnings.Count == 1,
            "A report could redirect retention to another job's run folder.");
        store.SaveRun(mismatched);
        job.Applications[0].ContentId = job.Applications[1].ContentId;
        rejected = false;
        try { store.SaveJob(job); }
        catch (InvalidDataException) { rejected = true; }
        Check(rejected, "Duplicate target content IDs were accepted.");
        job.Applications[0].ContentId = Guid.NewGuid().ToString();
        var xml = XDocument.Parse(AutomationTaskScheduler.PreviewXml(job));
        XNamespace ns = "http://schemas.microsoft.com/windows/2004/02/mit/task";
        Check(xml.Descendants(ns + "UserId").Single().Value is "S-1-5-18" or "SYSTEM" &&
            xml.Descendants(ns + "RunLevel").Single().Value == "HighestAvailable" &&
            xml.Descendants(ns + "MultipleInstancesPolicy").Single().Value == "IgnoreNew" &&
            xml.Descendants(ns + "Enabled").First(element => element.Parent!.Name == ns + "Settings").Value == "false" &&
            xml.Descendants(ns + "Arguments").Single().Value == $"--run {job.Id}" &&
            xml.Descendants(ns + "CalendarTrigger").Any(), "Task definition did not enforce disabled SYSTEM execution and job isolation.");
        ValidateTaskXml(xml);
        job.Frequency = "Weekly";
        job.DayOfWeek = 5;
        xml = XDocument.Parse(AutomationTaskScheduler.PreviewXml(job));
        Check(xml.Descendants(ns + "DaysOfWeek").Single().Element(ns + "Friday") is not null, "Weekly task day was incorrect.");
        ValidateTaskXml(xml);
        xml = XDocument.Parse(AutomationTaskScheduler.PreviewXml(job, verification: true));
        Check(!xml.Descendants(ns + "CalendarTrigger").Any() && xml.Descendants(ns + "Arguments").Single().Value == $"--verify {job.Id}",
            "Verification scheduled recurring work or ran updates.");
        ValidateTaskXml(xml);
        Check(!xml.Descendants(ns + "RestartOnFailure").Any(),
            "One-shot SYSTEM verification must not specify an incomplete retry policy.");

        var oldTask = new MigrationTask { State = 3, Enabled = true };
        var oldFolder = new MigrationFolder(oldTask);
        var newFolder = new MigrationFolder(oldTask);
        AutomationTaskScheduler.ReplaceTask(newFolder, oldFolder, job.Id, job.Name, new object());
        Check(newFolder.RegisteredName == job.Name && oldFolder.DeletedName == job.Id && !oldTask.Enabled &&
            AutomationTaskScheduler.GetTaskId(newFolder.RegisteredName, $"--run {job.Id}") == job.Id,
            "Renaming a GUID task failed to use the job name, preserve its identity, or remove the disabled original.");
        oldTask = new MigrationTask { State = 4, Enabled = true };
        oldFolder = new MigrationFolder(oldTask);
        newFolder = new MigrationFolder(oldTask);
        rejected = false;
        try { AutomationTaskScheduler.ReplaceTask(newFolder, oldFolder, job.Id, job.Name, new object()); }
        catch (InvalidOperationException) { rejected = true; }
        Check(rejected && oldTask.Enabled && newFolder.RegisteredName is null && oldFolder.DeletedName is null,
            "Moving a running legacy task was allowed.");
        oldTask = new MigrationTask { State = 3, Enabled = true };
        oldFolder = new MigrationFolder(oldTask);
        newFolder = new MigrationFolder(oldTask) { FailRegistration = true };
        rejected = false;
        try { AutomationTaskScheduler.ReplaceTask(newFolder, oldFolder, job.Id, job.Name, new object()); }
        catch (IOException) { rejected = true; }
        Check(rejected && !oldTask.Enabled && oldFolder.DeletedName is null,
            "Failed task registration removed the legacy task or left it enabled.");
        oldTask = new MigrationTask { State = 3, Enabled = true };
        oldFolder = new MigrationFolder(oldTask) { FailDelete = true };
        newFolder = new MigrationFolder(oldTask);
        rejected = false;
        try { AutomationTaskScheduler.ReplaceTask(newFolder, oldFolder, job.Id, job.Name, new object()); }
        catch (IOException) { rejected = true; }
        Check(rejected && newFolder.DeletedName == job.Name && !oldTask.Enabled,
            "A failed removal of the original task left two tasks running the same job.");
        Check(AutomationTaskScheduler.GetTaskId("Verify-app updates", $"--run {job.Id}") == job.Id &&
            AutomationTaskScheduler.GetTaskId($"Verify-{job.Id}", $"--verify {job.Id}") == $"Verify-{job.Id}" &&
            AutomationTaskScheduler.GetTaskId("Unmanaged task", "--run invalid") == "Unmanaged task",
            "Friendly task names confused update, verification, or unmanaged task identities.");

        var names = new AutomationStore(Path.Combine(root, "names"));
        var originalName = job.Name;
        job.Name = new string('N', AutomationJob.MaxNameLength);
        names.SaveJob(job);
        foreach (var invalidName in new[] { new string('N', AutomationJob.MaxNameLength + 1), @"Nightly\apps", "Nightly: apps", "Nightly apps.", " Nightly apps" })
        {
            job.Name = invalidName;
            rejected = false;
            try { names.ValidateJobName(job); }
            catch (InvalidDataException) { rejected = true; }
            Check(rejected, $"An invalid Windows task name was accepted: '{invalidName}'.");
        }
        job.Name = originalName;
        names.SaveJob(job);
        var duplicate = new AutomationJob
        {
            Name = job.Name.ToUpperInvariant(), Server = job.Server, RunnerPath = job.RunnerPath,
            Applications = job.Applications
        };
        rejected = false;
        try { names.SaveJob(duplicate); }
        catch (InvalidDataException) { rejected = true; }
        Check(rejected && names.LoadJobs().Single().Id == job.Id && names.LoadJob(job.Id).Name == job.Name,
            "Task-name collisions were allowed or renaming lost the saved job identity.");
        await RunResilienceTestsAsync(root, job.Server, job.RunnerPath);
        _ = new AutomationTaskScheduler().List();
        var pidPath = Path.Combine(root, "contained-child.pid");
        var info = new ProcessStartInfo(AutomationEnvironment.PowerShellPath) { UseShellExecute = false, CreateNoWindow = true };
        info.Environment["COMPANION_CONTAINMENT_PID"] = pidPath;
        foreach (var argument in new[] { "-NoLogo", "-NoProfile", "-NonInteractive", "-Command",
            "$child=Start-Process -FilePath (Join-Path $PSHOME 'pwsh.exe') -ArgumentList '-NoLogo','-NoProfile','-NonInteractive','-Command','Start-Sleep -Seconds 30' -PassThru; [IO.File]::WriteAllText($env:COMPANION_CONTAINMENT_PID+'.tmp',[string]$child.Id); [IO.File]::Move($env:COMPANION_CONTAINMENT_PID+'.tmp',$env:COMPANION_CONTAINMENT_PID); Start-Sleep -Seconds 30" })
            info.ArgumentList.Add(argument);
        using var parent = new Process { StartInfo = info };
        Process? child = null;
        try
        {
            using (var processJob = new AutomationProcessJob())
            {
                parent.Start();
                processJob.Add(parent);
                for (var i = 0; i < 100 && !File.Exists(pidPath); i++) await Task.Delay(100);
                Check(File.Exists(pidPath), "The contained worker did not launch its child.");
                child = Process.GetProcessById(int.Parse(File.ReadAllText(pidPath)));
            }
            Check(parent.WaitForExit(5000) && child.WaitForExit(5000), "Closing the runner's job left an unattended child alive.");
        }
        finally
        {
            if (parent.Id != 0 && !parent.HasExited) { parent.Kill(entireProcessTree: true); parent.WaitForExit(5000); }
            if (child is not null) { if (!child.HasExited) child.Kill(); child.Dispose(); }
        }
        Console.WriteLine("PASS: saved automation jobs, SYSTEM verification gates, partial failures, idempotency, overlap locks, retention, and task definitions");
        Console.WriteLine("PASS: Windows validates daily, weekly, and SYSTEM verification XML without creating tasks; friendly-name migration disables first and preserves failed registrations");
        Console.WriteLine("PASS: job/task names preserve GUID identity, allow 120 characters, reject invalid names and case-insensitive collisions");
        Console.WriteLine("PASS: unattended worker and descendants terminate when the runner's process-job handle closes");
    }

    private static async Task RunResilienceTestsAsync(string root, string server, string runnerPath)
    {
        static void Check(bool success, string message) { if (!success) throw new InvalidOperationException(message); }
        static bool GrantsUsers(string path) => new FileInfo(path).GetAccessControl()
            .GetAccessRules(true, true, typeof(SecurityIdentifier)).Cast<FileSystemAccessRule>()
            .Any(rule => rule.IdentityReference.Value == "S-1-5-32-545");
        var store = new AutomationStore(Path.Combine(root, "resilience"));
        var job = new AutomationJob
        {
            Name = "Resilience", Server = server, RunnerPath = runnerPath,
            Applications = [new AutomationApplication { AppId = "vlc", ContentId = Guid.NewGuid().ToString() }]
        };
        store.SaveJob(job);
        var now = DateTimeOffset.UtcNow;

        File.WriteAllText(Path.Combine(store.JobsDirectory, Guid.NewGuid().ToString("N") + ".json"), "");
        File.WriteAllText(Path.Combine(store.JobsDirectory, Guid.NewGuid().ToString("N") + ".json"), "{\"id\":");
        var good = new AutomationRun { JobId = job.Id, Started = now, Finished = now, Outcome = "Succeeded" };
        store.SaveRun(good);
        var empty = new AutomationRun { JobId = job.Id };
        Directory.CreateDirectory(store.RunDirectory(empty));
        File.WriteAllText(Path.Combine(store.RunDirectory(empty), "report.json"), "");
        Directory.CreateDirectory(Path.Combine(store.RunsDirectory, "New folder"));
        Directory.CreateDirectory(Path.Combine(store.RunsDirectory, job.Id, "New folder"));
        var warnings = new List<string>();
        Check(store.LoadJobs(warnings).Single().Id == job.Id && warnings.Count == 2,
            "A corrupt job file hid the other jobs or was not reported.");
        warnings.Clear();
        Check(store.LoadRuns(null, warnings).Single().Id == good.Id && warnings.Count == 3,
            "An empty report or stray folder broke run history or was not reported.");

        var reportPath = Path.Combine(store.RunDirectory(good), "report.json");
        var reader = new FileStream(reportPath, FileMode.Open, FileAccess.Read, FileShare.Read);
        var release = Task.Run(async () => { await Task.Delay(300); reader.Dispose(); });
        good.Error = "Replaced while read";
        store.SaveRun(good);
        await release;
        Check(store.LoadRuns(job.Id).Single().Error == "Replaced while read", "Saving a report failed while a reader held it open.");

        var stale = new AutomationRun { JobId = job.Id, Started = now.AddDays(-40) };
        var waiting = new AutomationRun { JobId = job.Id, Started = now.AddMinutes(-5) };
        store.SaveRun(stale);
        store.SaveRun(waiting);
        Check(store.MarkInterrupted(job, Guid.NewGuid().ToString("N"), now, AutomationEngine.ExecutionLimit) == 1,
            "Interrupted-run marking selected the wrong runs.");
        var runs = store.LoadRuns(job.Id);
        Check(runs.Single(run => run.Id == stale.Id) is { Outcome: "Interrupted", Finished: not null } &&
            runs.Single(run => run.Id == waiting.Id) is { Outcome: "Running", Finished: null },
            "A killed run stayed Running or a recent run was marked interrupted.");
        var activity = Path.Combine(store.RunDirectory(stale), "activity.log");
        File.WriteAllText(activity, "Fixture log");
        using (new FileStream(activity, FileMode.Open, FileAccess.Read, FileShare.Read))
        {
            var failed = false;
            try { store.Prune(job, now); }
            catch (IOException) { failed = true; }
            Check(failed && store.LoadRuns(job.Id).Any(run => run.Id == stale.Id),
                "A partly pruned run vanished from history and could never be pruned again.");
        }
        store.Prune(job, now);
        Check(!Directory.Exists(store.RunDirectory(stale)) && Directory.Exists(store.RunDirectory(waiting)),
            "A previously locked run was not pruned on the next attempt.");

        var state = new FakeState();
        IAutomationBackend Backend(string directory, Action<string> log) => new FakeBackend(state, job.VersionStatus);
        Check(await new AutomationEngine(store).RunAsync(job, true, "S-1-5-18", Backend, CancellationToken.None) == 0,
            "The resilience job did not verify.");
        var lockPath = Path.Combine(store.Root, "execution.lock");
        var lease = AutomationEnvironment.OpenLockFile(lockPath);
        var waiter = new AutomationEngine(store) { LockWait = TimeSpan.FromSeconds(30), LockPollInterval = TimeSpan.FromMilliseconds(50) };
        var queued = waiter.RunAsync(job, false, "S-1-5-18", Backend, CancellationToken.None);
        await Task.Delay(300);
        var waited = !queued.IsCompleted;
        lease.Dispose();
        Check(waited && await queued == 0, "A scheduled run did not wait for the job holding the execution lock.");
        using (AutomationEnvironment.OpenLockFile(lockPath))
            Check(await new AutomationEngine(store) { LockWait = TimeSpan.FromMilliseconds(200), LockPollInterval = TimeSpan.FromMilliseconds(50) }
                .RunAsync(job, false, "S-1-5-18", Backend, CancellationToken.None) == 3 && store.LoadRuns(job.Id).First().Outcome == "Busy",
                "A run that waited past its limit was not reported as Busy.");
        using (AutomationEnvironment.OpenLockFile(lockPath))
        {
            var started = Stopwatch.StartNew();
            Check(await waiter.RunAsync(job, true, "S-1-5-18", Backend, CancellationToken.None) == 3 && started.Elapsed < TimeSpan.FromSeconds(5),
                "SYSTEM verification waited for the execution lock.");
        }

        Check(!GrantsUsers(lockPath), "The execution lock grants Users access.");
        File.Delete(lockPath);
        File.WriteAllText(lockPath, "");
        var inherited = new FileInfo(lockPath).GetAccessControl();
        inherited.AddAccessRule(new FileSystemAccessRule(new SecurityIdentifier(WellKnownSidType.BuiltinUsersSid, null),
            FileSystemRights.ReadAndExecute, AccessControlType.Allow));
        new FileInfo(lockPath).SetAccessControl(inherited);
        AutomationEnvironment.SecureLockFile(lockPath);
        Check(!GrantsUsers(lockPath) && new FileInfo(lockPath).GetAccessControl().AreAccessRulesProtected,
            "A pre-existing lock file kept Users access.");
        Console.WriteLine("PASS: unreadable jobs/reports are skipped with warnings, report replacement retries, killed runs are marked and pruned, locks wait and exclude Users");

        var legacy = Path.Combine(root, "legacy");
        Directory.CreateDirectory(legacy);
        Check(!AutomationEnvironment.IsLegacyData(legacy), "An empty legacy folder blocked automation.");
        if (AutomationEnvironment.IsAdministrator)
        {
            Directory.CreateDirectory(Path.Combine(legacy, "Jobs"));
            Check(AutomationEnvironment.IsLegacyData(legacy), "Administrator-owned legacy jobs were ignored.");
            var security = new DirectoryInfo(legacy).GetAccessControl();
            security.SetOwner(WindowsIdentity.GetCurrent().User!);
            new DirectoryInfo(legacy).SetAccessControl(security);
            Check(!AutomationEnvironment.IsLegacyData(legacy), "A user-created legacy folder blocked automation.");
            Console.WriteLine("PASS: only administrator-owned legacy data with jobs blocks automation");
        }
        else Console.WriteLine("SKIP: legacy-owner checks require an elevated test process.");

        var previous = "";
        var activityLog = "";
        var logged = 0;
        for (var line = 1; line <= 6; line++)
        {
            activityLog += $"Activity {line}\n";
            var text = activityLog + "\nWorker output";
            logged += AutomationBackend.NewProgressLines(previous, text).Split(Environment.NewLine, StringSplitOptions.RemoveEmptyEntries).Length;
            previous = text;
        }
        Check(logged == 7, $"Worker progress was logged {logged} times instead of once per line.");
        Console.WriteLine("PASS: worker progress logs each new line once");
    }

    public sealed class MigrationTask
    {
        public int State { get; set; }
        public bool Enabled { get; set; }
    }

    public sealed class MigrationFolder(MigrationTask task)
    {
        public string? RegisteredName { get; private set; }
        public string? DeletedName { get; private set; }
        public bool FailRegistration { get; init; }
        public bool FailDelete { get; init; }
        public MigrationTask GetTask(string name) => task;
        public void RegisterTaskDefinition(string name, object definition, int flags, string user,
            object? password, int logonType, string security)
        {
            if (task.Enabled) throw new InvalidOperationException("The legacy task was not disabled before registration.");
            if (flags != 2) throw new InvalidOperationException("Renaming must create a new task without overwriting an existing task.");
            if (FailRegistration) throw new IOException("Fixture registration failure.");
            RegisteredName = name;
        }
        public void DeleteTask(string name, int flags)
        {
            if (FailDelete) throw new IOException("Fixture deletion failure.");
            DeletedName = name;
        }
    }

    private sealed class FakeState
    {
        public int Checks, Downloads, Uploads;
        public bool FailVlc, UnknownBuild, Updated, TimeoutVlc;
    }

    private sealed class FakeBackend(FakeState state, string status) : IAutomationBackend
    {
        public Task VerifyEnvironmentAsync(CancellationToken token) => Task.CompletedTask;
        public Task<AutomationInventory> CheckAsync(AutomationApplication app, CancellationToken token)
        {
            state.Checks++;
            return Task.FromResult(new AutomationInventory(state.UnknownBuild ? "" :
                app.AppId == "jiffshot" && !state.Updated ? "1.0" : "2.0"));
        }
        public Task<ApplicationRelease> GetReleaseAsync(AutomationApplication app, CancellationToken token)
        {
            if (state.FailVlc && app.AppId == "vlc") throw new IOException("Fixture vendor unavailable.");
            if (state.TimeoutVlc && app.AppId == "vlc") throw new TaskCanceledException("Fixture HTTP timeout.");
            return Task.FromResult(new ApplicationRelease("2.0", new Uri("https://example.test/installer")));
        }
        public Task<PreparedApplication> PrepareAsync(AutomationApplication app, ApplicationRelease release, string root, CancellationToken token)
        {
            state.Downloads++;
            return Task.FromResult(new PreparedApplication(root, "installer.msi", "fixture command"));
        }
        public Task<AutomationUpload> UploadAsync(AutomationApplication app, ApplicationRelease release, PreparedApplication package, CancellationToken token)
        {
            state.Uploads++;
            state.Updated = true;
            return Task.FromResult(new AutomationUpload(false, 4, status));
        }
        public void Dispose() { }
    }
}
