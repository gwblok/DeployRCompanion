using System.IO.Compression;
using DeployRCompanion;

internal static class DeploymentLogTests
{
    internal const string Steps = """
        {"RunId":"run-1","TaskSequenceName":"Test sequence","ComputerName":"PC01","Status":"Success","Steps":[
        {"StepName":"Windows PE","State":"Success","StartTime":"2026-12-01T10:00:00Z","EndTime":"2026-12-01T10:10:00Z","ReturnCode":0},
        {"StepName":"Optional","State":"Skipped","StartTime":"2026-12-01T10:00:00Z","EndTime":"2026-12-01T10:00:00Z","ReturnCode":0},
        {"StepName":"Apply OS","State":"Success","StartTime":"2026-12-01T10:00:00Z","EndTime":"2026-12-01T10:06:00Z","ReturnCode":0},
        {"StepName":"Reboot","State":"Success","StartTime":"2026-12-01T10:06:00Z","EndTime":"2026-12-01T10:06:00Z","ReturnCode":3010},
        {"StepName":"Agent","State":"Success","StartTime":"2026-12-01T10:08:00Z","EndTime":"2026-12-01T10:10:00Z","ReturnCode":0},
        {"StepName":"Certificates","State":"Failed","StartTime":"2026-12-01T10:10:00Z","EndTime":"2026-12-01T10:10:02Z","ReturnCode":0},
        {"StepName":"Install certificate","State":"Failed","StartTime":"2026-12-01T10:10:00Z","EndTime":"2026-12-01T10:10:01Z","ReturnCode":1111},
        {"StepName":"Tools","State":"Success","StartTime":"2026-12-01T10:10:02Z","EndTime":"2026-12-01T10:12:30Z","ReturnCode":0},
        {"StepName":"Install updates","State":"Success","StartTime":"2026-12-01T10:12:30Z","EndTime":"2026-12-01T10:30:00Z","ReturnCode":0}]}
        """;

    internal const string Downloads = """
        {"RunId":"RUN-1","ComputerName":"PC01","Contents":[
        {"ContentName":"OS","StepName":"Apply OS","Url":"https://server.test/Content/os/1/install.wim","StartTime":"2026-12-01T10:01:00Z","EndTime":"2026-12-01T10:04:20Z","ElapsedSeconds":200,"SpeedMbps":200,"TotalBytes":5000000000,"SourceBytes":500000000,"CacheBytes":500000000,"PeerBytes":4000000000,"Retries":0},
        {"ContentName":"Agent","StepName":"Agent","StartTime":"2026-12-01T10:08:00Z","EndTime":"2026-12-01T10:09:02Z","ElapsedSeconds":62,"SpeedMbps":38.7,"TotalBytes":300000000,"SourceBytes":300000000,"Retries":0},
        {"ContentName":"Tool A","StepName":"Tools","StartTime":"2026-12-01T10:10:05Z","EndTime":"2026-12-01T10:11:06Z","ElapsedSeconds":61,"SpeedMbps":13.1,"TotalBytes":100000000,"SourceBytes":100000000,"Retries":2},
        {"ContentName":"Tool B","StepName":"Tools","StartTime":"2026-12-01T10:11:10Z","EndTime":"2026-12-01T10:12:13Z","ElapsedSeconds":63,"SpeedMbps":25.4,"TotalBytes":200000000,"SourceBytes":200000000,"Retries":0}]}
        """;

