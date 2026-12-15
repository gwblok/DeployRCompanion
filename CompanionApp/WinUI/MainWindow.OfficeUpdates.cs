using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace DeployRCompanion;

public sealed partial class MainWindow
{
    private sealed record OfficeComparison(Version Uploaded, Version Online, string Channel);
    private OfficeComparison? officeComparison;

    private void SetOfficeUpdateBanner(string title, string message, InfoBarSeverity severity)
    {
        OfficeUpdateBanner.Title = title;
        OfficeUpdateBanner.Message = message;
        OfficeUpdateBanner.Severity = severity;
        OfficeUpdateBanner.IsOpen = true;
        AutomationProperties.SetName(OfficeUpdateBanner, title);
        AutomationProperties.SetItemStatus(OfficeUpdateBanner, severity.ToString());
    }

    private void ShowOfficeComparison(string itemId, Version? uploaded, Version online, string channel, string? pinned)
    {
        if (itemId.Length == 0)
            SetOfficeUpdateBanner("Office content not created", $"Available online ({channel}): {online}. No uploaded content item exists to compare.", InfoBarSeverity.Warning);
        else if (uploaded is null)
            SetOfficeUpdateBanner("Uploaded Office build unknown", $"Available online ({channel}): {online}. No build is recorded on completed uploads; an update comparison is not available.", InfoBarSeverity.Warning);
        else
        {
            officeComparison = new(uploaded, online, channel);
            var message = $"Uploaded: {uploaded}\nAvailable online ({channel}): {online}.";
            if (!string.IsNullOrWhiteSpace(pinned))
                message += $"\nImported XML is pinned to {pinned}; building uses that pinned version, not necessarily the latest online build.";
            SetOfficeUpdateBanner(online > uploaded ? "Office update available" : online == uploaded ? "Office is up to date" : "Uploaded Office build is newer",
                message, online > uploaded ? InfoBarSeverity.Warning : online == uploaded ? InfoBarSeverity.Success : InfoBarSeverity.Informational);
            OfficeChanges.IsEnabled = online > uploaded;
        }
    }

    private async void OfficeChanges_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async token =>
    {
        var comparison = officeComparison ?? throw new InvalidOperationException("Refresh Office status before viewing changes.");
        var changes = await OfficePackage.GetChangelogAsync(comparison.Channel, comparison.Uploaded, comparison.Online, token);
        var content = new StackPanel { Spacing = 12, MaxWidth = 540 };
        var range = new TextBlock
        {
            Text = $"Uploaded: {comparison.Uploaded}\nOnline ({comparison.Channel}): {comparison.Online}\nMicrosoft's published release notes for builds newer than the uploaded build, up to the online build.",
            TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true
        };
        AutomationProperties.SetAutomationId(range, "OfficeChangesRange");
        content.Children.Add(range);
        var coverage = new TextBlock
        {
            Text = (!changes.IncludesOnlineBuild ? "Microsoft has not published recognizable notes for the online build on this page. " : "") +
                (!changes.CoversUploadedBuild ? "The uploaded build predates this page's coverage; archived notes may be needed for the full interval. " : "") +
                "Some releases list only generic fixes. Feature rollouts and security updates may be documented separately.",
            TextWrapping = TextWrapping.Wrap
        };
        AutomationProperties.SetAutomationId(coverage, "OfficeChangesCoverage");
        content.Children.Add(coverage);
        if (changes.Releases.Length == 0)
            content.Children.Add(new TextBlock { Text = "No published entries were found in this build range. This does not mean there were no changes.", TextWrapping = TextWrapping.Wrap });
        foreach (var release in changes.Releases)
        {
            var build = new TextBlock { Text = $"Build {release.Build} | {release.Title}", FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, TextWrapping = TextWrapping.Wrap };
            AutomationProperties.SetAutomationId(build, $"OfficeChangeBuild_{release.Build}");
            content.Children.Add(build);
            content.Children.Add(new TextBlock { Text = release.Notes, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true });
            content.Children.Add(new HyperlinkButton { Content = "Microsoft release notes for this build", NavigateUri = release.Source });
        }
        content.Children.Add(new HyperlinkButton { Content = "Open official channel release notes / archives", NavigateUri = OfficePackage.ReleaseNotesUri(comparison.Channel) });
        dialogOpen = true;
        try
        {
            var dialog = new ContentDialog
            {
                XamlRoot = Root.XamlRoot, RequestedTheme = Root.RequestedTheme,
                Title = "Office changes since uploaded build",
                Content = new ScrollViewer { MaxHeight = 420, Content = content },
                CloseButtonText = "Close", DefaultButton = ContentDialogButton.Close
            };
            await dialog.ShowAsync();
        }
        finally { dialogOpen = false; }
    });
}
