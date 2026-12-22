using System.ComponentModel;
using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.Windows.Storage.Pickers;

namespace DeployRCompanion;

public sealed partial class MainWindow
{
    private Dictionary<string, StepContributionRow> contributionRows = [];
    private HashSet<Guid>? publishedStepIds;
    private DateTimeOffset? contributionCatalogCheckedAt;

    private void RebuildStepContributionRows()
    {
        contributionRows = serverItems.ToDictionary(item => item.Id, item =>
        {
            var isCustom = Guid.TryParse(item.Id, out var id) && id != Guid.Empty &&
                !id.ToString("D").StartsWith("0000", StringComparison.Ordinal);
            var published = publishedStepIds?.Contains(id);
            var canExport = isCustom && published == false;
            var status = published == true ? "In catalog" : !isCustom ? "Not eligible for export" :
                published is null ? "Catalog status unknown" : "Not in catalog";
            var row = new StepContributionRow(item, status, canExport)
            {
                Selected = canExport && contributionRows.GetValueOrDefault(item.Id)?.Selected == true
            };
            row.PropertyChanged += (_, _) => UpdateStepContributionActions();
            return row;
        });
    }

    private void UpdateStepContributionActions()
    {
        if (loading) return;
        var eligible = contributionRows.Values.Count(row => row.CanExport);
        var selected = contributionRows.Values.Count(row => row.Selected);
        var ready = connected && !busy && serverSection == "steps";
        StepContributionCheck.IsEnabled = ready;
        StepContributionUnpublished.IsEnabled = ready && publishedStepIds is not null;
        StepContributionSelect.IsEnabled = ready && eligible > selected;
        StepContributionExport.IsEnabled = ready && selected > 0;
        StepContributionExport.Content = selected == 0 ? "Export for GitHub..." : $"Export for GitHub ({selected})...";
        StepContributionStatus.Text = contributionCatalogCheckedAt is { } checkedAt
            ? $"{eligible} not in catalog; {selected} checked for export. GitHub checked at {checkedAt.ToLocalTime():t}."
            : "Catalog status unknown. Check GitHub before selecting steps to export.";
    }

