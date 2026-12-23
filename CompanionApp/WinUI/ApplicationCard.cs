using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace DeployRCompanion;

public sealed class ApplicationCard
{
    public Expander View { get; } = new();
    public ApplicationDefinition Definition { get; }
    public ApplicationRelease? Release { get; set; }
    public CheckBox Selected { get; }
    public TextBlock ServerStatus { get; } = new() { Text = "DeployR: Connect to check", TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true };
    public TextBlock OnlineStatus { get; } = new() { Text = "Online: Refresh to check", TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true };
    public TextBlock State { get; } = new() { Text = "Not checked", FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
        TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true };
    public Button Build { get; } = new() { Content = "Review and create/update", IsEnabled = false };
    private readonly ComboBox architecture;
    private readonly ComboBox language;
    private readonly TextBox itemTags;
    private readonly TextBox versionTags;
    private readonly TextBlock automationTags = new() { TextWrapping = TextWrapping.Wrap };
    private readonly CheckBox newVersion;
    private bool applyingServerTags;
    private string tagsServer;
    private string tagsContentItemId;
    private bool tagsInitialized;

    public event Action<ApplicationCard, bool>? SettingsChanged;
    public event Action<ApplicationCard>? BuildRequested;

    public ApplicationCard(ApplicationDefinition definition, ApplicationSettings settings)
    {
        Definition = definition;
        tagsServer = settings.TagsServer;
        tagsContentItemId = settings.TagsContentItemId;
        tagsInitialized = settings.TagsInitialized;
        View.HorizontalAlignment = HorizontalAlignment.Stretch;
        View.HorizontalContentAlignment = HorizontalAlignment.Stretch;
        AutomationProperties.SetAutomationId(View, $"Application_{definition.Id}");
        AutomationProperties.SetAutomationId(ServerStatus, $"ApplicationServer_{definition.Id}");
        AutomationProperties.SetAutomationId(OnlineStatus, $"ApplicationOnline_{definition.Id}");
        AutomationProperties.SetAutomationId(State, $"ApplicationState_{definition.Id}");
        Selected = new CheckBox { IsChecked = settings.Selected, VerticalAlignment = VerticalAlignment.Center };
        AutomationProperties.SetAutomationId(Selected, $"ApplicationSelect_{definition.Id}");
        AutomationProperties.SetName(Selected, $"Select {definition.Name}");
        var header = new Grid { ColumnSpacing = 16, MinWidth = 480 };
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        header.Children.Add(Selected);
        var summary = new StackPanel { Spacing = 4 };
        summary.Children.Add(new TextBlock { Text = definition.Name, FontSize = 18 });
        summary.Children.Add(ServerStatus);
        summary.Children.Add(OnlineStatus);
        summary.Children.Add(State);
        Grid.SetColumn(summary, 1);
        header.Children.Add(summary);
        View.Header = header;
        architecture = new ComboBox { Header = "Architecture", ItemsSource = ApplicationPackage.NewArchitectures, SelectedItem = settings.Architecture };
        language = new ComboBox { Header = "Language", ItemsSource = ApplicationPackage.Languages, SelectedItem = settings.Language,
            Visibility = definition.Localized ? Visibility.Visible : Visibility.Collapsed };
        if (architecture.SelectedItem is null || definition.Localized && language.SelectedItem is null)
            throw new InvalidDataException($"Invalid saved options for {definition.Name}.");
        itemTags = new TextBox { Header = "Content item tags (comma separated)", Text = settings.ItemTags };
        versionTags = new TextBox { Header = "Version tags (comma separated)", Text = settings.VersionTags };
        newVersion = new CheckBox { Content = "Create a new version instead of overwriting version 1", IsChecked = settings.CreateNewVersion };
        AutomationProperties.SetAutomationId(architecture, $"ApplicationArchitecture_{definition.Id}");
        AutomationProperties.SetAutomationId(language, $"ApplicationLanguage_{definition.Id}");
        AutomationProperties.SetAutomationId(itemTags, $"ApplicationItemTags_{definition.Id}");
        AutomationProperties.SetAutomationId(versionTags, $"ApplicationVersionTags_{definition.Id}");
        AutomationProperties.SetAutomationId(automationTags, $"ApplicationAutomationTags_{definition.Id}");
        AutomationProperties.SetAutomationId(newVersion, $"ApplicationNewVersion_{definition.Id}");
        AutomationProperties.SetAutomationId(Build, $"ApplicationBuild_{definition.Id}");
        var exampleFile = definition.Id == "sysinternals" ? "SysinternalsSuite.zip"
            : definition.Id is "firefox" or "thunderbird" or "7zip" or "jiffshot" or "paintdotnet" or "rdm" or "windirstat" or "chrome" or "libreoffice"
                ? "installer-filename.msi" : "installer-filename.exe";
        var installationHint = new TextBlock { Text = $"Example installation command (actual filename is determined at download): {ApplicationPackage.InstallCommand(definition, exampleFile)}",
            TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true };
        AutomationProperties.SetAutomationId(installationHint, $"ApplicationInstallHint_{definition.Id}");
        var content = new StackPanel { Spacing = 12, Padding = new Thickness(12) };
        foreach (var control in new UIElement[] { architecture, language, itemTags, versionTags, automationTags, newVersion,
            installationHint,
            new TextBlock { Text = "Current item tags and version 1 tags load from DeployR (latest uploaded version if version 1 is absent). On upload, each list replaces the user tags on its item or version. Viewing or editing these lists does not change existing server versions.",
                TextWrapping = TextWrapping.Wrap }, Build })
            content.Children.Add(control);
        View.Content = content;
        UpdateRequiredVersionTags();
        architecture.SelectionChanged += (_, _) => { UpdateRequiredVersionTags(); SettingsChanged?.Invoke(this, true); };
        language.SelectionChanged += (_, _) => { UpdateRequiredVersionTags(); SettingsChanged?.Invoke(this, true); };
        itemTags.TextChanged += (_, _) => { if (!applyingServerTags) SettingsChanged?.Invoke(this, false); };
        versionTags.TextChanged += (_, _) => { if (!applyingServerTags) SettingsChanged?.Invoke(this, false); };
        versionTags.LostFocus += (_, _) => UpdateRequiredVersionTags();
        foreach (var checkbox in new[] { Selected, newVersion })
        {
            checkbox.Checked += (_, _) => SettingsChanged?.Invoke(this, false);
            checkbox.Unchecked += (_, _) => SettingsChanged?.Invoke(this, false);
        }
        Build.Click += (_, _) => BuildRequested?.Invoke(this);
    }

