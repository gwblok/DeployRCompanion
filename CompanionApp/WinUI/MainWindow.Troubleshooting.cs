using System.Net;
using System.Net.Http;
using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.Windows.Storage.Pickers;

namespace DeployRCompanion;

public sealed partial class MainWindow
{
    public sealed record DiagnosticCheck(string Category, string Name, string Status, string Detail, string? AuthTestUri = null)
    {
        public string Heading => $"{Status} | {Category} | {Name}";
        public Visibility AuthTestVisibility => AuthTestUri is not null ? Visibility.Visible : Visibility.Collapsed;
        // Same palette as the connection indicator.
        public Microsoft.UI.Xaml.Media.SolidColorBrush StatusBrush => new(Status switch
        {
            "Pass" => Microsoft.UI.Colors.MediumSeaGreen,
            "Warning" => Microsoft.UI.Colors.Goldenrod,
            "Fail" => Microsoft.UI.Colors.IndianRed,
            _ => Microsoft.UI.Colors.Gray
        });
    }

    private sealed record DiagnosticReport(string Machine, DateTimeOffset CheckedAt, List<DiagnosticCheck> Checks);
    private static readonly string[] DiagnosticStatuses = ["Fail", "Warning", "Info", "Pass", "Skipped"];
    private static readonly int[] DiagnosticEventWindows = [1, 3, 7, 30];
    private readonly Dictionary<string, DiagnosticReport> diagnosticReports = [];
    private string troubleshootingScope = "Prerequisites";

    private static string? TroubleshootingScope(string? tag) => tag switch
    {
        "troubleshooting-prerequisites" => "Prerequisites",
        "troubleshooting-databases" => "Databases",
        "troubleshooting-boot" => "Boot",
        "troubleshooting-platformr" => "PlatformR",
        "troubleshooting-events" => "Events",
        _ => null
    };

    // Keep in sync with the categories emitted by CompanionTroubleshooting.ps1.
    private static string? DiagnosticScopeForCategory(string category) => category switch
    {
        "Services" or "Prerequisites" or "Network" or "StifleR integration" => "Prerequisites",
        "Database" or "Certificates" => "Databases",
        "Content" or "x64 boot images" => "Boot",
        "PlatformR licensing" or "PlatformR services" => "PlatformR",
        _ when category.EndsWith(" events", StringComparison.Ordinal) => "Events",
        _ => null
    };

    private int DiagnosticEventDays => DiagnosticEventWindows[Math.Clamp(TroubleshootingEventWindow.SelectedIndex, 0, DiagnosticEventWindows.Length - 1)];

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
            "PlatformR" => "Ready to check PlatformR licenses, online services, and every registered infrastructure service.",
            "Events" => "Ready to group recent warnings and errors from 2Pint event logs, .NET Runtime, application crashes, and 2Pint service failures.",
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
        TroubleshootingEventWindow.Visibility = troubleshootingScope == "Events" ? Visibility.Visible : Visibility.Collapsed;
        TroubleshootingEventWindow.IsEnabled = !busy;
        TroubleshootingResults.IsEnabled = !busy;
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

    private void TroubleshootingEventWindow_Changed(object sender, SelectionChangedEventArgs args)
    {
        if (loading || TroubleshootingResults is null || !diagnosticReports.Remove("Events")) return;
        if (troubleshootingScope == "Events")
        {
            ShowTroubleshootingResults();
            UpdateTroubleshootingActions();
        }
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
            string.Join(" | ", DiagnosticStatuses
                .Select(status => (status, count: report.Checks.Count(check => check.Status == status)))
                .Where(item => item.status != "Info" || item.count > 0)
                .Select(item => $"{item.status}: {item.count}"));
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
        return ParseDiagnosticReport(await RunOperationAsync("Troubleshooting", new { settings.Server, scope, eventDays = DiagnosticEventDays }, token));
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

    private async void TroubleshootingTestApiAuth_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async token =>
    {
        CaptureSettings();
        if (!UsingLocalServer || !AutomationEnvironment.IsAdministrator)
            throw new InvalidOperationException("Run Companion as administrator directly on the selected DeployR server.");

        var scope = troubleshootingScope;
        if (sender is not Button { DataContext: DiagnosticCheck check } ||
            diagnosticReports.GetValueOrDefault(scope) is not { } report || !report.Checks.Contains(check) ||
            !Uri.TryCreate(check.AuthTestUri, UriKind.Absolute, out var uri) || uri.Scheme != Uri.UriSchemeHttps ||
            string.IsNullOrEmpty(uri.Host) || uri.UserInfo.Length != 0 || uri.Query.Length != 0 || uri.Fragment.Length != 0)
            throw new InvalidOperationException("Run the prerequisites checks again to get a valid HTTPS API endpoint.");

        var credential = await PromptDiagnosticApiCredentialAsync(uri);
        if (credential is null) return;
        var result = await TestDiagnosticApiAsync(check, uri, credential, token);
        diagnosticReports[scope] = report with
        {
            Checks = report.Checks.Select(item => item == check ? result : item)
                .OrderBy(item => Array.IndexOf(DiagnosticStatuses, item.Status))
                .ThenBy(item => item.Category).ThenBy(item => item.Name).ToList()
        };
        TroubleshootingStatus.SelectedIndex = 0;
        ShowTroubleshootingResults();
    }, disconnectOnCancel: false);

