using System.Text.Json;
using Microsoft.UI.Xaml;

namespace DeployRCompanion;

public sealed partial class MainWindow
{
    public sealed class StiflerSqlHistoryCandidate
    {
        public string Instance { get; set; } = "";
        public string Database { get; set; } = "";
        public string Display => $"{Instance} | {Database}";
    }

    public sealed class BackupInventory
    {
        public string DeployrType { get; set; } = "";
        public string DeployrDetails { get; set; } = "";
        public bool StiflerInstalled { get; set; }
        public bool StiflerRegistry { get; set; }
        public List<StiflerSqlHistoryCandidate> StiflerSqlHistory { get; set; } = [];
        public string StiflerSqlHistoryError { get; set; } = "";
        public bool IpxeInstalled { get; set; }
        public bool IpxeRegistry { get; set; }
        public bool TwoPxeInstalled { get; set; }
        public bool TwoPxeRegistry { get; set; }
        public string IpxeComponentError { get; set; } = "";
        public string IpxeInstance { get; set; } = "";
        public List<string> IpxeDatabases { get; set; } = [];
        public string IpxeError { get; set; } = "";
        public string ContentRoot { get; set; } = "";
    }

    private BackupInventory? backupInventory;
    private bool backupRunning;

    private void UpdateBackupActions()
    {
        if (loading) return;
        var local = UsingLocalServer;
        var inventory = local ? backupInventory : null;
        FullBackupAvailability.Text = !local
            ? "Server backup is available only on the selected local DeployR server."
            : !AutomationEnvironment.IsAdministrator
                ? "Run Companion as administrator to create a server backup."
                : !connected ? "Connect to the local DeployR server to identify built-in content." : "Local server connected. Review the backup before stopping DeployR.";
        FullBackupDatabase.Text = inventory is null ? "Database detection has not completed." : $"DeployR database: {inventory.DeployrType} | {inventory.DeployrDetails}";
        FullBackupSource.Text = inventory is null ? "" : $"Content root: {inventory.ContentRoot}";
        FullBackupDestination.Text = $"Latest backup: {Path.Combine(settings.BackupPath, "DeployR-Full-Backup")}. Change the backup folder in Settings.";
        FullBackupRefresh.IsEnabled = local && !busy;
        FullBackupCreate.IsEnabled = local && connected && !busy && AutomationEnvironment.IsAdministrator && inventory is not null;
        FullBackupContent.IsEnabled = local && !busy;
        FullBackupStifleR.IsEnabled = local && !busy && inventory is not null && (inventory.StiflerRegistry || inventory.StiflerInstalled);
        FullBackupStifleRHistory.IsEnabled = FullBackupStifleR.IsEnabled && FullBackupStifleR.IsChecked == true &&
            inventory?.StiflerInstalled == true && inventory.StiflerSqlHistory.Count > 0;
        FullBackupIpxe.IsEnabled = local && !busy && inventory is not null &&
            (inventory.IpxeInstalled || inventory.IpxeRegistry || inventory.TwoPxeInstalled);
        FullBackupIpxeDatabase.IsEnabled = FullBackupIpxe.IsEnabled && FullBackupIpxe.IsChecked == true && inventory?.IpxeInstalled == true && inventory.IpxeDatabases.Count > 0;
    }

    private void FullBackupSelection_Changed(object sender, RoutedEventArgs args) => UpdateBackupActions();

