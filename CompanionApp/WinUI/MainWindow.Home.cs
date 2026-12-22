using System.Runtime.InteropServices;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace DeployRCompanion;

public sealed partial class MainWindow
{
    private string? homeAutomationAttention;
    private DateTime? productLastChecked;

    private void UpdateHomeStatus()
    {
        var local = UsingLocalServer;
        var profile = settings.ServerProfiles.Single(profile => profile.Id == settings.SelectedServerProfileId);
        HomeServerName.Text = ServerConnectionDiagnostics.Hostname(settings.Server, profile.Name);
        ToolTipService.SetToolTip(HomeServerName, $"Profile: {profile.Name}");
        HomeServerUrl.Text = IsEmptyUrl(settings.Server) ? "No server configured. Open Connection settings to get started." : settings.Server;
        HomeServerLocation.Text = local ? "Local DeployR server" : "Remote connection";
        HomeConnectionStatus.Text = connected ? "Connected" : connectionDiagnostic ?? "Not connected - select Connect to browse and upload server content.";
        var sourceRepo = SourceRepoBox.Text.Trim();
        HomeStorage.Text = sourceRepo.Length > 0
            ? local
                ? $"Preferred download SourceRepo: {sourceRepo}\nDownloads fall back to ProgramData if this folder is unavailable or not writable."
                : $"Server SourceRepo: {sourceRepo}\nRemote downloads use this computer's ProgramData, not the server's SourceRepo."
            : "SourceRepo is not configured. Downloads use ProgramData. Set SourceRepo in Settings and select Save settings to keep it.";
        HomeStorage.Text += $"\nApp settings, logs, and download fallback: {store.DataRoot}";
        HomeContent.IsEnabled = connected && !busy;
        HomeReviewUpdates.IsEnabled = local && !busy;
        HomeAutomationOpen.IsEnabled = local && !busy;
        var products = ProductUpdatesList.ItemsSource as List<ProductUpdateRow>;
        HomeUpdatesDetails.ItemsSource = local ? products : null;
        var available = products?.Count(product => product.CanUpgrade) ?? 0;
        var fromZip = products?.Count(product => product.CanUpgrade && product.Source == "Local ZIP") ?? 0;
        HomeUpdatesSummary.Text = !local
            ? "Available only when Companion is running directly on the selected DeployR server. Remote update checks are not supported."
            : productCheckCancellation is not null && !productCheckCancellation.IsCancellationRequested
                ? "Checking installed and online versions..."
                : productCheckIncomplete
                    ? "Version check incomplete. Review the error and update logs under Product updates, then refresh to retry."
                    : products is null
                        ? "Versions have not been checked."
                        : available > 0
                            ? $"{available} product update(s) available{(fromZip > 0 ? $" ({fromZip} from a local ZIP)" : "")}. Review installed and available versions before upgrading."
                            : "\u2713 All installed products are up to date.";
        var upToDate = local && products is not null && available == 0 && !productCheckIncomplete && productCheckCancellation is null;
        var hasUpdates = local && products is not null && available > 0;
        if (upToDate || hasUpdates)
            HomeUpdatesSummary.Foreground = (Microsoft.UI.Xaml.Media.Brush)Application.Current.Resources[
                upToDate ? "SystemFillColorSuccessBrush" : "AccentTextFillColorPrimaryBrush"];
        else
            HomeUpdatesSummary.ClearValue(TextBlock.ForegroundProperty);
        HomeReviewUpdates.Content = hasUpdates ? "Review updates" : "Open Product updates";
        HomeReviewUpdates.Style = hasUpdates ? (Style)Application.Current.Resources["AccentButtonStyle"] : null;
        HomeUpdatesCheckedAt.Text = !local
            ? "Connect locally on the server to compare installed and online versions."
            : productLastChecked is { } checkedAt && !productCheckIncomplete
                ? $"Last checked: {checkedAt:g}.{(hasUpdates ? " Select Review updates to see the upgrade." : "")}"
                : ProductCheckedAt.Text;
        var attention = new List<string>();
        if (!connected) attention.Add("Connect to your selected server to browse its content and create or update applications.");
        if (!connected && connectionDiagnostic is not null) attention.Add(connectionDiagnostic);
        if (registryWarning is not null) attention.Add(registryWarning);
        if (!connected && passcodeWarning is not null) attention.Add(passcodeWarning);
        if (VersionText.Text.StartsWith("Client unavailable:", StringComparison.Ordinal)) attention.Add(VersionText.Text);
        if (local)
        {
            if (productCheckIncomplete && productCheckCancellation is null) attention.Add("The product version check did not complete. Review the error and update logs under Product updates.");
            else if (available > 0) attention.Add($"{available} installed product(s) have updates available. Select Review updates.");
            // A ZIP is still offered when the online check fails, but a newer online release could be missed.
            foreach (var product in products?.Where(product => product.Error.Length == 0 && product.OnlineError.Length > 0) ?? [])
                attention.Add($"{product.Name}: the online release check failed, so a newer online release may exist. The update shown comes from a local ZIP.");
            if (homeAutomationAttention is not null) attention.Add(homeAutomationAttention);
        }
        HomeAttention.Text = attention.Count == 0 ? "No outstanding alerts from the last checks." : string.Join(Environment.NewLine, attention.Select(message => $"- {message}"));
    }

