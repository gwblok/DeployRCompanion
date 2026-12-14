using System.Xml.Linq;
using System.Diagnostics;
using DeployRCompanion;

internal static class AutomationTests
{
    public static async Task RunAsync(string root)
    {
        static void Check(bool success, string message) { if (!success) throw new InvalidOperationException(message); }
        var store = new AutomationStore(Path.Combine(root, "automation"));
        var job = new AutomationJob
        {
            Name = "Nightly apps", Server = "https://example.test:7281",
            RunnerPath = @"C:\Program Files\DeployRMarket\fixture\DeployRMarket.Runner.exe",
            Applications = new[] { "vlc", "jiffshot", "7zip" }.Select(id =>
                new AutomationApplication { AppId = id, ContentId = Guid.NewGuid().ToString() }).ToList()
        };
        store.SaveJob(job);
        var saved = File.ReadAllText(store.JobPath(job.Id));
        Check(store.LoadJob(job.Id).Applications.Count == 3 && !store.IsVerified(job), "New job was verified implicitly.");
        var engine = new AutomationEngine(store);
        var state = new FakeState();
        IAutomationBackend Backend(string directory, Action<string> log) => new FakeBackend(state);
        Check(await engine.RunAsync(job, false, "S-1-5-18", Backend, CancellationToken.None) == 1 && state.Checks == 0,
            "An unverified job performed work.");
        Check(await engine.RunAsync(job, true, "S-1-5-18", Backend, CancellationToken.None) == 0 && store.IsVerified(job) &&
            state.Downloads == 0 && state.Uploads == 0, "SYSTEM verification wrote application content or failed to persist.");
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
        using (var lease = new FileStream(Path.Combine(store.Root, "execution.lock"), FileMode.Open, FileAccess.ReadWrite, FileShare.None))
            Check(await engine.RunAsync(job, false, "S-1-5-18", Backend, CancellationToken.None) == 3 &&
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
        var rejected = false;
        try { store.LoadJob(@"..\outside"); }
        catch (InvalidDataException) { rejected = true; }
        Check(rejected, "Job IDs allowed path traversal.");
        var mismatched = new AutomationRun { JobId = job.Id };
        store.SaveRun(mismatched);
        var mismatchedPath = Path.Combine(store.RunDirectory(mismatched), "report.json");
        File.WriteAllText(mismatchedPath, System.Text.Json.JsonSerializer.Serialize(new AutomationRun
            { Id = mismatched.Id, JobId = Guid.NewGuid().ToString("N") }, CompanionJson.Options));
        rejected = false;
        try { store.LoadRuns(job.Id); }
        catch (InvalidDataException) { rejected = true; }
        Check(rejected, "A report could redirect retention to another job's run folder.");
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
        job.Frequency = "Weekly";
        job.DayOfWeek = 5;
        xml = XDocument.Parse(AutomationTaskScheduler.PreviewXml(job));
        Check(xml.Descendants(ns + "DaysOfWeek").Single().Element(ns + "Friday") is not null, "Weekly task day was incorrect.");
        xml = XDocument.Parse(AutomationTaskScheduler.PreviewXml(job, verification: true));
        Check(!xml.Descendants(ns + "CalendarTrigger").Any() && xml.Descendants(ns + "Arguments").Single().Value == $"--verify {job.Id}",
            "Verification scheduled recurring work or ran updates.");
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
        Console.WriteLine("PASS: unattended worker and descendants terminate when the runner's process-job handle closes");
    }

    private sealed class FakeState
    {
        public int Checks, Downloads, Uploads;
        public bool FailVlc, UnknownBuild, Updated;
    }

    private sealed class FakeBackend(FakeState state) : IAutomationBackend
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
            return Task.FromResult(new AutomationUpload(false, 4));
        }
        public void Dispose() { }
    }
}