    private async Task RefreshBackupStatusAsync(CancellationToken token)
    {
        CaptureSettings();
        backupInventory = null;
        FullBackupStifleR.IsChecked = false;
        FullBackupStifleRHistory.IsChecked = false;
        FullBackupIpxe.IsChecked = false;
        FullBackupIpxeDatabase.ItemsSource = null;
        FullBackupStifleRInfo.Text = "";
        FullBackupStifleRHistoryInfo.Text = "";
        FullBackupIpxeInfo.Text = "";
        UpdateBackupActions();
        if (!UsingLocalServer) return;
        ActivityBox.Text = "Detecting local databases and content location. SQL discovery can take some time...";
        ActivityDrawer.IsExpanded = true;
        using var session = new WorkerSession(Path.Combine(AppContext.BaseDirectory, "Worker", "CompanionWorker.ps1"), store.DataRoot);
        RecordPowerShellAction("BackupStatus", new { server = settings.Server });
        var outcome = await session.RunAsync("BackupStatus", new { server = settings.Server }, "", true,
            new Progress<string>(text => ActivityBox.Text = text), token);
        if (!outcome.Completion.Success)
            throw new InvalidOperationException($"{outcome.Completion.ErrorMessage}\n\nOperation files: {outcome.RunDirectory}");
        var inventory = outcome.Result?.Deserialize<BackupInventory>(CompanionJson.Options)
            ?? throw new InvalidDataException("Database discovery returned no result.");
        if (inventory.DeployrType is not ("SQLite" or "SQL Server") || string.IsNullOrWhiteSpace(inventory.DeployrDetails) ||
            string.IsNullOrWhiteSpace(inventory.ContentRoot) ||
            inventory.IpxeDatabases is null || inventory.IpxeDatabases.Any(string.IsNullOrWhiteSpace) ||
            inventory.StiflerSqlHistory is null || inventory.StiflerSqlHistory.Count > 1 || inventory.StiflerSqlHistory.Any(candidate =>
                candidate is null || string.IsNullOrWhiteSpace(candidate.Instance) || string.IsNullOrWhiteSpace(candidate.Database)))
            throw new InvalidDataException("Database discovery returned an invalid DeployR database.");
        backupInventory = inventory;
        FullBackupStifleRInfo.Text = !inventory.StiflerRegistry
            ? "StifleR registry not detected."
            : inventory.StiflerInstalled
                ? "Includes all StifleR registry subkeys and offline ESE databases. StifleR Server will stop and restart."
                : "StifleR registry detected without StifleR Server; registry only will be backed up.";
        FullBackupStifleRHistoryInfo.Text = !inventory.StiflerInstalled
            ? "SQL History is scanned when StifleR Server is installed."
            : (inventory.StiflerSqlHistory.Count == 0
                ? "No configured and accessible local SQL History database was found."
                : $"Configured SQL History: {inventory.StiflerSqlHistory[0].Display}.") +
                (inventory.StiflerSqlHistoryError.Length > 0 ? $" SQL History scan incomplete: {inventory.StiflerSqlHistoryError}" : "");
        FullBackupIpxeInfo.Text = inventory.IpxeComponentError.Length > 0
            ? $"iPXE component detection failed: {inventory.IpxeComponentError}"
            : inventory.IpxeInstalled && inventory.IpxeError.Length > 0
            ? $"iPXE database detection failed: {inventory.IpxeError}"
            : $"2PXE: {(inventory.TwoPxeInstalled ? "detected" : "not detected")}; iPXE Web Service: {(inventory.IpxeInstalled ? $"SQL instance {inventory.IpxeInstance}" : inventory.IpxeRegistry ? "registry detected" : "not detected")}.";
        FullBackupIpxeDatabase.ItemsSource = inventory.IpxeDatabases;
        if (inventory.IpxeDatabases.Count == 1) FullBackupIpxeDatabase.SelectedIndex = 0;
        FullBackupStifleR.IsChecked = inventory.StiflerInstalled || inventory.StiflerRegistry;
        FullBackupStifleRHistory.IsChecked = inventory.StiflerInstalled && inventory.StiflerSqlHistory.Count > 0;
        FullBackupIpxe.IsChecked = inventory.IpxeInstalled || inventory.IpxeRegistry || inventory.TwoPxeInstalled;
        UpdateBackupActions();
    }

    private async void BackupRefresh_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(RefreshBackupStatusAsync);