    private async Task RefreshHomeAsync(CancellationToken token, bool checkUpdates = false)
    {
        CaptureSettings();
        homeAutomationAttention = null;
        HomeAutomationRecent.Text = "";
        UpdateHomeStatus();
        if (!UsingLocalServer)
        {
            HomeAutomationSummary.Text = "Run Companion directly on the selected DeployR server to view its Scheduled Tasks, recent results, and logs.";
            return;
        }
        try
        {
            AutomationEnvironment.RequireSecureData();
            var snapshot = await ReadAutomationSnapshotAsync(token);
            var tasks = snapshot.tasks.Where(task => snapshot.jobs.Any(job => job.Id == task.Id)).ToList();
            HomeAutomationSummary.Text = $"{snapshot.jobs.Count} saved job(s), {tasks.Count(task => task.Enabled)} enabled, {tasks.Count(task => task.Running)} running.";
            var recent = snapshot.runs.Where(run => run.Kind == "Update").Take(5).ToList();
            HomeAutomationRecent.Text = recent.Count == 0 ? "No recorded application update runs." : string.Join(Environment.NewLine + Environment.NewLine, recent.Select(run => run.Summary));
            var failures = snapshot.runs.Count(run => run.Kind == "Update" && run.Started >= DateTimeOffset.UtcNow.AddDays(-7) &&
                (run.Outcome is "Failed" or "Partial failure" || run.Outcome.StartsWith("Interrupted", StringComparison.Ordinal)));
            if (failures > 0) homeAutomationAttention = $"{failures} failed or interrupted automation run(s) in the last 7 days. Open Scheduled Tasks and logs.";
            if (snapshot.jobs.Any(job => !tasks.Any(task => task.Id == job.Id)))
                homeAutomationAttention = string.Join(Environment.NewLine, new[] { homeAutomationAttention, "One or more saved jobs have no scheduled task. Re-save those jobs in Scheduled Tasks." }.Where(message => message is not null));
            var oldRunners = snapshot.runnerWarnings.Count(pair => pair.Value is not null);
            if (oldRunners > 0)
                homeAutomationAttention = string.Join(Environment.NewLine, new[] { homeAutomationAttention, $"{OldRunnerSummary(oldRunners)} in Scheduled Tasks." }.Where(message => message is not null));
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or InvalidOperationException or
            System.Text.Json.JsonException or System.Security.SecurityException or COMException)
        {
            HomeAutomationSummary.Text = $"Automation reports unavailable: {exception.Message}";
            homeAutomationAttention = $"Automation: {exception.Message}";
            ActivityBox.Text += $"\nERROR: Home automation refresh: {exception.Message}";
            Notify("Home automation refresh failed", exception.Message, InfoBarSeverity.Error);
        }
        UpdateHomeStatus();
        if (checkUpdates || (ProductUpdatesList.ItemsSource is null && !productCheckIncomplete))
            StartProductCheck();
    }

    private async void HomeRefresh_Click(object sender, RoutedEventArgs args) =>
        await ExecuteAsync(token => RefreshHomeAsync(token, checkUpdates: true));

    private void HomeNavigate_Click(object sender, RoutedEventArgs args)
    {
        var tag = (string)((Button)sender).Tag;
        if (tag is "applications" or "office")
        {
            ApplicationsNavigationItem.IsExpanded = true;
            Navigation.SelectedItem = tag == "office" ? OfficeNavigationItem : CustomApplicationsNavigationItem;
            return;
        }
        Navigation.SelectedItem = tag == "settings" ? Navigation.SettingsItem :
            Navigation.MenuItems.OfType<NavigationViewItem>().Single(item => item.Tag is string value && value == tag);
    }
}
