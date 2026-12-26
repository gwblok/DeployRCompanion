using System.Diagnostics;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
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

    public sealed class ProductLocalZip
    {
        public string FileName { get; set; } = "";
        public string Path { get; set; } = "";
        public long Length { get; set; }
        public string Fingerprint { get; set; } = "";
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
        // "Online release" or "Local ZIP": where AvailableVersion would be installed from.
        public string Source { get; set; } = "";
        public string OnlineVersion { get; set; } = "";
        public string OnlineError { get; set; } = "";
        public string ZipNote { get; set; } = "";
        public ProductLocalZip? LocalZip { get; set; }
        public List<InstalledProductComponent> Components { get; set; } = [];
        public string Versions => $"Installed: {InstalledVersion} | Available: {(AvailableVersion.Length == 0 ? "Check failed" : AvailableVersion)} | Channel: {Channel}";
        public string Details => string.Join(Environment.NewLine, new[]
        {
            string.Join(Environment.NewLine, Components.Select(component => $"{component.Name}: {component.Version}")),
            LocalZip is null ? "" : $"Local ZIP: {LocalZip.Path}",
            Source == "Local ZIP" && OnlineVersion.Length > 0 ? $"Latest online release: {OnlineVersion}" : "",
            Error.Length == 0 && OnlineError.Length > 0 ? $"Online check failed: {OnlineError}" : "",
            ZipNote,
            Error.Length == 0 ? "" : $"ERROR: {Error}"
        }.Where(line => line.Length > 0));
    }

    public sealed class ProductCleanupItem
    {
        public string Kind { get; set; } = "";
        public string ProductId { get; set; } = "";
        public string Name { get; set; } = "";
        public string Version { get; set; } = "";
        public string Path { get; set; } = "";
        public long Bytes { get; set; }
    }

    public sealed class ProductCleanupKept
    {
        public string Name { get; set; } = "";
        public List<string> Versions { get; set; } = [];
    }

    private sealed record ProductCleanupPlan(List<ProductCleanupItem> Items, List<ProductCleanupKept> Kept, long TotalBytes, string Message);
    private sealed record ProductCleanupResult(string Message, int Failed);

    private bool installingProducts;
    private bool productCheckIncomplete;
    private CancellationTokenSource? productCheckCancellation;
    private Task? productCheckTask;
    private bool restartProductCheck;
    private string? productRunDirectory;
    private string? downloadsFolder;

    // Newer 2Pint product ZIPs are collected here; Companion also copies matching ZIPs in from the Downloads folder.
    private string ProductZipFolder => Path.Combine(store.DataRoot, "ProductZips");
    private string DownloadsFolder => downloadsFolder ??= KnownFolders.Downloads();

    private WorkerSession CreateProductWorker() =>
        new(Path.Combine(AppContext.BaseDirectory, "Worker", "CompanionWorker.ps1"), store.DataRoot);

    private Task<string> ResolveStorageAsync(string category, CancellationToken token, string? fallbackOverride = null)
    {
        var sourceRepo = settings.ServerProfiles.Single(profile => profile.Id == settings.SelectedServerProfileId).SourceRepo;
        var local = UsingLocalServer;
        var fallback = fallbackOverride ?? Path.Combine(store.DataRoot, category == "Content" ? "Downloads" : category);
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
                : "Local DeployR server detected. Version checks install nothing, but they copy newer 2Pint product ZIPs from your Downloads folder into the ZIP folder. Run Companion as administrator to install upgrades or clean up old installers.";
        ProductZipFolderText.Text =
            $"Save 2Pint Software product ZIPs, such as DeployR-1.4.2651.3279.zip, in this folder to upgrade without downloading them again:\n{ProductZipFolder}\n" +
            $"Each version check also copies newer ZIPs from your Downloads folder ({DownloadsFolder}) into it; the Downloads copy is never changed or deleted. " +
            "Save only ZIPs you downloaded from 2Pint Software.";
        var checking = productCheckCancellation is not null;
        ProductRefresh.IsEnabled = local && !busy && !checking;
        ProductPreview.IsEnabled = local && !busy && !checking;
        ProductUpdatesList.IsEnabled = local && !busy && !checking;
        ProductOpenZipFolder.IsEnabled = local && !busy;
        ProductCleanup.IsEnabled = local && !busy && !checking && AutomationEnvironment.IsAdministrator;
        var selected = ProductUpdatesList.SelectedItems.Cast<ProductUpdateRow>().ToArray();
        ProductUpgrade.IsEnabled = local && !busy && !checking && AutomationEnvironment.IsAdministrator &&
            selected.Length > 0 && selected.All(product => product.CanUpgrade);
        ProductLogs.IsEnabled = local && !busy && productRunDirectory is not null;
    }

    private void ClearProductUpdates()
    {
        productCheckIncomplete = false;
        ProductUpdatesList.ItemsSource = null;
        productLastChecked = null;
        ProductCheckedAt.Text = "Versions have not been checked.";
        UpdateProductUpdateActions();
        UpdateHomeStatus();
    }

    private void CancelProductCheck()
    {
        restartProductCheck = false;
        productCheckCancellation?.Cancel();
    }

    private void StartProductCheck(bool onlyIfNeeded = false)
    {
        if (closing) return;
        try { CaptureSettings(); }
        catch (InvalidDataException exception)
        {
            Notify("Product version check unavailable", exception.Message, InfoBarSeverity.Warning);
            return;
        }
        UpdateProductUpdateActions();
        UpdateHomeStatus();
        if (!UsingLocalServer) return;
        if (onlyIfNeeded && (productCheckIncomplete || ProductUpdatesList.ItemsSource is not null)) return;
        if (productCheckCancellation is not null)
        {
            if (productCheckCancellation.IsCancellationRequested) restartProductCheck = true;
            return;
        }
        var cancellation = new CancellationTokenSource();
        productCheckCancellation = cancellation;
        UpdateProductUpdateActions();
        UpdateHomeStatus();
        productCheckTask = RunProductCheckAsync(cancellation);
    }

    private async Task RunProductCheckAsync(CancellationTokenSource cancellation)
    {
        try { await RefreshProductUpdatesAsync(cancellation.Token, background: true); }
        catch (OperationCanceledException) when (cancellation.IsCancellationRequested) { }
        catch (Exception exception)
        {
            productCheckIncomplete = true;
            ProductCheckedAt.Text = $"Version check failed: {exception.Message}";
            if (!busy && !closing && !Feedback.IsOpen)
                Notify("Product version check failed", exception.Message, InfoBarSeverity.Warning);
        }
        finally
        {
            productCheckCancellation = null;
            cancellation.Dispose();
            UpdateProductUpdateActions();
            UpdateHomeStatus();
            if (restartProductCheck && !closing)
            {
                restartProductCheck = false;
                StartProductCheck();
            }
        }
    }

    private Task RefreshProductUpdatesAsync(CancellationToken token) => RefreshProductUpdatesAsync(token, background: false);

    private async Task RefreshProductUpdatesAsync(CancellationToken token, bool background)
    {
        CaptureSettings();
        ClearProductUpdates();
        if (!UsingLocalServer) return;
        productCheckIncomplete = true;
        ProductCheckedAt.Text = "Checking installed and online versions...";
        HomeUpdatesSummary.Text = "Checking installed and online versions...";
        try
        {
            using var updates = CreateProductWorker();
            // Created up front so there is always a folder to drop ZIPs into; the worker copies Downloads matches into it.
            Directory.CreateDirectory(ProductZipFolder);
            var request = new { server = settings.Server, includePreview = ProductPreview.IsChecked == true, zipFolder = ProductZipFolder, downloadsFolder = DownloadsFolder };
            RecordPowerShellAction("ProductStatus", request);
            var outcome = await updates.RunAsync("ProductStatus", request, "", true,
                new Progress<string>(text => { if (!background) ActivityBox.Text = text; }), token);
            token.ThrowIfCancellationRequested();
            productRunDirectory = outcome.RunDirectory;
            if (!outcome.Completion.Success)
                throw new InvalidOperationException($"{outcome.Completion.ErrorMessage}\nLogs: {outcome.RunDirectory}");
            var rows = outcome.Result!["products"]?.Deserialize<List<ProductUpdateRow>>(CompanionJson.Options)
                ?? throw new InvalidDataException("Product status did not return an installed/release inventory.");
            ProductUpdatesList.ItemsSource = rows;
            productLastChecked = DateTime.Now;
            ProductCheckedAt.Text = $"Last checked: {productLastChecked:g}." +
                (rows.Any(row => row.CanUpgrade) ? " Select available updates to review the upgrade." : "");
            var errors = rows.Where(row => row.Error.Length > 0).Select(row => $"{row.Name}: {row.Error}").ToArray();
            if (errors.Length > 0) throw new InvalidOperationException(string.Join(Environment.NewLine, errors));
            productCheckIncomplete = false;
        }
        finally { UpdateHomeStatus(); }
    }

    private void ProductRefresh_Click(object sender, RoutedEventArgs args) => StartProductCheck();
    private void ProductPreview_Click(object sender, RoutedEventArgs args) => StartProductCheck();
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
        var zipRows = selected.Where(row => row.LocalZip is not null).ToArray();
        var zipNotice = zipRows.Length == 0 ? "" :
            $"Local ZIP: {string.Join("; ", zipRows.Select(row => $"{row.LocalZip!.FileName} ({FormatBytes(row.LocalZip.Length)})"))}. " +
            "Companion cannot compare a ZIP you supply with a published checksum, so it records the ZIP's SHA-256 in the activity log, and each installer must carry a valid 2Pint Software signature and the expected version before it runs. Install only ZIPs you downloaded from 2Pint Software.\n\n";
        if (await AskAsync("Upgrade local 2Pint Software?",
            $"{summary}\n\nStifleR is processed before DeployR. Only installed components are upgraded. Preview releases are included only if you explicitly enabled them.\n\n{zipNotice}" +
            "Stop deployments and other maintenance, and take verified database backups before continuing. Upgraded product services are set to Automatic and started after installation. This does not create backups or provide automatic rollback.\n\n" +
            "The operation cannot be cancelled or closed after confirmation. No automatic reboot is requested; a reboot-required result stops remaining installers.\n\n" +
            $"Packages are retained under {downloadPath}. Detailed activity and MSI logs are saved under {store.DataRoot}\\Runs.\n\n" +
            $"After a fully successful upgrade, Companion removes installer files for the upgraded products that are older than their two newest versions from {ProductZipFolder} and {downloadPath}. Your Downloads folder is never touched.",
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
                ? AutomationEnvironment.OpenLockFile(Path.Combine(AutomationEnvironment.DataRoot, "execution.lock")) : null;
            // The worker opens this lock itself; restrict it first so a standard user cannot hold it open.
            AutomationEnvironment.SecureLockFile(ProductLockPath);
            worker.Stop();
            SetConnection(null, "Disconnected for product maintenance - reconnect after upgrading");
            ClearProductUpdates();
            using var updates = CreateProductWorker();
            // The worker re-reads the ZIP folder and only proceeds if the source and fingerprint still match what was reviewed here.
            var expected = selected.Select(UpgradeTarget).ToArray();
            var services = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var resume = false;
            WorkerResult outcome;
            while (true)
            {
                outcome = await updates.RunAsync("ProductUpgrade", new
                {
                    server = settings.Server, includePreview = ProductPreview.IsChecked == true, downloadPath,
                    zipFolder = ProductZipFolder, lockPath = ProductLockPath, expected, resume, upgradedServices = services
                }, "", true, new Progress<string>(text => ActivityBox.Text = text), CancellationToken.None);
                productRunDirectory = outcome.RunDirectory;
                if (outcome.Completion.Success) break;
                var failure = new InvalidOperationException($"{outcome.Completion.ErrorMessage}\nLogs: {outcome.RunDirectory}. Review the logs before retrying; completed upgrades are not rolled back.");
                if (outcome.Completion.ErrorKind != ProductUpgradeRetry.InstallerFailed || !await AskRetryInstallerAsync(outcome.Completion.ErrorMessage)) throw failure;
                var progress = ProductUpgradeProgress.Read(outcome.RunDirectory);
                services.UnionWith(progress.Services);
                expected = await RemainingUpgradesAsync(updates, expected.Where(target => !progress.Products.Contains(target.Id)).ToArray());
                resume = true;
            }
            var reboot = outcome.Result!["rebootRequired"]?.GetValue<bool>()
                ?? throw new InvalidDataException("The upgrade did not return its reboot status.");
            var message = outcome.Result["message"]?.GetValue<string>()
                ?? throw new InvalidDataException("The upgrade did not return a completion message.");
            var cleanup = reboot ? "" : await CleanUpAfterUpgradeAsync(updates, downloadPath, selected.Select(row => row.Id).ToHashSet());
            var refreshWarning = "";
            // The upgrade already succeeded; a failed re-check must not hide that result.
            try { await RefreshProductUpdatesAsync(CancellationToken.None); }
            catch (Exception exception) { refreshWarning = $"\nThe version re-check failed: {exception.Message}"; }
            finally { productRunDirectory = outcome.RunDirectory; }
            Notify(reboot ? "Reboot required" : "Product upgrades completed",
                $"{message}{(cleanup.Length == 0 ? "" : $"\n{cleanup}")}{refreshWarning}\nLogs: {outcome.RunDirectory}",
                reboot || refreshWarning.Length > 0 ? InfoBarSeverity.Warning : InfoBarSeverity.Success);
        }
        finally
        {
            installingProducts = false;
            resetConnection = true;
            VersionText.Text = "Product maintenance finished. Reconnect to reload the DeployR client/module.";
        }
    });

    private static ProductUpgradeTarget UpgradeTarget(ProductUpdateRow row) => new(row.Id, row.Name, row.AvailableVersion, row.Channel,
        row.InstalledState, row.Source, row.LocalZip?.Fingerprint ?? "", row.CanUpgrade, row.Error);

    private async Task<bool> AskRetryInstallerAsync(string? error) => await AskAsync("The installer did not finish",
        $"{error}\n\nClose the programs that use 2Pint Software, such as consoles, dashboards, and PowerShell windows with the DeployR module loaded. Then retry the installer. " +
        "Companion checks the installed versions again and runs only what is still missing.", "Retry installer", "Stop") == ContentDialogResult.Primary;

    private async Task<ProductUpgradeTarget[]> RemainingUpgradesAsync(WorkerSession updates, ProductUpgradeTarget[] unfinished)
    {
        // No Downloads import here: only the release that was reviewed may be installed.
        var outcome = await updates.RunAsync("ProductStatus",
            new
            {
                server = settings.Server, includePreview = ProductPreview.IsChecked == true, zipFolder = ProductZipFolder,
                resumeIds = unfinished.Select(target => target.Id).ToArray()
            },
            "", true, new Progress<string>(text => ActivityBox.Text = text), CancellationToken.None);
        if (!outcome.Completion.Success)
            throw new InvalidOperationException($"{outcome.Completion.ErrorMessage}\nLogs: {outcome.RunDirectory}");
        var rows = outcome.Result!["products"]?.Deserialize<List<ProductUpdateRow>>(CompanionJson.Options)
            ?? throw new InvalidDataException("Product status did not return an installed/release inventory.");
        return ProductUpgradeRetry.Remaining(unfinished, rows.Select(UpgradeTarget).ToArray());
    }

    private async void ProductLogs_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(_ =>
    {
        if (productRunDirectory is null || !Directory.Exists(productRunDirectory))
            throw new DirectoryNotFoundException("No product update logs are available.");
        Process.Start(new ProcessStartInfo(productRunDirectory) { UseShellExecute = true });
        return Task.CompletedTask;
    });

    private async void ProductOpenZipFolder_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(_ =>
    {
        Directory.CreateDirectory(ProductZipFolder);
        Process.Start(new ProcessStartInfo(ProductZipFolder) { UseShellExecute = true });
        return Task.CompletedTask;
    });

    private async void ProductCleanup_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async token =>
    {
        CaptureSettings();
        if (!UsingLocalServer || !AutomationEnvironment.IsAdministrator)
            throw new UnauthorizedAccessException("Cleaning up installers requires administrator rights on the selected DeployR server itself.");
        var downloadPath = await ResolveStorageAsync("2Pint Software Updates", token);
        using var cleanup = CreateProductWorker();
        var plan = await PreviewProductCleanupAsync(cleanup, downloadPath, token);
        if (plan.Items.Count == 0)
        {
            Notify("Nothing to clean up", plan.Message, InfoBarSeverity.Informational);
            return;
        }
        if (await AskAsync("Remove old installers?", DescribeProductCleanup(plan), $"Remove {plan.Items.Count} item(s)") != ContentDialogResult.Primary) return;
        var result = await ApplyProductCleanupAsync(cleanup, downloadPath, plan.Items, token);
        Notify(result.Failed > 0 ? "Cleanup finished with problems" : "Old installers removed",
            $"{result.Message}\nLogs: {productRunDirectory}", result.Failed > 0 ? InfoBarSeverity.Warning : InfoBarSeverity.Success);
    });

    private string ProductLockPath => Path.Combine(store.DataRoot, "product-updates.lock");

    private async Task<ProductCleanupPlan> PreviewProductCleanupAsync(WorkerSession session, string downloadPath, CancellationToken token)
    {
        var request = new { server = settings.Server, zipFolder = ProductZipFolder, downloadPath, mode = "Preview" };
        RecordPowerShellAction("ProductCleanup", request);
        var outcome = await session.RunAsync("ProductCleanup", request, "", true, new Progress<string>(text => ActivityBox.Text = text), token);
        productRunDirectory = outcome.RunDirectory;
        if (!outcome.Completion.Success)
            throw new InvalidOperationException($"{outcome.Completion.ErrorMessage}\nLogs: {outcome.RunDirectory}");
        var result = outcome.Result!;
        return new ProductCleanupPlan(
            result["items"]?.Deserialize<List<ProductCleanupItem>>(CompanionJson.Options)
                ?? throw new InvalidDataException("Cleanup did not return its list of old installers."),
            result["kept"]?.Deserialize<List<ProductCleanupKept>>(CompanionJson.Options) ?? [],
            result["totalBytes"]?.GetValue<long>() ?? 0,
            result["message"]?.GetValue<string>() ?? "");
    }

    private async Task<ProductCleanupResult> ApplyProductCleanupAsync(WorkerSession session, string downloadPath,
        IEnumerable<ProductCleanupItem> items, CancellationToken token)
    {
        // Only the paths that were shown are sent; the worker rebuilds its own plan and skips anything no longer eligible.
        var request = new
        {
            server = settings.Server, zipFolder = ProductZipFolder, downloadPath, mode = "Apply", lockPath = ProductLockPath,
            confirmedPaths = items.Select(item => item.Path).ToArray()
        };
        RecordPowerShellAction("ProductCleanup", request);
        AutomationEnvironment.SecureLockFile(ProductLockPath);
        var outcome = await session.RunAsync("ProductCleanup", request, "", true, new Progress<string>(text => ActivityBox.Text = text), token);
        productRunDirectory = outcome.RunDirectory;
        if (!outcome.Completion.Success)
            throw new InvalidOperationException($"{outcome.Completion.ErrorMessage}\nLogs: {outcome.RunDirectory}");
        var result = outcome.Result!;
        return new ProductCleanupResult(
            result["message"]?.GetValue<string>() ?? throw new InvalidDataException("Cleanup did not return a completion message."),
            (result["failed"] as JsonArray)?.Count ?? 0);
    }

    private async Task<string> CleanUpAfterUpgradeAsync(WorkerSession session, string downloadPath, ISet<string> upgradedProducts)
    {
        try
        {
            var plan = await PreviewProductCleanupAsync(session, downloadPath, CancellationToken.None);
            var items = plan.Items.Where(item => upgradedProducts.Contains(item.ProductId)).ToList();
            if (items.Count == 0) return "";
            var result = await ApplyProductCleanupAsync(session, downloadPath, items, CancellationToken.None);
            return $"Old installers: {result.Message}";
        }
        // The upgrade itself already succeeded, so a cleanup problem is reported without failing it.
        catch (Exception exception) when (exception is IOException or InvalidOperationException or InvalidDataException or JsonException or UnauthorizedAccessException)
        {
            return $"Old installers were not cleaned up: {exception.Message}";
        }
    }

    private string DescribeProductCleanup(ProductCleanupPlan plan)
    {
        var text = new StringBuilder();
        text.AppendLine($"Companion keeps the two newest versions of each 2Pint Software product and removes older installer files. {plan.Items.Count} item(s), {FormatBytes(plan.TotalBytes)}, will be removed:");
        foreach (var product in plan.Items.GroupBy(item => item.Name).OrderBy(group => group.Key, StringComparer.OrdinalIgnoreCase))
        {
            text.AppendLine().AppendLine(product.Key);
            foreach (var item in product.OrderByDescending(item => Version.TryParse(item.Version, out var version) ? version : new Version(0, 0)))
                text.AppendLine($"  {item.Version}: {(item.Kind == "ZIP" ? "ZIP file" : "extracted installer files")}, {FormatBytes(item.Bytes)}").AppendLine($"  {item.Path}");
        }
        if (plan.Kept.Count > 0)
            text.AppendLine().AppendLine("Kept: " + string.Join("; ", plan.Kept.Select(kept => $"{kept.Name} {string.Join(", ", kept.Versions)}")));
        text.AppendLine().Append($"Your Downloads folder is never touched. Nothing is removed until you confirm. Cleanup covers {ProductZipFolder} and the current package folder only.");
        return text.ToString();
    }

    private static string FormatBytes(long bytes) => bytes switch
    {
        >= 1L << 30 => $"{bytes / (double)(1L << 30):0.0} GB",
        >= 1L << 20 => $"{bytes / (double)(1L << 20):0.#} MB",
        >= 1L << 10 => $"{bytes / (double)(1L << 10):0.#} KB",
        _ => $"{bytes} bytes"
    };
}