    private async void FullBackupCreate_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async _ =>
    {
        CaptureSettings();
        if (!UsingLocalServer || !connected || !AutomationEnvironment.IsAdministrator || backupInventory is null)
            throw new InvalidOperationException("Run as administrator, connect to the local DeployR server, and refresh database detection first.");
        var stifler = FullBackupStifleR.IsChecked == true;
        var ipxe = FullBackupIpxe.IsChecked == true;
        var includeContent = FullBackupContent.IsChecked == true;
        var includeStifleRSqlHistory = stifler && FullBackupStifleRHistory.IsChecked == true;
        var historyCandidate = backupInventory.StiflerSqlHistory.SingleOrDefault();
        var ipxeDatabase = FullBackupIpxeDatabase.SelectedItem as string ?? "";
        if (stifler && !backupInventory.StiflerRegistry)
            throw new InvalidOperationException("Refresh detection before selecting StifleR.");
        if (includeStifleRSqlHistory && (historyCandidate is null || !backupInventory.StiflerSqlHistory.Contains(historyCandidate)))
            throw new InvalidOperationException("Refresh detection to select the configured StifleR SQL History database.");
        if (ipxe && backupInventory.IpxeComponentError.Length > 0)
            throw new InvalidOperationException($"Refresh iPXE component detection before backing it up: {backupInventory.IpxeComponentError}");
        if (ipxe && backupInventory.IpxeInstalled && !backupInventory.IpxeDatabases.Contains(ipxeDatabase, StringComparer.OrdinalIgnoreCase))
            throw new InvalidOperationException("Select the iPXE Web Service database to back up.");
        var additional = (stifler ? "\nStifleR registry" + (backupInventory.StiflerInstalled ? ", ESE databases" : "") +
            (includeStifleRSqlHistory ? $", SQL History: {historyCandidate!.Display}" : "") : "") +
            (ipxe ? "\niPXE and 2PXE registry" + (backupInventory.IpxeInstalled ? $", Web Service SQL database: {ipxeDatabase}" : "") : "");
        var stiflerWarning = stifler && backupInventory.StiflerInstalled
            ? "\nStifleR Server also stops for its ESE backup and is restarted if it was running. Stop dependent services first."
            : "";
        var historyWarning = stifler && backupInventory.StiflerSqlHistoryError.Length > 0
            ? $"\nSQL History could not be verified and is not included: {backupInventory.StiflerSqlHistoryError}"
            : "";
        if (await AskAsync("Stop DeployR and create server backup?",
            $"Database: {backupInventory.DeployrType} | {backupInventory.DeployrDetails}\nContent: {(includeContent ? backupInventory.ContentRoot : "not included")}\n" +
            $"Destination: {Path.Combine(settings.BackupPath, "DeployR-Full-Backup")}\nAdditional products:{(additional.Length == 0 ? " none" : additional)}\n\n" +
            "DeployRService will stop during the backup. Active deployments will be interrupted. " +
            "Built-in content is excluded. This updates the latest DeployR copy; deleted files remain and previous file versions are not kept. " +
            (includeContent ? "" : "Any older content copy remains but will not be updated. ") +
            "Additional product copies are retained per run. " +
            "Registry exports may contain secrets; protect the backup. Other registry settings and configuration outside the content root are not included. " +
            "The database, content, and registry may still be changed by external processes.\n\n" +
            $"{stiflerWarning}{historyWarning}\nThe backup cannot be cancelled or closed while running. If interrupted or restart fails, start affected services manually and check the backup status.",
            "Stop and back up") != Microsoft.UI.Xaml.Controls.ContentDialogResult.Primary) return;
        backupRunning = true;
        CancelButton.Visibility = Visibility.Collapsed;
        ActivityDrawer.IsExpanded = true;
        try
        {
            var result = await RunOperationAsync("FullBackupCreate", new
            {
                server = settings.Server, settings.ModulePath, root = settings.BackupPath,
                expectedType = backupInventory.DeployrType, expectedDetails = backupInventory.DeployrDetails,
                expectedContentRoot = backupInventory.ContentRoot, includeContent, includeStifler = stifler,
                expectedStifleRServer = backupInventory.StiflerInstalled, includeStifleRSqlHistory,
                stiflerSqlInstance = historyCandidate?.Instance ?? "", stiflerSqlDatabase = historyCandidate?.Database ?? "",
                includeIpxe = ipxe, expectedIpxeWs = backupInventory.IpxeInstalled, expectedTwoPxe = backupInventory.TwoPxeInstalled,
                ipxeInstance = backupInventory.IpxeInstance, ipxeDatabase, confirmed = true
            }, CancellationToken.None);
            var folder = result["folder"]?.GetValue<string>();
            if (string.IsNullOrWhiteSpace(folder) || !Directory.Exists(folder))
                throw new InvalidDataException("The server backup did not return an accessible folder.");
            Notify("Server backup complete", $"Saved to {folder}. Reconnect to DeployR before further operations.", Microsoft.UI.Xaml.Controls.InfoBarSeverity.Success);
        }
        finally
        {
            backupRunning = false;
            resetConnection = true;
            // A worker that will not exit must not hide the backup result or leave the window unable to close.
            try { worker.Stop(); }
            catch (Exception exception) when (exception is IOException or InvalidOperationException or System.ComponentModel.Win32Exception)
            {
                ActivityBox.Text += $"{Environment.NewLine}WARNING: The PowerShell worker did not stop cleanly: {exception.Message}";
            }
            SetConnection(null, "DeployR connection discarded after server backup. Connect again.");
        }
    });
}
