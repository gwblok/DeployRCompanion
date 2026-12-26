using System.Diagnostics;
using System.Security.Cryptography;
using System.Globalization;
using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.UI;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Microsoft.Windows.Storage.Pickers;
using Windows.Graphics;

namespace DeployRCompanion;

public sealed partial class MainWindow : Window
{
    private readonly SettingsStore store;
    private readonly WorkerSession worker;
    private readonly CompanionSettings settings;
    private readonly DeployRRegistryConnection? registryConnection;
    private List<CompanionDefinition> definitions = [];
    private readonly DispatcherTimer catalogBadgeTimer = new();
    private List<ServerInventoryItem> serverItems = [];
    private ServerInventoryItem? loadedContentItem;
    private string? serverSection;
    private List<ContentEditTarget> contentEditTargets = [];
    private List<ContentEditGroup> contentEditGroups = [];
    private CancellationTokenSource? operationCancellation;
    private bool loading = true;
    private bool started;
    private bool busy;
    private bool connected;
    private bool resetConnection = true;
    private bool dialogOpen;
    private bool closing;
    private bool allowClose;
    private string? suggestedDashboardUrl;
    private const string HttpsPrefix = "https://";
    private string? passcodeWarning;
    private string? registryWarning;
    private string? connectionDiagnostic;
    private int officeProfile;
    private readonly List<ApplicationCard> applicationCards = [];
    private bool applicationFeedback;

    public MainWindow()
    {
        var dataRoot = Path.Combine(Environment.GetEnvironmentVariable("ProgramData")
            ?? Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "DeployRCompanion");
        // Lock ProgramData before reading anything from it: the elevated app runs and publishes files kept there.
        DataRootProtection.RequireElevated();
        DataRootProtection.Secure(dataRoot);
        store = SettingsStore.ForApplication(dataRoot);
        settings = store.Load();
        try { registryConnection = DeployRRegistryConnectionReader.ReadLocalMachine(); }
        catch (Exception exception) when (exception is IOException or InvalidDataException or UnauthorizedAccessException or System.Security.SecurityException)
        {
            registryWarning = $"Could not read the DeployR server machine settings: {exception.Message}";
        }
        if (registryConnection is not null)
        {
            var local = settings.ServerProfiles.FirstOrDefault(profile => SameServer(profile.Server, registryConnection.Server));
            if (local is null)
            {
                local = new ServerProfile
                {
                    Name = "Local DeployR server", Server = registryConnection.Server,
                    DashboardUrl = registryConnection.DashboardUrl ?? ""
                };
                settings.ServerProfiles.Add(local);
            }
            else if (string.IsNullOrWhiteSpace(local.DashboardUrl) && registryConnection.DashboardUrl is not null)
                local.DashboardUrl = registryConnection.DashboardUrl;
        }
        SettingsStore.SelectServerProfile(settings, settings.DefaultServerProfileId);
        worker = new WorkerSession(Path.Combine(AppContext.BaseDirectory, "Worker", "CompanionWorker.ps1"), store.DataRoot);
        InitializeComponent();
        catalogBadgeTimer.Tick += (_, _) => UpdateCatalogBadge();
        Closed += (_, _) => catalogBadgeTimer.Stop();
        InitializeHelp();
        ShowCompanionVersion();
        LoadPowerShellGuidePage("home");
        StifleRInstallCommand.Text = StifleRCommand;
        AppWindow.SetIcon(Path.Combine(AppContext.BaseDirectory, "Assets", "DeployRCompanion.ico"));
        ExtendsContentIntoTitleBar = true;
        SetTitleBar(AppTitleBar);
        SystemBackdrop = new MicaBackdrop();
        var workArea = DisplayArea.GetFromWindowId(AppWindow.Id, DisplayAreaFallback.Primary).WorkArea;
        var width = Math.Min(1600, workArea.Width - 60);
        var height = Math.Min(1040, workArea.Height - 60);
        AppWindow.MoveAndResize(new RectInt32(workArea.X + (workArea.Width - width) / 2,
            workArea.Y + (workArea.Height - height) / 2, width, height));
        AppWindow.Closing += Window_Closing;
        Root.ActualThemeChanged += (_, _) => UpdateTitleBarTheme();
        RefreshServerProfiles();
        RestoreConnectionUrls();
        StorageFallbackText.Text = $"Fallback storage: {store.DataRoot}";
        BackupPathBox.Text = settings.BackupPath;
        ModuleBox.Text = settings.ModulePath;
        ThemeBox.SelectedIndex = settings.Theme switch { "Light" => 1, "Dark" => 2, _ => 0 };
        OverwriteBox.IsChecked = settings.AlwaysOverwrite;
        InitializeOsdHistory();
        SavePasscodeBox.IsChecked = settings.SavePasscode;
        try { PasscodeBox.Password = store.RestorePasscode(settings); }
        catch (Exception exception) when (exception is CryptographicException or FormatException)
        {
            passcodeWarning = "The saved passcode could not be decrypted for this Windows user and computer. Re-enter it in Settings.";
        }
        AutoConnectBox.IsChecked = settings.AutoConnect;
        UpdateAutoConnectAvailability();
        officeProfile = settings.SelectedOfficeProfile;
        OfficeProfile.SelectedIndex = officeProfile;
        RestoreOfficeSettings(CurrentOfficeSettings);
        WatchOfficeSettings();
        CreateApplicationCards();
        InitializeAutomation();
        ApplyTheme();
        loading = false;
        savedStep = StepSnapshot();
        UpdateStifleRActions();
        UpdateWinPEActions();
        Navigation.SelectedItem = Navigation.MenuItems.OfType<NavigationViewItem>().First(item => item.Tag is "home");
    }

    private async void Root_Loaded(object sender, RoutedEventArgs args)
    {
        if (started) return;
        started = true;
        // Not awaited: the GitHub check runs alongside startup and never holds up other work.
        _ = CheckCompanionUpdateAsync();
        await ExecuteAsync(async token =>
        {
            if (File.Exists(store.CatalogPath)) LoadCatalog(store.CatalogPath);
            await ReadClientInfoAsync(token);
        });
        var startupWarnings = new[] { registryWarning, passcodeWarning }.Where(message => message is not null);
        if (startupWarnings.Any())
            Notify("Startup warning", string.Join(Environment.NewLine + Environment.NewLine, startupWarnings), InfoBarSeverity.Warning);
        if (UsingLocalServer || (AutoConnectBox.IsEnabled && AutoConnectBox.IsChecked == true))
            await ExecuteAsync(token => ConnectToDeployRAsync(token));
        if (HomePane.Visibility == Visibility.Visible)
            await ExecuteAsync(token => RefreshHomeAsync(token), clearFeedback: false);
        if (settings.OsdHistory.CollectAtStartup) await CollectOsdHistoryAsync(quiet: true);
    }

    private void StifleRNavigationIcon_Opened(SvgImageSource sender, SvgImageSourceOpenedEventArgs args) =>
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetItemStatus(StifleRNavigationItem, sender.UriSource.AbsolutePath);

    private void StifleRIcon_OpenFailed(SvgImageSource sender, SvgImageSourceFailedEventArgs args)
    {
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetItemStatus(StifleRNavigationItem, "Failed");
        Notify("StifleR icon could not load", $"The bundled StifleR SVG could not be decoded: {args.Status}", InfoBarSeverity.Error);
    }

    private void CompanionLogo_Opened(object sender, RoutedEventArgs args)
    {
        if (sender is Image { Source: BitmapImage bitmap } image)
            Microsoft.UI.Xaml.Automation.AutomationProperties.SetItemStatus(image, bitmap.UriSource.AbsolutePath);
    }

    private void CompanionLogo_Failed(object sender, ExceptionRoutedEventArgs args) =>
        Notify("Companion logo could not load", args.ErrorMessage, InfoBarSeverity.Error);

