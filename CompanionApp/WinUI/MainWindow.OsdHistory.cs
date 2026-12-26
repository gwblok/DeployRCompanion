using System.Diagnostics;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace DeployRCompanion;

public sealed partial class MainWindow
{
    private IReadOnlyList<OsdRecord> osdRecords = [];
    private List<OsdHistoryColumn> osdColumns = [];
    private bool osdCollecting;

    private OsdHistory OsdHistoryStore => new(Path.Combine(store.DataRoot, "OSDHistory"));

    private void InitializeOsdHistory()
    {
        var saved = settings.OsdHistory;
        OsdCollectAtStartup.IsChecked = saved.CollectAtStartup;
        OsdRetention.SelectedIndex = saved.Retention switch { "Size" => 1, "All" => 2, _ => 0 };
        ShowOsdRetentionValue();
        foreach (var column in OsdHistoryColumn.All)
        {
            var box = new CheckBox { Content = column.Header, Tag = column.Key, IsChecked = saved.Columns.Contains(column.Key) };
            AutomationProperties.SetAutomationId(box, $"OsdColumn_{column.Key}");
            box.Click += OsdColumn_Click;
            OsdColumnChoices.Children.Add(box);
        }
    }

    private string SelectedOsdRetention => (string)((ComboBoxItem)OsdRetention.SelectedItem).Tag;

    private void ShowOsdRetentionValue()
    {
        var retention = SelectedOsdRetention;
        OsdRetentionValue.Visibility = retention == "All" ? Visibility.Collapsed : Visibility.Visible;
        OsdRetentionValue.Header = retention == "Size" ? "Size in MB" : "Months";
        OsdRetentionValue.Text = (retention == "Size" ? settings.OsdHistory.RetentionMegabytes : settings.OsdHistory.RetentionMonths).ToString();
    }

    private void OsdRetention_Changed(object sender, SelectionChangedEventArgs args)
    {
        if (!loading) ShowOsdRetentionValue();
    }

    private void CaptureOsdHistorySettings()
    {
        var retention = SelectedOsdRetention;
        var changed = new OsdHistorySettings
        {
            CollectAtStartup = OsdCollectAtStartup.IsChecked == true, Retention = retention,
            RetentionMonths = settings.OsdHistory.RetentionMonths, RetentionMegabytes = settings.OsdHistory.RetentionMegabytes,
            Columns = settings.OsdHistory.Columns
        };
        if (retention != "All")
        {
            if (!int.TryParse(OsdRetentionValue.Text.Trim(), out var value))
                throw new InvalidDataException($"Enter a whole number for the OSD history {(retention == "Size" ? "size in MB" : "months")}.");
            if (retention == "Size") changed.RetentionMegabytes = value;
            else changed.RetentionMonths = value;
        }
        changed.Validate();
        settings.OsdHistory = changed;
    }

    private void UpdateOsdHistoryActions()
    {
        OsdCollect.IsEnabled = !busy && !osdCollecting;
        OsdHistoryList.IsEnabled = !busy;
    }

