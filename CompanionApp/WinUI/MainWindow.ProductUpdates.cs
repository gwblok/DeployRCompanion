using System.Diagnostics;
using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace DeployRCompanion;

public sealed partial class MainWindow
{
    public sealed class InstalledProductComponent
    {
        public string Name { get; set; } = "";
        public string Version { get; set; } = "";
    }

    public sealed class ProductUpdateRow
    {
        public string Id { get; set; } = "";
        public string Name { get; set; } = "";
        public string InstalledVersion { get; set; } = "";
        public string InstalledState { get; set; } = "";
        public string AvailableVersion { get; set; } = "";
        public string Channel { get; set; } = "";
        public bool CanUpgrade { get; set; }
        public string Status { get; set; } = "";
        public string Error { get; set; } = "";
        public List<InstalledProductComponent> Components { get; set; } = [];
        public string Versions => $"Installed: {InstalledVersion} | Available: {(AvailableVersion.Length == 0 ? "Check failed" : AvailableVersion)} | Channel: {Channel}";
        public string Details => string.Join(Environment.NewLine, Components.Select(component => $"{component.Name}: {component.Version}")) +
            (Error.Length == 0 ? "" : $"{Environment.NewLine}ERROR: {Error}");
    }

    private bool installingProducts;
    private bool productCheckIncomplete;
    private string? productRunDirectory;

    private Task<string> ResolveStorageAsync(string category, CancellationToken token)
    {
        var sourceRepo = settings.ServerProfiles.Single(profile => profile.Id == settings.SelectedServerProfileId).SourceRepo;
        var local = UsingLocalServer;
        var fallback = Path.Combine(store.DataRoot, category == "Content" ? "Downloads" : category);
        IProgress<string> progress = new Progress<string>(message =>
        {
            ActivityBox.Text += Environment.NewLine + message;
            if (message.StartsWith("WARNING:", StringComparison.Ordinal))
            {
                ActivityDrawer.IsExpanded = true;
                Notify("SourceRepo fallback", message, InfoBarSeverity.Warning);
            }
        });
        return Task.Run(() => ContentStorage.Resolve(sourceRepo, local, category, fallback, progress.Report), token);
    }

    private void UpdateProductUpdateActions()
    {
        if (loading) return;
        var local = UsingLocalServer;
        ProductAvailability.Text = !local
            ? "Product updates are available only when Companion is running directly on the selected DeployR server. Remote updates are not supported."
            : AutomationEnvironment.IsAdministrator
                ? "Local DeployR server detected. Review installed and available versions before upgrading. Services may restart; a maintenance window and verified database backups are required."
                : "Local DeployR server detected. Version checks are read-only. Run Companion as administrator to install upgrades.";
        ProductRefresh.IsEnabled = local && !busy;
        ProductPreview.IsEnabled = local && !busy;
        ProductUpdatesList.IsEnabled = local && !busy;
        var selected = ProductUpdatesList.SelectedItems.Cast<ProductUpdateRow>().ToArray();
        ProductUpgrade.IsEnabled = local && !busy && AutomationEnvironment.IsAdministrator &&
            selected.Length > 0 && selected.All(product => product.CanUpgrade);
        ProductLogs.IsEnabled = local && !busy && productRunDirectory is not null;
    }

    private void ClearProductUpdates()
    {
        productCheckIncomplete = false;
        ProductUpdatesList.ItemsSource = null;
        ProductCheckedAt.Text = "Versions have not been checked.";
        UpdateProductUpdateActions();
        UpdateHomeStatus();
    }

    private async Task RefreshProductUpdatesAsync(CancellationToken token)
    {
        CaptureSettings();
        ClearProductUpdates();
        if (!UsingLocalServer) return;
        productCheckIncomplete = true;
        HomeUpdatesSummary.Text = "Checking installed and online versions...";
        try
        {
            using var updates = new WorkerSession(Path.Combine(AppContext.BaseDirectory, "Worker", "CompanionWorker.ps1"), store.DataRoot);
            RecordPowerShellAction("ProductStatus", new { server = settings.Server, includePreview = ProductPreview.IsChecked == true });
            var outcome = await updates.RunAsync("ProductStatus",
                new { server = settings.Server, includePreview = ProductPreview.IsChecked == true },
                "", true, new Progress<string>(text => ActivityBox.Text = text), token);
            productRunDirectory = outcome.RunDirectory;
            if (!outcome.Completion.Success)
                throw new InvalidOperationException($"{outcome.Completion.ErrorMessage}\nLogs: {outcome.RunDirectory}");
            var rows = outcome.Result!["products"]?.Deserialize<List<ProductUpdateRow>>(CompanionJson.Options)
                ?? throw new InvalidDataException("Product status did not return an installed/release inventory.");
            ProductUpdatesList.ItemsSource = rows;
            ProductCheckedAt.Text = $"Last checked: {DateTime.Now:g}. Select available updates to review the upgrade.";
            var errors = rows.Where(row => row.Error.Length > 0).Select(row => $"{row.Name}: {row.Error}").ToArray();
            if (errors.Length > 0) throw new InvalidOperationException(string.Join(Environment.NewLine, errors));
            productCheckIncomplete = false;
        }
        finally { UpdateHomeStatus(); }
    }