    private async void StepContributionCheck_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async token =>
    {
        publishedStepIds = null;
        contributionCatalogCheckedAt = null;
        StepContributionUnpublished.IsChecked = false;
        RebuildStepContributionRows();
        FilterServerInventory();
        var result = await RunOperationAsync("Refresh", new { }, token);
        var catalog = result.Deserialize<CompanionCatalog>(CompanionJson.Options);
        if (catalog?.StepDefinitions is not { Count: > 0 } entries)
            throw new InvalidDataException("GitHub did not return a step-definition catalog.");
        var published = new HashSet<Guid>();
        foreach (var entry in entries)
            if (entry is null || !Guid.TryParse(entry.Id, out var id) || id == Guid.Empty || !published.Add(id))
                throw new InvalidDataException("The GitHub catalog contains a missing or duplicate step-definition GUID.");
        publishedStepIds = published;
        contributionCatalogCheckedAt = DateTimeOffset.Now;
        RebuildStepContributionRows();
        FilterServerInventory();
    }, disconnectOnCancel: false);

    private void StepContributionFilter_Click(object sender, RoutedEventArgs args) => FilterServerInventory();

    private void StepContributionSelect_Click(object sender, RoutedEventArgs args)
    {
        foreach (var row in contributionRows.Values.Where(row => row.CanExport)) row.Selected = true;
        UpdateStepContributionActions();
    }

    private async void StepContributionExport_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async token =>
    {
        var ids = contributionRows.Values.Where(row => row.Selected && row.CanExport).Select(row => row.Item.Id).ToArray();
        if (!connected || serverSection != "steps" || publishedStepIds is null || ids.Length == 0)
            throw new InvalidOperationException("Connect, check the GitHub catalog, and select unpublished steps.");
        var result = await RunOperationAsync("ContributionReview", new { settings.Server, settings.ModulePath, ids }, token);
        var review = result.Deserialize<StepContributionReview>(CompanionJson.Options)
            ?? throw new InvalidDataException("The contribution review is missing.");
        if (string.IsNullOrWhiteSpace(review.Fingerprint) || review.Definitions.Count != ids.Length ||
            !review.Definitions.Select(step => Guid.Parse(step.Id)).ToHashSet().SetEquals(ids.Select(Guid.Parse)))
            throw new InvalidDataException("The contribution review did not return the selected definitions.");

        var fields = new StackPanel { Spacing = 12, MaxWidth = 540 };
        fields.Children.Add(new TextBlock
        {
            Text = "Review the selected definitions and dependencies before sharing them publicly. " +
                   "Already published dependencies are reused only if verified against GitHub. Remove private settings and secrets before opening a PR.",
            TextWrapping = TextWrapping.Wrap
        });
        var contributor = new TextBox { Header = "Contributor name", MaxLength = 100 };
        var testedVersion = new TextBox { Header = "DeployR version tested", MaxLength = 100 };
        fields.Children.Add(contributor);
        fields.Children.Add(testedVersion);
        var descriptions = review.Definitions.Select(step =>
        {
            var dependencyText = step.Dependencies.Count == 0 ? "No referenced content" :
                string.Join("\n", step.Dependencies.Select(dep =>
                    $"{dep.Name} ({dep.Id}) — version(s) {string.Join(", ", dep.Versions)}; " +
                    (dep.Published ? "verify and reuse from GitHub" : "include all versions")));
            fields.Children.Add(new TextBlock
            {
                Text = $"{step.Name} ({step.Id})\n{dependencyText}", TextWrapping = TextWrapping.Wrap
            });
            var description = step.Description.Trim();
            var box = new TextBox
            {
                Header = $"Catalog description: {step.Name}", MaxLength = 500, TextWrapping = TextWrapping.Wrap,
                Text = description.Length <= 500 ? description : ""
            };
            fields.Children.Add(box);
            return (step.Id, Box: box);
        }).ToArray();

        var dialog = new ContentDialog
        {
            XamlRoot = Root.XamlRoot, RequestedTheme = Root.RequestedTheme, Title = "Review step contribution",
            Content = new ScrollViewer { MaxHeight = 410, Content = fields },
            PrimaryButtonText = "Choose ZIP location", CloseButtonText = "Cancel", DefaultButton = ContentDialogButton.Close
        };
        void UpdateReview() => dialog.IsPrimaryButtonEnabled =
            !string.IsNullOrWhiteSpace(contributor.Text) && !string.IsNullOrWhiteSpace(testedVersion.Text) &&
            descriptions.All(description => !string.IsNullOrWhiteSpace(description.Box.Text));
        foreach (var box in descriptions.Select(description => description.Box).Append(contributor).Append(testedVersion))
            box.TextChanged += (_, _) => UpdateReview();
        UpdateReview();

        dialogOpen = true;
        string destination;
        try
        {
            if (await dialog.ShowAsync() != ContentDialogResult.Primary) return;
            var picker = new FileSavePicker(AppWindow.Id) { SuggestedFileName = $"StepDefinitionContribution-{DateTime.Now:yyyyMMdd-HHmmss}" };
            picker.FileTypeChoices.Add("ZIP archive", [".zip"]);
            var file = await picker.PickSaveFileAsync();
            if (file is null) return;
            destination = file.Path;
        }
        finally { dialogOpen = false; }

        var export = await RunOperationAsync("ContributionExport", new
        {
            settings.Server, settings.ModulePath, ids, review.Fingerprint, contributor = contributor.Text,
            testedWithDeployR = testedVersion.Text,
            definitions = descriptions.Select(description => new { description.Id, Description = description.Box.Text }).ToArray()
        }, token);
        var source = export["zipPath"]?.GetValue<string>() ?? throw new InvalidDataException("The worker did not return a ZIP.");
        var directory = Path.GetDirectoryName(destination) ?? throw new IOException("The selected ZIP location is invalid.");
        var temporary = Path.Combine(directory, $".CompanionExport-{Guid.NewGuid():N}.tmp");
        try
        {
            await using (var input = File.OpenRead(source))
            await using (var output = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write, FileShare.None, 81920, useAsync: true))
                await input.CopyToAsync(output, token);
            token.ThrowIfCancellationRequested();
            File.Move(temporary, destination, overwrite: true);
        }
        finally
        {
            File.Delete(temporary);
            File.Delete(source);
        }
        Notify("Contribution ZIP saved",
            $"{destination}\n{ids.Length} definition(s), {export["includedContent"]} included content item(s), " +
            $"{export["reusedContent"]} reused from GitHub. Extract into a working branch, rebuild the manifest, and open a PR.",
            InfoBarSeverity.Success);
    });
}

public sealed class StepContributionRow(ServerInventoryItem item, string status, bool canExport) : INotifyPropertyChanged
{
    private bool selected;
    public ServerInventoryItem Item { get; } = item;
    public bool CanExport { get; } = canExport;
    public string Label => $"{Item.Summary} | {status}";
    public string CheckboxLabel => $"Export {Item.Name}";
    public string AutomationId => $"StepContribution_{Item.Id}";
    public bool Selected
    {
        get => selected;
        set
        {
            value &= CanExport;
            if (selected == value) return;
            selected = value;
            PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(Selected)));
        }
    }
    public event PropertyChangedEventHandler? PropertyChanged;
    public override string ToString() => Item.Name;
}

internal sealed record StepContributionReview(string Fingerprint, List<StepContributionDefinition> Definitions);
internal sealed record StepContributionDefinition(string Id, string Name, string Description, List<StepContributionDependency> Dependencies);
internal sealed record StepContributionDependency(string Id, string Name, List<string> Versions, bool Published);
