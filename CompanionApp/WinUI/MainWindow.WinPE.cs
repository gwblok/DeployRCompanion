using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace DeployRCompanion;

public sealed partial class MainWindow
{
    private sealed record PreparedWinPE(string Server, string Make, string Version, string Folder, string Fingerprint, string SourceUrl, string? ScratchRoot);
    private PreparedWinPE? winPEPackage;

    private string SelectedWinPEMake => (WinPEMake.SelectedItem as ComboBoxItem)?.Content?.ToString()
        ?? throw new InvalidOperationException("Select a driver-pack manufacturer.");

    private void UpdateWinPEActions()
    {
        if (loading) return;
        if (winPEPackage is not null && !SameServer(winPEPackage.Server, settings.Server))
        {
            DiscardPreparedWinPE();
            WinPESummary.Text = "The selected server changed. Prepare the driver pack again.";
        }
        var local = UsingLocalServer;
        var admin = AutomationEnvironment.IsAdministrator;
        var make = SelectedWinPEMake;
        WinPEContentDescription.Text = $"Content item: Driver Pack - {make} - WinPE | Manufacturer: {make} | Model: WinPE\n" +
            "Published versions are Active. Existing items are checked before you choose whether to append or overwrite.";
        var storage = local ? "Local preparation uses SourceRepo or its ProgramData fallback."
            : $"Remote preparation uses temporary files on this computer under {Path.Combine(store.DataRoot, "Temp")}.";
        WinPEAvailability.Text = !admin
            ? $"Run Companion as administrator to prepare and publish WinPE driver packs. {storage}"
            : !connected
                ? $"Connect to DeployR before publishing. {storage}"
                : $"Prepare a pack, then review it before publishing to the selected DeployR server. {storage}";
        WinPEMake.IsEnabled = !busy;
        WinPEPrepare.IsEnabled = admin && !busy;
        WinPEPublish.IsEnabled = admin && connected && !busy && winPEPackage is not null;
    }

    private void WinPEMake_Changed(object sender, SelectionChangedEventArgs args)
    {
        if (loading) return;
        DiscardPreparedWinPE();
        WinPESummary.Text = "No driver pack prepared for the selected manufacturer.";
        UpdateWinPEActions();
    }

