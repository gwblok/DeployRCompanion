using System.Diagnostics;
using System.Text.Json;
using Microsoft.UI.Xaml;

namespace DeployRCompanion;

public sealed partial class MainWindow
{
    public sealed class BackupInventory
    {
        public string DeployrType { get; set; } = "";
        public string DeployrDetails { get; set; } = "";
        public bool StiflerInstalled { get; set; }
        public bool IpxeInstalled { get; set; }
        public string IpxeInstance { get; set; } = "";
        public List<string> IpxeDatabases { get; set; } = [];
        public string IpxeError { get; set; } = "";
        public string ContentRoot { get; set; } = "";
    }

    private BackupInventory? backupInventory;
    private bool backupRunning;
    private string? latestBackupPath;

    private void UpdateBackupActions()
    {
        if (loading) return;
        var local = UsingLocalServer;
        var inventory = local ? backupInventory : null;
        BackupAvailability.Text = !local
            ? "Database backups are available only when Companion is running on the selected DeployR server."
            : AutomationEnvironment.IsAdministrator
                ? "Local server detected. Review the selected databases before creating a backup."
                : "Local server detected. Run Companion as administrator to create a backup.";
        BackupLocationInfo.Text = $"Backup folder: {settings.BackupPath}. Change it in Settings.";
        BackupRefresh.IsEnabled = local && !busy;
        BackupCreate.IsEnabled = local && !busy && AutomationEnvironment.IsAdministrator && inventory is not null;
        BackupStifleR.IsEnabled = local && !busy && inventory?.StiflerInstalled == true;
        BackupIpxe.IsEnabled = local && !busy && inventory?.IpxeInstalled == true && inventory.IpxeDatabases.Count > 0;
        BackupIpxeDatabase.IsEnabled = local && !busy && inventory?.IpxeInstalled == true && inventory.IpxeDatabases.Count > 0;
        BackupOpen.IsEnabled = !busy && latestBackupPath is not null;
        FullBackupAvailability.Text = !local
            ? "Full server backup is available only on the selected local DeployR server."
            : !AutomationEnvironment.IsAdministrator
                ? "Run Companion as administrator to create a full server backup."
                : !connected ? "Connect to the local DeployR server to identify built-in content." : "Local server connected. Review the backup before stopping DeployR.";
        FullBackupDatabase.Text = inventory is null ? "Database detection has not completed." : $"DeployR database: {inventory.DeployrType} | {inventory.DeployrDetails}";
        FullBackupSource.Text = inventory is null ? "" : $"Content root: {inventory.ContentRoot}";
        FullBackupDestination.Text = $"Latest backup: {Path.Combine(settings.BackupPath, "DeployR-Full-Backup")}. Change the backup folder in Settings.";
        FullBackupRefresh.IsEnabled = local && !busy;
        FullBackupCreate.IsEnabled = local && connected && !busy && AutomationEnvironment.IsAdministrator && inventory is not null;
    }