    private async Task ShowOsdHistoryAsync()
    {
        try
        {
            var problems = new List<string>();
            osdRecords = await Task.Run(() => OsdHistoryStore.Load(problems));
            FilterOsdHistory();
            OsdHistoryStatus.Text = osdRecords.Count == 0
                ? "No deployments are saved yet. Select Collect now to copy the deployment logs from this DeployR server."
                : $"{osdRecords.Count} saved deployment(s) in {OsdHistoryStore.Folder}. {DescribeOsdRetention()}";
            if (problems.Count > 0) OsdHistoryStatus.Text += $"\n{problems.Count} saved summary file(s) could not be read: {string.Join("; ", problems.Take(3))}";
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
        {
            osdRecords = [];
            FilterOsdHistory();
            OsdHistoryStatus.Text = $"The OSD history could not be read: {exception.Message}";
        }
    }

    private string DescribeOsdRetention() => settings.OsdHistory.Retention switch
    {
        "Months" => $"Deployments older than {settings.OsdHistory.RetentionMonths} month(s) are removed.",
        "Size" => $"The oldest deployments are removed above {settings.OsdHistory.RetentionMegabytes} MB.",
        _ => "Nothing is removed automatically."
    };

    private async Task CollectOsdHistoryAsync(bool quiet)
    {
        if (osdCollecting) return;
        osdCollecting = true;
        UpdateOsdHistoryActions();
        try
        {
            var options = settings.OsdHistory;
            var history = OsdHistoryStore;
            var result = await Task.Run(() =>
            {
                var logs = DeploymentLogCatalog.FindLogsFolder();
                if (logs is null || !Directory.Exists(logs))
                    throw new DirectoryNotFoundException(logs is null
                        ? "DeployR is not installed on this computer, so it has no deployment logs to collect."
                        : $"The DeployR Logs folder was not found: {logs}");
                return history.Collect(logs, options, DateTime.Now, CancellationToken.None);
            });
            if (closing) return;
            await ShowOsdHistoryAsync();
            if (result.Problems.Count > 0)
                Notify("Some deployment logs were not collected", $"{string.Join("\n", result.Problems.Take(5))}\nThey are tried again next time.", InfoBarSeverity.Warning);
            else if (!quiet)
                Notify("OSD history updated", $"{result.Added} deployment(s) added, {result.Removed} removed by the retention setting.", InfoBarSeverity.Success);
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or InvalidDataException or System.Security.SecurityException)
        {
            if (!closing) Notify("OSD history was not updated", exception.Message, InfoBarSeverity.Warning);
        }
        finally
        {
            osdCollecting = false;
            if (!closing) UpdateOsdHistoryActions();
        }
    }

    private async void OsdCollect_Click(object sender, RoutedEventArgs args)
    {
        // Use the limit shown in Settings, even when it is not saved yet: collecting also removes old copies.
        try { CaptureOsdHistorySettings(); }
        catch (InvalidDataException exception)
        {
            Notify("OSD history was not updated", exception.Message, InfoBarSeverity.Warning);
            return;
        }
        await CollectOsdHistoryAsync(quiet: false);
    }

    private void OsdFilter_Changed(object sender, object args) => FilterOsdHistory();

    private void FilterOsdHistory()
    {
        if (loading) return;
        var days = int.Parse((string)((ComboBoxItem)OsdPeriod.SelectedItem).Tag);
        var since = days == 0 ? DateTime.MinValue : DateTime.Now.AddDays(-days);
        var query = OsdSearch.Text.Trim();
        var records = osdRecords.Where(record => record.Collected >= since && (query.Length == 0 ||
            new[] { record.ComputerName, record.TaskSequence, record.Status, record.StartedBy, record.Model }
                .Any(value => value.Contains(query, StringComparison.CurrentCultureIgnoreCase)))).ToList();
        var summary = OsdHistorySummary.Of(records);
        OsdTiles.Children.Clear();
        AddOsdTile("Deployments", summary.Total.ToString(), "");
        AddOsdTile("Succeeded", summary.Succeeded.ToString(), $"{DeploymentLogAnalysis.Percent(summary.Succeeded, summary.Total):0}%", "SystemFillColorSuccessBrush");
        AddOsdTile("Failed", summary.Failed.ToString(), $"{DeploymentLogAnalysis.Percent(summary.Failed, summary.Total):0}%", "SystemFillColorCriticalBrush");
        AddOsdTile("Not finished", summary.Other.ToString(), "The log has no final result");
        AddOsdTile("Average run time", summary.Succeeded == 0 ? "-" : DeploymentLogAnalysis.Duration(summary.AverageSeconds), "Successful deployments");
        AddOsdTile("Downloaded", DeploymentLogAnalysis.Size(summary.TotalBytes),
            $"{DeploymentLogAnalysis.Percent(summary.PeerBytes, summary.TotalBytes):0}% from peers");

        var columns = OsdHistoryColumn.All.Where(column => settings.OsdHistory.Columns.Contains(column.Key)).ToList();
        OsdHeader.Children.Clear();
        OsdHeader.Children.Add(OsdRow(columns, column => column.Header, true));
        osdColumns = columns;
        OsdHistoryList.ItemsSource = records;
        OsdCount.Text = records.Count == 0 && osdRecords.Count > 0 ? "No deployments match the period or search."
            : records.Count == 0 ? "" : $"{records.Count} of {osdRecords.Count} deployment(s). Select one to open its analysis.";
    }

    // Rows are built only for the deployments on screen, so a long history stays quick to filter.
    private void OsdHistoryList_ContainerContentChanging(ListViewBase sender, ContainerContentChangingEventArgs args)
    {
        if (args.InRecycleQueue || args.Item is not OsdRecord record || args.ItemContainer.ContentTemplateRoot is not ContentControl row) return;
        row.Content = OsdRow(osdColumns, column => column.Value(record), false, record);
        AutomationProperties.SetName(args.ItemContainer, string.Join(", ", osdColumns.Select(column => (column.Header, Value: column.Value(record)))
            .Where(cell => cell.Value.Length > 0).Select(cell => $"{cell.Header}: {cell.Value}")));
        args.Handled = true;
    }

    private void AddOsdTile(string title, string value, string note, string? brush = null)
    {
        var number = new TextBlock { Text = value, FontSize = 24, FontWeight = FontWeights.SemiBold };
        if (brush is not null && value != "0") number.Foreground = (Brush)Application.Current.Resources[brush];
        var tile = new Border
        {
            CornerRadius = new CornerRadius(8), Padding = new Thickness(16, 12, 16, 12), Width = 176,
            Background = (Brush)Application.Current.Resources["CardBackgroundFillColorDefaultBrush"],
            BorderThickness = new Thickness(1), BorderBrush = (Brush)Application.Current.Resources["CardStrokeColorDefaultBrush"],
            Child = new StackPanel { Children = { new TextBlock { Text = title }, number, new TextBlock { Text = note, FontSize = 12, Opacity = 0.75 } } }
        };
        AutomationProperties.SetName(tile, $"{title}: {value}");
        OsdTiles.Children.Add(tile);
    }

    private static Grid OsdRow(List<OsdHistoryColumn> columns, Func<OsdHistoryColumn, string> text, bool header, OsdRecord? record = null)
    {
        var row = new Grid { ColumnSpacing = 12 };
        for (var index = 0; index < columns.Count; index++)
        {
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(columns[index].Width, GridUnitType.Star) });
            var cell = new TextBlock { Text = text(columns[index]), TextTrimming = TextTrimming.CharacterEllipsis };
            if (header) cell.FontWeight = FontWeights.SemiBold;
            else ToolTipService.SetToolTip(cell, cell.Text.Length > 0 ? cell.Text : null);
            if (record is not null && columns[index].Key == "Result" && (record.Succeeded || record.Failed))
                cell.Foreground = (Brush)Application.Current.Resources[record.Succeeded ? "SystemFillColorSuccessBrush" : "SystemFillColorCriticalBrush"];
            Grid.SetColumn(cell, index);
            row.Children.Add(cell);
        }
        return row;
    }

    private void OsdColumn_Click(object sender, RoutedEventArgs args)
    {
        var chosen = OsdColumnChoices.Children.OfType<CheckBox>().Where(box => box.IsChecked == true).Select(box => (string)box.Tag).ToList();
        if (chosen.Count == 0)
        {
            ((CheckBox)sender).IsChecked = true;
            return;
        }
        settings.OsdHistory.Columns = chosen;
        FilterOsdHistory();
        try { store.SaveOsdHistoryColumns(chosen); }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or InvalidDataException or CompanionSecurityException)
        {
            Notify("The column choice was not saved", exception.Message, InfoBarSeverity.Warning);
        }
    }

    private void OsdHistoryList_SelectionChanged(object sender, SelectionChangedEventArgs args)
    {
        if (OsdHistoryList.SelectedItem is not OsdRecord record) return;
        OsdHistoryList.SelectedItem = null;
        OpenDeploymentLog(record.LogPath, record.Name);
    }

    private async void OsdOpenFolder_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(_ =>
    {
        Directory.CreateDirectory(OsdHistoryStore.Folder);
        Process.Start(new ProcessStartInfo(OsdHistoryStore.Folder) { UseShellExecute = true });
        return Task.CompletedTask;
    }, disconnectOnCancel: false);
}
