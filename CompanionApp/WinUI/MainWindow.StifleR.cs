using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.Windows.Storage.Pickers;

namespace DeployRCompanion;

public sealed partial class MainWindow
{
    private const string StifleRCommand = "msiexec.exe /i \"StifleR-ClientApp-x64.msi\" AUTOSTART=1 REBOOT=ReallySuppress OPTIONS=\"%WorkingDir%\\StifleRClient.2psImport\" /qn /l*v \"C:\\Windows\\Temp\\StifleRClientInstall.log\"";
    private sealed record StifleRPackage(string Server, string Folder, string Version, string InstallerHash, string SettingsHash);
    private StifleRPackage? stifleRPackage;
    private string? stifleRStatusServer;
    private string? stifleRBundleVersion;
    private sealed record StifleRConfigDraft(string Content, string? Saved, string SourcePath);
    private readonly Dictionary<string, StifleRConfigDraft> stifleRConfigDrafts = new();
    private string? stifleRConfigServer;
    private string? stifleRSavedConfig;

    private void RestoreStifleRConfig()
    {
        if (stifleRConfigServer is not null)
            stifleRConfigDrafts[stifleRConfigServer] = new(StifleRSettingsJson.Text, stifleRSavedConfig, StifleRSettingsPath.Text);
        var previousServer = stifleRConfigServer;
        stifleRConfigServer = null;
        string? configPath = null;
        try
        {
            var server = IsEmptyUrl(settings.Server) ? "" : SettingsStore.StifleRConfigServer(settings.Server);
            stifleRConfigServer = server;
            if (previousServer == server) return;
            stifleRSavedConfig = null;
            StifleRSettingsPath.Text = "";
            StifleRSettingsJson.Text = "";
            configPath = server.Length > 0 ? store.StifleRConfigPath(server) : null;
            if (stifleRConfigDrafts.TryGetValue(server, out var draft))
            {
                stifleRSavedConfig = draft.Saved;
                StifleRSettingsPath.Text = draft.SourcePath;
                StifleRSettingsJson.Text = draft.Content;
            }
            else if (server.Length > 0)
            {
                stifleRSavedConfig = store.LoadStifleRConfig(server);
                if (stifleRSavedConfig is not null)
                {
                    StifleRSettingsPath.Text = store.StifleRConfigPath(server);
                    StifleRSettingsJson.Text = stifleRSavedConfig;
                }
            }
            UpdateStifleRConfigStatus();
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or JsonException or InvalidDataException)
        {
            stifleRSavedConfig = null;
            StifleRSettingsPath.Text = "";
            StifleRSettingsJson.Text = "";
            StifleRConfigStatus.Text = "Saved config could not be loaded. Load a valid file or paste JSON, then Save config to replace it.";
            throw new InvalidDataException($"Could not load the saved StifleR config{(configPath is null ? "" : $" at {configPath}")}: {exception.Message}", exception);
        }
    }

    private void UpdateStifleRConfigStatus()
    {
        if (StifleRConfigStatus is null) return;
        StifleRConfigStatus.Text = string.IsNullOrEmpty(stifleRConfigServer)
            ? "Select a DeployR server in Settings to save its config."
            : stifleRSavedConfig is null ? "Not saved. Select Save config to reuse these settings after restarting."
            : StifleRSettingsJson.Text == stifleRSavedConfig ? "Saved in ProgramData for this server."
            : "Unsaved changes. Select Save config to update the saved copy.";
    }

    private void StifleRSettings_Changed(object sender, TextChangedEventArgs args)
    {
        if (StifleRSettingsValidation is null) return;
        stifleRPackage = null;
        StifleRPreparedSummary.Text = "Settings changed. Prepare the client + settings before publishing.";
        try { StifleRSettingsValidation.Text = $"Valid settings | {SettingsStore.ValidateStifleRSettings(StifleRSettingsJson.Text)} setting(s). The editor contents will be packaged."; }
        catch (Exception exception) when (exception is JsonException or InvalidDataException)
        {
            StifleRSettingsValidation.Text = $"Settings needed: {exception.Message}";
        }
        UpdateStifleRConfigStatus();
        UpdateStifleRActions();
    }

    private void StifleRName_Changed(object sender, TextChangedEventArgs args)
    {
        if (StifleRItemVersion is null) return;
        StifleRItemVersion.Text = "Refresh required";
        StifleRItemDetail.Text = StifleRContentName.Text.Trim();
        UpdateStifleRActions();
    }

