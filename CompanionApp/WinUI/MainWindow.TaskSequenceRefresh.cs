using System.Text;
using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace DeployRCompanion;

public sealed partial class MainWindow
{
    // Catalog steps keep their script inside each task-sequence step, so re-importing a definition does not change existing task sequences.
    private async void TaskSequenceRefresh_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async token =>
    {
        if (!File.Exists(store.CatalogPath)) throw new InvalidOperationException("Refresh the catalog first.");
        CaptureSettings();
        var request = new { settings.Server, settings.ModulePath, manifestPath = store.CatalogPath };
        var result = await RunOperationAsync("TaskSequenceRefreshScan", request, token, GetConnectionPasscode());
        var scan = result.Deserialize<TaskSequenceRefreshScan>(CompanionJson.Options)
            ?? throw new InvalidDataException("The task-sequence scan returned no result.");
        var warnings = scan.Warnings.Count == 0 ? "" : $"\n\nNot changed:\n{string.Join("\n", scan.Warnings)}";
        var writable = scan.TaskSequences.Where(sequence => !sequence.ReadOnly).ToList();
        if (writable.Count == 0)
        {
            var reason = scan.Definitions == 0 ? "No catalog step definitions are on this server."
                : "Every task-sequence step made from a catalog step definition is already up to date.";
            if (scan.TaskSequences.Count > 0) reason = "Only read-only task sequences have steps to refresh; they are left as they are.";
            Notify("Nothing to refresh", reason + warnings, InfoBarSeverity.Informational);
            return;
        }

        var summary = new StringBuilder();
        summary.AppendLine("Hidden scripts are replaced with the version from the step definition on the server, and missing options get their default. Values you set are kept.");
        summary.AppendLine("Each task sequence is backed up before it changes.");
        foreach (var sequence in scan.TaskSequences)
        {
            summary.AppendLine().AppendLine(sequence.ReadOnly ? $"{sequence.Name} (read-only, skipped)" : sequence.Name);
            foreach (var version in sequence.Versions)
                foreach (var change in version.Changes)
                    summary.AppendLine($"  Version {version.VersionNo}: {change}");
        }
        if (await AskAsync($"Refresh {writable.Count} task sequence(s)?", summary.ToString().TrimEnd() + warnings, "Refresh") != ContentDialogResult.Primary) return;

        var backupRoot = Path.Combine(store.DataRoot, "TaskSequenceBackups");
        var applied = await RunOperationAsync("TaskSequenceRefreshApply",
            new { settings.Server, settings.ModulePath, manifestPath = store.CatalogPath, scan.Fingerprint, backupRoot, confirmed = true }, token);
        var outcome = applied.Deserialize<TaskSequenceRefreshOutcome>(CompanionJson.Options)
            ?? throw new InvalidDataException("The task-sequence refresh returned no result.");
        var failures = outcome.Results.Where(item => item.Status == "Failed").Select(item => $"{item.Name}: {item.Message}").ToList();
        var message = $"Updated: {outcome.Updated}, failed: {outcome.Failed}, skipped: {outcome.Skipped}." +
            (outcome.BackupFolder is { Length: > 0 } folder ? $"\nBackups: {folder}" : "") +
            (failures.Count > 0 ? $"\n{string.Join("\n", failures)}" : "");
        Notify("Task sequences refreshed", message, outcome.Failed > 0 ? InfoBarSeverity.Warning : InfoBarSeverity.Success);
        ActivityDrawer.IsExpanded = true;
    });
}

internal sealed record TaskSequenceRefreshScan(string Fingerprint, int Definitions, List<string> Warnings, List<TaskSequenceRefreshSequence> TaskSequences);
internal sealed record TaskSequenceRefreshSequence(string Id, string Name, bool ReadOnly, List<TaskSequenceRefreshVersion> Versions);
internal sealed record TaskSequenceRefreshVersion(long VersionNo, List<string> Changes);
internal sealed record TaskSequenceRefreshOutcome(string? BackupFolder, int Updated, int Failed, int Skipped, List<TaskSequenceRefreshItem> Results);
internal sealed record TaskSequenceRefreshItem(string Id, string Name, string Status, string Message);