    private async void ProductRefresh_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(RefreshProductUpdatesAsync);
    private async void ProductPreview_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(RefreshProductUpdatesAsync);
    private void ProductSelection_Changed(object sender, SelectionChangedEventArgs args) => UpdateProductUpdateActions();

    private async void ProductUpgrade_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async token =>
    {
        CaptureSettings();
        if (!UsingLocalServer || !AutomationEnvironment.IsAdministrator)
            throw new UnauthorizedAccessException("Upgrades require administrator rights on the selected DeployR server itself.");
        var selected = ProductUpdatesList.SelectedItems.Cast<ProductUpdateRow>().ToArray();
        if (selected.Length == 0 || selected.Any(row => !row.CanUpgrade))
            throw new InvalidOperationException("Select only installed products with available upgrades.");
        var downloadPath = await ResolveStorageAsync("2Pint Software Updates", token);
        var summary = string.Join(Environment.NewLine, selected.OrderBy(row => row.Id == "DeployR").Select(row =>
            $"{row.Name}: {row.InstalledVersion} -> {row.AvailableVersion} ({row.Channel})"));
        if (await AskAsync("Upgrade local 2Pint Software?",
            $"{summary}\n\nStifleR is processed before DeployR. Only installed components are upgraded. Preview releases are included only if you explicitly enabled them.\n\n" +
            "Stop deployments and other maintenance, and take verified database backups before continuing. Services may restart. This does not create backups or provide automatic rollback.\n\n" +
            "The operation cannot be cancelled or closed after confirmation. No automatic reboot is requested; a reboot-required result stops remaining installers.\n\n" +
            $"Packages are retained under {downloadPath}. Detailed activity and MSI logs are saved under {store.DataRoot}\\Runs.",
            "I have backups - upgrade") != ContentDialogResult.Primary) return;
        installingProducts = true;
        RecordPowerShellAction("ProductUpgrade", new
        {
            server = settings.Server,
            packages = selected.Select(row => new { row.Name, row.AvailableVersion, row.Channel }).ToArray(),
            downloadPath
        });
        CancelButton.Visibility = Visibility.Collapsed;
        ActivityDrawer.IsExpanded = true;
        try
        {
            AutomationEnvironment.RequireSecureData();
            using var automationLease = Directory.Exists(AutomationEnvironment.DataRoot)
                ? new FileStream(Path.Combine(AutomationEnvironment.DataRoot, "execution.lock"),
                    FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None) : null;
            worker.Stop();
            SetConnection(null, "Disconnected for product maintenance - reconnect after upgrading");
            ClearProductUpdates();
            using var updates = new WorkerSession(Path.Combine(AppContext.BaseDirectory, "Worker", "CompanionWorker.ps1"), store.DataRoot);
            var outcome = await updates.RunAsync("ProductUpgrade", new
            {
                server = settings.Server, includePreview = ProductPreview.IsChecked == true, downloadPath,
                lockPath = Path.Combine(store.DataRoot, "product-updates.lock"),
                expected = selected.Select(row => new { id = row.Id, version = row.AvailableVersion, row.Channel, row.InstalledState }).ToArray()
            }, "", true, new Progress<string>(text => ActivityBox.Text = text), CancellationToken.None);
            productRunDirectory = outcome.RunDirectory;
            if (!outcome.Completion.Success)
                throw new InvalidOperationException($"{outcome.Completion.ErrorMessage}\nLogs: {outcome.RunDirectory}. Review the logs before retrying; completed upgrades are not rolled back.");
            var reboot = outcome.Result!["rebootRequired"]?.GetValue<bool>()
                ?? throw new InvalidDataException("The upgrade did not return its reboot status.");
            var message = outcome.Result["message"]?.GetValue<string>()
                ?? throw new InvalidDataException("The upgrade did not return a completion message.");
            try { await RefreshProductUpdatesAsync(CancellationToken.None); }
            finally { productRunDirectory = outcome.RunDirectory; }
            Notify(reboot ? "Reboot required" : "Product upgrades completed", $"{message}\nLogs: {outcome.RunDirectory}",
                reboot ? InfoBarSeverity.Warning : InfoBarSeverity.Success);
        }
        finally
        {
            installingProducts = false;
            resetConnection = true;
            VersionText.Text = "Product maintenance finished. Reconnect to reload the DeployR client/module.";
        }
    });

    private async void ProductLogs_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(_ =>
    {
        if (productRunDirectory is null || !Directory.Exists(productRunDirectory))
            throw new DirectoryNotFoundException("No product update logs are available.");
        Process.Start(new ProcessStartInfo(productRunDirectory) { UseShellExecute = true });
        return Task.CompletedTask;
    });
}
