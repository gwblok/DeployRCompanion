using System.Globalization;
using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace DeployRCompanion;

public sealed partial class MainWindow
{
    private sealed record PreparedWinPE(string Server, string Make, string Version, string Folder, string Fingerprint, string SourceUrl, string? ScratchRoot);
    private PreparedWinPE? winPEPackage;

    private sealed record WinPEServerVersion(int Number, string Status, string PackVersion, string Description, string Updated, long ContentSize);

    private sealed record WinPEServerPack(string Make, bool Exists, IReadOnlyList<WinPEServerVersion> Versions, string Error)
    {
        // Prefer the newest Active version with uploaded content; otherwise show the newest uploaded version.
        public WinPEServerVersion? Current =>
            Versions.FirstOrDefault(version => version.ContentSize > 0 && version.Status == "Active")
            ?? Versions.FirstOrDefault(version => version.ContentSize > 0);
    }

    private static readonly string[] WinPEMakes = ["HP", "Dell", "Panasonic", "Lenovo"];
    private readonly Dictionary<string, WinPEServerPack> winPEServerPacks = new(StringComparer.Ordinal);
    private string? winPEStatusServer;
    private bool winPEStatusChecking;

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
        WinPEContentDescription.Text = $"Content item: Driver Pack - {make} - WinPE | Manufacturer: {make} | Model: WinPE | Tags: {make}, WinPE, x64\n" +
            "Published versions are Active. Existing items are checked before you choose whether to append or overwrite." +
            (make == "Lenovo" ? "\nLenovo publishes one pack per platform. Companion combines its built-in list of recent ThinkPad, ThinkCentre, and ThinkStation packs; " +
                "the Readme lists the models." : "");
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
        // Keep results only while they describe the connected server; a running check owns the cards.
        if (!winPEStatusChecking && (!connected || winPEStatusServer is null || !SameServer(winPEStatusServer, settings.Server)))
        {
            winPEStatusServer = null;
            ClearWinPEServerStatus(connected ? "Not checked" : "Connect to check", connected
                ? $"Select Refresh server status to check {settings.Server}."
                : "Connect to DeployR to see which WinPE driver packs are already uploaded.");
        }
        WinPEServerRefresh.IsEnabled = connected && !busy;
    }

    private async void WinPEServerRefresh_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(RefreshWinPEStatusAsync);

    private async Task RefreshWinPEStatusAsync(CancellationToken token)
    {
        CaptureSettings();
        if (!connected) throw new InvalidOperationException("Connect to DeployR before checking WinPE driver packs.");
        var server = settings.Server;
        winPEStatusChecking = true;
        winPEStatusServer = null;
        ClearWinPEServerStatus("Checking...", $"Checking {server} for the HP, Dell, Panasonic and Lenovo WinPE driver packs...");
        try
        {
            var result = await RunOperationAsync("WinPEDriverStatus", new { settings.Server, settings.ModulePath }, token, GetConnectionPasscode());
            var packs = ParseWinPEServerPacks(result);
            winPEStatusServer = server;
            foreach (var pack in packs)
            {
                winPEServerPacks[pack.Make] = pack;
                ShowWinPEServerPack(pack);
            }
            WinPEServerStatus.Text = $"Driver packs on {server} | checked {DateTime.Now:t}";
            var failed = packs.Where(pack => pack.Error.Length > 0).ToList();
            if (failed.Count > 0)
                Notify("Some WinPE driver packs could not be checked",
                    string.Join(Environment.NewLine, failed.Select(pack => $"{pack.Make}: {pack.Error}")), InfoBarSeverity.Warning);
        }
        catch (Exception exception) when (exception is not OperationCanceledException)
        {
            if (connected)
            {
                // Keep the failure visible; UpdateWinPEActions would otherwise reset the cards to "Not checked".
                winPEStatusServer = server;
                ClearWinPEServerStatus("Check failed", $"Could not check {server}: {exception.Message.Split('\n')[0].Trim()}");
            }
            throw;
        }
        finally
        {
            winPEStatusChecking = false;
            UpdateWinPEActions();
        }
    }

    private static List<WinPEServerPack> ParseWinPEServerPacks(JsonObject result)
    {
        var packs = (result["packs"] as JsonArray ?? throw new InvalidDataException("The WinPE status check returned no driver packs."))
            .Select(node => node as JsonObject ?? throw new InvalidDataException("The WinPE status check returned an invalid driver pack."))
            .Select(pack => new WinPEServerPack(
                pack["make"]?.GetValue<string>() ?? throw new InvalidDataException("The WinPE status check returned a pack without a manufacturer."),
                pack["exists"]?.GetValue<bool>() ?? false,
                (pack["versions"] as JsonArray ?? [])
                    .Select(node => node as JsonObject ?? throw new InvalidDataException("The WinPE status check returned an invalid content version."))
                    .Select(version => new WinPEServerVersion(
                        version["versionNo"]?.GetValue<int>() ?? throw new InvalidDataException("The WinPE status check returned a version without a number."),
                        version["status"]?.GetValue<string>() ?? "",
                        version["packVersion"]?.GetValue<string>() ?? "",
                        version["description"]?.GetValue<string>() ?? "",
                        version["lastModifiedDate"]?.GetValue<string>() ?? "",
                        version["contentSize"]?.GetValue<long>() ?? 0))
                    .OrderByDescending(version => version.Number)
                    .ToList(),
                pack["error"]?.GetValue<string>() ?? ""))
            .ToList();
        if (packs.Count != WinPEMakes.Length || WinPEMakes.Any(make => packs.Count(pack => pack.Make == make) != 1))
            throw new InvalidDataException("The WinPE status check must return exactly one HP, Dell, Panasonic and Lenovo driver pack.");
        return packs;
    }

    private (TextBlock Headline, TextBlock Detail, TextBlock History) WinPEServerCard(string make) => make switch
    {
        "HP" => (WinPEServerHP, WinPEServerHPDetail, WinPEServerHPVersions),
        "Dell" => (WinPEServerDell, WinPEServerDellDetail, WinPEServerDellVersions),
        "Panasonic" => (WinPEServerPanasonic, WinPEServerPanasonicDetail, WinPEServerPanasonicVersions),
        "Lenovo" => (WinPEServerLenovo, WinPEServerLenovoDetail, WinPEServerLenovoVersions),
        _ => throw new ArgumentOutOfRangeException(nameof(make), make, "Unsupported WinPE driver-pack manufacturer.")
    };

    private void ClearWinPEServerStatus(string headline, string summary)
    {
        winPEServerPacks.Clear();
        foreach (var make in WinPEMakes)
        {
            var card = WinPEServerCard(make);
            card.Headline.Text = headline;
            card.Detail.Text = $"Driver Pack - {make} - WinPE";
            card.History.Text = "";
        }
        WinPEServerStatus.Text = summary;
    }

    private void ShowWinPEServerPack(WinPEServerPack pack)
    {
        var card = WinPEServerCard(pack.Make);
        var name = $"Driver Pack - {pack.Make} - WinPE";
        card.History.Text = "";
        if (pack.Error.Length > 0)
        {
            card.Headline.Text = "Check failed";
            card.Detail.Text = pack.Error;
            return;
        }
        if (!pack.Exists)
        {
            card.Headline.Text = "Not on server";
            card.Detail.Text = $"No '{name}' content item yet. Publishing creates it.";
            return;
        }
        var current = pack.Current;
        if (current is null)
        {
            card.Headline.Text = "No content";
            card.Detail.Text = pack.Versions.Count == 0
                ? $"'{name}' exists but has no content versions."
                : $"'{name}' exists, but none of its {pack.Versions.Count} content version(s) has uploaded files.";
        }
        else
        {
            card.Headline.Text = current.PackVersion.Length > 0 ? current.PackVersion : "Version not recorded";
            card.Detail.Text = $"Content version {current.Number} | {DescribeWinPEStatus(current.Status)} | {DescribeWinPEUpdated(current.Updated)}" +
                (current.PackVersion.Length == 0 && current.Description.Length > 0
                    ? $"{Environment.NewLine}Description: {(current.Description.Length > 120 ? current.Description[..117] + "..." : current.Description)}"
                    : "");
        }
        var others = pack.Versions.Where(version => current is null || version.Number != current.Number).ToList();
        if (others.Count > 0)
            card.History.Text = "Other versions:" + Environment.NewLine +
                string.Join(Environment.NewLine, others.Take(4).Select(DescribeWinPEServerVersion)) +
                (others.Count > 4 ? $"{Environment.NewLine}...and {others.Count - 4} more" : "");
    }

    private static string DescribeWinPEServerVersion(WinPEServerVersion version) =>
        $"v{version.Number}: {(version.PackVersion.Length > 0 ? version.PackVersion : "version not recorded")} | {DescribeWinPEStatus(version.Status)}" +
        (version.ContentSize > 0 ? "" : " | no content");

    private static string DescribeWinPEStatus(string status) => status switch
    {
        "In_Development" => "In development",
        "" => "Status unknown",
        _ => status
    };

    private static string DescribeWinPEUpdated(string value) =>
        value.Length == 0 ? "update date not recorded"
        : DateTimeOffset.TryParse(value, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var date)
            ? $"updated {date.ToLocalTime().ToString("g", CultureInfo.CurrentCulture)}"
            : $"updated {value}";

    private string DescribeWinPEServerMatch(string make, string version)
    {
        // Only use results from the selected server; the publish step re-checks the server before writing.
        if (winPEStatusServer is null || !SameServer(winPEStatusServer, settings.Server) ||
            !winPEServerPacks.TryGetValue(make, out var pack) || pack.Error.Length > 0)
            return "";
        var match = pack.Versions.FirstOrDefault(item => item.ContentSize > 0 && string.Equals(item.PackVersion, version, StringComparison.Ordinal));
        if (match is not null)
            return $"{Environment.NewLine}Already on the server as content version {match.Number} ({DescribeWinPEStatus(match.Status)}). " +
                "Publish again only if you want to replace or duplicate that content.";
        var current = pack.Current;
        return current is null
            ? $"{Environment.NewLine}Not on the server yet."
            : $"{Environment.NewLine}Not on the server yet. On the server now: " +
                $"{(current.PackVersion.Length > 0 ? current.PackVersion : "version not recorded")} (content version {current.Number}).";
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
            WinPESummary.Text = $"Ready: {make} WinPE {version}\nDrivers: {folder}\nSource: {sourceUrl}{DescribeWinPEServerMatch(make, version)}";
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
            $"Manufacturer: {package.Make} | Model: WinPE\nTags added: {package.Make}, WinPE, x64\nPrepared files: {package.Folder}\n\n" +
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
        try { await RefreshWinPEStatusAsync(token); }
        catch (Exception exception) when (exception is not OperationCanceledException and not WorkerUnavailableException)
        {
            // The publish already succeeded; the cards show the failed check instead of failing the operation.
            ActivityBox.Text += $"{Environment.NewLine}WARNING: The WinPE server status could not be refreshed: {exception.Message}";
        }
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
