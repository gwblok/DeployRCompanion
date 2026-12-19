using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.Windows.Storage.Pickers;

namespace DeployRCompanion;

public sealed partial class MainWindow
{
    public sealed record DiagnosticCheck(string Category, string Name, string Status, string Detail)
    {
        public string Heading => $"{Status} | {Category} | {Name}";
    }

    private sealed record DiagnosticReport(string Machine, DateTimeOffset CheckedAt, List<DiagnosticCheck> Checks);
    private static readonly string[] DiagnosticStatuses = ["Fail", "Warning", "Pass", "Skipped"];
    private readonly Dictionary<string, DiagnosticReport> diagnosticReports = [];
    private string troubleshootingScope = "Prerequisites";

    private static string? TroubleshootingScope(string? tag) => tag switch
    {
        "troubleshooting-prerequisites" => "Prerequisites",
        "troubleshooting-databases" => "Databases",
        "troubleshooting-boot" => "Boot",
        _ => null
    };

    // Keep in sync with the categories emitted by CompanionTroubleshooting.ps1.
    private static string? DiagnosticScopeForCategory(string category) => category switch
    {
        "Services" or "Prerequisites" or "Network" or "StifleR integration" => "Prerequisites",
        "Database" or "Certificates" => "Databases",
        "Content" or "x64 boot images" => "Boot",
        _ => null
    };

    private void UpdateTroubleshootingActions(string? tag = null)
    {
        if (loading) return;
        if (TroubleshootingScope(tag) is { } scope && scope != troubleshootingScope)
        {
            troubleshootingScope = scope;
            TroubleshootingStatus.SelectedIndex = 0;
            ShowTroubleshootingResults();
        }
        var local = UsingLocalServer;
        var ready = troubleshootingScope switch
        {
            "Databases" => "Ready to check database connections and certificates.",
            "Boot" => connected
                ? "The local DeployR server is connected. Ready to check content and x64 boot images."
                : "Content checks are available. Connect to the local DeployR server to include x64 boot images and their assigned content.",
            _ => "Ready to check services, prerequisites, network, and StifleR integration."
        };
        TroubleshootingAvailability.Text = !local
            ? "Troubleshooting requires Companion to be running directly on the selected DeployR server."
            : !AutomationEnvironment.IsAdministrator
                ? "Restart Companion as administrator to run checks on this DeployR server."
                : ready;
        var report = diagnosticReports.GetValueOrDefault(troubleshootingScope);
        TroubleshootingRun.IsEnabled = !busy && local && AutomationEnvironment.IsAdministrator;
        TroubleshootingExport.IsEnabled = !busy && local && AutomationEnvironment.IsAdministrator;
        TroubleshootingStatus.IsEnabled = !busy && local && report is not null;
        if (!local && diagnosticReports.Count > 0)
        {
            diagnosticReports.Clear();
            ShowTroubleshootingResults();
        }
    }

    private void TroubleshootingStatus_Changed(object sender, SelectionChangedEventArgs args)
    {
        if (!loading && TroubleshootingResults is not null) ShowTroubleshootingResults();
    }

    private void ShowTroubleshootingResults()
    {
        if (diagnosticReports.GetValueOrDefault(troubleshootingScope) is not { } report)
        {
            TroubleshootingSummary.Text = "Checks have not been run.";
            TroubleshootingResults.ItemsSource = null;
            return;
        }
        var filter = TroubleshootingStatus.SelectedIndex;
        TroubleshootingResults.ItemsSource = report.Checks
            .Where(check => filter <= 0 || check.Status == DiagnosticStatuses[filter - 1])
            .ToList();
        TroubleshootingSummary.Text = $"{report.Machine} | {report.CheckedAt.ToLocalTime():g} | " +
            string.Join(" | ", DiagnosticStatuses.Select(status => $"{status}: {report.Checks.Count(check => check.Status == status)}"));
    }

    private static DiagnosticReport ParseDiagnosticReport(JsonNode? result)
    {
        var report = result?.Deserialize<DiagnosticReport>(CompanionJson.Options);
        if (report is null || string.IsNullOrWhiteSpace(report.Machine) || report.CheckedAt == default ||
            report.Checks is not { Count: > 0 } || report.Checks.Any(check => check is null ||
                !DiagnosticStatuses.Contains(check.Status) || string.IsNullOrWhiteSpace(check.Category) ||
                string.IsNullOrWhiteSpace(check.Name) || string.IsNullOrWhiteSpace(check.Detail)))
            throw new InvalidDataException("Troubleshooting returned incomplete check results.");
        return report with
        {
            Checks = report.Checks.OrderBy(check => Array.IndexOf(DiagnosticStatuses, check.Status))
                .ThenBy(check => check.Category).ThenBy(check => check.Name).ToList()
        };
    }

    private async Task<DiagnosticReport> RunTroubleshootingAsync(string scope, CancellationToken token)
    {
        CaptureSettings();
        if (!UsingLocalServer || !AutomationEnvironment.IsAdministrator)
            throw new InvalidOperationException("Run Companion as administrator directly on the selected DeployR server.");
        return ParseDiagnosticReport(await RunOperationAsync("Troubleshooting", new { settings.Server, scope }, token));
    }

    private async void TroubleshootingRun_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async token =>
    {
        var scope = troubleshootingScope;
        diagnosticReports.Remove(scope);
        TroubleshootingStatus.SelectedIndex = 0;
        ShowTroubleshootingResults();
        TroubleshootingSummary.Text = "Running checks on the local DeployR server...";
        try
        {
            diagnosticReports[scope] = await RunTroubleshootingAsync(scope, token);
        }
        finally
        {
            if (scope == troubleshootingScope)
            {
                ShowTroubleshootingResults();
                if (!diagnosticReports.ContainsKey(scope))
                    TroubleshootingSummary.Text = "Checks did not finish. Run checks to try again.";
            }
        }
    }, disconnectOnCancel: false);

    private async void TroubleshootingExport_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async token =>
    {
        if (!UsingLocalServer || !AutomationEnvironment.IsAdministrator)
            throw new InvalidOperationException("Run Companion as administrator directly on the selected DeployR server.");
        var picker = new FileSavePicker(AppWindow.Id) { SuggestedFileName = $"DeployR-Troubleshooting-{DateTime.Now:yyyyMMdd-HHmmss}" };
        picker.FileTypeChoices.Add("Text report", [".txt"]);
        var file = await picker.PickSaveFileAsync();
        if (file is null) return;
        TroubleshootingSummary.Text = "Running all troubleshooting checks for the full report...";
        DiagnosticReport report;
        try
        {
            report = await RunTroubleshootingAsync("All", token);
        }
        finally
        {
            ShowTroubleshootingResults();
        }
        foreach (var group in report.Checks.GroupBy(check => DiagnosticScopeForCategory(check.Category)))
            if (group.Key is not null) diagnosticReports[group.Key] = report with { Checks = group.ToList() };
        ShowTroubleshootingResults();
        UpdateTroubleshootingActions();
        var lines = new[] { "DeployR Companion - Troubleshooting (full report)", $"Server: {report.Machine}", $"Checked: {report.CheckedAt:O}" }
            .Concat(report.Checks.SelectMany(check => new[] { "", check.Heading, check.Detail }));
        await File.WriteAllLinesAsync(file.Path, lines, token);
        Notify("Troubleshooting report saved", file.Path, InfoBarSeverity.Success);
    }, disconnectOnCancel: false);
}
