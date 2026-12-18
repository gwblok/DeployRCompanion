using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace DeployRCompanion;

public sealed partial class MainWindow
{
    private WinGetPrepared? preparedWinGet;

    private void UpdateWinGetActions()
    {
        WinGetQuery.IsEnabled = !busy;
        WinGetResults.IsEnabled = !busy;
        WinGetArchitecture.IsEnabled = !busy;
        WinGetSearch.IsEnabled = !busy;
        WinGetPrepare.IsEnabled = !busy && WinGetResults.SelectedItem is WinGetSearchResult;
        WinGetPublish.IsEnabled = !busy && connected && preparedWinGet is not null;
    }

    private void WinGetOptions_Changed(object sender, SelectionChangedEventArgs args)
    {
        if (loading) return;
        preparedWinGet = null;
        WinGetDetails.Text = "Download the selected package to review its installer.";
        UpdateWinGetActions();
    }

    private void WinGetQuery_Changed(object sender, TextChangedEventArgs args)
    {
        if (loading) return;
        WinGetResults.ItemsSource = null;
        preparedWinGet = null;
        WinGetDetails.Text = "Search, select a package, and download it to review its installer.";
        UpdateWinGetActions();
    }

    private async void WinGetSearch_Click(object sender, RoutedEventArgs args) =>
        await ExecuteAsync(async token =>
        {
            preparedWinGet = null;
            WinGetResults.ItemsSource = null;
            WinGetDetails.Text = "Searching WinGet...";
            IReadOnlyList<WinGetSearchResult> results;
            try { results = await WinGetPackage.SearchAsync(WinGetQuery.Text.Trim(), token); }
            catch
            {
                WinGetDetails.Text = "Search did not complete. See the error above.";
                throw;
            }
            WinGetResults.ItemsSource = results;
            WinGetDetails.Text = results.Count == 0
                ? "No packages matched the search."
                : $"Found {results.Count} package(s). Select one to download and review.";
        }, disconnectOnCancel: false);

    private async void WinGetPrepare_Click(object sender, RoutedEventArgs args) =>
        await ExecuteAsync(async token =>
        {
            var result = WinGetResults.SelectedItem as WinGetSearchResult
                ?? throw new InvalidOperationException("Select a WinGet package first.");
            var architecture = (WinGetArchitecture.SelectedItem as ComboBoxItem)?.Content as string
                ?? throw new InvalidOperationException("Select an architecture.");
            preparedWinGet = null;
            WinGetDetails.Text = "Downloading and verifying the installer...";
            var root = await ResolveStorageAsync("Applications", token);
            ActivityDrawer.IsExpanded = true;
            WinGetPrepared package;
            try
            {
                package = await WinGetPackage.PrepareAsync(result, architecture, root,
                    new Progress<string>(text => ActivityBox.Text = text), token);
            }
            catch
            {
                WinGetDetails.Text = "Installer download or verification did not complete. See the error above.";
                throw;
            }
            preparedWinGet = package;
            WinGetDetails.Text = $"{package.Name}\nPackage ID: {package.Id}\nVersion: {package.Version}\n" +
                $"Architecture: {package.Architecture}\nInstaller type: {package.InstallerType}\n" +
                $"Locale: {(package.Locale.Length == 0 ? "Not specified" : package.Locale)}\n" +
                $"Installer: {package.InstallerFile}\nSource: {package.InstallerUrl}\nSHA-256: {package.Sha256}\n" +
                $"Installation command: {package.InstallationCommand}\n\nFiles: {package.Folder}";
        }, disconnectOnCancel: false);

    private async void WinGetPublish_Click(object sender, RoutedEventArgs args) =>
        await ExecuteAsync(async token =>
        {
            if (!connected) throw new InvalidOperationException("Connect to DeployR before publishing a WinGet application.");
            var package = preparedWinGet ?? throw new InvalidOperationException("Download and review the installer first.");
            CaptureSettings();
            var passcode = GetConnectionPasscode();
            var name = $"{package.Name} [{package.Id}]";
            var match = await RunOperationAsync("WinGetCheck", new
            {
                settings.Server, settings.ModulePath, name, wingetPackageId = package.Id,
                applicationVersion = package.Version, architecture = package.Architecture
            }, token, passcode);
            var existingId = match["id"]?.GetValue<string>()
                ?? throw new InvalidDataException("WinGet preflight returned no item ID.");
            var identityConflict = match["identityConflict"]?.GetValue<bool>()
                ?? throw new InvalidDataException("WinGet preflight returned no identity-conflict status.");
            var duplicate = match["duplicate"]?.GetValue<bool>()
                ?? throw new InvalidDataException("WinGet preflight returned no duplicate-version status.");
            var uploadedBuild = match["uploadedBuild"]?.GetValue<string>()
                ?? throw new InvalidDataException("WinGet preflight returned no uploaded-version status.");
            if (identityConflict) throw new InvalidOperationException("The content item name or WinGet package identity conflicts with existing content. Resolve the conflict before publishing.");
            if (duplicate) throw new InvalidOperationException("This package version and architecture have already been uploaded. No server changes were made.");
            var target = existingId.Length == 0 ? "Create a new content item and version 1" : $"Append a new version to content item {existingId}";
            var review = $"{target} on {settings.Server}.\n\n{name}\nVersion: {package.Version}\nArchitecture: {package.Architecture}\n" +
                $"Installer type: {package.InstallerType}\nSHA-256: {package.Sha256}\nCommand: {package.InstallationCommand}\n\n" +
                "The installer is not run locally. A matching manifest hash does not establish publisher trust. " +
                "Review the package before confirming. The uploaded version remains in development.";
            if (await AskAsync("Publish WinGet application?", review, "Publish") != ContentDialogResult.Primary) return;
            var result = await RunOperationAsync("WinGetUpload", new
            {
                settings.Server, settings.ModulePath, name, wingetPackageId = package.Id, existingId,
                expectedUploadedBuild = uploadedBuild,
                contentFolder = package.Folder, installerFile = package.InstallerFile,
                installationCommand = package.InstallationCommand, applicationVersion = package.Version,
                architecture = package.Architecture, sha256 = package.Sha256, createNewVersion = true,
                itemTags = Array.Empty<string>(), versionTags = Array.Empty<string>()
            }, token, passcode);
            var version = result["version"]?.ToString() ?? throw new InvalidDataException("WinGet upload returned no content version.");
            preparedWinGet = null;
            Notify("WinGet application uploaded", $"Content version {version} is in development. Files retained at {package.Folder}.", InfoBarSeverity.Success);
        });
}
