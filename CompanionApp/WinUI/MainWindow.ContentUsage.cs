using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace DeployRCompanion;

public sealed partial class MainWindow
{
    private Dictionary<string, ContentUsage>? contentUsage;
    private DateTimeOffset contentUsageScannedAt;

    private void UpdateContentUsageActions()
    {
        ServerUsageBar.Visibility = serverSection == "content" ? Visibility.Visible : Visibility.Collapsed;
        ContentUsageScanButton.IsEnabled = connected && !busy && serverSection == "content";
        ContentUsageFilter.IsEnabled = !busy && contentUsage is not null;
        ContentUsageStatus.Text = contentUsage is null
            ? "Scan the server to see which content items are not used. Nothing is changed."
            : $"{ContentUsageScan.Summarize(contentUsage.Values)} Scanned at {contentUsageScannedAt.ToLocalTime():t}.";
    }

    private void SetContentUsage(Dictionary<string, ContentUsage>? usage)
    {
        contentUsage = usage;
        foreach (var item in serverItems) item.Usage = usage?.GetValueOrDefault(item.Id);
        if (usage is null) ContentUsageFilter.SelectedIndex = 0;
        UpdateContentUsageActions();
    }

    private bool MatchesUsageFilter(ServerInventoryItem item) =>
        serverSection != "content" || (string)((ComboBoxItem)ContentUsageFilter.SelectedItem).Tag is not { } state ||
        state == "All" || item.Usage?.State == state;

    private void ShowContentUsage(ServerInventoryItem item)
    {
        var usage = serverSection == "content" ? contentUsage?.GetValueOrDefault(item.Id) : null;
        ServerDetailUsage.Text = usage?.Details ?? "";
        ServerDetailUsage.Visibility = usage is null ? Visibility.Collapsed : Visibility.Visible;
    }

    private void ContentUsageFilter_Changed(object sender, SelectionChangedEventArgs args) => FilterServerInventory();

    private async void ContentUsageScan_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async token =>
    {
        if (!connected || serverSection != "content") throw new InvalidOperationException("Connect and open Content items before scanning.");
        // Reload the list first so the rows and the scan describe the same server state.
        await RefreshServerInventoryAsync(token);
        var result = await RunOperationAsync("ContentUsage", new { settings.Server, settings.ModulePath }, token);
        var scan = result.Deserialize<ContentUsageScan>(CompanionJson.Options)
            ?? throw new InvalidDataException("The content usage scan is invalid.");
        contentUsageScannedAt = DateTimeOffset.Now;
        SetContentUsage(scan.ById());
        FilterServerInventory();
    });
}