    private void UpdateStifleRActions()
    {
        if (loading) return;
        var local = UsingLocalServer;
        if (stifleRStatusServer is not null && !SameServer(stifleRStatusServer, settings.Server))
        {
            stifleRStatusServer = null;
            stifleRBundleVersion = null;
            StifleRItemVersion.Text = StifleROnlineVersion.Text = StifleRServerVersion.Text = "Not checked";
        }
        if (stifleRPackage is not null && !SameServer(stifleRPackage.Server, settings.Server))
        {
            stifleRPackage = null;
            StifleRPreparedSummary.Text = "Server changed. Prepare the client again for this server.";
        }
        if (!connected) StifleRItemVersion.Text = "Connect to check";
        StifleRAvailability.Text = !local
            ? "Run Companion directly on the selected DeployR server to inspect installed StifleR versions and publish client content. Settings can be drafted here."
            : !AutomationEnvironment.IsAdministrator
                ? "Local server detected. Read-only checks and preparation are available. Run as administrator to capture and publish content."
                : connected ? "Local server connected. Prepare and review before any DeployR content is changed."
                    : "Local server detected. Connect to DeployR to check or publish its content item.";
        StifleRRefresh.IsEnabled = StifleRInspect.IsEnabled = local && !busy;
        var valid = false;
        try { SettingsStore.ValidateStifleRSettings(StifleRSettingsJson.Text); valid = true; }
        catch (Exception exception) when (exception is JsonException or InvalidDataException) { valid = false; }
        StifleRSaveConfig.IsEnabled = !busy && valid && !string.IsNullOrEmpty(stifleRConfigServer);
        StifleRPrepare.IsEnabled = local && !busy && valid;
        StifleRPublish.IsEnabled = local && !busy && connected && AutomationEnvironment.IsAdministrator &&
            stifleRPackage is not null && valid && !string.IsNullOrWhiteSpace(StifleRContentName.Text);
    }

