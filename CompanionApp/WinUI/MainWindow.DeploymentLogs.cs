using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.Windows.Storage.Pickers;

namespace DeployRCompanion;

public sealed partial class MainWindow
{
    private const string DeploymentLogTagPrefix = "deployment-log:";
    private const int MaximumOpenDeploymentLogs = 8;
    private IReadOnlyList<DeploymentLogEntry> deploymentLogs = [];

    private static bool IsDeploymentLogTag(string? tag) => tag?.StartsWith(DeploymentLogTagPrefix, StringComparison.Ordinal) == true;

    /// <summary>Opened log sub-pages share the Deployment analysis help and PowerShell examples.</summary>
    private static string? NavigationPageTag(string? tag) => IsDeploymentLogTag(tag) ? "deployment-logs" : tag;

    private string DeploymentLogTitle(string? tag) =>
        DeploymentLogsNavigationItem.MenuItems.OfType<NavigationViewItem>().FirstOrDefault(item => Equals(item.Tag, tag))?.Content as string ?? "";

    private void ShowDeploymentLogPage(string? tag)
    {
        var detail = IsDeploymentLogTag(tag);
        DeploymentLogListPanel.Visibility = detail ? Visibility.Collapsed : Visibility.Visible;
        DeploymentLogFile.Visibility = detail ? Visibility.Visible : Visibility.Collapsed;
        if (!detail) DeploymentLogResults.Visibility = Visibility.Collapsed;
    }

    private async Task RefreshDeploymentLogListAsync() => await ExecuteAsync(async token =>
    {
        deploymentLogs = [];
        FilterDeploymentLogs();
        DeploymentLogFolder.Text = "Looking for deployment logs...";
        string? folder = null;
        try
        {
            folder = await Task.Run(DeploymentLogCatalog.FindLogsFolder, token);
            if (folder is null)
            {
                DeploymentLogFolder.Text = "DeployR is not installed on this computer, so there is no local Logs folder. Use Open another file to analyze a copied log ZIP or JSON file.";
                return;
            }
            if (!Directory.Exists(folder))
            {
                DeploymentLogFolder.Text = $"The DeployR Logs folder was not found: {folder}\nNo deployment logs have been uploaded yet, or the content location has moved.";
                return;
            }
            deploymentLogs = await Task.Run(() => DeploymentLogCatalog.List(folder), token);
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or InvalidDataException or System.Security.SecurityException)
        {
            DeploymentLogFolder.Text = $"Could not read the DeployR Logs folder{(folder is null ? "" : $" {folder}")}: {exception.Message}\nRun Companion as administrator, or use Open another file.";
            return;
        }
        FilterDeploymentLogs();
        DeploymentLogFolder.Text = deploymentLogs.Count == 0
            ? $"No deployment log ZIPs were found in {folder}. Logs are named yyyyMMdd_HHmmss_COMPUTERNAME.zip."
            : $"{deploymentLogs.Count} deployment log{(deploymentLogs.Count == 1 ? "" : "s")} in {folder}, newest first. Select one to analyze it.";
    }, disconnectOnCancel: false);

    private void FilterDeploymentLogs()
    {
        var filter = DeploymentLogSearch.Text.Trim();
        DeploymentLogList.ItemsSource = filter.Length == 0 ? deploymentLogs
            : deploymentLogs.Where(entry => entry.ComputerName.Contains(filter, StringComparison.OrdinalIgnoreCase)).ToList();
    }

    private void DeploymentLogSearch_TextChanged(object sender, TextChangedEventArgs args) => FilterDeploymentLogs();

    private async void DeploymentLogRefresh_Click(object sender, RoutedEventArgs args) => await RefreshDeploymentLogListAsync();

    private void DeploymentLogList_ItemClick(object sender, ItemClickEventArgs args)
    {
        if (args.ClickedItem is DeploymentLogEntry entry) OpenDeploymentLog(entry.FullPath, entry.Title);
    }

    private async void DeploymentLogOpen_Click(object sender, RoutedEventArgs args)
    {
        var picker = new FileOpenPicker(AppWindow.Id);
        picker.FileTypeFilter.Add(".zip");
        picker.FileTypeFilter.Add(".log");
        picker.FileTypeFilter.Add(".json");
        var file = await picker.PickSingleFileAsync();
        if (file is null) return;
        // DeployR.log and the JSON files share fixed names, so their folder identifies the deployment.
        var title = !Path.GetExtension(file.Path).Equals(".zip", StringComparison.OrdinalIgnoreCase)
            ? Path.GetFileName(Path.GetDirectoryName(file.Path)) is { Length: > 0 } folder ? folder : Path.GetFileNameWithoutExtension(file.Path)
            : Path.GetFileNameWithoutExtension(file.Path);
        OpenDeploymentLog(file.Path, title);
    }

    /// <summary>Adds (or reuses) a sub-page under Deployment analysis for the log and selects it.</summary>
    private void OpenDeploymentLog(string path, string title)
    {
        if (busy) return;
        var tag = DeploymentLogTagPrefix + Path.GetFullPath(path);
        var items = DeploymentLogsNavigationItem.MenuItems;
        var item = items.OfType<NavigationViewItem>().FirstOrDefault(existing => string.Equals(existing.Tag as string, tag, StringComparison.OrdinalIgnoreCase));
        if (item is null)
        {
            while (items.Count >= MaximumOpenDeploymentLogs) items.RemoveAt(0);
            item = new NavigationViewItem { Content = title, Tag = tag, Icon = new FontIcon { Glyph = "\uE8A5" } };
            ToolTipService.SetToolTip(item, path);
            Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(item, "DeploymentLogNav_" + title);
            items.Add(item);
        }
        DeploymentLogsNavigationItem.IsExpanded = true;
        Navigation.SelectedItem = item;
    }

    private async Task ShowDeploymentLogAsync(string tag) => await ExecuteAsync(async token =>
    {
        var path = tag[DeploymentLogTagPrefix.Length..];
        DeploymentLogResults.Visibility = Visibility.Collapsed;
        DeploymentLogFile.Text = $"Reading {path}...";
        try
        {
            var analysis = await Task.Run(() => DeploymentLogAnalysis.Load(path), token);
            DeploymentLogFile.Text = path;
            DeploymentLogResults.Show(analysis);
            DeploymentLogResults.Visibility = Visibility.Visible;
        }
        catch (Exception exception) when (exception is not OperationCanceledException)
        {
            DeploymentLogFile.Text = $"Could not analyze {path}: {exception.Message}";
            throw;
        }
    }, disconnectOnCancel: false);
}