    internal static void Run()
    {
        var run = DeploymentLogAnalysis.Parse(Steps, Downloads);
        Check(run.TotalSeconds == 1800, "The deployment time is wrong.");
        Check(run.Steps.Where(item => item.IsGroup).Select(item => item.Name).SequenceEqual(["Windows PE", "Certificates"]), "Groups were not recognized.");
        Check(run.Timeline.Sum(item => item.Seconds) == run.TotalSeconds, "Timeline entries are double counted or missing.");
        Check(run.Steps.Single(item => item.Name == "Apply OS").DownloadSeconds == 200 &&
            run.Steps.Single(item => item.Name == "Tools").DownloadSeconds == 124, "Downloads were not matched to steps by time.");
        Check(run.DownloadSeconds == 386 && Math.Round(run.SavedPercent, 1) == 80.4, "Download totals are wrong.");
        Check(run.FailedCount == 1 && run.SkippedCount == 1, "Failed or skipped steps were miscounted.");

        DeploymentFinding Find(string text) => run.Findings.SingleOrDefault(item => item.Title.Contains(text, StringComparison.Ordinal)) ??
            throw new InvalidOperationException($"Missing or repeated finding: {text}");
        Check(run.Findings[0] == Find("Install certificate failed") && run.Findings[0].Detail.Contains("still reports Success", StringComparison.Ordinal),
            "A failure hidden by overall success was not reported first.");
        Check(Find("Install updates took 58%").Severity == DeploymentFindingSeverity.Warning, "The longest step was not reported.");
        Check(Find("3 downloads each took about 1m 2s").Detail.Contains("about 2m 42s", StringComparison.Ordinal), "The stalled download estimate is wrong.");
        Check(!run.Findings.Any(item => item.Title.Contains("downloaded slowly", StringComparison.Ordinal)), "Stalled downloads were reported twice.");
        Check(Find("Tool A needed 2").Severity == DeploymentFindingSeverity.Warning, "Retries were not reported.");
        Check(Find("2m with no step running").Detail.StartsWith("Restart after Reboot", StringComparison.Ordinal), "The restart gap was not reported.");
        Check(Find("3 downloads came mostly").Severity == DeploymentFindingSeverity.Info, "Server downloads were not reported.");

        var stepsOnly = DeploymentLogAnalysis.Parse(Steps, null);
        Check(!stepsOnly.HasDownloads && stepsOnly.Findings.Count > 0, "Step results alone could not be analyzed.");
        var downloadsOnly = DeploymentLogAnalysis.Parse(null, Downloads);
        Check(!downloadsOnly.HasSteps && downloadsOnly.Downloads.Count == 4 && downloadsOnly.TotalSeconds == 673, "Download statistics alone could not be analyzed.");
        CheckInvalid(() => DeploymentLogAnalysis.Parse(null, null), "Neither");
        CheckInvalid(() => DeploymentLogAnalysis.Parse("{", null), "not valid");
        CheckInvalid(() => DeploymentLogAnalysis.Parse("{}", null), "no completed steps");
        CheckInvalid(() => DeploymentLogAnalysis.Parse(Steps, Downloads.Replace("RUN-1", "run-2")), "different deployments");
        CheckInvalid(() => DeploymentLogAnalysis.Parse(Steps, Downloads.Replace("\"SpeedMbps\":200", "\"SpeedMbps\":1e999")), "invalid download metrics");
        var outside = DeploymentLogAnalysis.Parse(Steps, Downloads.Replace("T10:01:00Z", "T09:01:00Z"));
        Check(outside.DownloadSeconds == 446, "Download time outside the step-results window was counted against the deployment.");

        var root = Path.Combine(Path.GetTempPath(), $"DeployRCompanionLogTests-{Guid.NewGuid():N}");
        Directory.CreateDirectory(root);
        try
        {
            var archive = Path.Combine(root, "logs.zip");
            using (var zip = ZipFile.Open(archive, ZipArchiveMode.Create))
                foreach (var (name, json) in new[] { ("Logs/DeployR-StepResults.json", Steps), ("Logs/DeployR-DownloadStats.json", Downloads) })
                {
                    using var writer = new StreamWriter(zip.CreateEntry(name).Open(), new System.Text.UTF8Encoding(true));
                    writer.Write(json);
                }
            Check(DeploymentLogAnalysis.Load(archive).Findings.Count == run.Findings.Count, "The ZIP gave different results.");
            using (var zip = ZipFile.Open(archive, ZipArchiveMode.Update))
                zip.GetEntry("Logs/DeployR-StepResults.json")!.Delete();
            Check(!DeploymentLogAnalysis.Load(archive).HasSteps && DeploymentLogAnalysis.Load(archive).HasDownloads,
                "A ZIP with only download statistics was not analyzed.");
            using (var zip = ZipFile.Open(archive, ZipArchiveMode.Update))
                zip.CreateEntry("Other/DeployR-DownloadStats.json");
            CheckInvalid(() => DeploymentLogAnalysis.Load(archive), "multiple copies");

            var stepPath = Path.Combine(root, DeploymentLogAnalysis.StepResultsFile.ToLowerInvariant());
            var downloadPath = Path.Combine(root, DeploymentLogAnalysis.DownloadStatsFile);
            File.WriteAllText(stepPath, Steps);
            Check(!DeploymentLogAnalysis.Load(stepPath).HasDownloads, "Step JSON could not be opened without a companion file.");
            File.Delete(stepPath);
            File.WriteAllText(downloadPath, Downloads);
            Check(!DeploymentLogAnalysis.Load(downloadPath).HasSteps, "Download JSON could not be opened without a companion file.");
            File.WriteAllText(Path.Combine(root, DeploymentLogAnalysis.StepResultsFile), Steps);
            Check(DeploymentLogAnalysis.Load(downloadPath).HasSteps, "The second JSON file was not read.");
            CheckInvalid(() => DeploymentLogAnalysis.Load(Path.Combine(root, "other.json")), "Select a DeployR log ZIP");

            var logs = Directory.CreateDirectory(Path.Combine(root, "Logs")).FullName;
            foreach (var name in new[] { "20261216_082227_MN-Z2G4-2PL-01.zip", "20261218_084537_CLIENT.zip", "20261218_084537_alpha.zip",
                         "20261301_000000_BADDATE.zip", "Cleanup.log", "Sync.log", "notes.zip", "20261218_084537_.zip" })
                File.WriteAllText(Path.Combine(logs, name), "x");
            Directory.CreateDirectory(Path.Combine(logs, "20261219_000000_FOLDER.zip"));
            var listed = DeploymentLogCatalog.List(logs);
            Check(listed.Select(item => item.FileName).SequenceEqual(
                ["20261218_084537_alpha.zip", "20261218_084537_CLIENT.zip", "20261216_082227_MN-Z2G4-2PL-01.zip"]),
                "Deployment log ZIPs were not listed newest first, or other files were included.");
            Check(listed[2].ComputerName == "MN-Z2G4-2PL-01" && listed[2].Collected == new DateTime(2026, 12, 16, 8, 22, 27) &&
                listed[2].Title == "20261216_082227_MN-Z2G4-2PL-01", "A deployment log file name was parsed incorrectly.");
            Check(DeploymentLogCatalog.ContentRoot(@"D:\DeployRContentLib\") == @"D:\DeployRContentLib\" &&
                DeploymentLogCatalog.ContentRoot(null).EndsWith(@"2Pint Software\DeployR", StringComparison.OrdinalIgnoreCase),
                "The DeployR content location was resolved incorrectly.");
            CheckInvalid(() => DeploymentLogCatalog.ContentRoot("Relative"), "not an absolute path");
        }
        finally { Directory.Delete(root, true); }
        RunDeployRLog();
        Console.WriteLine("PASS: deployment log analysis of steps, groups, downloads, restarts, stalls, partial logs, DeployR.log, ZIP or JSON input, and the Logs folder list");
    }

    private static string Entry(string time, string message, int type = 1) =>
        $"<![LOG[{message}]LOG]!><time=\"{time}.000+000\" date=\"12-18-2026\" component=\"Test\" context=\"\" type=\"{type}\" thread=\"0\" file=\"Test.cs:1\">\n";

    private static void RunDeployRLog()
    {
        var text = string.Concat(
            Entry("14:00:00", "Setting COMPUTERNAME = 'PC02' (Public), was ''"),
            Entry("14:00:00", "Setting TIMEZONE = 'Central Standard Time' (Public), was ''"),
            Entry("14:00:00", "Setting WIFIPASSWORD = 'plain' (Public), was ''"),
            Entry("14:00:00", "Setting SCRIPTNAME = 'private.ps1' (Private), was ''"),
            Entry("14:00:00", "Setting DEPLOYRCLIENTVERSION = '1.4.1' (Public), was ''"),
            Entry("14:00:00", "Setting DEPLOYRSERVERVERSION = '1.4.2' (Public), was ''"),
            Entry("14:00:10", "Displaying custom web page https://server.test/WebUI.html"),
            Entry("14:00:40", "Setting OSDCOMPUTERNAME = 'PC02' (Public), was ''"),
            Entry("14:01:00", "========== Task Sequence Start =========="),
            Entry("14:01:00", "Begin execution of Task Sequence Lab TS with run ID 11111111-1111-1111-1111-111111111111"),
            Entry("14:01:00", "Initializing step Name=Windows PE ID=00000000-0000-0000-0000-00000000000a"),
            Entry("14:01:00", "Executing Lab TS - Windows PE"),
            Entry("14:01:00", "Entering group ID=00000000-0000-0000-0000-00000000000a Name=Windows PE"),
            Entry("14:01:00", "Initializing step Name=Disabled step ID=00000000-0000-0000-0000-00000000000b"),
            Entry("14:01:00", "Initializing step Name=Dell only ID=00000000-0000-0000-0000-00000000000c"),
            Entry("14:01:00", "Condition: MakeAlias = Dell evaluated to false"),
            Entry("14:01:00", "Step Lab TS - Windows PE - Dell only will be skipped due to condition"),
            Entry("14:01:00", "Initializing step Name=Apply OS ID=00000000-0000-0000-0000-00000000000d"),
            Entry("14:01:00", "Executing Lab TS - Windows PE - Apply OS"),
            Entry("14:01:00", "Requesting content 00000000-0000-0000-0000-000000000123:1"),
            Entry("14:01:00", "BCMon: Content length: 100"),
            Entry("14:02:00", "---------- Step Start ----------"),
            Entry("14:05:00", "Script executed, exit code = 0, elapsed = 00:03:00"),
            Entry("14:05:00", "Step result: Success"),
            Entry("14:05:00", "---------- Step End ----------"),
            Entry("14:05:00", "Initializing step Name=Reboot ID=00000000-0000-0000-0000-00000000000e"),
            Entry("14:05:00", "Executing Lab TS - Windows PE - Reboot"),
            Entry("14:05:00", "---------- Step Start ----------"),
            Entry("14:05:00", "Step requested a reboot."),
            Entry("14:05:00", "Step result: Success"),
            Entry("14:05:00", "---------- Step End ----------"),
            Entry("14:05:00", "Group is not yet complete, will continue after restart"),
            Entry("14:05:00", "Step result: InProgress"),
            Entry("14:05:00", "---------- Step End ----------"),
            Entry("14:05:00", "A reboot is needed before continuing."),
            Entry("14:05:01", "Final return code = 3010"),
            Entry("14:09:01", "========== Task Sequence Start =========="),
            Entry("14:09:01", "Initializing step Name=Windows PE ID=00000000-0000-0000-0000-00000000000a"),
            Entry("14:09:01", "Executing Lab TS - Windows PE"),
            Entry("14:09:01", "Entering group ID=00000000-0000-0000-0000-00000000000a Name=Windows PE"),
            Entry("14:09:01", "Initializing step Name=Apply OS ID=00000000-0000-0000-0000-00000000000d"),
            Entry("14:09:01", "Initializing step Name=Install agent ID=00000000-0000-0000-0000-00000000000f"),
            Entry("14:09:01", "Executing Lab TS - Windows PE - Install agent"),
            Entry("14:09:01", "---------- Step Start ----------"),
            Entry("14:09:02", "Warning: agent is slow", 2),
            Entry("14:09:05", "ERROR: download failed\nat line 4", 3),
            Entry("14:09:05", "Script executed, exit code = 1111, elapsed = 00:00:04"),
            Entry("14:09:05", "Step failed: Install agent Error: Step Install agent failed with unexpected return code = 1111", 3),
            Entry("14:09:05", "Step result: Failed"),
            Entry("14:09:05", "---------- Step End ----------"),
            Entry("14:09:05", "Step failed: Windows PE Error: Step Install agent failed with unexpected return code = 1111", 3),
            Entry("14:09:05", "Step result: Failed"),
            Entry("14:09:05", "---------- Step End ----------"),
            Entry("14:09:05", "Task Sequence execution stopped due to error in step: Step Install agent failed with unexpected return code = 1111", 3));
        var log = DeployRLog.Parse(text);
        string State(string name) => log.Steps.Single(step => step.Name == name).State;
        Check(log.Steps.Select(step => step.Name).SequenceEqual(["Windows PE", "Disabled step", "Dell only", "Apply OS", "Reboot", "Install agent"]),
            "DeployR.log steps were not combined across the restart in task sequence order.");
        Check(State("Windows PE") == "Failed" && State("Disabled step") == "Not run" && State("Dell only") == "Skipped" &&
            State("Apply OS") == "Success" && State("Install agent") == "Failed", "DeployR.log step states are wrong.");
        var group = log.Steps[0];
        var apply = log.Steps.Single(step => step.Name == "Apply OS");
        var agent = log.Steps.Single(step => step.Name == "Install agent");
        Check(group.IsGroup && group.Runs == 2 && group.ActiveSeconds == 244 && apply.Depth == 1 && apply.Parent == group,
            "Groups, depth, or time across the restart are wrong.");
        Check(apply.PreparationSeconds == 60 && apply.Content.SequenceEqual(["00000000-0000-0000-0000-000000000123:1"]) && apply.ReturnCode == 0 &&
            apply.Lines.Count(line => line.IsDownloadDetail) == 1, "Step content, return code, or log lines are wrong.");
        Check(agent.ReturnCode == 1111 && agent.ErrorMessage!.StartsWith("Install agent Error", StringComparison.Ordinal) &&
            agent.Lines.Count(line => line.Level != DeployRLogLevel.Info) == 3 && log.StepOf(agent.Lines[0]) == agent,
            "The failed step's details are wrong.");
        Check(log.Steps.Single(step => step.Name == "Reboot").RestartRequested && log.Restarts == 1 && log.RestartSeconds == 240,
            "The restart was not measured.");
        Check(log.Outcome == "Failed" && log.FailureMessage!.StartsWith("Step Install agent failed", StringComparison.Ordinal) &&
            log.WebPromptSeconds == 30 && log.PreparationSeconds == 60 && log.TotalSeconds == 545, "The run outcome or timings are wrong.");
        Check(log.Variable("WIFIPASSWORD") == "********" && log.Entries.All(entry => !entry.Message.Contains("plain")) &&
            log.Variable("SCRIPTNAME") is null && log.Variable("COMPUTERNAME") == "PC02", "Variables were not read, or a secret was not masked.");

        var run = DeploymentLogAnalysis.Parse(null, null, text);
        Check(run.ComputerName == "PC02" && run.TaskSequenceName == "Lab TS" && run.Status == "Failed" && run.IsDeviceZone &&
            run.ToDisplay(log.FirstEntry).Hour == 8, "The DeployR.log summary or device time zone is wrong.");
        Check(run.Steps.Single(item => item.Name == "Windows PE").IsGroup && run.Steps.Single(item => item.Name == "Apply OS").Depth == 1 &&
            run.Steps.Single(item => item.Name == "Apply OS").DownloadSeconds == 60, "DeployR.log steps were not used for the analysis.");
        Check(run.Timeline.Any(item => item.Step is null && item.Name == "Restart after Reboot" && item.Seconds == 241) &&
            !run.Timeline.Any(item => item.Name is "Disabled step" or "Dell only"), "The restart gap or steps that did not run are wrong in the timeline.");
        Check(run.Findings[0].Title == "The deployment finished with status Failed" && run.Findings[0].Detail.Contains("Step Install agent failed", StringComparison.Ordinal) &&
            run.Findings.Any(item => item.Title == "Install agent failed") && !run.Findings.Any(item => item.Title == "Windows PE failed") &&
            run.Findings.Any(item => item.Title.StartsWith("The boot media does not match", StringComparison.Ordinal)),
            "DeployR.log findings are wrong.");
        CheckInvalid(() => DeployRLog.Parse("not a log"), "contains no DeployR log entries");

        // A firmware update restarts the device in the middle of a step; DeployR runs the step again in the next session.
        var interrupted = DeployRLog.Parse(string.Concat(
            Entry("15:00:00", "Setting DEPLOYRROOT = 'C:\\_2P' (Public), was ''"),
            Entry("15:00:01", "Initializing step Name=Update firmware ID=00000000-0000-0000-0000-000000000001"),
            Entry("15:00:01", "Executing Lab TS - Update firmware"),
            Entry("15:00:02", "---------- Step Start ----------"),
            Entry("15:01:00", "Applying BIOS update"),
            Entry("15:03:00", "Setting DEPLOYRROOT = 'C:\\_2P' (Public), was ''"),
            Entry("15:03:05", "========== Task Sequence Start =========="),
            Entry("15:03:05", "Initializing step Name=Update firmware ID=00000000-0000-0000-0000-000000000001"),
            Entry("15:03:05", "Executing Lab TS - Update firmware"),
            Entry("15:03:06", "---------- Step Start ----------"),
            Entry("15:04:00", "Step result: Success"),
            Entry("15:04:00", "---------- Step End ----------"),
            Entry("15:04:00", "Task sequence completed successfully.")));
        var firmware = interrupted.Steps.Single();
        Check(firmware.State == "Success" && firmware.Interrupted && firmware.Runs == 2 && firmware.ActiveSeconds == 114 &&
            interrupted.Restarts == 1 && interrupted.UnexpectedRestarts == 1 && interrupted.RestartSeconds == 120 && interrupted.Outcome == "Success",
            "A restart in the middle of a step was not handled.");

        // Windows PE starts one hour ahead, then DeployR corrects the clock.
        var corrected = DeployRLog.Parse(string.Concat(
            Entry("16:00:00", "Setting DEPLOYRROOT = 'C:\\_2P' (Public), was ''"),
            Entry("16:01:00", "Checking connectivity"),
            Entry("15:01:00", "Connectivity check succeeded on try #0"),
            Entry("15:00:58", "Written by another thread"),
            Entry("15:03:00", "========== Task Sequence Start =========="),
            Entry("15:20:00", "Task sequence completed successfully.")));
        Check(corrected.TotalSeconds == 1200 && corrected.PreparationSeconds == 180 && corrected.FirstEntry.Hour == 15 &&
            corrected.Entries.Select(entry => entry.Index).SequenceEqual(Enumerable.Range(0, 6)),
            $"A clock corrected during the deployment gives a wrong duration: {corrected.TotalSeconds}.");

        // Downloads carry the clock of their moment: one before the change, one after it, and one whose time occurred twice.
        var shifted = DeploymentLogAnalysis.Parse(null, """
            {"Contents":[
              {"ContentName":"Before","StepName":"First","StartTime":"2026-12-18T16:01:10Z","EndTime":"2026-12-18T16:01:40Z","ElapsedSeconds":30,"TotalBytes":1,"SourceBytes":1},
              {"ContentName":"After","StepName":"Second","StartTime":"2026-12-18T15:10:00Z","EndTime":"2026-12-18T15:11:00Z","ElapsedSeconds":60,"TotalBytes":1,"SourceBytes":1},
              {"ContentName":"Twice","StepName":"Second","StartTime":"2026-12-18T16:01:10Z","EndTime":"2026-12-18T16:01:40Z","ElapsedSeconds":30,"TotalBytes":1,"SourceBytes":1}]}
            """, string.Concat(
            Entry("16:00:00", "Setting DEPLOYRROOT = 'C:\\_2P' (Public), was ''"),
            Entry("16:01:00", "Initializing step Name=First ID=00000000-0000-0000-0000-000000000001"),
            Entry("16:01:00", "Executing Lab TS - First"),
            Entry("16:01:50", "---------- Step Start ----------"),
            Entry("16:02:00", "Clock is about to change"),
            Entry("15:02:00", "Step result: Success"),
            Entry("15:02:00", "---------- Step End ----------"),
            Entry("15:05:00", "Initializing step Name=Second ID=00000000-0000-0000-0000-000000000002"),
            Entry("15:05:00", "Executing Lab TS - Second"),
            Entry("16:03:00", "---------- Step Start ----------"),
            Entry("16:04:00", "Step result: Success"),
            Entry("16:04:00", "---------- Step End ----------"),
            Entry("16:04:00", "Task sequence completed successfully.")));
        Check(string.Join(",", shifted.Downloads.Select(item => $"{item.ContentName} {item.StartTime:HH:mm:ss}")) == "Before 15:01:10,After 15:10:00,Twice 16:01:10" &&
            shifted.DownloadSeconds == 120, $"Downloads were not moved with the clock: {string.Join(",", shifted.Downloads.Select(item => $"{item.ContentName} {item.StartTime:HH:mm:ss}"))}, {shifted.DownloadSeconds}.");
    }

    private static void CheckInvalid(Action action, string message)
    {
        try { action(); }
        catch (InvalidDataException exception) when (exception.Message.Contains(message, StringComparison.Ordinal)) { return; }
        throw new InvalidOperationException($"Expected an error containing '{message}'.");
    }

    private static void Check(bool condition, string message)
    {
        if (!condition) throw new InvalidOperationException(message);
    }
}