    private string[] StifleRCacheRoots()
    {
        var roots = new List<string> { Path.Combine(store.DataRoot, "2Pint Software Updates", "StifleRServer"),
            Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads", "StifleR", "Extracted") };
        var sourceRepo = settings.ServerProfiles.Single(profile => profile.Id == settings.SelectedServerProfileId).SourceRepo;
        if (!string.IsNullOrWhiteSpace(sourceRepo))
        {
            if (!Path.IsPathFullyQualified(sourceRepo)) throw new InvalidDataException("SourceRepo must be an absolute path. Correct it in Settings.");
            roots.Insert(0, Path.Combine(sourceRepo, "2Pint Software Updates", "StifleRServer"));
        }
        return roots.ToArray();
    }

    private async Task RefreshStifleRAsync(CancellationToken token, bool inspectOnline = false)
    {
        CaptureSettings();
        RestoreStifleRConfig();
        UpdateStifleRActions();
        if (!UsingLocalServer) return;
        stifleRStatusServer = settings.Server;
        StifleROnlineVersion.Text = StifleRServerVersion.Text = "Checking...";
        StifleRItemVersion.Text = connected ? "Checking..." : "Connect to check";
        var errors = new List<string>();
        try
        {
            var downloadPath = inspectOnline ? await ResolveStorageAsync("2Pint Software Updates", token) : "";
            var result = await RunOperationAsync("StifleRClientStatus", new
            {
                server = settings.Server, cacheRoots = StifleRCacheRoots(), inspectOnline, downloadPath
            }, token);
            var installed = result["serverVersion"]?.GetValue<string>() ?? throw new InvalidDataException("Missing installed StifleR Server status.");
            var client = result["onlineClientVersion"]?.GetValue<string>() ?? throw new InvalidDataException("Missing online client status.");
            var bundle = result["bundleVersion"]?.GetValue<string>() ?? throw new InvalidDataException("Missing StifleR bundle status.");
            stifleRBundleVersion = bundle;
            StifleRServerVersion.Text = installed.Length > 0 ? installed : "Not installed";
            StifleROnlineVersion.Text = client.Length > 0 ? client : bundle.Length > 0 ? "Not inspected" : "Check failed";
            StifleROnlineDetail.Text = bundle.Length > 0
                ? $"Stable bundle: {bundle}" + (client.Length > 0 ? " | Client MSI metadata inspected" : " | Download / inspect to read its client version")
                : "Online release lookup failed. Cached clients can still be prepared.";
            var error = result["releaseError"]?.GetValue<string>();
            if (!string.IsNullOrEmpty(error)) errors.Add(error);
        }
        catch (Exception exception) when (exception is not WorkerUnavailableException &&
            exception is IOException or InvalidOperationException or UnauthorizedAccessException or JsonException or InvalidDataException)
        {
            StifleROnlineVersion.Text = StifleRServerVersion.Text = "Check failed";
            errors.Add(exception.Message);
        }
        if (connected)
        {
            try
            {
                var match = await RunOperationAsync("StifleRClientCheck", new { settings.Server, settings.ModulePath, name = StifleRContentName.Text.Trim() },
                    token, GetConnectionPasscode());
                var id = match["id"]?.GetValue<string>() ?? throw new InvalidDataException("Missing content item lookup result.");
                var build = match["uploadedBuild"]?.GetValue<string>() ?? "";
                StifleRItemVersion.Text = id.Length == 0 ? "Not created" : build.Length > 0 ? build : "Version unknown";
                StifleRItemDetail.Text = StifleRContentName.Text.Trim() + (id.Length > 0 ? $" | Content version {match["latestVersion"]}" : "");
            }
            catch (Exception exception) when (exception is not WorkerUnavailableException &&
                exception is IOException or InvalidOperationException or UnauthorizedAccessException or JsonException or InvalidDataException)
            {
                StifleRItemVersion.Text = "Check failed";
                errors.Add(exception.Message);
            }
        }
        if (errors.Count > 0) throw new InvalidOperationException(string.Join(Environment.NewLine, errors));
    }

    private async void StifleRRefresh_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(token => RefreshStifleRAsync(token));
    private async void StifleRInspect_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(token => RefreshStifleRAsync(token, true));

    private async Task LoadStifleRSettingsAsync()
    {
        var path = StifleRSettingsPath.Text.Trim();
        if (!Path.IsPathFullyQualified(path) || Path.GetExtension(path).ToLowerInvariant() is not (".json" or ".2psimport"))
            throw new InvalidDataException("Choose an absolute path to a .2psImport or .json settings file.");
        if (new FileInfo(path).Length > 1048576) throw new InvalidDataException("The settings file is larger than 1 MB.");
        var content = await File.ReadAllTextAsync(path);
        SettingsStore.ValidateStifleRSettings(content);
        StifleRSettingsJson.Text = content;
    }

    private async void StifleRSaveConfig_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(_ =>
    {
        CaptureSettings();
        RestoreStifleRConfig();
        var path = store.SaveStifleRConfig(settings.Server, StifleRSettingsJson.Text);
        stifleRSavedConfig = StifleRSettingsJson.Text;
        StifleRSettingsPath.Text = path;
        UpdateStifleRConfigStatus();
        Notify("StifleR config saved", $"Companion will reload this server's config from {path}. No DeployR content was changed.", InfoBarSeverity.Success);
        return Task.CompletedTask;
    });

    private async void StifleRLoad_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(_ => LoadStifleRSettingsAsync());
    private async void StifleRBrowse_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async _ =>
    {
        var picker = new FileOpenPicker(AppWindow.Id);
        picker.FileTypeFilter.Add(".2psImport");
        picker.FileTypeFilter.Add(".json");
        var file = await picker.PickSingleFileAsync();
        if (file is null) return;
        StifleRSettingsPath.Text = file.Path;
        await LoadStifleRSettingsAsync();
    });