    private async Task RefreshBackupStatusAsync(CancellationToken token)
    {
        CaptureSettings();
        backupInventory = null;
        BackupStifleR.IsChecked = false;
        BackupIpxe.IsChecked = false;
        BackupIpxeDatabase.ItemsSource = null;
        BackupDeployRInfo.Text = "Database detection has not completed.";
        BackupStifleRInfo.Text = "";
        BackupIpxeInfo.Text = "";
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
            inventory.IpxeDatabases is null || inventory.IpxeDatabases.Any(string.IsNullOrWhiteSpace))
            throw new InvalidDataException("Database discovery returned an invalid DeployR database.");
        backupInventory = inventory;
        BackupDeployRInfo.Text = $"DeployR database: {inventory.DeployrType} | {inventory.DeployrDetails}";
        BackupStifleRInfo.Text = inventory.StiflerInstalled
            ? "StifleR Server is installed. Its ESE database folders will be copied offline."
            : "StifleR Server is not installed on this computer.";
        BackupIpxeInfo.Text = inventory.IpxeInstalled
            ? inventory.IpxeError.Length > 0
                ? $"iPXE database detection failed: {inventory.IpxeError}"
                : $"iPXE Anywhere Web Service SQL instance: {inventory.IpxeInstance}. Select the correct database."
            : "iPXE Anywhere Web Service is not installed on this computer.";
        BackupIpxeDatabase.ItemsSource = inventory.IpxeDatabases;
        if (inventory.IpxeDatabases.Count == 1) BackupIpxeDatabase.SelectedIndex = 0;
        UpdateBackupActions();
    }

    private async void BackupRefresh_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(RefreshBackupStatusAsync);

    private async void FullBackupCreate_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async _ =>
    {
        CaptureSettings();
        if (!UsingLocalServer || !connected || !AutomationEnvironment.IsAdministrator || backupInventory is null)
            throw new InvalidOperationException("Run as administrator, connect to the local DeployR server, and refresh database detection first.");
        if (await AskAsync("Stop DeployR and create full backup?",
            $"Database: {backupInventory.DeployrType} | {backupInventory.DeployrDetails}\nContent root: {backupInventory.ContentRoot}\n" +
            $"Destination: {Path.Combine(settings.BackupPath, "DeployR-Full-Backup")}\n\n" +
            "DeployRService will stop during the database and content copy. Active deployments will be interrupted. " +
            "Built-in content is excluded. This updates one latest copy; files deleted from the source remain in the backup, and previous file versions are not kept. " +
            "The database and content may still be changed by external processes. Registry and configuration outside the content root are not included.\n\n" +
            "The backup cannot be cancelled or closed while running. If interrupted or restart fails, start DeployRService manually and check the backup status.",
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
                expectedContentRoot = backupInventory.ContentRoot, confirmed = true
            }, CancellationToken.None);
            var folder = result["folder"]?.GetValue<string>();
            if (string.IsNullOrWhiteSpace(folder) || !Directory.Exists(folder))
                throw new InvalidDataException("The full backup did not return an accessible folder.");
            latestBackupPath = folder;
            Notify("Full backup complete", $"Saved to {folder}. Reconnect to DeployR before further operations.", Microsoft.UI.Xaml.Controls.InfoBarSeverity.Success);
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
            SetConnection(null, "DeployR connection discarded after full backup. Connect again.");
        }
    });

    private async void BackupCreate_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async token =>
    {
        CaptureSettings();
        if (!UsingLocalServer || !AutomationEnvironment.IsAdministrator || backupInventory is null)
            throw new InvalidOperationException("Run as administrator on the selected DeployR server and refresh database detection first.");
        var stifler = BackupStifleR.IsChecked == true;
        var ipxe = BackupIpxe.IsChecked == true;
        var ipxeDatabase = BackupIpxeDatabase.SelectedItem as string ?? "";
        if ((stifler && !backupInventory.StiflerInstalled) || (ipxe && !backupInventory.IpxeInstalled))
            throw new InvalidOperationException("Refresh database detection before selecting installed products.");
        if (ipxe && !backupInventory.IpxeDatabases.Contains(ipxeDatabase, StringComparer.OrdinalIgnoreCase))
            throw new InvalidOperationException("Select the iPXE database to back up.");
        var selection = $"DeployR ({backupInventory.DeployrType})" +
            (stifler ? "\nStifleR Server ESE databases" : "") +
            (ipxe ? $"\niPXE Anywhere SQL database: {ipxeDatabase}" : "");
        var warning = stifler
            ? "\n\nStifleR Server will be stopped during the copy and restarted if it was running. If restart fails or the app is forcibly terminated, you may need to start it manually."
            : "";
        if (await AskAsync("Create database backup?",
            $"Back up:\n{selection}\n\nFolder: {settings.BackupPath}{warning}\n\n" +
            "The backup cannot be cancelled or closed while running. Partial files are retained if it fails. " +
            "Database backups do not include product configuration or content files.",
            "Create backup") != Microsoft.UI.Xaml.Controls.ContentDialogResult.Primary) return;
        RecordPowerShellAction("BackupCreate", new
        {
            server = settings.Server, root = settings.BackupPath, database = backupInventory.DeployrDetails,
            includeStifler = stifler, includeIpxe = ipxe, ipxeDatabase
        });
        backupRunning = true;
        CancelButton.Visibility = Visibility.Collapsed;
        ActivityDrawer.IsExpanded = true;
        try
        {
            using var session = new WorkerSession(Path.Combine(AppContext.BaseDirectory, "Worker", "CompanionWorker.ps1"), store.DataRoot);
            var outcome = await session.RunAsync("BackupCreate", new
            {
                server = settings.Server, root = settings.BackupPath, expectedType = backupInventory.DeployrType,
                expectedDetails = backupInventory.DeployrDetails,
                includeStifler = stifler, includeIpxe = ipxe, ipxeInstance = backupInventory.IpxeInstance, ipxeDatabase, confirmed = true
            }, "", true, new Progress<string>(text => ActivityBox.Text = text), CancellationToken.None);
            if (!outcome.Completion.Success)
                throw new InvalidOperationException($"{outcome.Completion.ErrorMessage}\n\nOperation files: {outcome.RunDirectory}");
            latestBackupPath = outcome.Result?["folder"]?.GetValue<string>();
            if (string.IsNullOrWhiteSpace(latestBackupPath) || !Directory.Exists(latestBackupPath))
                throw new InvalidDataException("The backup did not return an accessible backup folder.");
            Notify("Database backup completed", $"Saved to {latestBackupPath}.", Microsoft.UI.Xaml.Controls.InfoBarSeverity.Success);
        }
        finally { backupRunning = false; }
    });

    private async void BackupOpen_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(_ =>
    {
        if (latestBackupPath is null || !Directory.Exists(latestBackupPath))
            throw new DirectoryNotFoundException("The latest backup folder is unavailable.");
        Process.Start(new ProcessStartInfo(latestBackupPath) { UseShellExecute = true });
        return Task.CompletedTask;
    });
}
