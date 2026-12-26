using System.Diagnostics;
using System.IO.Compression;
using DeployRCompanion;

internal static class OsdHistoryTests
{
    internal static void Run(string steps, string downloads)
    {
        CheckOutput();
        CheckRetry();
        CheckProgress();
        var root = Path.Combine(Path.GetTempPath(), $"DeployRCompanionOsdTests-{Guid.NewGuid():N}");
        var logs = Path.Combine(root, "Logs");
        Directory.CreateDirectory(logs);
        try
        {
            void Log(string name, string stepJson)
            {
                using var zip = ZipFile.Open(Path.Combine(logs, name + ".zip"), ZipArchiveMode.Create);
                foreach (var (file, text) in new[] { ("DeployR-StepResults.json", stepJson), ("DeployR-DownloadStats.json", downloads), ("Other/setup.log", "not kept") })
                {
                    using var writer = new StreamWriter(zip.CreateEntry(file).Open());
                    writer.Write(text);
                }
            }
            Log("20261201_100000_PC01", steps);
            Log("20261101_100000_PC02", steps.Replace("\"Status\":\"Success\"", "\"Status\":\"Failed\""));
            Log("20250101_100000_OLD", steps);
            File.WriteAllText(Path.Combine(logs, "20261202_100000_BROKEN.zip"), "not a zip");
            File.WriteAllText(Path.Combine(logs, "Sync.log"), "ignored");
            var before = Directory.GetFiles(logs).ToDictionary(path => path, File.GetLastWriteTimeUtc);
            var now = new DateTime(2026, 12, 26, 12, 0, 0);
            var history = new OsdHistory(Path.Combine(root, "History"));
            var months = new OsdHistorySettings { Retention = "Months", RetentionMonths = 12 };

            var first = history.Collect(logs, months, now, CancellationToken.None);
            Check(first.Added == 2 && first.Removed == 0 && first.Problems.Count == 1 && first.Problems[0].Contains("BROKEN"), "Collection did not skip only old and damaged logs.");
            var records = history.Load();
            Check(records.Select(record => record.ComputerName).SequenceEqual(["PC01", "PC02"]), "Saved deployments are not listed newest first.");
            var run = records[0];
            Check(run is { Succeeded: true, Seconds: 1800, TaskSequence: "Test sequence", FailedStep: "Install certificate", HasDownloads: true } &&
                run.TotalBytes == 5_600_000_000 && run.StartedBy == "", "The saved summary is wrong.");
            Check(records[1].Failed && DeploymentLogAnalysis.Load(run.LogPath).TotalSeconds == 1800, "A saved log cannot be opened.");
            using (var zip = ZipFile.OpenRead(run.LogPath)) Check(zip.Entries.Count == 2, "The copy holds files the history does not need.");
            Check(history.Collect(logs, months, now, CancellationToken.None).Added == 0, "A saved deployment was collected twice.");

            var summary = OsdHistorySummary.Of(records);
            Check(summary is { Total: 2, Succeeded: 1, Failed: 1, Other: 0, AverageSeconds: 1800 }, "The overview counts are wrong.");
            Check(OsdHistorySummary.Of([]).AverageSeconds == 0, "An empty overview failed.");
            foreach (var column in OsdHistoryColumn.All) _ = column.Value(run);
            Check(OsdHistoryColumn.All.Select(column => column.Key).Distinct().Count() == OsdHistoryColumn.All.Count, "Report column keys repeat.");

            Check(months.Columns.All(key => OsdHistoryColumn.All.Any(column => column.Key == key)), "A default column does not exist.");

            // A damaged summary is saved again while DeployR still has the log.
            File.WriteAllText(Path.ChangeExtension(run.LogPath, ".json"), "{");
            Check(history.Load().Count == 1 && history.Collect(logs, months, now, CancellationToken.None).Added == 1 && history.Load().Count == 2, "A damaged summary was not repaired.");

            // So is a deployment whose log copy is missing.
            var lost = new List<string>();
            File.Delete(run.LogPath);
            Check(history.Load(lost).Count == 1 && lost.Count == 1 && history.Collect(logs, months, now, CancellationToken.None).Added == 1 &&
                File.Exists(run.LogPath) && history.Load().Count == 2, "A missing log copy was not collected again.");

            Check(history.Collect(logs, months, now.AddMonths(10).AddDays(20), CancellationToken.None).Removed == 1 && history.Load().Single().ComputerName == "PC01",
                "The time limit removed the wrong deployment.");
            Check(history.Collect(logs, new OsdHistorySettings { Retention = "All" }, now, CancellationToken.None).Added == 2, "Keeping everything did not collect older logs.");

            // Pad the copies so the 1 MB limit applies, then check they are not collected again.
            foreach (var record in history.Load()) File.WriteAllBytes(record.LogPath, new byte[700 * 1024]);
            var size = new OsdHistorySettings { Retention = "Size", RetentionMegabytes = 1 };
            Check(history.ApplyRetention(size, now) == 2 && history.Load().Single().ComputerName == "PC01", "The size limit did not keep the newest deployment.");
            Check(history.Collect(logs, size, now, CancellationToken.None) is { Added: 0, Removed: 0 }, "Deployments removed by size were collected again.");
            Check(history.Collect(logs, new OsdHistorySettings { Retention = "Size", RetentionMegabytes = 50 }, now, CancellationToken.None).Added == 2, "A larger size limit did not collect older logs.");
            Check(!Directory.EnumerateFiles(history.Folder, "*.tmp").Any(), "Temporary files were left behind.");
            Check(before.All(file => File.GetLastWriteTimeUtc(file.Key) == file.Value) && Directory.GetFiles(logs).Length == before.Count, "DeployR's own logs were changed.");

            foreach (var invalid in new[] { new OsdHistorySettings { Retention = "Days" }, new OsdHistorySettings { RetentionMonths = 0 }, new OsdHistorySettings { RetentionMegabytes = -1 } })
                Rejects<InvalidDataException>(invalid.Validate);
        }
        finally { Directory.Delete(root, recursive: true); }
        Console.WriteLine("PASS: OSD history collection, report, limits, and repair; plain worker output; upgrade retry selection");
    }