    private async void Navigation_SelectionChanged(NavigationView sender, NavigationViewSelectionChangedEventArgs args)
    {
        if (loading) return;
        var tag = args.IsSettingsSelected ? "settings" : (args.SelectedItem as NavigationViewItem)?.Tag as string;
        if (tag != "applications" && applicationFeedback)
        {
            Feedback.IsOpen = false;
            applicationFeedback = false;
        }
        if (AutomationPane.Visibility == Visibility.Visible && automationView == AutomationView.Editor && tag != "scheduled")
        {
            if (!await ConfirmDiscardAutomationAsync())
            {
                loading = true;
                try { Navigation.SelectedItem = Navigation.MenuItems.OfType<NavigationViewItem>().Single(item => item.Tag is "scheduled"); }
                finally { loading = false; }
                return;
            }
            ShowAutomationList();
        }
        LoadPowerShellGuidePage(NavigationPageTag(tag));
        SelectHelpPage(NavigationPageTag(tag));
        (string Title, string Description)? placeholder = tag switch
        {
            "scripts" => ("Scripts", "Import reusable scripts into your DeployR environment."),
            "tasks" => ("Task sequences", "Create and import task sequences for DeployR."),
            _ => null
        };
        var nextServerSection = tag?.StartsWith("server-", StringComparison.Ordinal) == true ? tag["server-".Length..] : null;
        if (nextServerSection is not null and not "edit" && nextServerSection != serverSection)
        {
            ServerSearchBox.Text = "";
            ServerContentTypeFilter.SelectedIndex = 0;
        }
        serverSection = nextServerSection;
        ServerStepExportBar.Visibility = serverSection == "steps" ? Visibility.Visible : Visibility.Collapsed;
        UpdateBootstrapActions();
        UpdateContentUsageActions();
        StepBuilderPane.Visibility = tag == "step-builder" ? Visibility.Visible : Visibility.Collapsed;
        ServerContentTypeFilter.Visibility = serverSection == "content" ? Visibility.Visible : Visibility.Collapsed;
        HomePane.Visibility = tag == "home" ? Visibility.Visible : Visibility.Collapsed;
        CatalogPane.Visibility = tag == "steps" ? Visibility.Visible : Visibility.Collapsed;
        SettingsPane.Visibility = tag == "settings" ? Visibility.Visible : Visibility.Collapsed;
        SupportPane.Visibility = tag == "support" ? Visibility.Visible : Visibility.Collapsed;
        OfficePane.Visibility = tag == "office" ? Visibility.Visible : Visibility.Collapsed;
        ApplicationsPane.Visibility = tag == "applications" ? Visibility.Visible : Visibility.Collapsed;
        WinGetPane.Visibility = tag == "winget" ? Visibility.Visible : Visibility.Collapsed;
        AutomationPane.Visibility = tag == "scheduled" ? Visibility.Visible : Visibility.Collapsed;
        ProductUpdatesPane.Visibility = tag == "product-updates" ? Visibility.Visible : Visibility.Collapsed;
        StifleRPane.Visibility = tag == "stifler-application" ? Visibility.Visible : Visibility.Collapsed;
        WinPEPane.Visibility = tag == "driver-packs" ? Visibility.Visible : Visibility.Collapsed;
        TransferPane.Visibility = tag == "transfer" ? Visibility.Visible : Visibility.Collapsed;
        FullBackupPane.Visibility = tag == "full-backup" ? Visibility.Visible : Visibility.Collapsed;
        TroubleshootingPane.Visibility = TroubleshootingScope(tag) is not null ? Visibility.Visible : Visibility.Collapsed;
        DeploymentLogPane.Visibility = NavigationPageTag(tag) == "deployment-logs" ? Visibility.Visible : Visibility.Collapsed;
        OsdHistoryPane.Visibility = tag == "osd-history" ? Visibility.Visible : Visibility.Collapsed;
        ShowDeploymentLogPage(tag);
        UpdateTroubleshootingActions(tag);
        ServerPane.Visibility = serverSection is not null and not "edit" ? Visibility.Visible : Visibility.Collapsed;
        ContentEditPane.Visibility = serverSection == "edit" ? Visibility.Visible : Visibility.Collapsed;
        PlaceholderPane.Visibility = placeholder is not null ? Visibility.Visible : Visibility.Collapsed;
        ScriptsSource.Visibility = tag == "scripts" ? Visibility.Visible : Visibility.Collapsed;
        PageTitle.Text = placeholder?.Title ?? (tag switch
        {
            "home" => "Home", "steps" => "Step definitions", "step-builder" => "Step builder", "settings" => "Settings", "support" => "Support", "applications" => "Applications",
            "office" => "Office", "winget" => "Applications - WinGet", "scheduled" => "Scheduled Tasks",
            "product-updates" => "2Pint Software updates",
            "stifler-application" => "StifleR application",
            "driver-packs" => "WinPE driver packs",
            "transfer" => "Server-to-server transfer",
            "full-backup" => "Server backup",
            "troubleshooting-prerequisites" => "Troubleshooting - Prerequisites",
            "troubleshooting-databases" => "Troubleshooting - Databases & certificates",
            "troubleshooting-boot" => "Troubleshooting - Boot images & content",
            "troubleshooting-platformr" => "Troubleshooting - PlatformR Status",
            "troubleshooting-events" => "Troubleshooting - Event logs",
            "deployment-logs" => "Deployment analysis",
            "osd-history" => "OSD history",
            _ when IsDeploymentLogTag(tag) => $"Deployment analysis - {DeploymentLogTitle(tag)}",
            "server-steps" => "Your custom step definitions", "server-content" => "Your content items",
            "server-boot" => "Windows x64 boot images", "server-edit" => "Bulk edit content", _ => "DeployR Companion"
        });
        PageSubtitle.Text = placeholder?.Description ?? (tag == "home" ? "Your server, updates, and automation at a glance."
            : tag == "step-builder" ? "Create a custom step definition with its PowerShell script, then import it into DeployR."
            : tag == "stifler-application" ? "Package the StifleR Client with your settings and publish it as a DeployR application."
            : tag == "driver-packs" ? "Prepare and publish HP, Dell, Panasonic, or Lenovo WinPE drivers."
            : tag == "transfer" ? "Copy task sequences, content items, and step definitions between connected DeployR servers."
            : tag == "full-backup" ? "Back up DeployR and optionally other local 2Pint products."
            : tag == "troubleshooting-prerequisites" ? "Check services, installed prerequisites, product releases, network, and StifleR integration."
            : tag == "troubleshooting-databases" ? "Check DeployR and iPXE database connections, server certificates, and live TLS bindings."
            : tag == "troubleshooting-boot" ? "Check the content volume, runtimes, sync, ADK, x64 boot images, and assigned content."
            : tag == "troubleshooting-platformr" ? "Check PlatformR license expiry, node usage, online services, and every infrastructure service."
            : tag == "troubleshooting-events" ? "Group recent 2Pint, .NET, application crash, and service-control events, with guidance for known issues."
            : tag == "deployment-logs" ? "Choose a computer's deployment logs from this DeployR server, or open a copied log file."
            : tag == "osd-history" ? "Results, run times, and downloads of the deployments saved from this DeployR server."
            : IsDeploymentLogTag(tag) ? "Deployment timing, step failures, and content downloads from this computer's logs."
            : tag == "product-updates" ? "Compare installed and available versions, then review upgrades on this DeployR server."
            : tag == "scheduled" ? "View saved tasks, check their results, or create a new application update task."
            : tag == "office" ? "Create an offline Microsoft 365 Apps application for DeployR."
            : tag == "winget" ? "Find WinGet applications for your DeployR server."
            : tag == "applications" ? "Compare available installers and create or update your DeployR applications."
            : serverSection == "edit" ? "Review and update only the item and version rows you select."
            : serverSection == "content" ? "Browse content, activate versions, and delete content items."
            : serverSection == "boot" ? "Review Windows x64 boot images and request regeneration."
            : serverSection is not null
            ? "Live, read-only information from your connected DeployR server."
            : tag == "settings"
            ? "Your server. Your workspace. Your preferred look."
            : tag == "support"
            ? "Project links and outbound network destinations used by Companion."
            : "Discover useful content. Bring it into your deployments.");
        UpdateSelection();
        if (tag == "home")
        {
            UpdateHomeStatus();
            if (started) await ExecuteAsync(token => RefreshHomeAsync(token));
        }
        else if (serverSection is not null && connected)
            await ExecuteAsync(serverSection == "edit" ? RefreshContentEditorAsync : RefreshServerInventoryAsync);
        else if (tag == "office" && connected)
            await ExecuteAsync(RefreshOfficeStatusAsync);
        else if (tag == "driver-packs" && connected)
            await ExecuteAsync(RefreshWinPEStatusAsync);
        else if (tag == "applications")
            await ExecuteAsync(RefreshApplicationsAsync);
        else if (tag == "scheduled")
            await RefreshAutomationPageAsync();
        else if (tag == "product-updates")
            StartProductCheck(onlyIfNeeded: true);
        else if (tag == "stifler-application")
            await ExecuteAsync(token => RefreshStifleRAsync(token));
        else if (tag == "transfer")
        {
            InitializeTransferPage();
            if (connected) await ExecuteAsync(RefreshTransferSourceAsync);
        }
        else if (tag == "full-backup")
            await ExecuteAsync(RefreshBackupStatusAsync);
        else if (tag == "osd-history")
            await ShowOsdHistoryAsync();
        else if (tag == "deployment-logs")
        {
            if (DeploymentLogsNavigationItem.MenuItems.Count > 0) DeploymentLogsNavigationItem.IsExpanded = true;
            await RefreshDeploymentLogListAsync();
        }
        else if (IsDeploymentLogTag(tag))
            await ShowDeploymentLogAsync(tag!);
    }

    private async Task RefreshServerInventoryAsync(CancellationToken token)
    {
        if (!connected || serverSection is null) throw new InvalidOperationException("Connect to DeployR before browsing server items.");
        serverItems = [];
        contributionRows = [];
        SetContentUsage(null);
        FilterServerInventory();
        ServerCount.Text = "No server inventory loaded. If loading fails, use Refresh server to retry.";
        var result = await RunOperationAsync("Inventory",
            new { settings.Server, settings.ModulePath, section = serverSection }, token);
        var inventory = result.Deserialize<ServerInventory>(CompanionJson.Options)
            ?? throw new InvalidDataException("The server inventory is invalid.");
        if (inventory.Section != serverSection || inventory.Items is null ||
            inventory.Items.Any(item => string.IsNullOrWhiteSpace(item.Id) || string.IsNullOrWhiteSpace(item.Name) ||
                item.References is null || (serverSection == "boot" && !Guid.TryParse(item.Id, out _))))
            throw new InvalidDataException("The server inventory has missing or invalid items.");
        serverItems = inventory.Items;
        if (serverSection == "steps") RebuildStepContributionRows();
        FilterServerInventory();
        if (serverSection == "boot" && ServerList.Items.Count > 0) ServerList.SelectedIndex = 0;
    }

    private void FilterServerInventory()
    {
        if (loading) return;
        var query = ServerSearchBox.Text.Trim();
        var type = serverSection == "content" ? (string)((ComboBoxItem)ServerContentTypeFilter.SelectedItem).Tag : "All";
        var visible = serverItems.Where(item => ContentPurpose.Matches(item.Purpose, type) && MatchesUsageFilter(item) &&
            (item.Name.Contains(query, StringComparison.OrdinalIgnoreCase) ||
            item.Summary.Contains(query, StringComparison.OrdinalIgnoreCase) ||
            item.Id.Contains(query, StringComparison.OrdinalIgnoreCase))).ToList();
        if (serverSection == "steps")
        {
            ServerList.ItemTemplate = (DataTemplate)ServerPane.Resources["ServerStepContributionTemplate"];
            var rows = visible.Select(item => contributionRows[item.Id])
                .Where(row => StepContributionUnpublished.IsChecked != true || row.CanExport).ToList();
            ServerList.ItemsSource = rows;
            visible = rows.Select(row => row.Item).ToList();
            UpdateStepContributionActions();
        }
        else
        {
            ServerList.ItemTemplate = (DataTemplate)ServerPane.Resources["ServerInventoryTemplate"];
            ServerList.ItemsSource = visible;
        }
        ServerDetailName.Text = "Select an item";
        ServerDetailId.Text = "";
        ServerDetailText.Text = "Read-only information from your connected DeployR server.";
        ServerDetailUsage.Visibility = Visibility.Collapsed;
        ServerReferences.ItemsSource = null;
        ContentVersions.ItemsSource = null;
        loadedContentItem = null;
        DeleteContentButton.Visibility = Visibility.Collapsed;
        BootRegenerateCommand.Text = "";
        BootRegenerateCommandPanel.Visibility = Visibility.Collapsed;
        ServerCount.Text = visible.Count == 0
            ? (serverItems.Count == 0 ? "No items found on the server for this section."
                : type == "All" && ContentUsageFilter.SelectedIndex == 0 ? "No items match your search." : "No items match your search or filters.")
            : $"{visible.Count} of {serverItems.Count} server item(s)";
    }

    private void ServerSearch_TextChanged(object sender, TextChangedEventArgs args) => FilterServerInventory();
    private void ServerContentTypeFilter_Changed(object sender, SelectionChangedEventArgs args) => FilterServerInventory();

    private async void ServerList_SelectionChanged(object sender, SelectionChangedEventArgs args)
    {
        loadedContentItem = null;
        DeleteContentButton.Visibility = Visibility.Collapsed;
        var item = ServerList.SelectedItem switch
        {
            StepContributionRow row => row.Item,
            ServerInventoryItem inventoryItem => inventoryItem,
            _ => null
        };
        if (item is null) return;
        ShowServerItem(item);
        if (serverSection != "content" || !connected || busy) return;
        await ExecuteAsync(token => LoadServerContentDetailsAsync(item, token));
    }

    private async Task LoadServerContentDetailsAsync(ServerInventoryItem item, CancellationToken token)
    {
        ServerDetailText.Text = "Full content-item details have not loaded. Reselect the item to retry if loading fails.";
        var result = await RunOperationAsync("Inventory",
            new { settings.Server, settings.ModulePath, section = "content", contentId = item.Id }, token);
        var inventory = result.Deserialize<ServerInventory>(CompanionJson.Options);
        if (inventory?.Section != "content" || inventory.Items is null || inventory.Items.Count != 1 ||
            inventory.Items[0].Id != item.Id || inventory.Items[0].References is null ||
            inventory.Items[0].Versions is null || inventory.Items[0].Versions.Any(version =>
                version.ContentId != item.Id || version.VersionNo is null or <= 0))
            throw new InvalidDataException("The server did not return the selected content item.");
        loadedContentItem = inventory.Items[0];
        ShowServerItem(loadedContentItem);
        DeleteContentButton.Visibility = Visibility.Visible;
    }

    private async void BootReference_Click(object sender, RoutedEventArgs args)
    {
        if (sender is not HyperlinkButton { Tag: string id } || string.IsNullOrEmpty(id)) return;
        await ExecuteAsync(async token =>
        {
            Navigation.SelectedItem = Navigation.MenuItems.OfType<NavigationViewItem>()
                .Single(item => item.Tag as string == "server-content");
            ServerSearchBox.Text = "";
            ServerContentTypeFilter.SelectedIndex = 0;
            await RefreshServerInventoryAsync(token);
            var item = serverItems.SingleOrDefault(item => item.Id == id)
                ?? throw new InvalidDataException($"The referenced content item {id} is no longer available on this server.");
            ServerList.SelectedItem = item;
            await LoadServerContentDetailsAsync(item, token);
        });
    }

    private void ShowServerItem(ServerInventoryItem item)
    {
        ServerDetailName.Text = item.Name;
        ServerDetailId.Text = item.Id;
        ServerDetailId.Visibility = serverSection == "content" && item.Metadata.Count > 0 ? Visibility.Collapsed : Visibility.Visible;
        ServerDetailStack.Spacing = serverSection == "content" ? 8 : 16;
        ServerDetailText.Text = serverSection == "content" && item.Metadata.Count > 0
            ? ContentMetadataFormatter.Format(item.Metadata, true) : item.Details;
        ShowContentUsage(item);
        ServerReferences.ItemsSource = item.References;
        foreach (var version in item.Versions) version.IsInitiallyExpanded = item.Versions.Count == 1 || version.IsActive;
        ContentVersions.ItemsSource = item.Versions;
        BootRegenerateCommandPanel.Visibility = serverSection == "boot" ? Visibility.Visible : Visibility.Collapsed;
        BootRegenerateCommand.Text = serverSection == "boot"
            ? $"Import-Module -Name {PowerShellGuideCatalog.Quote(settings.ModulePath)}\n" +
              $"Connect-DeployR -Url {PowerShellGuideCatalog.Quote(settings.Server)} -Passcode (Read-Host 'DeployR passcode' -MaskInput)\n" +
              $"Invoke-DeployRRestMethod -RelativeUri '/v1/BootImage/{Guid.Parse(item.Id):D}/Generate?regenerate=true' -Method POST"
            : "";
    }

    private async void ServerRefresh_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(RefreshServerInventoryAsync);