    private async Task<NetworkCredential?> PromptDiagnosticApiCredentialAsync(Uri uri)
    {
        var username = new TextBox { Header = @"Windows username (DOMAIN\user or user@domain)" };
        var password = new PasswordBox { Header = "Password" };
        var content = new StackPanel { Spacing = 12 };
        content.Children.Add(new TextBlock
        {
            Text = $"Test read-only API access at {uri.GetLeftPart(UriPartial.Authority)}. Credentials are used only for this test and are not saved.",
            TextWrapping = TextWrapping.Wrap
        });
        content.Children.Add(username);
        content.Children.Add(password);
        var dialog = new ContentDialog
        {
            XamlRoot = Root.XamlRoot, RequestedTheme = Root.RequestedTheme, Title = "Sign in to test the StifleR API",
            Content = content, PrimaryButtonText = "Test API", CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Close, IsPrimaryButtonEnabled = false
        };
        void UpdateButton() => dialog.IsPrimaryButtonEnabled = !string.IsNullOrWhiteSpace(username.Text) && password.Password.Length > 0;
        username.TextChanged += (_, _) => UpdateButton();
        password.PasswordChanged += (_, _) => UpdateButton();
        dialogOpen = true;
        try
        {
            if (await dialog.ShowAsync() != ContentDialogResult.Primary) return null;
            var user = username.Text.Trim();
            var separator = user.IndexOf('\\');
            return separator < 0 ? new NetworkCredential(user, password.Password)
                : new NetworkCredential(user[(separator + 1)..], password.Password, user[..separator]);
        }
        finally
        {
            password.Password = "";
            dialogOpen = false;
        }
    }

    private static async Task<DiagnosticCheck> TestDiagnosticApiAsync(DiagnosticCheck check, Uri uri, NetworkCredential credential, CancellationToken token)
    {
        using var client = new HttpClient(new HttpClientHandler { AllowAutoRedirect = false, Credentials = credential })
        {
            Timeout = TimeSpan.FromSeconds(10)
        };
        DiagnosticCheck Warning(string detail) => check with { Status = "Warning", Detail = detail };
        try
        {
            using var response = await client.GetAsync(uri, token);
            if (response.StatusCode == HttpStatusCode.Unauthorized)
                return Warning("HTTP 401: Sign-in was not accepted. Check the Windows username and password.");
            if (response.StatusCode == HttpStatusCode.Forbidden)
                return Warning("HTTP 403: Access denied. Verify that the account has permission to read the StifleR API.");
            if (!response.IsSuccessStatusCode)
                return Warning($"The API test returned HTTP {(int)response.StatusCode}. Verify the configured API URL and server health.");
            using var stream = await response.Content.ReadAsStreamAsync(token);
            using var body = await JsonDocument.ParseAsync(stream, cancellationToken: token);
            if (body.RootElement.ValueKind != JsonValueKind.Array ||
                body.RootElement.EnumerateArray().Any(license => license.ValueKind != JsonValueKind.Object ||
                    !license.TryGetProperty("licenseType", out _)))
                return Warning("The endpoint did not return a license list. Verify the configured StifleR API URL.");
            return check with { Status = "Pass", Detail = $"Sign-in test passed: the license API at {uri.Authority} returned a license list.", AuthTestUri = null };
        }
        catch (JsonException)
        {
            return Warning("The endpoint did not return a JSON license list. Verify the configured StifleR API URL.");
        }
        catch (HttpRequestException)
        {
            return Warning($"Could not read the API at {uri.Authority}. Check the server, network, and TLS trust.");
        }
        catch (OperationCanceledException) when (!token.IsCancellationRequested)
        {
            return Warning($"The API request to {uri.Authority} timed out.");
        }
    }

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
        var lines = new[] { "DeployR Companion - Troubleshooting (full report)", $"Server: {report.Machine}", $"Checked: {report.CheckedAt:O}",
                $"Event log window: last {(DiagnosticEventDays == 1 ? "24 hours" : $"{DiagnosticEventDays} days")}" }
            .Concat(report.Checks.SelectMany(check => new[] { "", check.Heading, check.Detail }));
        await File.WriteAllLinesAsync(file.Path, lines, token);
        Notify("Troubleshooting report saved", file.Path, InfoBarSeverity.Success);
    }, disconnectOnCancel: false);
}