    public void LoadServerTags(string server, string contentItemId, IEnumerable<string> currentItemTags, IEnumerable<string> currentVersionTags)
    {
        var normalizedServer = server.TrimEnd('/');
        if (tagsInitialized &&
            string.Equals(tagsServer.TrimEnd('/'), normalizedServer, StringComparison.OrdinalIgnoreCase) &&
            string.Equals(tagsContentItemId, contentItemId, StringComparison.OrdinalIgnoreCase))
            return;

        var itemValues = tagsInitialized ? currentItemTags : MergeTags(itemTags.Text, currentItemTags);
        var versionValues = tagsInitialized ? currentVersionTags : MergeTags(versionTags.Text, currentVersionTags);
        applyingServerTags = true;
        try
        {
            itemTags.Text = string.Join(", ", itemValues);
            versionTags.Text = string.Join(", ", versionValues);
            UpdateRequiredVersionTags();
        }
        finally
        {
            applyingServerTags = false;
        }
        tagsServer = normalizedServer;
        tagsContentItemId = contentItemId;
        tagsInitialized = true;
        SettingsChanged?.Invoke(this, false);
    }

    private static string[] MergeTags(string localTags, IEnumerable<string> serverTags) =>
        serverTags.Concat(ApplicationPackage.SplitTags(localTags)).Distinct(StringComparer.OrdinalIgnoreCase).ToArray();

    private void UpdateRequiredVersionTags()
    {
        var required = new List<string> { (string)architecture.SelectedItem };
        if (Definition.Localized) required.Add((string)language.SelectedItem);
        var custom = ApplicationPackage.SplitTags(versionTags.Text).Where(tag =>
            !string.Equals(tag, "Windows", StringComparison.OrdinalIgnoreCase) &&
            !new[] { "x64", "x86", "arm64" }.Contains(tag, StringComparer.OrdinalIgnoreCase) &&
            !tag.StartsWith("Language:", StringComparison.OrdinalIgnoreCase) &&
            (!Definition.Localized || !ApplicationPackage.Languages.Contains(tag, StringComparer.OrdinalIgnoreCase)));
        var wasApplying = applyingServerTags;
        applyingServerTags = true;
        try
        {
            versionTags.Text = string.Join(", ", custom.Concat(new[] { "Windows" }).Concat(required));
            automationTags.Text = $"Automation (Scheduled Tasks) auto-updates require these version tags: {string.Join(", ", required)}. " +
                "They are added automatically; Windows is also included. Changing architecture/language replaces the managed tags.";
        }
        finally { applyingServerTags = wasApplying; }
    }

    public ApplicationSettings Capture()
    {
        UpdateRequiredVersionTags();
        return new()
        {
            Architecture = (string)architecture.SelectedItem,
            Language = language.SelectedItem as string ?? "en-US",
            ItemTags = itemTags.Text, VersionTags = versionTags.Text,
            TagsServer = tagsServer, TagsContentItemId = tagsContentItemId, TagsInitialized = tagsInitialized,
            Selected = Selected.IsChecked == true, CreateNewVersion = newVersion.IsChecked == true
        };
    }
}