    private async void BootRegenerate_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async token =>
    {
        if (!connected || serverSection != "boot" || ServerList.SelectedItem is not ServerInventoryItem item ||
            !Guid.TryParse(item.Id, out var id) || id == Guid.Empty)
            throw new InvalidOperationException("Connect and select a valid Windows x64 boot image first.");
        var assignments = string.Join("\n", item.References.Select(reference => $"{reference.Label}: {reference.DisplayText}"));
        var message = $"Server: {settings.Server}\nBoot image: {item.Name}\nID: {item.Id}\n\nAssigned content:\n{assignments}\n\n" +
            "Queue a full regeneration of this boot image? This changes the server. Generation continues on the server; refresh to monitor its status.";
        if (await AskAsync("Regenerate boot image?", message, "Regenerate") != ContentDialogResult.Primary) return;
        await RequestBootRegenerationAsync(item, token);
        Notify("Regeneration requested", $"DeployR accepted the request for {item.Name}. Refresh server to monitor its status.", InfoBarSeverity.Success);
        ActivityDrawer.IsExpanded = true;
    });

    private async Task RequestBootRegenerationAsync(ServerInventoryItem item, CancellationToken token)
    {
        var references = item.References.Select(reference => new { reference.Label, reference.Id, reference.Version }).ToArray();
        await RunOperationAsync("RegenerateBootImage", new
        {
            settings.Server, settings.ModulePath, imageId = item.Id, name = item.Name, references, confirmed = true
        }, token);
    }

    private async void DeleteContent_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async token =>
    {
        var item = loadedContentItem;
        if (!connected || serverSection != "content" || item is null ||
            ServerList.SelectedItem is not ServerInventoryItem selected || selected.Id != item.Id ||
            !Guid.TryParse(item.Id, out _))
            throw new InvalidOperationException("Connect and select a fully loaded content item before deleting it.");
        var versions = item.Versions.OrderBy(version => version.VersionNo).ToList();
        var versionList = versions.Count == 0 ? "None" : string.Join(", ", versions.Select(version => $"v{version.VersionNo} ({version.Status})"));
        var message = $"Server: {settings.Server}\nContent item: {item.Name}\nID: {item.Id}\nVersions: {versionList}\n\n" +
            (contentUsage?.GetValueOrDefault(item.Id) is { } usage
                ? $"Usage scan at {contentUsageScannedAt.ToLocalTime():t}: {usage.Details}\n\n" : "") +
            "Request permanent deletion of this content item and all its versions? DeployR determines whether references permit deletion. " +
            "Companion does not check task sequences, boot images, or other dependencies again at this point; check them first. This cannot be undone. " +
            "Companion will not delete versions individually if DeployR rejects the item deletion.";
        if (await AskAsync("Delete content item?", message, "Delete item") != ContentDialogResult.Primary) return;
        await RunOperationAsync("DeleteContent", new
        {
            settings.Server, settings.ModulePath, contentId = item.Id, name = item.Name,
            versions = versions.Select(version => new { version.VersionNo, version.Status }).ToArray(),
            confirmed = true
        }, token);
        loadedContentItem = null;
        DeleteContentButton.Visibility = Visibility.Collapsed;
        Notify("Content item deleted", $"DeployR no longer lists {item.Name}.", InfoBarSeverity.Success);
        ActivityDrawer.IsExpanded = true;
        // Removing an item cannot make the others used, so keep the scan for the next deletion.
        var remainingUsage = contentUsage;
        var usageFilter = ContentUsageFilter.SelectedIndex;
        remainingUsage?.Remove(item.Id);
        await RefreshServerInventoryAsync(token);
        SetContentUsage(remainingUsage);
        ContentUsageFilter.SelectedIndex = usageFilter;
        FilterServerInventory();
    });

    private async Task RefreshContentEditorAsync(CancellationToken token)
    {
        contentEditTargets = [];
        FilterContentEditor();
        ContentEditCount.Text = "Loading editable metadata. Refresh to retry if loading fails.";
        var result = await RunOperationAsync("EditInventory", new { settings.Server, settings.ModulePath }, token);
        var inventory = result.Deserialize<ContentEditInventory>(CompanionJson.Options)
            ?? throw new InvalidDataException("The editable content inventory is invalid.");
        if (inventory.Targets is null || inventory.Targets.Any(target => !Guid.TryParse(target.ContentId, out _) ||
            target.VersionNo is <= 0 || target.Tags is null) ||
            inventory.Targets.GroupBy(target => target.ContentId, StringComparer.OrdinalIgnoreCase).Any(group =>
                group.Count(target => target.VersionNo is null) != 1 ||
                group.Where(target => target.VersionNo is not null).GroupBy(target => target.VersionNo).Any(versions => versions.Count() > 1)))
            throw new InvalidDataException("The editable inventory has invalid item or version metadata.");
        contentEditTargets = inventory.Targets;
        FilterContentEditor();
    }

    private void FilterContentEditor()
    {
        if (loading) return;
        var query = ContentEditSearch.Text.Trim();
        var type = (string)((ComboBoxItem)ContentEditTypeFilter.SelectedItem).Tag;
        contentEditGroups = contentEditTargets.GroupBy(target => target.ContentId, StringComparer.OrdinalIgnoreCase)
            .Where(group => ContentPurpose.Matches(group.Single(target => target.VersionNo is null).Purpose, type) &&
                group.Any(target => target.Title.Contains(query, StringComparison.OrdinalIgnoreCase) ||
                target.Summary.Contains(query, StringComparison.OrdinalIgnoreCase)))
            .Select(group => new ContentEditGroup(group.Single(target => target.VersionNo is null),
                group.Where(target => target.VersionNo is not null))).ToList();
        foreach (var group in contentEditGroups) group.SelectionChanged += (_, _) => UpdateContentEditSelection();
        ContentEditList.ItemsSource = contentEditGroups;
        UpdateContentEditSelection();
    }

    private void UpdateContentEditSelection()
    {
        if (loading) return;
        var selected = contentEditGroups.Sum(group => group.Selections.Count(selection => selection.Selected));
        ContentEditCount.Text = $"{selected} selected | {contentEditGroups.Count} content item(s) | {contentEditGroups.Sum(group => group.Versions.Count)} version(s)";
        ContentEditApply.IsEnabled = !busy && connected && selected > 0;
    }

    private void ContentEditSearch_Changed(object sender, TextChangedEventArgs args) => FilterContentEditor();
    private void ContentEditTypeFilter_Changed(object sender, SelectionChangedEventArgs args) => FilterContentEditor();
    private async void ContentEditRefresh_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(RefreshContentEditorAsync);

    private async void ActivateVersion_Click(object sender, RoutedEventArgs args)
    {
        if (sender is not Button { Tag: ContentEditTarget target }) return;
        await ExecuteAsync(token => ApplyContentChangesAsync([target], "Active", "None", [], token));
    }

    private async void ContentEditApply_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async token =>
    {
        var targets = contentEditGroups.SelectMany(group => group.Selections)
            .Where(selection => selection.Selected).Select(selection => selection.Target).ToList();
        var status = (string)((ComboBoxItem)ContentEditStatus.SelectedItem).Tag;
        var tagMode = (string)((ComboBoxItem)ContentEditTagMode.SelectedItem).Tag;
        var tags = ContentEditTags.Text.Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries)
            .Distinct(StringComparer.OrdinalIgnoreCase).ToArray();
        await ApplyContentChangesAsync(targets, status, tagMode, tags, token);
    });

    private async Task ApplyContentChangesAsync(List<ContentEditTarget> targets, string status, string tagMode,
        string[] tags, CancellationToken token)
    {
        if (!connected || targets.Count == 0) throw new InvalidOperationException("Connect and select the exact item/version rows to edit.");
        if (string.IsNullOrEmpty(status) && tagMode == "None") throw new InvalidOperationException("Choose a status or tag change.");
        if (tagMode is "Add" or "Remove" or "Replace" && tags.Length == 0)
            throw new InvalidOperationException("Enter tags, or choose Clear all tags to remove every tag.");
        if (tagMode == "None" && targets.Any(target => target.VersionNo is null))
            throw new InvalidOperationException("Status changes require selecting version rows, not item-tag rows.");
        var statusDescription = string.IsNullOrEmpty(status) ? "Unchanged" : status;
        var tagDescription = tagMode == "None" ? "Unchanged" : tagMode == "Clear" ? "Clear all tags" : $"{tagMode}: {string.Join(", ", tags)}";
        var summary = $"Server: {settings.Server}\nVersion status: {statusDescription} (version rows only)\nTags: {tagDescription}\n\n" +
            string.Join("\n", targets.Select(target => $"{target.Title} [{target.ContentId}] - {target.Summary}")) +
            "\n\nOnly these rows will be changed. Existing metadata is checked before any writes. Changes are not transactional; successful updates are not rolled back if another row fails.";
        if (await AskAsync("Apply content metadata changes?", summary, "Apply changes") != ContentDialogResult.Primary) return;
        var result = await RunOperationAsync("EditContent",
            new { settings.Server, settings.ModulePath, targets = targets.Select(target => new { target.ContentId, target.VersionNo, target.Tags, target.Status }).ToArray(),
                status, tagMode, tags, confirmed = true }, token);
        var outcome = result.Deserialize<ContentEditResult>(CompanionJson.Options)
            ?? throw new InvalidDataException("The server returned no metadata-edit results.");
        var outcomeText = $"Updated: {outcome.Updated}, unchanged: {outcome.Unchanged}, failed: {outcome.Failed}.";
        var targetNames = targets.ToDictionary(target => target.Key, target => target.Title);
        var details = string.Join("\n", outcome.Results.Select(row =>
            $"{targetNames.GetValueOrDefault(row.Key, row.Key)}: {row.Outcome}{(string.IsNullOrEmpty(row.Error) ? "" : $" - {row.Error}")}"));
        // Show write outcomes even if the follow-up read fails after a partial update.
        Notify("Content metadata changes", outcomeText, outcome.Failed > 0 ? InfoBarSeverity.Error : InfoBarSeverity.Success);
        ActivityDrawer.IsExpanded = true;
        try
        {
            if (serverSection == "edit") await RefreshContentEditorAsync(token);
            else if (ServerList.SelectedItem is ServerInventoryItem selected) await LoadServerContentDetailsAsync(selected, token);
        }
        finally { ActivityBox.Text += $"\n{outcomeText}\n{details}"; }
    }

    private void LoadCatalog(string path)
    {
        var catalog = JsonSerializer.Deserialize<CompanionCatalog>(File.ReadAllText(path), CompanionJson.Options)
            ?? throw new InvalidDataException("The catalog is invalid.");
        SetCatalog(catalog);
    }

    private void SetCatalog(CompanionCatalog catalog)
    {
        if (catalog.StepDefinitions is null || catalog.StepDefinitions.Count == 0 ||
            catalog.StepDefinitions.Any(item => !Guid.TryParse(item.Id, out _) ||
                string.IsNullOrWhiteSpace(item.Name) || item.ReferencedContentItems is null))
            throw new InvalidDataException("The catalog has missing or invalid step definitions. Refresh the catalog.");
        definitions = catalog.StepDefinitions;
        UpdateCatalogBadge();
        FilterCatalog();
    }

    private void UpdateCatalogBadge()
    {
        catalogBadgeTimer.Stop();
        var now = DateTimeOffset.UtcNow;
        var latestAddition = CompanionCatalog.LatestAddition(definitions, now);
        NewStepsBadge.Visibility = latestAddition.HasValue ? Visibility.Visible : Visibility.Collapsed;
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetItemStatus(StepsNavigationItem,
            latestAddition.HasValue ? "New step definitions available" : "");
        if (latestAddition is { } addedAt)
        {
            catalogBadgeTimer.Interval = addedAt + CompanionCatalog.NewWindow - now;
            catalogBadgeTimer.Start();
        }
    }

    private void FilterCatalog()
    {
        if (loading) return;
        var selected = CatalogList.SelectedItems.Cast<CompanionDefinition>().Select(item => Guid.Parse(item.Id)).ToHashSet();
        var query = SearchBox.Text.Trim();
        var matches = definitions.Where(item => item.Name.Contains(query, StringComparison.OrdinalIgnoreCase) ||
            (item.Description?.Contains(query, StringComparison.OrdinalIgnoreCase) ?? false) ||
            item.ReferenceSummary.Contains(query, StringComparison.OrdinalIgnoreCase));
        var visible = CompanionCatalog.Sort(matches, CatalogSort.SelectedIndex == 1);
        CatalogList.ItemsSource = visible;
        foreach (var item in visible.Where(item => selected.Contains(Guid.Parse(item.Id)))) CatalogList.SelectedItems.Add(item);
        CatalogCount.Text = $"{visible.Count} of {definitions.Count} step definitions";
        UpdateSelection();
    }

    private void Search_TextChanged(object sender, TextChangedEventArgs args) => FilterCatalog();

    private void CatalogSort_SelectionChanged(object sender, SelectionChangedEventArgs args) => FilterCatalog();

    private void Catalog_SelectionChanged(object sender, SelectionChangedEventArgs args)
    {
        if (loading) return;
        var selected = args.AddedItems.OfType<CompanionDefinition>().LastOrDefault()
            ?? CatalogList.SelectedItems.OfType<CompanionDefinition>().LastOrDefault();
        DetailName.Text = selected?.Name ?? "Make it yours";
        DetailId.Text = selected?.Id ?? "No selection";
        DetailContent.Text = selected?.ReferenceSummary ?? "Content is checked and imported before its steps.";
        DetailHint.Text = selected is null ? "Choose a step, or select several to import together."
            : string.IsNullOrWhiteSpace(selected.Description) ? "No description is available in this catalog. Refresh after catalog updates are published."
            : selected.Description;
        UpdateSelection();
    }

    private void UpdateSelection()
    {
        if (loading) return;
        var count = CatalogList.SelectedItems.Count;
        SelectionText.Text = count == 0 ? "No steps selected" : $"{count} step(s) selected";
        ImportButton.IsEnabled = !busy && count > 0;
        ImportButton.Content = count > 0 ? $"Import selected ({count})" : "Import selected";
    }

    private void CaptureSettings(bool save = false)
    {
        var profileName = ServerProfileNameBox.Text.Trim();
        if (profileName.Length == 0) throw new InvalidDataException("Enter a server profile name.");
        settings.ServerProfiles.Single(profile => profile.Id == settings.SelectedServerProfileId).Name = profileName;
        settings.Server = IsEmptyUrl(ServerBox.Text) ? "" : ServerBox.Text.Trim();
        settings.DashboardUrl = IsEmptyUrl(DashboardBox.Text) ? "" : DashboardBox.Text.Trim();
        settings.ServerProfiles.Single(profile => profile.Id == settings.SelectedServerProfileId).SourceRepo = SourceRepoBox.Text.Trim();
        settings.BackupPath = BackupPathBox.Text.Trim();
        settings.ModulePath = ModuleBox.Text.Trim();
        settings.Theme = (string)((ComboBoxItem)ThemeBox.SelectedItem).Content;
        settings.AlwaysOverwrite = OverwriteBox.IsChecked == true;
        CaptureOsdHistorySettings();
        settings.SavePasscode = SavePasscodeBox.IsChecked == true;
        settings.AutoConnect = AutoConnectBox.IsEnabled && AutoConnectBox.IsChecked == true;
        UpdateOfficeSettings(CaptureOfficeSettings());
        if (save) store.Save(settings, PasscodeBox.Password);
        else store.UpdateDraft(settings, PasscodeBox.Password);
    }

    private static bool SameServer(string left, string right) =>
        string.Equals(left.Trim().TrimEnd('/'), right.Trim().TrimEnd('/'), StringComparison.OrdinalIgnoreCase);

    private bool UsingLocalServer => registryConnection is not null && SameServer(settings.Server, registryConnection.Server);

    private static bool IsEmptyUrl(string value) =>
        string.IsNullOrWhiteSpace(value) || string.Equals(value.Trim(), HttpsPrefix, StringComparison.OrdinalIgnoreCase);

    private static string? SuggestDashboardUrl(string server)
    {
        if (!Uri.TryCreate(server.Trim(), UriKind.Absolute, out var uri) ||
            uri.Scheme != Uri.UriSchemeHttps || uri.UserInfo.Length > 0 ||
            uri.Query.Length > 0 || uri.Fragment.Length > 0 || uri.AbsolutePath != "/")
            return null;
        return new UriBuilder(uri) { Port = 9000, Path = "/Dashboard" }.Uri.AbsoluteUri;
    }

    private void RestoreConnectionUrls()
    {
        ServerBox.Text = IsEmptyUrl(settings.Server) ? HttpsPrefix : settings.Server;
        suggestedDashboardUrl = SuggestDashboardUrl(ServerBox.Text);
        DashboardBox.Text = IsEmptyUrl(settings.DashboardUrl) ? suggestedDashboardUrl ?? HttpsPrefix : settings.DashboardUrl;
    }

    private void RefreshServerProfiles()
    {
        var wasLoading = loading;
        loading = true;
        try
        {
            ServerProfilePicker.ItemsSource = null;
            ServerProfilePicker.ItemsSource = settings.ServerProfiles;
            ServerProfilePicker.SelectedItem = settings.ServerProfiles.Single(profile => profile.Id == settings.SelectedServerProfileId);
            ServerProfileNameBox.Text = ((ServerProfile)ServerProfilePicker.SelectedItem).Name;
            SourceRepoBox.Text = ((ServerProfile)ServerProfilePicker.SelectedItem).SourceRepo;
            DefaultServerText.Text = $"Startup default: {settings.ServerProfiles.Single(profile => profile.Id == settings.DefaultServerProfileId).Name}";
        }
        finally { loading = wasLoading; }
    }

    private void RestoreServerProfile()
    {
        loading = true;
        try
        {
            RestoreConnectionUrls();
            SavePasscodeBox.IsChecked = settings.SavePasscode;
            PasscodeBox.Password = "";
            try { PasscodeBox.Password = store.RestorePasscode(settings); }
            catch (Exception exception) when (exception is CryptographicException or FormatException)
            {
                Notify("Saved passcode unavailable", "Re-enter the passcode for this profile on this Windows user and computer.", InfoBarSeverity.Warning);
            }
            AutoConnectBox.IsChecked = settings.AutoConnect;
            UpdateAutoConnectAvailability();
            RefreshServerProfiles();
        }
        finally { loading = false; }
        InvalidateConnection();
        worker.Stop();
        CancelProductCheck();
        ClearProductUpdates();
        if (StifleRPane.Visibility == Visibility.Visible) RestoreStifleRConfig();
    }

    private async void ServerProfile_Changed(object sender, SelectionChangedEventArgs args)
    {
        if (loading || busy || ServerProfilePicker.SelectedItem is not ServerProfile selected ||
            selected.Id == settings.SelectedServerProfileId) return;
        await ExecuteAsync(token => SelectServerProfileAsync(selected, token));
    }

    private async Task SelectServerProfileAsync(ServerProfile selected, CancellationToken token)
    {
        try
        {
            CaptureSettings();
            SettingsStore.SelectServerProfile(settings, selected.Id);
            RestoreServerProfile();
        }
        finally
        {
            RefreshServerProfiles();
            if (TransferPane.Visibility == Visibility.Visible) InitializeTransferPage();
        }
        if (HomePane.Visibility == Visibility.Visible)
            await RefreshHomeAsync(token);
    }

    private async void AddServer_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(_ =>
    {
        CaptureSettings();
        var profile = new ServerProfile { Name = $"DeployR server {settings.ServerProfiles.Count + 1}" };
        settings.ServerProfiles.Add(profile);
        SettingsStore.SelectServerProfile(settings, profile.Id);
        RestoreServerProfile();
        CaptureSettings();
        return Task.CompletedTask;
    });

    private async void DefaultServer_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(_ =>
    {
        CaptureSettings();
        settings.DefaultServerProfileId = settings.SelectedServerProfileId;
        RefreshServerProfiles();
        return Task.CompletedTask;
    });

    private async void RemoveServer_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async _ =>
    {
        if (settings.ServerProfiles.Count == 1) throw new InvalidOperationException("Keep at least one server profile.");
        var profile = settings.ServerProfiles.Single(profile => profile.Id == settings.SelectedServerProfileId);
        if (await AskAsync("Remove server profile?", $"Remove '{profile.Name}' and its saved passcode? Select Save settings to keep this change. No server content will be changed.", "Remove") != ContentDialogResult.Primary) return;
        var next = settings.ServerProfiles.First(candidate => candidate.Id != profile.Id);
        settings.ServerProfiles.Remove(profile);
        if (settings.DefaultServerProfileId == profile.Id) settings.DefaultServerProfileId = next.Id;
        SettingsStore.SelectServerProfile(settings, next.Id);
        RestoreServerProfile();
        CaptureSettings();
    });

    private CheckBox[] OfficeExclusionBoxes =>
    [
        OfficeExcludeAccess, OfficeExcludeExcel, OfficeExcludeOneDrive, OfficeExcludeOneNote,
        OfficeExcludeOutlook, OfficeExcludeOutlookNew, OfficeExcludePowerPoint, OfficeExcludePublisher,
        OfficeExcludeSkype, OfficeExcludeTeams, OfficeExcludeWord
    ];

    private OfficeSettings CaptureOfficeSettings() => new()
    {
        Name = OfficeName.Text,
        NameSuffix = OfficeNameSuffix.Text,
        ItemTags = OfficeItemTags.Text,
        VersionTags = OfficeVersionTags.Text,
        XmlPath = OfficeXmlPath.Text,
        Product = (string)((ComboBoxItem)OfficeProduct.SelectedItem).Tag,
        Visio = ((ComboBoxItem)OfficeVisio.SelectedItem).Tag as string ?? "",
        Project = ((ComboBoxItem)OfficeProject.SelectedItem).Tag as string ?? "",
        AccessRuntime = OfficeAccessRuntime.IsChecked == true,
        Architecture = (string)((ComboBoxItem)OfficeArchitecture.SelectedItem).Tag,
        Channel = (string)((ComboBoxItem)OfficeChannel.SelectedItem).Tag,
        Language = (string)((ComboBoxItem)OfficeLanguage.SelectedItem).Tag,
        AdditionalLanguages = OfficeAdditionalLanguages.Text,
        ExcludedApps = OfficeExclusionBoxes.Where(box => box.IsChecked == true).Select(box => (string)box.Tag).ToList(),
        Company = OfficeCompany.Text,
        RemoveMsi = OfficeRemoveMsi.IsChecked == true,
        ShowUi = OfficeShowUi.IsChecked == true,
        AcceptEula = OfficeAcceptEula.IsChecked == true,
        CreateNewVersion = OfficeCreateNewVersion.IsChecked == true
    };

    private void RestoreOfficeSettings(OfficeSettings office)
    {
        OfficeName.Text = office.ApplicationName(officeProfile);
        OfficeNameSuffix.Text = office.NameSuffix;
        OfficeItemTags.Text = office.ItemTags;
        OfficeVersionTags.Text = office.VersionTags;
        OfficeNameSuffix.Visibility = officeProfile == 0 ? Visibility.Collapsed : Visibility.Visible;
        OfficeNameSuffix.PlaceholderText = $"variant {officeProfile}";
        OfficeXmlPath.Text = office.XmlPath;
        SelectOfficeOption(OfficeProduct, office.Product);
        SelectOfficeOption(OfficeVisio, office.Visio);
        SelectOfficeOption(OfficeProject, office.Project);
        OfficeAccessRuntime.IsChecked = office.AccessRuntime;
        SelectOfficeOption(OfficeArchitecture, office.Architecture);
        SelectOfficeOption(OfficeChannel, office.Channel);
        SelectOfficeOption(OfficeLanguage, office.Language);
        OfficeAdditionalLanguages.Text = office.AdditionalLanguages;
        var knownExclusions = OfficeExclusionBoxes.Select(box => (string)box.Tag).ToHashSet(StringComparer.Ordinal);
        if (office.ExcludedApps.Any(app => !knownExclusions.Contains(app)))
            throw new InvalidDataException("Saved Office app exclusions include an unsupported value.");
        foreach (var box in OfficeExclusionBoxes) box.IsChecked = office.ExcludedApps.Contains((string)box.Tag);
        OfficeCompany.Text = office.Company;
        OfficeRemoveMsi.IsChecked = office.RemoveMsi;
        OfficeShowUi.IsChecked = office.ShowUi;
        OfficeAcceptEula.IsChecked = office.AcceptEula;
        OfficeCreateNewVersion.IsChecked = office.CreateNewVersion;
    }

    private static void SelectOfficeOption(ComboBox combo, string value)
    {
        var selected = combo.Items.OfType<ComboBoxItem>().FirstOrDefault(item => (item.Tag as string ?? "") == value)
            ?? throw new InvalidDataException($"Unsupported saved Office option: {value}");
        combo.SelectedItem = selected;
    }

    private void WatchOfficeSettings()
    {
        foreach (var box in new[] { OfficeNameSuffix, OfficeXmlPath, OfficeAdditionalLanguages, OfficeCompany, OfficeItemTags, OfficeVersionTags })
            box.TextChanged += OfficeSettingsChanged;
        foreach (var combo in new[] { OfficeProduct, OfficeVisio, OfficeProject, OfficeArchitecture, OfficeChannel, OfficeLanguage })
            combo.SelectionChanged += OfficeSettingsChanged;
        foreach (var box in OfficeExclusionBoxes.Concat([OfficeAccessRuntime, OfficeRemoveMsi, OfficeShowUi, OfficeAcceptEula, OfficeCreateNewVersion]))
        {
            box.Checked += OfficeSettingsChanged;
            box.Unchecked += OfficeSettingsChanged;
        }
    }

    private void OfficeSettingsChanged(object sender, RoutedEventArgs args)
    {
        if (loading) return;
        try
        {
            var office = CaptureOfficeSettings();
            OfficeName.Text = office.Name = office.ApplicationName(officeProfile);
            store.SaveOffice(office, officeProfile);
            UpdateOfficeSettings(office);
            if (ReferenceEquals(sender, OfficeNameSuffix) || ReferenceEquals(sender, OfficeChannel) || ReferenceEquals(sender, OfficeXmlPath))
                ClearOfficeStatus();
        }
        catch (Exception exception)
        {
            Notify("Office settings not saved", exception.Message, InfoBarSeverity.Error);
        }
    }

    private OfficeSettings CurrentOfficeSettings => officeProfile == 0 ? settings.Office : settings.OfficeVariants[officeProfile - 1];

    private void UpdateOfficeSettings(OfficeSettings office)
    {
        if (officeProfile == 0) settings.Office = office;
        else settings.OfficeVariants[officeProfile - 1] = office;
        settings.SelectedOfficeProfile = officeProfile;
    }

    private async void OfficeProfile_Changed(object sender, SelectionChangedEventArgs args)
    {
        if (loading || OfficeProfile.SelectedIndex == officeProfile) return;
        var previous = officeProfile;
        try
        {
            var office = CaptureOfficeSettings();
            store.SaveOffice(office, officeProfile);
            UpdateOfficeSettings(office);
            loading = true;
            officeProfile = OfficeProfile.SelectedIndex;
            RestoreOfficeSettings(CurrentOfficeSettings);
            store.SaveOffice(CaptureOfficeSettings(), officeProfile);
            settings.SelectedOfficeProfile = officeProfile;
            ClearOfficeStatus();
        }
        catch (Exception exception)
        {
            loading = true;
            officeProfile = previous;
            OfficeProfile.SelectedIndex = previous;
            RestoreOfficeSettings(CurrentOfficeSettings);
            Notify("Office profile not changed", exception.Message, InfoBarSeverity.Error);
            return;
        }
        finally { loading = false; }
        // Let the dropdown finish committing its selection before disabling the page for lookup.
        await Task.Yield();
        if (connected) await ExecuteAsync(RefreshOfficeStatusAsync);
    }

    private void ApplyTheme()
    {
        Root.RequestedTheme = ThemeBox.SelectedIndex switch
        {
            1 => ElementTheme.Light, 2 => ElementTheme.Dark, _ => ElementTheme.Default
        };
        UpdateTitleBarTheme();
        consoleWindow?.ApplyTheme(Root.RequestedTheme);
    }

    private void UpdateTitleBarTheme()
    {
        var dark = Root.ActualTheme == ElementTheme.Dark;
        var stifleRUri = new Uri(dark ? "ms-appx:///Assets/StifleR.Dark.svg" : "ms-appx:///Assets/StifleR.Light.svg");
        if (StifleRNavigationIcon.Source is not SvgImageSource svg || svg.UriSource != stifleRUri)
        {
            var source = new SvgImageSource();
            source.Opened += StifleRNavigationIcon_Opened;
            source.OpenFailed += StifleRIcon_OpenFailed;
            source.UriSource = stifleRUri;
            StifleRNavigationIcon.Source = source;
        }
        var logoUri = new Uri(dark ? "ms-appx:///Assets/DeployRCompanion.Dark.png" : "ms-appx:///Assets/DeployRCompanion.png");
        if (TitleBarLogo.Source is not BitmapImage bitmap || bitmap.UriSource != logoUri)
        {
            var source = new BitmapImage(logoUri);
            TitleBarLogo.Source = source;
            NavigationLogo.Source = source;
        }
        if (!AppWindowTitleBar.IsCustomizationSupported()) return;
        var bar = AppWindow.TitleBar;
        bar.ButtonBackgroundColor = Colors.Transparent;
        bar.ButtonInactiveBackgroundColor = Colors.Transparent;
        bar.ButtonForegroundColor = dark ? Colors.White : Colors.Black;
        bar.ButtonHoverForegroundColor = bar.ButtonForegroundColor;
        bar.ButtonInactiveForegroundColor = Colors.Gray;
        bar.ButtonHoverBackgroundColor = dark
            ? Windows.UI.Color.FromArgb(32, 255, 255, 255)
            : Windows.UI.Color.FromArgb(16, 0, 0, 0);
    }

    private void Theme_Changed(object sender, SelectionChangedEventArgs args)
    {
        if (!loading) ApplyTheme();
    }

    private void ConnectionSetting_Changed(object sender, TextChangedEventArgs args)
    {
        InvalidateConnection();
        UpdateAutoConnectAvailability();
    }

    private void ServerUrl_Changed(object sender, TextChangedEventArgs args)
    {
        if (!loading && !SameServer(ServerBox.Text, settings.Server))
        {
            CancelProductCheck();
            ClearProductUpdates();
        }
        if (!loading &&
            (IsEmptyUrl(DashboardBox.Text) || (suggestedDashboardUrl is not null && SameServer(DashboardBox.Text, suggestedDashboardUrl))) &&
            SuggestDashboardUrl(ServerBox.Text) is string suggested)
        {
            suggestedDashboardUrl = suggested;
            DashboardBox.Text = suggested;
        }
        ConnectionSetting_Changed(sender, args);
    }

    private void Passcode_Changed(object sender, RoutedEventArgs args)
    {
        InvalidateConnection();
        UpdateAutoConnectAvailability();
    }

    private void SavePasscode_Changed(object sender, RoutedEventArgs args) => UpdateAutoConnectAvailability();

    private string GetConnectionPasscode() =>
        registryConnection is not null &&
        SameServer(ServerBox.Text, registryConnection.Server)
            ? registryConnection.Passcode
            : PasscodeBox.Password;

    private void UpdateAutoConnectAvailability()
    {
        if (registryConnection is not null &&
            SameServer(ServerBox.Text, registryConnection.Server))
        {
            AutoConnectBox.IsEnabled = false;
            AutoConnectBox.IsChecked = true;
            return;
        }

        var canAutoConnect = SavePasscodeBox.IsChecked == true &&
            !IsEmptyUrl(ServerBox.Text) &&
            !string.IsNullOrWhiteSpace(ModuleBox.Text) &&
            !string.IsNullOrEmpty(PasscodeBox.Password);
        AutoConnectBox.IsEnabled = canAutoConnect;
        if (!canAutoConnect) AutoConnectBox.IsChecked = false;
    }

    private void InvalidateConnection()
    {
        if (loading) return;
        resetConnection = true;
        SetConnection(null, "Not connected - select Connect");
        VersionText.Text = "Check client or connect to read the selected client's file versions.";
    }

    private void SetConnection(ServerConnection? connection, string? message = null)
    {
        connectionDiagnostic = null;
        connected = connection is not null;
        ConnectionDot.Fill = new SolidColorBrush(connected ? Colors.MediumSeaGreen : Colors.Gray);
        ConnectionText.Text = message ?? (connection is null ? "Not connected" :
            $"Connected to {connection.Server} | verified {DateTimeOffset.Parse(connection.CheckedAt).ToLocalTime():HH:mm:ss}");
        DisconnectButton.IsEnabled = connected && !busy;
        DisconnectButton.Visibility = connected && !busy ? Visibility.Visible : Visibility.Collapsed;
        OfficeStatusRefresh.IsEnabled = connected && !busy;
        UpdateApplicationActions();
        UpdateWinGetActions();
        foreach (var item in Navigation.MenuItems.OfType<NavigationViewItem>())
            item.IsEnabled = !busy && (item.Tag is not string tag || !tag.StartsWith("server-", StringComparison.Ordinal) || connected);
        if (!connected)
        {
            ClearOfficeStatus();
            foreach (var card in applicationCards)
            {
                card.ServerStatus.Text = "DeployR: Connect to check";
                card.State.Text = "Not checked";
            }
            serverItems = [];
            contributionRows = [];
            SetContentUsage(null);
            FilterServerInventory();
            contentEditTargets = [];
            FilterContentEditor();
            if (serverSection is not null)
                Navigation.SelectedItem = Navigation.MenuItems.OfType<NavigationViewItem>().First(item => item.Tag is "home");
        }
        UpdateHomeStatus();
        UpdateStifleRActions();
        UpdateWinPEActions();
        UpdateTransferState();
        UpdateBackupActions();
        UpdateTroubleshootingActions();
    }

    private void UpdateVersions(JsonObject result)
    {
        VersionText.Text = $"Client: {result["clientVersion"]?.GetValue<string>() ?? "unknown (assembly not found)"} | " +
            $"Module: {result["moduleVersion"]?.GetValue<string>() ?? "unknown (manifest not found)"}";
        ToolTipService.SetToolTip(VersionText, ModuleBox.Text);
    }

    private async Task ReadClientInfoAsync(CancellationToken token)
    {
        var outcome = await worker.RunAsync("ClientInfo", new { modulePath = ModuleBox.Text.Trim() }, "", resetConnection,
            new Progress<string>(text => ActivityBox.Text = text), token);
        resetConnection = false;
        if (outcome.Completion.Success) UpdateVersions(outcome.Result!);
        else VersionText.Text = $"Client unavailable: {outcome.Completion.ErrorMessage}";
    }

    private async Task<JsonObject> RunOperationAsync(string action, object request, CancellationToken token, string passcode = "", DashboardCredentials? dashboardCredentials = null)
    {
        ActivityBox.Text = $"Starting {action}...";
        RecordPowerShellAction(action, request);
        if (action is "TransferInventory" or "TransferPrepare" or "ContributionExport")
            ActivityDrawer.IsExpanded = true;
        var serverAction = action is "Connect" or "Inventory" or "EditInventory" or "EditContent" or "Preflight" or "Import" or
            "OfficeStatus" or "OfficeCheck" or "OfficeUpload" or "ApplicationStatus" or "ApplicationCheck" or "ApplicationUpload" or
            "WinGetCheck" or "WinGetUpload" or "DashboardApplicationUpload" or "StifleRClientCheck" or "StifleRClientUpload" or
            "WinPEDriverStatus" or "WinPEDriverCheck" or "WinPEDriverPublish" or "TransferInventory" or "TransferPrepare" or
            "ContributionReview" or "ContributionExport" or "StepBuilderCheck" or "StepBuilderPublish" or "TaskSequenceRefreshScan" or "TaskSequenceRefreshApply";
        if (serverAction)
        {
            ConnectionDot.Fill = new SolidColorBrush(Colors.Goldenrod);
            ConnectionText.Text = action switch
            {
                "TransferInventory" => $"Loading transfer inventory: {settings.Server}",
                "TransferPrepare" => $"Preparing transfer: {settings.Server}",
                _ => $"Checking server access: {settings.Server}"
            };
        }
        var outcome = await worker.RunAsync(action, request, passcode, resetConnection,
            new Progress<string>(text => ActivityBox.Text = text), token, dashboardCredentials);
        resetConnection = false;
        if (serverAction)
        {
            SetConnection(outcome.Completion.Connection);
            if (!outcome.Completion.Success && connected)
                ConnectionText.Text += outcome.Completion.ErrorKind == "ImportForbidden" ? " | Import forbidden (403)" : " | Operation failed";
        }
        if (!outcome.Completion.Success)
        {
            var message = outcome.Completion.ErrorMessage;
            if (!connected && serverAction)
            {
                connectionDiagnostic = await ReadFailedConnectionDiagnosticAsync(token);
                message += $"{Environment.NewLine}{Environment.NewLine}{connectionDiagnostic}";
                ActivityBox.Text += $"{Environment.NewLine}{connectionDiagnostic}";
                UpdateHomeStatus();
            }
            throw new InvalidOperationException($"{message}\n\nOperation files: {outcome.RunDirectory}");
        }
        return outcome.Result!;
    }

    private async Task<string> ReadFailedConnectionDiagnosticAsync(CancellationToken token)
    {
        if (!UsingLocalServer)
            return "The selected server is remote. Its Windows service status was not checked; run Companion on that DeployR server to inspect DeployRService.";
        try
        {
            var outcome = await worker.RunAsync("ServiceStatus", new { }, "", false,
                new Progress<string>(text => ActivityBox.Text += Environment.NewLine + text), token);
            if (!outcome.Completion.Success)
                return $"Could not read the local DeployRService status: {outcome.Completion.ErrorMessage}\nDiagnostic logs: {outcome.RunDirectory}";
            var status = outcome.Result!["status"]?.GetValue<string>()
                ?? throw new InvalidDataException("The service check did not return a status.");
            return ServerConnectionDiagnostics.DescribeLocalService(status);
        }
        catch (Exception exception) when (exception is IOException or InvalidOperationException or UnauthorizedAccessException or JsonException)
        {
            return $"Could not read the local DeployRService status: {exception.Message}";
        }
    }

    private void SetBusy(bool value)
    {
        busy = value;
        UpdateTransferState();
        FullBackupPane.IsEnabled = !value;
        UpdateBackupActions();
        UpdateTroubleshootingActions();
        UpdateOsdHistoryActions();
        DeploymentLogOpen.IsEnabled = !value;
        DeploymentLogRefresh.IsEnabled = !value;
        DeploymentLogList.IsEnabled = !value;
        WinPEPane.IsEnabled = !value;
        UpdateWinPEActions();
        StifleRPane.IsEnabled = !value;
        UpdateStifleRActions();
        HomePane.IsEnabled = !value;
        UpdateProductUpdateActions();
        SettingsPane.IsEnabled = !value;
        OfficePane.IsEnabled = !value;
        AutomationPane.IsEnabled = !value;
        OfficeStatusRefresh.IsEnabled = !value && connected;
        UpdateApplicationActions();
        UpdateWinGetActions();
        CatalogList.IsEnabled = !value;
        SearchBox.IsEnabled = !value;
        RefreshButton.IsEnabled = !value;
        ServerList.IsEnabled = !value;
        ServerSearchBox.IsEnabled = !value;
        ServerContentTypeFilter.IsEnabled = !value;
        ServerRefreshButton.IsEnabled = !value;
        UpdateContentUsageActions();
        UpdateStepContributionActions();
        UpdateBootstrapActions();
        UpdateStepBuilderActions();
        DeleteContentButton.IsEnabled = !value && connected;
        BootRegenerateButton.IsEnabled = !value && connected;
        ContentVersions.IsEnabled = !value;
        ServerReferences.IsEnabled = !value;
        foreach (var control in new Control[] { ContentEditList, ContentEditSearch, ContentEditTypeFilter, ContentEditRefresh, ContentEditStatus, ContentEditTagMode, ContentEditTags })
            control.IsEnabled = !value;
        UpdateContentEditSelection();
        ConnectButton.IsEnabled = !value;
        ServerProfilePicker.IsEnabled = !value;
        DisconnectButton.IsEnabled = !value && connected;
        DisconnectButton.Visibility = !value && connected ? Visibility.Visible : Visibility.Collapsed;
        CancelButton.IsEnabled = value;
        CancelButton.Visibility = value ? Visibility.Visible : Visibility.Collapsed;
        OperationProgress.Visibility = value ? Visibility.Visible : Visibility.Collapsed;
        foreach (var item in Navigation.MenuItems.OfType<NavigationViewItem>())
            item.IsEnabled = !value && (item.Tag is not string tag || !tag.StartsWith("server-", StringComparison.Ordinal) || connected);
        foreach (var item in Navigation.FooterMenuItems.OfType<NavigationViewItem>())
            item.IsEnabled = !value;
        if (Navigation.SettingsItem is NavigationViewItem settingsItem) settingsItem.IsEnabled = !value;
        UpdateSelection();
        UpdateHomeStatus();
    }

    private async Task ExecuteAsync(Func<CancellationToken, Task> operation, bool clearFeedback = true, bool disconnectOnCancel = true)
    {
        if (busy) return;
        using var cancellation = new CancellationTokenSource();
        operationCancellation = cancellation;
        SetBusy(true);
        if (clearFeedback) Feedback.IsOpen = false;
        try { await operation(cancellation.Token); }
        catch (OperationCanceledException) when (cancellation.IsCancellationRequested)
        {
            if (disconnectOnCancel) SetConnection(null, "Not connected - operation cancelled");
            ActivityBox.Text += "\nOperation cancelled. Already imported items and applied metadata changes are not rolled back.";
            Notify("Operation cancelled", disconnectOnCancel ? "Select Connect to sign in again." : "No server changes were made.", InfoBarSeverity.Warning);
        }
        catch (Exception exception)
        {
            if (exception is WorkerUnavailableException)
            {
                resetConnection = true;
                SetConnection(null, "Worker unavailable - select Connect to retry");
            }
            ActivityDrawer.IsExpanded = true;
            ActivityBox.Text += $"\nERROR: {exception.Message}";
            Notify("Operation failed", exception.Message, InfoBarSeverity.Error,
                applicationScoped: ApplicationsPane.Visibility == Visibility.Visible);
        }
        finally
        {
            operationCancellation = null;
            SetBusy(false);
        }
    }

    private void Notify(string title, string message, InfoBarSeverity severity, bool applicationScoped = false)
    {
        applicationFeedback = applicationScoped;
        Feedback.Title = title;
        Feedback.Message = message;
        Feedback.Severity = severity;
        Feedback.IsOpen = true;
    }

    private async Task<ContentDialogResult> AskAsync(string title, string message, string primary, string close = "Cancel", string secondary = "")
    {
        dialogOpen = true;
        try
        {
            var dialog = new ContentDialog
            {
                XamlRoot = Root.XamlRoot,
                RequestedTheme = Root.RequestedTheme,
                Title = title,
                Content = new ScrollViewer
                {
                    MaxHeight = 420,
                    Content = new TextBlock { Text = message, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true, MaxWidth = 540 }
                },
                PrimaryButtonText = primary,
                SecondaryButtonText = secondary,
                CloseButtonText = close,
                DefaultButton = ContentDialogButton.Close
            };
            return await dialog.ShowAsync();
        }
        finally { dialogOpen = false; }
    }

    private async void Connect_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(token => ConnectToDeployRAsync(token));

    private async Task ConnectToDeployRAsync(CancellationToken token, bool notifyConnected = true)
    {
        CaptureSettings();
        var result = await RunOperationAsync("Connect", new { settings.Server, settings.ModulePath }, token, GetConnectionPasscode());
        UpdateVersions(result);
        if (notifyConnected)
            Notify("Connected", "The authenticated session will be reused for imports.", InfoBarSeverity.Success);
        if (OfficePane.Visibility == Visibility.Visible) await RefreshOfficeStatusAsync(token);
        if (ApplicationsPane.Visibility == Visibility.Visible) await RefreshApplicationsAsync(token);
        if (StifleRPane.Visibility == Visibility.Visible) await RefreshStifleRAsync(token);
        if (WinPEPane.Visibility == Visibility.Visible) await RefreshWinPEStatusAsync(token);
    }

    private async void Refresh_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async token =>
    {
        var result = await RunOperationAsync("Refresh", new { }, token);
        // Validate the download before replacing the cached catalog.
        SetCatalog(result.Deserialize<CompanionCatalog>(CompanionJson.Options) ?? throw new InvalidDataException("The catalog is invalid."));
        var temporary = store.CatalogPath + ".tmp";
        await File.WriteAllTextAsync(temporary, result.ToJsonString(CompanionJson.Options), token);
        File.Move(temporary, store.CatalogPath, overwrite: true);
        Notify("Catalog refreshed", $"{definitions.Count} step definitions are ready to explore.", InfoBarSeverity.Success);
    });

    private async void Import_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async token =>
    {
        var ids = CatalogList.SelectedItems.Cast<CompanionDefinition>().Select(item => item.Id).ToArray();
        if (ids.Length == 0) throw new InvalidOperationException("Select one or more step definitions.");
        CaptureSettings();
        if (await AskAsync("Import selected steps?", $"Scan and import {ids.Length} step(s) into {settings.Server}? You can review or skip conflicts before any server changes.", "Scan & import") != ContentDialogResult.Primary) return;
        var downloadPath = Path.Combine(store.DataRoot, "Downloads");
        Directory.CreateDirectory(downloadPath);
        // Sample content gets a stable folder only in a usable SourceRepo on this server; otherwise it stays in the staging download.
        var sourceRoot = await ResolveStorageAsync("Companion Content", token, downloadPath);
        var contentSourceRoot = string.Equals(sourceRoot, downloadPath, StringComparison.OrdinalIgnoreCase) ? "" : sourceRoot;
        var result = await RunOperationAsync("Preflight", new { settings.Server, settings.ModulePath, downloadPath, contentSourceRoot, ids, manifestPath = store.CatalogPath }, token, GetConnectionPasscode());
        var plan = result.Deserialize<ImportPlan>(CompanionJson.Options) ?? throw new InvalidDataException("The import scan returned no plan.");
        var decisions = new List<ImportDecision>();
        foreach (var item in plan.Items)
        {
            var action = item.Action;
            if (item.References.Any(id => decisions.Any(decision => decision.Key == $"ContentItem/{id}" && decision.Action == "Skip"))) action = "Skip";
            if (action == "Update" && !settings.AlwaysOverwrite)
            {
                var answer = await AskAsync("Overwrite matching GUID?",
                    $"{item.Type}: {item.Name}\nGUID: {item.Id}\nServer name: {item.ExistingName}\n\nOverwrite this item? Skipping required content also skips dependent steps. Cancel ends the entire import before any writes.",
                    "Overwrite", "Cancel import", "Skip");
                if (answer == ContentDialogResult.None) { NotifyCancelledScan(); return; }
                if (answer == ContentDialogResult.Secondary) action = "Skip";
            }
            if (action is not ("Reuse" or "Skip") && item.NameMatches.Count > 0)
            {
                var matches = string.Join("\n", item.NameMatches.Select(match => $"{match.Name} [{match.Id}]"));
                var answer = await AskAsync("Same name, different GUID",
                    $"{item.Name}\nIncoming GUID: {item.Id}\n\nName-only matches:\n{matches}\n\nContinue with the incoming GUID? Existing name-only matches will not be overwritten or remapped. Duplicate names may result.",
                    "Continue", "Cancel import", "Skip");
                if (answer == ContentDialogResult.None) { NotifyCancelledScan(); return; }
                if (answer == ContentDialogResult.Secondary) action = "Skip";
            }
            decisions.Add(new ImportDecision(item.Key, action, item.NameMatches.Select(match => match.Id).ToArray()));
        }
        var imported = await RunOperationAsync("Import", new { settings.Server, settings.ModulePath, plan.PlanId, decisions, settings.AlwaysOverwrite }, token);
        var summary = $"Created: {imported["counts"]?["Create"]}, updated: {imported["counts"]?["Update"]}, reused: {imported["counts"]?["Reuse"]}, skipped: {imported["counts"]?["Skip"]}.";
        var folders = imported["sourceFolders"]?.AsArray().Select(node => node?.GetValue<string>()).OfType<string>().ToArray() ?? [];
        var notes = imported["sourceNotes"]?.AsArray().Count ?? 0;
        if (folders.Length > 0) summary += $"\nSample content source: {string.Join("; ", folders)}";
        var confirmed = Names(imported["confirmed"]);
        var unconfirmed = Names(imported["unconfirmed"]);
        if (confirmed.Length > 0) summary += $"\nConfirmed on the server: {string.Join(", ", confirmed)}";
        if (unconfirmed.Length > 0)
            Notify("Import finished - check the server", $"{summary}\nCould not be confirmed on the server: {string.Join("; ", unconfirmed)}", InfoBarSeverity.Warning);
        else if (notes > 0)
            Notify("Import complete - review sample files", $"{summary}\n{notes} sample file(s) differ from your SourceRepo copy and were not replaced. See the activity log.", InfoBarSeverity.Warning);
        else Notify("Import complete", summary, InfoBarSeverity.Success);
        ActivityDrawer.IsExpanded = true;
    });

    private static string[] Names(JsonNode? list) => list?.AsArray().Select(node => node?.GetValue<string>()).OfType<string>().ToArray() ?? [];

    private void NotifyCancelledScan() => Notify("Import cancelled", "No server changes were made.", InfoBarSeverity.Informational);

    private async void Setup_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async token =>
    {
        CaptureSettings();
        if (await AskAsync("Download the DeployR client?", "The download can be hundreds of megabytes. Extraction requires running this app as administrator. No task sequence will be started.", "Download") != ContentDialogResult.Primary) return;
        var result = await RunOperationAsync("SetupClient", new { settings.Server, dataRoot = store.DataRoot }, token);
        ModuleBox.Text = result["modulePath"]!.GetValue<string>();
        CaptureSettings();
        UpdateVersions(result);
        Notify("Client ready", "The client was extracted into its version-named folder.", InfoBarSeverity.Success);
    });

    private async void ClientInfo_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(ReadClientInfoAsync);

    private async void Save_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(_ =>
    {
        CaptureSettings(save: true);
        RefreshServerProfiles();
        Notify("Settings saved", store.SettingsLocation, InfoBarSeverity.Success);
        return Task.CompletedTask;
    });

    private async void BrowseSourceRepo_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async _ =>
    {
        var picker = new FolderPicker(AppWindow.Id);
        var folder = await picker.PickSingleFolderAsync();
        if (folder is not null) SourceRepoBox.Text = folder.Path;
    });

    private async void BrowseBackupPath_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async _ =>
    {
        var picker = new FolderPicker(AppWindow.Id);
        var folder = await picker.PickSingleFolderAsync();
        if (folder is not null) BackupPathBox.Text = folder.Path;
    });

    private async void BrowseOfficeXml_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async _ =>
    {
        var picker = new FileOpenPicker(AppWindow.Id);
        picker.FileTypeFilter.Add(".xml");
        var file = await picker.PickSingleFileAsync();
        if (file is not null) OfficeXmlPath.Text = file.Path;
    });

    private async Task<System.Xml.Linq.XDocument> ReadOfficeConfigurationAsync(CancellationToken token)
    {
        var xmlPath = OfficeXmlPath.Text.Trim();
        var products = new[] { ((ComboBoxItem)OfficeVisio.SelectedItem).Tag as string,
            ((ComboBoxItem)OfficeProject.SelectedItem).Tag as string,
            OfficeAccessRuntime.IsChecked == true ? "AccessRuntimeRetail" : "" }
            .OfType<string>()
            .Where(product => product.Length > 0).ToArray();
        var exclusions = OfficeExclusionBoxes
            .Where(box => box.IsChecked == true).Select(box => (string)box.Tag).ToList();
        if (OfficeExcludeOneDrive.IsChecked == true) exclusions.Add("Groove");
        var configuration = xmlPath.Length == 0
            ? OfficePackage.CreateConfiguration(
                (string)((ComboBoxItem)OfficeProduct.SelectedItem).Tag,
                products,
                (string)((ComboBoxItem)OfficeArchitecture.SelectedItem).Tag,
                (string)((ComboBoxItem)OfficeChannel.SelectedItem).Tag,
                (string)((ComboBoxItem)OfficeLanguage.SelectedItem).Tag, OfficeAdditionalLanguages.Text,
                exclusions, OfficeCompany.Text, OfficeRemoveMsi.IsChecked == true,
                OfficeShowUi.IsChecked == true, OfficeAcceptEula.IsChecked == true)
            : OfficePackage.ReadConfiguration(await File.ReadAllTextAsync(xmlPath, token));
        return OfficePackage.ReadConfiguration(configuration.ToString());
    }

    private void ClearOfficeStatus()
    {
        officeComparison = null;
        OfficeChanges.IsEnabled = false;
        SetOfficeUpdateBanner(connected ? "Refresh Office status" : "Connect to compare Office builds",
            connected ? "The selection changed. Refresh to compare uploaded and online builds." : "Connect to DeployR to check whether newer Office content is available.",
            InfoBarSeverity.Informational);
        OfficeServerStatus.Text = connected
            ? "Selection changed. Refresh status to check the content item."
            : "Connect to DeployR to check the content item.";
        OfficeOnlineStatus.Text = connected
            ? "Refresh status to check the available online build."
            : "Connect to DeployR to check the available online build.";
    }

    private async void OfficeStatusRefresh_Click(object sender, RoutedEventArgs args) =>
        await ExecuteAsync(RefreshOfficeStatusAsync);

    private async Task RefreshOfficeStatusAsync(CancellationToken token)
    {
        if (!connected) throw new InvalidOperationException("Connect to DeployR before checking Office status.");
        ClearOfficeStatus();
        SetOfficeUpdateBanner("Checking Office builds", "Comparing the uploaded content with Microsoft's online build.", InfoBarSeverity.Informational);
        OfficeServerStatus.Text = $"Checking content item on {settings.Server}...";
        OfficeOnlineStatus.Text = "Checking Microsoft's available online build...";
        string? itemId = null;
        Version? uploaded = null;
        Version? online = null;
        string? channel = null;
        string? pinned = null;
        var errors = new List<string>();
        try
        {
            try
            {
                var result = await RunOperationAsync("OfficeStatus",
                    new { settings.Server, settings.ModulePath, name = OfficeName.Text.Trim() }, token);
                var id = result["id"]?.GetValue<string>() ?? throw new InvalidDataException("Office status returned no item ID.");
                var build = result["uploadedBuild"]?.GetValue<string>() ?? "";
                itemId = id;
                if (build.Length > 0) uploaded = OfficePackage.ParseBuild(build);
                var updated = result["lastModifiedDate"]?.GetValue<string>() ?? "";
                var updatedText = updated.Length == 0 ? "Not recorded"
                    : DateTimeOffset.TryParse(updated, CultureInfo.InvariantCulture, DateTimeStyles.None, out var date)
                        ? date.ToLocalTime().ToString("g") : throw new InvalidDataException("The server returned an invalid Office update date.");
                OfficeServerStatus.Text = id.Length == 0
                    ? $"Content item '{OfficeName.Text.Trim()}' does not exist on {settings.Server}."
                    : $"Content item '{OfficeName.Text.Trim()}' exists on {settings.Server}.\nLast updated: {updatedText}\nUploaded build: {(build.Length == 0 ? "Unknown (no build recorded on uploaded versions)" : build)}";
            }
            catch (Exception exception) when (!token.IsCancellationRequested && exception is not WorkerUnavailableException)
            {
                OfficeServerStatus.Text = $"Server status unavailable: {exception.Message}";
                errors.Add(exception.Message);
            }
            try
            {
                var configuration = await ReadOfficeConfigurationAsync(token);
                var build = await OfficePackage.GetLatestBuildAsync(configuration, token);
                online = build;
                channel = (string?)configuration.Root!.Element("Add")!.Attribute("Channel") ?? "Current";
                OfficeOnlineStatus.Text = $"Available online build ({channel}): {build}";
                pinned = (string?)configuration.Root.Element("Add")!.Attribute("Version");
                if (!string.IsNullOrWhiteSpace(pinned)) OfficeOnlineStatus.Text += $"\nConfigured XML build: {pinned}";
            }
            catch (Exception exception) when (!token.IsCancellationRequested)
            {
                OfficeOnlineStatus.Text = $"Online build unavailable: {exception.Message}";
                errors.Add(exception.Message);
            }
            if (errors.Count > 0)
            {
                SetOfficeUpdateBanner("Office comparison unavailable", "One or more checks failed. Review the status details below and refresh to retry.", InfoBarSeverity.Warning);
                throw new InvalidOperationException(string.Join("\n", errors));
            }
            ShowOfficeComparison(itemId ?? throw new InvalidDataException("Missing Office content lookup."),
                uploaded, online ?? throw new InvalidDataException("Missing online Office build."),
                channel ?? throw new InvalidDataException("Missing Office channel."), pinned);
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested)
        {
            ClearOfficeStatus();
            throw;
        }
    }

    private async void OfficeBuild_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async token =>
    {
        CaptureSettings();
        var name = OfficeName.Text.Trim();
        if (name.Length == 0) throw new InvalidDataException("Enter a DeployR application name.");
        var profileNames = new[] { settings.Office }.Concat(settings.OfficeVariants)
            .Select((office, index) => office.ApplicationName(index)).ToArray();
        if (profileNames.Distinct(StringComparer.OrdinalIgnoreCase).Count() != 4)
            throw new InvalidDataException("Choose different name suffixes so all four Office applications have unique names.");
        if (!connected) throw new InvalidOperationException("Connect to DeployR before creating an Office application.");
        var passcode = GetConnectionPasscode();
        var configuration = await ReadOfficeConfigurationAsync(token);
        var match = await RunOperationAsync("OfficeCheck", new { settings.Server, settings.ModulePath, name }, token, passcode);
        var existingId = match["id"]?.GetValue<string>() ?? throw new InvalidDataException("Office preflight returned no item ID.");
        var availableBuild = await OfficePackage.GetAvailableBuildAsync(configuration, token);
        var uploadedBuildText = match["uploadedBuild"]?.GetValue<string>() ?? "";
        Version? uploadedBuild = null;
        if (uploadedBuildText.Length > 0)
            uploadedBuild = Version.Parse(uploadedBuildText);
        if (uploadedBuild is not null && availableBuild <= uploadedBuild)
        {
            Notify("Office is up to date", $"Available build: {availableBuild}. Previously uploaded: {uploadedBuild}. Download and upload skipped.", InfoBarSeverity.Informational);
            return;
        }
        var createNewVersion = OfficeCreateNewVersion.IsChecked == true;
        var officePath = await ResolveStorageAsync("Office", token);
        var target = existingId.Length == 0
            ? $"Create a new folder-type application named '{name}'."
            : createNewVersion
                ? $"Add a new in-development version to the existing application '{name}' [{existingId}]."
                : $"Overwrite version 1 of '{name}' [{existingId}], creating version 1 if it is missing. Existing version 1 content will be permanently replaced; other versions are unchanged.";
        var answer = await AskAsync("Build and upload Office?",
            $"{target}\n\nAvailable Office build: {availableBuild}." +
            (uploadedBuild is not null ? $" An updated build is available; previously uploaded: {uploadedBuild}." : " No previously uploaded build was identified.") +
            $"\n\nDownload and run Microsoft's Office Deployment Tool, download the configured Office files, then capture and upload them through DeployR at {settings.Server}. " +
            $"The download can be several gigabytes and local WIM capture requires additional disk space. Files will be retained under {officePath}. " +
            "Silent tool extraction accepts the Office Deployment Tool license. SourcePath and DownloadPath in imported XML are removed so the package uses its local content. " +
            "Any product keys or other settings in the XML will be included in the uploaded content. Server items and versions are not rolled back if an upload fails.",
            existingId.Length == 0 ? "Build and upload" : createNewVersion ? "Add version" : "Overwrite version 1");
        if (answer != ContentDialogResult.Primary) return;
        ActivityDrawer.IsExpanded = true;
        RecordPowerShellStep("office-package");
        var folder = await OfficePackage.PrepareAsync(officePath, configuration,
            new Progress<string>(text => ActivityBox.Text = text), token);
        var result = await RunOperationAsync("OfficeUpload",
            new { settings.Server, settings.ModulePath, name, existingId, contentFolder = folder, createNewVersion,
                itemTags = ApplicationPackage.SplitTags(OfficeItemTags.Text), versionTags = ApplicationPackage.SplitTags(OfficeVersionTags.Text) },
            token, passcode);
        ClearOfficeStatus();
        Notify(result["skipped"]?.GetValue<bool>() == true ? "Office upload skipped" : "Office application uploaded",
            result["skipped"]?.GetValue<bool>() == true
                ? $"Downloaded build is not newer than the previously uploaded build. Upload skipped. Files retained at {folder}."
                : $"Content item {result["id"]}, version {result["version"]} is in development. Files retained at {folder}.",
            result["skipped"]?.GetValue<bool>() == true ? InfoBarSeverity.Informational : InfoBarSeverity.Success);
    });

    private void CreateApplicationCards()
    {
        foreach (var definition in ApplicationPackage.Catalog)
        {
            var card = new ApplicationCard(definition, new ApplicationSettings());
            card.SettingsChanged += ApplicationSettingsChanged;
            card.BuildRequested += async selected => await ExecuteAsync(token => BuildApplicationsAsync([selected], token));
            applicationCards.Add(card);
            ApplicationCards.Children.Add(card.View);
        }
    }

    private void ApplicationSettingsChanged(ApplicationCard card, bool queryChanged)
    {
        if (queryChanged)
        {
            card.Release = null;
            card.OnlineStatus.Text = "Online: Settings changed - refresh versions";
            card.State.Text = "Not checked";
        }
        UpdateApplicationActions();
    }

    private void UpdateApplicationActions()
    {
        ApplicationsRefresh.IsEnabled = !busy;
        ApplicationsBuild.IsEnabled = !busy && connected && applicationCards.Any(card => card.Selected.IsChecked == true);
        foreach (var card in applicationCards)
        {
            card.View.IsEnabled = !busy;
            card.Build.IsEnabled = !busy && connected;
        }
    }

    private async void ApplicationsRefresh_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(RefreshApplicationsAsync);
    private async void ApplicationsBuild_Click(object sender, RoutedEventArgs args) =>
        await ExecuteAsync(token => BuildApplicationsAsync(applicationCards.Where(card => card.Selected.IsChecked == true).ToArray(), token));

    private static string ApplicationErrorSummary(IEnumerable<string> names) =>
        string.Join("\n", names.Distinct(StringComparer.Ordinal).Select(name => $"App ({name}) has an error; details are on its card."));

    private async Task RefreshApplicationsAsync(CancellationToken token)
    {
        var applicationErrors = new HashSet<string>(StringComparer.Ordinal);
        string? serverError = null;
        JsonArray? inventory = null;
        foreach (var card in applicationCards)
        {
            card.Release = null;
            card.ServerStatus.Text = connected ? "DeployR: Checking..." : "DeployR: Connect to check";
            card.OnlineStatus.Text = "Online: Checking...";
            card.State.Text = "Not checked";
        }
        if (connected)
        {
            try
            {
                var result = await RunOperationAsync("ApplicationStatus",
                    new { settings.Server, settings.ModulePath, names = applicationCards.Select(card => card.Definition.Name).ToArray() }, token);
                inventory = result["items"] as JsonArray ?? throw new InvalidDataException("Application status returned no items.");
                if (inventory.Count != applicationCards.Count) throw new InvalidDataException("Application status returned an incomplete list.");
            }
            catch (Exception exception) when (!token.IsCancellationRequested && exception is not WorkerUnavailableException)
            {
                foreach (var card in applicationCards) card.ServerStatus.Text = "DeployR: Lookup failed";
                serverError = exception.Message;
            }
        }
        foreach (var card in applicationCards)
        {
            token.ThrowIfCancellationRequested();
            JsonNode? item = null;
            var installed = "";
            var exists = false;
            try
            {
                item = inventory?.SingleOrDefault(value => value?["name"]?.GetValue<string>() == card.Definition.Name);
                installed = item?["uploadedBuild"]?.GetValue<string>() ?? "";
                exists = item?["id"]?.GetValue<string>() is string id && id.Length > 0;
                if (item is not null)
                {
                    card.LoadServerTags(settings.Server, item["id"]?.GetValue<string>() ?? "",
                        ReadApplicationTags(item["itemTags"], card.Definition.Name, "content item"),
                        ReadApplicationTags(item["versionTags"], card.Definition.Name, "content version"));
                    var updated = item["lastModifiedDate"]?.GetValue<string>() ?? "";
                    card.ServerStatus.Text = exists
                        ? $"DeployR: {(installed.Length == 0 ? "Build unknown" : installed)} | Last updated: {(updated.Length == 0 ? "Not recorded" : DateTimeOffset.Parse(updated, CultureInfo.InvariantCulture).ToLocalTime().ToString("g"))}"
                        : "DeployR: Not created";
                }
            }
            catch (Exception exception) when (exception is InvalidDataException or InvalidOperationException or FormatException)
            {
                // One malformed item must not leave the remaining cards on "Checking...".
                item = null;
                card.ServerStatus.Text = $"DeployR: Lookup failed - {exception.Message}";
                applicationErrors.Add(card.Definition.Name);
            }
            try
            {
                card.Release = await ApplicationPackage.GetReleaseAsync(card.Definition, card.Capture(), token);
                card.OnlineStatus.Text = $"Online: {card.Release.Version}";
                card.State.Text = item is null ? "Server not checked" : !exists ? "Not created"
                    : installed.Length == 0 ? "Uploaded build unknown"
                    : ApplicationPackage.ParseVersion(card.Release.Version) > ApplicationPackage.ParseVersion(installed)
                        ? "Update available" : "Up to date";
            }
            catch (Exception exception) when (!token.IsCancellationRequested)
            {
                card.OnlineStatus.Text = $"Online: Lookup failed - {exception.Message}";
                card.State.Text = "Lookup failed";
                applicationErrors.Add(card.Definition.Name);
            }
        }
        var summary = ApplicationErrorSummary(applicationCards.Where(card => applicationErrors.Contains(card.Definition.Name))
            .Select(card => card.Definition.Name));
        if (serverError is not null)
            throw new InvalidOperationException(serverError + (summary.Length > 0 ? $"\n{summary}" : ""));
        if (summary.Length > 0) Notify("Application lookup issues", summary, InfoBarSeverity.Warning, applicationScoped: true);
    }

    private static string[] ReadApplicationTags(JsonNode? value, string application, string level)
    {
        if (value is null) return [];
        if (value is not JsonArray tags)
            throw new InvalidDataException($"{application}: {level} tags must be a JSON array, but the worker returned {value.GetValueKind()}. Refresh using the latest Companion worker.");
        return tags.Select(tag =>
        {
            if (tag is JsonValue json && json.TryGetValue<string>(out var text)) return text;
            throw new InvalidDataException($"{application}: {level} tags contain a non-text value ({tag?.GetValueKind().ToString() ?? "Null"}).");
        }).Where(tag => !string.IsNullOrWhiteSpace(tag)).ToArray();
    }

    private async Task BuildApplicationsAsync(ApplicationCard[] cards, CancellationToken token)
    {
        if (!connected) throw new InvalidOperationException("Connect to DeployR before creating applications.");
        if (cards.Length == 0) throw new InvalidOperationException("Select at least one application.");
        CaptureSettings();
        var passcode = GetConnectionPasscode();
        var plans = new List<(ApplicationCard Card, ApplicationRelease Release, string Id, ApplicationSettings Settings)>();
        foreach (var card in cards)
        {
            try
            {
                var options = card.Capture();
                var release = await ApplicationPackage.GetReleaseAsync(card.Definition, options, token);
                var match = await RunOperationAsync("ApplicationCheck",
                    new
                    {
                        settings.Server, settings.ModulePath, name = card.Definition.Name, architecture = options.Architecture,
                        language = card.Definition.Localized ? options.Language : ""
                    }, token, passcode);
                var id = match["id"]?.GetValue<string>() ?? throw new InvalidDataException("Application preflight returned no item ID.");
                var previous = match["uploadedBuild"]?.GetValue<string>() ?? "";
                if (previous.Length > 0 && ApplicationPackage.ParseVersion(release.Version) <= ApplicationPackage.ParseVersion(previous))
                {
                    card.State.Text = $"Skipped - already at {previous}";
                    continue;
                }
                plans.Add((card, release, id, options));
            }
            catch (Exception exception) when (!token.IsCancellationRequested && exception is not WorkerUnavailableException)
            {
                card.State.Text = $"Failed - {exception.Message}";
                ActivityBox.Text += $"\nERROR: {card.Definition.Name}: {exception.Message}";
                Notify("Application update issue", $"{ApplicationErrorSummary([card.Definition.Name])}\nReview stopped; no applications were uploaded.", InfoBarSeverity.Warning, applicationScoped: true);
                return;
            }
        }
        if (plans.Count == 0)
        {
            Notify("Applications up to date", "All selected applications already have the same or a newer uploaded version.", InfoBarSeverity.Informational);
            return;
        }
        var summary = string.Join("\n", plans.Select(plan =>
            $"{plan.Card.Definition.Name} {plan.Release.Version}: {(plan.Id.Length == 0 ? "create item and version 1" : plan.Settings.CreateNewVersion ? "add new version" : "overwrite version 1")}"));
        var downloadPath = await ResolveStorageAsync("Applications", token);
        if (await AskAsync("Create/update applications?", $"{summary}\n\nVersion 1 overwrites permanently replace its content. Other versions are unchanged. Downloads use official vendor/release sources. Installers are not run locally. The authenticated DeployR connection uploads a locally created WIM without Dashboard credentials. New versions remain in development.\n\nFiles are retained under {downloadPath}. Failed uploads can leave metadata; completed changes are not rolled back.", "Download and upload") != ContentDialogResult.Primary) return;
        var failures = new List<string>();
        foreach (var plan in plans)
        {
            token.ThrowIfCancellationRequested();
            try
            {
                plan.Card.State.Text = "Downloading...";
                RecordPowerShellStep("application-package");
                var package = await ApplicationPackage.PrepareAsync(plan.Card.Definition, plan.Release, downloadPath,
                    new Progress<string>(text => ActivityBox.Text = text), token);
                plan.Card.State.Text = "Uploading...";
                var result = await RunOperationAsync("ApplicationUpload", new
                {
                    settings.Server, settings.ModulePath, name = plan.Card.Definition.Name, existingId = plan.Id, contentFolder = package.Folder,
                    installerFile = package.InstallerFile, installationCommand = package.InstallationCommand,
                    applicationVersion = plan.Release.Version, architecture = plan.Settings.Architecture,
                    language = plan.Card.Definition.Localized ? plan.Settings.Language : "",
                    createNewVersion = plan.Settings.CreateNewVersion,
                    itemTags = ApplicationPackage.SplitTags(plan.Settings.ItemTags),
                    versionTags = ApplicationPackage.SplitTags(plan.Settings.VersionTags)
                }, token, passcode);
                plan.Card.State.Text = result["skipped"]?.GetValue<bool>() == true ? "Skipped - version no longer newer" : $"Uploaded - version {result["version"]} in development";
                plan.Card.ServerStatus.Text = result["skipped"]?.GetValue<bool>() == true
                    ? "DeployR: Refresh versions for current metadata"
                    : $"DeployR: {plan.Release.Version} | Refresh versions for current metadata";
            }
            catch (Exception exception) when (!token.IsCancellationRequested && exception is not WorkerUnavailableException)
            {
                plan.Card.State.Text = $"Failed - {exception.Message}";
                failures.Add(plan.Card.Definition.Name);
                ActivityBox.Text += $"\nERROR: {plan.Card.Definition.Name}: {exception.Message}";
            }
        }
        if (failures.Count > 0)
        {
            Notify("Application update issues", ApplicationErrorSummary(failures), InfoBarSeverity.Warning, applicationScoped: true);
            return;
        }
        Notify("Applications processed", $"{plans.Count} application(s) processed. Review and activate uploaded versions in DeployR.", InfoBarSeverity.Success);
    }

    private async void OpenData_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(_ =>
    {
        Process.Start(new ProcessStartInfo(store.DataRoot) { UseShellExecute = true });
        return Task.CompletedTask;
    });

    private async void Disconnect_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(_ =>
    {
        worker.Stop();
        resetConnection = true;
        SetConnection(null, "Disconnected - select Connect to sign in again");
        Notify("Disconnected", "The app's authenticated session has been discarded.", InfoBarSeverity.Informational);
        return Task.CompletedTask;
    });

    private async void Cancel_Click(object sender, RoutedEventArgs args)
    {
        if (!busy || dialogOpen || installingProducts || backupRunning) return;
        try
        {
            if (await AskAsync("Cancel this operation?", "Already imported items and applied metadata changes will remain on the server. The authenticated worker session will be discarded.", "Cancel operation", "Keep working") != ContentDialogResult.Primary) return;
            // The operation may have finished while the dialog was open; do not discard a session nothing is using.
            if (!busy || installingProducts || backupRunning) return;
            operationCancellation?.Cancel();
            worker.Stop();
            ResetTransferDestination();
            resetConnection = true;
            SetConnection(null, "Not connected - operation cancelled");
        }
        catch (Exception exception) { Notify("Cancellation failed", exception.Message, InfoBarSeverity.Error); }
    }

    private async void Window_Closing(AppWindow sender, AppWindowClosingEventArgs args)
    {
        if (allowClose) return;
        args.Cancel = true;
        if (installingProducts)
        {
            Notify("Product upgrade in progress", "Wait for the upgrade to finish before closing Companion. Check the activity/MSI logs for progress.", InfoBarSeverity.Warning);
            return;
        }
        if (backupRunning)
        {
            Notify("Backup in progress", "Wait for the backup and service restart to finish before closing.", InfoBarSeverity.Warning);
            return;
        }
        if (closing || dialogOpen) return;
        closing = true;
        try
        {
            if (busy && await AskAsync("Close DeployR Companion?", "Cancel the running operation and close? Already imported items and applied metadata changes will remain.", "Cancel operation & close", "Keep open") != ContentDialogResult.Primary) return;
            if (!await ConfirmDiscardAutomationAsync() || !await ConfirmDiscardStepAsync()) return;
            operationCancellation?.Cancel();
            CancelProductCheck();
            if (productCheckTask is not null) await productCheckTask;
            automationTimer?.Stop();
            worker.Dispose();
            transferWorker?.Dispose();
            DiscardPreparedWinPE();
            consoleWindow?.Close();
            allowClose = true;
            Close();
        }
        catch (Exception exception) { Notify("Unable to close", exception.Message, InfoBarSeverity.Error); }
        finally { closing = false; }
    }
}