    private static void CheckOutput()
    {
        Check(WorkerOutput.Plain("\u001b[33;1mWARNING: Waiting [1]\u001b[0m") == "WARNING: Waiting [1]", "Color codes were not removed.");
        var start = new ProcessStartInfo("pwsh.exe") { CreateNoWindow = true, RedirectStandardOutput = true, StandardOutputEncoding = WorkerOutput.ConsoleEncoding };
        foreach (var argument in new[] { "-NoProfile", "-NonInteractive", "-Command", "Write-Warning ('Service ' + [char]0xE9)" }) start.ArgumentList.Add(argument);
        using var process = Process.Start(start)!;
        var line = process.StandardOutput.ReadToEnd().Trim();
        process.WaitForExit();
        // A console code page without this letter replaces it with a plain one, never with an unreadable character.
        Check(WorkerOutput.Plain(line) is "WARNING: Service é" or "WARNING: Service e", $"PowerShell output is not readable: {line}");
    }

    private static void CheckRetry()
    {
        ProductUpgradeTarget Target(string id, string state = "1", bool canUpgrade = true, string version = "2.0", string error = "") =>
            new(id, id, version, "Current", state, "Local ZIP", "hash", canUpgrade, error);
        ProductUpgradeTarget[] reviewed = [Target("StifleR"), Target("DeployR")];
        var left = ProductUpgradeRetry.Remaining(reviewed, [Target("StifleR", "partly"), Target("DeployR")]);
        Check(left.Select(item => item.InstalledState).SequenceEqual(["partly", "1"]), "A retry did not use the current installed state.");
        Rejects<InvalidOperationException>(() => ProductUpgradeRetry.Remaining(reviewed, [Target("StifleR"), Target("DeployR", version: "3.0")]));
        Rejects<InvalidOperationException>(() => ProductUpgradeRetry.Remaining(reviewed, [Target("StifleR"), Target("DeployR") with { ZipFingerprint = "other" }]));
        Rejects<InvalidOperationException>(() => ProductUpgradeRetry.Remaining(reviewed, [Target("StifleR"), Target("DeployR", canUpgrade: false, error: "offline")]));
        Rejects<InvalidOperationException>(() => ProductUpgradeRetry.Remaining(reviewed, [Target("StifleR", canUpgrade: false), Target("DeployR", canUpgrade: false)]));
    }

    private static void CheckProgress()
    {
        var folder = Directory.CreateTempSubdirectory("DeployRCompanionProgress");
        try
        {
            Check(ProductUpgradeProgress.Read(folder.FullName).Products.Count == 0, "A missing progress file was not empty progress.");
            var file = Path.Combine(folder.FullName, "upgrade-progress.json");
            File.WriteAllText(file, "{\"services\":[\"StifleRServer\"],\"products\":[\"StifleRServer\"]}");
            Check(ProductUpgradeProgress.Read(folder.FullName) is { Products: ["StifleRServer"], Services: ["StifleRServer"] }, "The upgrade progress was not read.");
            File.WriteAllText(file, "{\"services\":null}");
            Rejects<InvalidDataException>(() => ProductUpgradeProgress.Read(folder.FullName));
        }
        finally { folder.Delete(recursive: true); }
    }

    private static void Rejects<T>(Action action) where T : Exception
    {
        try { action(); }
        catch (T) { return; }
        throw new InvalidOperationException($"Expected {typeof(T).Name}.");
    }

    private static void Check(bool condition, string message)
    {
        if (!condition) throw new InvalidOperationException(message);
    }
}