    private async void WinPEPrepare_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async token =>
    {
        CaptureSettings();
        if (!AutomationEnvironment.IsAdministrator)
            throw new UnauthorizedAccessException("Run Companion as administrator to prepare WinPE drivers.");
        var make = SelectedWinPEMake;
        DiscardPreparedWinPE();
        string? scratchRoot = null;
        WinPESummary.Text = $"Finding and preparing the latest {make} WinPE driver pack...";
        try
        {
            RecordPowerShellStep("winpe-prepare");
            string storageRoot;
            if (UsingLocalServer)
                storageRoot = await ResolveStorageAsync("DriverPacks", token);
            else
            {
                scratchRoot = Path.Combine(store.DataRoot, "Temp", $"WinPE-{Guid.NewGuid():N}");
                storageRoot = Path.Combine(scratchRoot, "DriverPacks");
            }
            var result = await RunOperationAsync("WinPEDriverPrepare", new { settings.Server, make, storageRoot }, token);
            var preparedMake = result["make"]?.GetValue<string>() ?? throw new InvalidDataException("Preparation did not return a manufacturer.");
            var version = result["version"]?.GetValue<string>() ?? throw new InvalidDataException("Preparation did not return a version.");
            var folder = result["folder"]?.GetValue<string>() ?? throw new InvalidDataException("Preparation did not return a content folder.");
            var fingerprint = result["fingerprint"]?.GetValue<string>() ?? throw new InvalidDataException("Preparation did not return a content fingerprint.");
            var sourceUrl = result["sourceUrl"]?.GetValue<string>() ?? throw new InvalidDataException("Preparation did not return a source URL.");
            if (!string.Equals(preparedMake, make, StringComparison.Ordinal))
                throw new InvalidDataException("The prepared driver pack does not match the selected manufacturer.");
            winPEPackage = new(settings.Server, make, version, folder, fingerprint, sourceUrl, scratchRoot);
            WinPESummary.Text = $"Ready: {make} WinPE {version}\nDrivers: {folder}\nSource: {sourceUrl}";
            Notify("WinPE drivers prepared", $"{make} {version} is ready for review. No DeployR content was changed.", InfoBarSeverity.Success);
        }
        finally
        {
            if (winPEPackage is null)
            {
                WinPESummary.Text = $"No {make} driver pack was prepared. See the activity log for details.";
                ReportWinPEScratchCleanup(scratchRoot);
            }
        }
    });

    private async void WinPEPublish_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async token =>
    {
        CaptureSettings();
        var package = winPEPackage ?? throw new InvalidOperationException("Prepare a driver pack first.");
        if (!connected || !AutomationEnvironment.IsAdministrator || !SameServer(package.Server, settings.Server))
            throw new InvalidOperationException("Publishing requires administrator rights and a connection to the selected DeployR server.");
        var match = await RunOperationAsync("WinPEDriverCheck", new { settings.Server, settings.ModulePath, make = package.Make },
            token, GetConnectionPasscode());
        var id = match["id"]?.GetValue<string>() ?? throw new InvalidDataException("The content lookup returned no item ID.");
        var number = match["latestVersion"]?.GetValue<int>() ?? throw new InvalidDataException("The content lookup returned no version number.");
        var stateToken = match["stateToken"]?.GetValue<string>() ?? throw new InvalidDataException("The content lookup returned no state token.");
        var append = true;
        if (id.Length > 0 && number > 0)
        {
            var answer = await AskAsync("Existing WinPE driver pack",
                $"Driver Pack - {package.Make} - WinPE already exists.\nLatest content version: {number}\n\n" +
                "Append creates a new content version. Overwrite permanently replaces the latest version, including content used by existing references.",
                "Append new version", "Cancel", $"Overwrite version {number}");
            if (answer == ContentDialogResult.None) return;
            append = answer == ContentDialogResult.Primary;
        }
        var mode = id.Length == 0 ? "Create item and version 1" : number == 0 ? "Create the first version" :
            append ? "Append a new version" : $"Overwrite content version {number}";
        if (await AskAsync("Publish WinPE drivers?",
            $"Driver Pack - {package.Make} - WinPE\nPackage: {package.Version}\n{mode}\nStatus: Active\n\n" +
            $"Manufacturer: {package.Make} | Model: WinPE\nPrepared files: {package.Folder}\n\n" +
            "Active content can be used immediately. Boot images are not rebuilt. Failed uploads can leave incomplete metadata or content; completed changes are not rolled back.",
            "Publish drivers") != ContentDialogResult.Primary) return;
        var result = await RunOperationAsync("WinPEDriverPublish", new
        {
            settings.Server, settings.ModulePath, make = package.Make, package.Folder, package.Fingerprint,
            package.Version, package.SourceUrl, existingId = id, expectedVersion = number, expectedStateToken = stateToken, createNewVersion = append
        }, token, GetConnectionPasscode());
        var publishedVersion = result["version"]?.GetValue<int>() ?? throw new InvalidDataException("Publishing did not return a content version.");
        var status = result["status"]?.GetValue<string>() ?? throw new InvalidDataException("Publishing did not return a content status.");
        if (publishedVersion <= 0 || status != "Active")
            throw new InvalidDataException("The server did not confirm an Active driver-pack version. Review the content before retrying.");
        WinPESummary.Text = $"Published: {package.Make} WinPE {package.Version} | Content version {publishedVersion} | {status}" +
            (package.ScratchRoot is null ? $"\nDrivers: {package.Folder}" : "");
        winPEPackage = package.ScratchRoot is null ? package : null;
        var cleanupWarning = ReportWinPEScratchCleanup(package.ScratchRoot);
        Notify("WinPE drivers published", $"{package.Make} WinPE content version {publishedVersion} is Active. Boot images were not rebuilt.{cleanupWarning}",
            cleanupWarning.Length == 0 ? InfoBarSeverity.Success : InfoBarSeverity.Warning);
    });

    private void DiscardPreparedWinPE()
    {
        var package = winPEPackage;
        winPEPackage = null;
        var warning = ReportWinPEScratchCleanup(package?.ScratchRoot);
        if (warning.Length > 0) Notify("WinPE temporary files retained", warning.Trim(), InfoBarSeverity.Warning);
    }

    private string ReportWinPEScratchCleanup(string? scratchRoot)
    {
        if (scratchRoot is null) return "";
        try
        {
            ContentStorage.DeleteWinPEScratch(store.DataRoot, scratchRoot);
            return "";
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or InvalidDataException)
        {
            var warning = $" Temporary files were retained at {scratchRoot}: {exception.Message}";
            ActivityBox.Text += Environment.NewLine + "WARNING:" + warning;
            return warning;
        }
    }
}