    private async void StifleRPrepare_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async token =>
    {
        CaptureSettings();
        if (!UsingLocalServer) throw new InvalidOperationException("Prepare StifleR content on the selected DeployR server.");
        SettingsStore.ValidateStifleRSettings(StifleRSettingsJson.Text);
        stifleRPackage = null;
        StifleRPreparedSummary.Text = "Finding a cached client; downloading the latest stable bundle only if needed...";
        var downloadPath = await ResolveStorageAsync("2Pint Software Updates", token);
        var result = await RunOperationAsync("StifleRClientPrepare", new
        {
            server = settings.Server, cacheRoots = StifleRCacheRoots(), downloadPath
        }, token);
        var source = result["path"]?.GetValue<string>() ?? throw new InvalidDataException("The client preparation returned no MSI.");
        var version = result["version"]?.GetValue<string>() ?? throw new InvalidDataException("The client preparation returned no MSI version.");
        var expectedHash = result["sha256"]?.GetValue<string>() ?? throw new InvalidDataException("The client preparation returned no MSI hash.");
        var root = await ResolveStorageAsync("Applications", token);
        var workspace = Path.GetDirectoryName(Path.TrimEndingDirectorySeparator(root))
            ?? throw new InvalidDataException("The application storage has no parent workspace.");
        var tempRoot = Path.Combine(workspace, "Temp");
        var folder = Path.Combine(root, "StifleR Client", version);
        var replace = Directory.Exists(folder);
        if (replace && await AskAsync("Replace prepared StifleR Client files?",
            $"Client {version}\n{folder}\n\nReplace this version's prepared MSI and settings? " +
            $"The previous folder, including any older GUID subfolders, will be retained under {tempRoot} for recovery. " +
            "This does not change content already uploaded to DeployR.",
            "Replace prepared files") != ContentDialogResult.Primary)
        {
            StifleRPreparedSummary.Text = "Preparation cancelled. The existing prepared files were not changed.";
            return;
        }
        RecordPowerShellStep("stifler-package");
        var package = await ContentStorage.PrepareStifleRAsync(source, version, expectedHash, StifleRSettingsJson.Text,
            root, tempRoot, replace, token);
        stifleRPackage = new(settings.Server, package.Folder, version, package.InstallerHash, package.SettingsHash);
        var bundle = result["bundleVersion"]?.GetValue<string>() ?? "";
        if (result["source"]?.GetValue<string>() == "Official release download" || (bundle.Length > 0 && bundle == stifleRBundleVersion))
        {
            stifleRBundleVersion = bundle;
            StifleROnlineVersion.Text = version;
            StifleROnlineDetail.Text = $"Stable bundle: {bundle} | Client MSI metadata inspected";
        }
        StifleRPreparedSummary.Text = $"Ready: StifleR Client {version} | {result["source"]}\nMSI + StifleRClient.2psImport: {folder}";
        if (package.PreviousFolder is not null)
        {
            var message = $"Previous prepared files retained at {package.PreviousFolder}";
            StifleRPreparedSummary.Text += $"\n{message}";
            ActivityBox.Text += $"\n{message}";
        }
        Notify("StifleR Client prepared", "The MSI and your settings are ready. No DeployR content has been changed.", InfoBarSeverity.Success);
    });

    private async void StifleRPublish_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async token =>
    {
        CaptureSettings();
        var package = stifleRPackage ?? throw new InvalidOperationException("Prepare the client + settings first.");
        if (!UsingLocalServer || !connected || !AutomationEnvironment.IsAdministrator || !SameServer(package.Server, settings.Server))
            throw new InvalidOperationException("Publishing requires an administrator on the connected local DeployR server.");
        SettingsStore.ValidateStifleRSettings(StifleRSettingsJson.Text);
        var name = StifleRContentName.Text.Trim();
        if (name.Length == 0) throw new InvalidDataException("Enter a content item name.");
        var match = await RunOperationAsync("StifleRClientCheck", new { settings.Server, settings.ModulePath, name }, token, GetConnectionPasscode());
        var id = match["id"]?.GetValue<string>() ?? throw new InvalidDataException("Missing content item lookup result.");
        var number = match["latestVersion"]?.GetValue<int>() ?? throw new InvalidDataException("Missing content version lookup result.");
        var append = StifleRVersionMode.SelectedIndex == 1;
        var status = StifleRVersionStatus.SelectedIndex == 0 ? "Active" : "In Development";
        var mode = id.Length == 0 ? "Create item and version 1" : append ? "Append a new version" : $"Overwrite latest content version {number}";
        if (await AskAsync("Publish StifleR Client application?",
            $"{name}\nClient MSI: {package.Version}\n{mode}\nStatus: {status}\n\n" +
            "The package includes the settings currently shown in the editor. Overwrites permanently replace the selected version's content and settings. Active content can be used immediately by deployments.\n\n" +
            "The same MSI version can be republished to apply settings changes. No local installer, IIS update, or boot-image regeneration will run. Failed uploads can leave metadata; completed changes are not rolled back.",
            "Publish content") != ContentDialogResult.Primary) return;
        var result = await RunOperationAsync("StifleRClientUpload", new
        {
            settings.Server, settings.ModulePath, name, existingId = id, expectedVersion = number,
            contentFolder = package.Folder, installerFile = "StifleR-ClientApp-x64.msi", installationCommand = StifleRCommand,
            applicationVersion = package.Version, architecture = "x64", language = "", createNewVersion = append, versionStatus = status,
            installerSha256 = package.InstallerHash, settingsSha256 = package.SettingsHash
        }, token, GetConnectionPasscode());
        StifleRPreparedSummary.Text = $"Published: StifleR Client {package.Version} | Content version {result["version"]} | {result["status"]}";
        try { await RefreshStifleRAsync(token); }
        catch (Exception exception) when (exception is not OperationCanceledException and not WorkerUnavailableException)
        {
            // The publish already succeeded; an offline release lookup must not turn it into "Operation failed".
            ActivityBox.Text += $"{Environment.NewLine}WARNING: The StifleR status could not be refreshed: {exception.Message}";
        }
        Notify("StifleR Client published", $"Client {package.Version}, content version {result["version"]}, {result["status"]}. Boot images were not rebuilt.", InfoBarSeverity.Success);
    });
}
