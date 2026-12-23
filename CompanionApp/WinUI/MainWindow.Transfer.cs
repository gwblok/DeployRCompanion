using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.Windows.Storage.Pickers;

namespace DeployRCompanion;

public sealed partial class MainWindow
{
    private const string EnrollmentTokenId = "00000000-0000-0000-0000-000000000007";

    public sealed class TransferItem
    {
        public string Id { get; set; } = "";
        public string Name { get; set; } = "";
        public string Type { get; set; } = "";
        public bool Selected { get; set; }
    }

    public sealed class TransferInventory
    {
        public List<TransferItem> TaskSequences { get; set; } = [];
        public List<TransferItem> ContentItems { get; set; } = [];
        public List<TransferItem> StepDefinitions { get; set; } = [];
    }

    private WorkerSession? transferWorker;
    private ServerConnection? transferConnection;
    private string? transferDestinationProfileId;
    private string? transferSourceInventoryServer;
    private readonly List<TransferItem> transferSourceItems = [];
    private readonly List<TransferItem> transferDestinationItems = [];
    private string transferSection = "TaskSequence";
    private bool transferUpdatingProfiles;
    private bool transferResetConnection = true;

    private void InitializeTransferPage()
    {
        if (loading) return;
        var selectedId = (TransferDestination.SelectedItem as ServerProfile)?.Id;
        transferUpdatingProfiles = true;
        try
        {
            var sourceChoices = settings.ServerProfiles.Where(profile => !string.IsNullOrWhiteSpace(profile.Server) ||
                profile.Id == settings.SelectedServerProfileId).ToArray();
            TransferSource.ItemsSource = sourceChoices;
            TransferSource.SelectedItem = sourceChoices.Single(profile => profile.Id == settings.SelectedServerProfileId);
            var choices = settings.ServerProfiles.Where(profile => !string.IsNullOrWhiteSpace(profile.Server) &&
                !SameServer(profile.Server, settings.Server)).ToArray();
            TransferDestination.ItemsSource = choices;
            TransferDestination.SelectedItem = choices.FirstOrDefault(profile => profile.Id == selectedId) ??
                choices.FirstOrDefault(profile => profile.Id == transferDestinationProfileId);
            if (transferConnection is not null &&
                !choices.Any(profile => profile.Id == transferDestinationProfileId && SameServer(profile.Server, transferConnection.Server)))
                ResetTransferDestination();
        }
        finally { transferUpdatingProfiles = false; }
        UpdateTransferState();
        FilterTransferInventory();
    }

    private void UpdateTransferState()
    {
        if (loading) return;
        if (transferSourceInventoryServer is not null &&
            (!connected || !SameServer(transferSourceInventoryServer, settings.Server)))
        {
            transferSourceItems.Clear();
            transferSourceInventoryServer = null;
            FilterTransferInventory();
        }
        var target = TransferDestination.SelectedItem as ServerProfile;
        var toFolder = TransferToFolder.IsChecked == true;
        var targetConnected = transferConnection is not null && target is not null &&
            target.Id == transferDestinationProfileId && SameServer(target.Server, transferConnection.Server) &&
            !SameServer(target.Server, settings.Server);
        TransferSourceName.Text = connected
            ? $"{settings.Server} | Connected{(transferSourceInventoryServer is null ? " | Refresh to load items" : "")}"
            : "Not connected. Connect the current server above or here.";
        TransferDestinationStatus.Text = toFolder ? "Exports are saved on this computer." : targetConnected
            ? $"{transferConnection!.Server} | Connected"
            : target is null ? "Choose another server from Settings." : $"{target.Server} | Not connected";
        TransferServerTarget.Visibility = toFolder ? Visibility.Collapsed : Visibility.Visible;
        TransferFolderTarget.Visibility = toFolder ? Visibility.Visible : Visibility.Collapsed;
        TransferDestinationSearch.Visibility = toFolder ? Visibility.Collapsed : Visibility.Visible;
        TransferDestinationList.Visibility = toFolder ? Visibility.Collapsed : Visibility.Visible;
        TransferToFolder.IsEnabled = !busy;
        TransferSourceConnect.IsEnabled = !busy && !connected;
        TransferSourceRefresh.IsEnabled = !busy && connected;
        TransferDestinationConnect.IsEnabled = !busy && target is not null && !targetConnected &&
            !SameServer(target.Server, settings.Server);
        TransferDestinationRefresh.IsEnabled = !busy && targetConnected;
        TransferSource.IsEnabled = !busy;
        TransferDestination.IsEnabled = !busy;
        TransferTasksSection.IsEnabled = !busy;
        TransferContentSection.IsEnabled = !busy;
        TransferStepsSection.IsEnabled = !busy;
        TransferSourceSearch.IsEnabled = !busy;
        TransferDestinationSearch.IsEnabled = !busy;
        TransferSourceList.IsEnabled = !busy;
        TransferDestinationList.IsEnabled = !busy;
        var count = transferSourceItems.Count(item => item.Selected);
        TransferReview.Content = toFolder ? "Review export..." : "Review transfer...";
        TransferReview.IsEnabled = !busy && connected && count > 0 &&
            (toFolder ? Path.IsPathFullyQualified(TransferFolderPath.Text.Trim()) : targetConnected);
        TransferSummary.Text = count == 0
            ? (toFolder ? "Connect the source server and select items to export." : "Connect both servers and select source items. Referenced dependencies and all content versions are included.")
            : $"{count} selected across all sections. Dependencies will be reviewed; content exports remain compressed WIMs in ProgramData.";
    }

    private void FilterTransferInventory()
    {
        if (loading) return;
        var sourceQuery = TransferSourceSearch.Text.Trim();
        var targetQuery = TransferDestinationSearch.Text.Trim();
        TransferSourceList.ItemsSource = transferSourceItems.Where(item => item.Type == transferSection &&
            (item.Name.Contains(sourceQuery, StringComparison.OrdinalIgnoreCase) || item.Id.Contains(sourceQuery, StringComparison.OrdinalIgnoreCase))).ToArray();
        TransferDestinationList.ItemsSource = transferDestinationItems.Where(item => item.Type == transferSection &&
            (item.Name.Contains(targetQuery, StringComparison.OrdinalIgnoreCase) || item.Id.Contains(targetQuery, StringComparison.OrdinalIgnoreCase))).ToArray();
    }

    private void TransferSection_Changed(object sender, RoutedEventArgs args)
    {
        if (loading || sender is not RadioButton { Tag: string section }) return;
        transferSection = section;
        FilterTransferInventory();
    }

    private void TransferSearch_Changed(object sender, TextChangedEventArgs args) => FilterTransferInventory();

    private void TransferMode_Changed(object sender, RoutedEventArgs args) => UpdateTransferState();

    private void TransferFolderPath_Changed(object sender, TextChangedEventArgs args) => UpdateTransferState();

    private async void TransferFolderBrowse_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async _ =>
    {
        var folder = await new FolderPicker(AppWindow.Id).PickSingleFolderAsync();
        if (folder is not null) TransferFolderPath.Text = folder.Path;
    });

    private void TransferItem_Click(object sender, RoutedEventArgs args)
    {
        if (sender is CheckBox { Tag: TransferItem item } checkBox)
        {
            item.Selected = checkBox.IsChecked == true;
            UpdateTransferState();
        }
    }

    private void TransferDestination_Changed(object sender, SelectionChangedEventArgs args)
    {
        if (loading || transferUpdatingProfiles) return;
        if (transferConnection is not null && (TransferDestination.SelectedItem as ServerProfile)?.Id != transferDestinationProfileId)
            ResetTransferDestination();
        UpdateTransferState();
    }

    private async void TransferSource_Changed(object sender, SelectionChangedEventArgs args)
    {
        if (loading || busy || transferUpdatingProfiles || TransferSource.SelectedItem is not ServerProfile selected ||
            selected.Id == settings.SelectedServerProfileId) return;
        await ExecuteAsync(token => SelectServerProfileAsync(selected, token));
    }

    private void ResetTransferDestination()
    {
        transferWorker?.Dispose();
        transferWorker = null;
        transferConnection = null;
        transferDestinationProfileId = null;
        transferResetConnection = true;
        transferDestinationItems.Clear();
        if (!loading)
        {
            FilterTransferInventory();
            UpdateTransferState();
        }
    }

    private static List<TransferItem> ReadTransferInventory(JsonObject result)
    {
        if (result["taskSequences"] is not JsonArray || result["contentItems"] is not JsonArray ||
            result["stepDefinitions"] is not JsonArray)
            throw new InvalidDataException("The server returned an incomplete transfer inventory.");
        var inventory = result.Deserialize<TransferInventory>(CompanionJson.Options)
            ?? throw new InvalidDataException("The server returned an invalid transfer inventory.");
        var rows = new List<TransferItem>();
        foreach (var (type, items) in new[]
        {
            ("TaskSequence", inventory.TaskSequences), ("ContentItem", inventory.ContentItems), ("StepDefinition", inventory.StepDefinitions)
        })
        {
            if (items is null || items.Any(item => item is null || !Guid.TryParse(item.Id, out _) || string.IsNullOrWhiteSpace(item.Name)) ||
                items.Select(item => item.Id).Distinct(StringComparer.OrdinalIgnoreCase).Count() != items.Count)
                throw new InvalidDataException($"The server returned invalid or duplicate {type} items.");
            foreach (var item in items) item.Type = type;
            rows.AddRange(items);
        }
        return rows;
    }

    private async Task RefreshTransferSourceAsync(CancellationToken token)
    {
        if (!connected) throw new InvalidOperationException("Connect the current source server first.");
        var server = settings.Server;
        var previouslySelected = transferSourceItems.Where(item => item.Selected).Select(item => $"{item.Type}/{item.Id}")
            .ToHashSet(StringComparer.OrdinalIgnoreCase);
        transferSourceItems.Clear();
        transferSourceInventoryServer = null;
        FilterTransferInventory();
        var result = await RunOperationAsync("TransferInventory", new { settings.Server, settings.ModulePath }, token, GetConnectionPasscode());
        var items = ReadTransferInventory(result);
        foreach (var item in items) item.Selected = previouslySelected.Contains($"{item.Type}/{item.Id}");
        transferSourceItems.AddRange(items);
        transferSourceInventoryServer = server;
        FilterTransferInventory();
        UpdateTransferState();
    }

    private async Task<JsonObject> RunTransferDestinationAsync(string action, object request, CancellationToken token, string passcode = "")
    {
        var session = transferWorker ?? throw new InvalidOperationException("Connect the destination server first.");
        RecordPowerShellAction(action, request);
        ActivityBox.Text = $"Starting destination {action}...";
        ActivityDrawer.IsExpanded = true;
        var outcome = await session.RunAsync(action, request, passcode, transferResetConnection,
            new Progress<string>(text => ActivityBox.Text = text), token);
        transferResetConnection = false;
        transferConnection = outcome.Completion.Connection;
        UpdateTransferState();
        if (!outcome.Completion.Success)
            throw new InvalidOperationException($"{outcome.Completion.ErrorMessage}\n\nOperation files: {outcome.RunDirectory}");
        return outcome.Result ?? throw new InvalidDataException("The destination worker returned no result.");
    }

    private async Task RefreshTransferDestinationAsync(CancellationToken token)
    {
        var target = TransferDestination.SelectedItem as ServerProfile ?? throw new InvalidOperationException("Select a destination server.");
        if (transferConnection is null || target.Id != transferDestinationProfileId || !SameServer(target.Server, transferConnection.Server))
            throw new InvalidOperationException("Connect the selected destination server first.");
        transferDestinationItems.Clear();
        FilterTransferInventory();
        var result = await RunTransferDestinationAsync("TransferInventory", new { server = target.Server, settings.ModulePath }, token);
        transferDestinationItems.AddRange(ReadTransferInventory(result));
        FilterTransferInventory();
        UpdateTransferState();
    }

    private async void TransferSourceConnect_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async token =>
    {
        await ConnectToDeployRAsync(token, notifyConnected: false);
        await RefreshTransferSourceAsync(token);
        Notify("Source connected", $"Connected and loaded transfer items from {settings.Server}.", InfoBarSeverity.Success);
    });

    private async void TransferSourceRefresh_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(RefreshTransferSourceAsync);
    private async void TransferDestinationRefresh_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(RefreshTransferDestinationAsync);

    private async void TransferDestinationConnect_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async token =>
    {
        CaptureSettings();
        var target = TransferDestination.SelectedItem as ServerProfile ?? throw new InvalidOperationException("Select a destination server.");
        if (SameServer(target.Server, settings.Server)) throw new InvalidOperationException("Choose a different destination server.");
        string? passcode;
        if (registryConnection is not null && SameServer(target.Server, registryConnection.Server))
            passcode = registryConnection.Passcode;
        else if (target.SavePasscode && target.ProtectedPasscode.Length > 0)
        {
            try { passcode = store.RestorePasscode(target); }
            catch (Exception exception) when (exception is CryptographicException or FormatException)
            {
                throw new InvalidDataException("The destination profile's saved passcode could not be decrypted. Re-enter it in Settings.", exception);
            }
        }
        else
            passcode = await PromptTransferPasscodeAsync(target);
        if (passcode is null) return;
        ResetTransferDestination();
        transferDestinationProfileId = target.Id;
        transferWorker = new WorkerSession(Path.Combine(AppContext.BaseDirectory, "Worker", "CompanionWorker.ps1"), store.DataRoot);
        try
        {
            await RunTransferDestinationAsync("Connect", new { server = target.Server, settings.ModulePath }, token, passcode);
            if (transferConnection is null || !SameServer(transferConnection.Server, target.Server))
                throw new InvalidDataException("The destination connection did not confirm the selected server.");
            await RefreshTransferDestinationAsync(token);
            Notify("Destination connected", $"Connected independently to {target.Server}.", InfoBarSeverity.Success);
        }
        finally { passcode = null; }
    });

    private async Task<string?> PromptTransferPasscodeAsync(ServerProfile target)
    {
        var password = new PasswordBox { Header = "Passcode (optional)" };
        var content = new StackPanel { Spacing = 12 };
        content.Children.Add(new TextBlock
        {
            Text = $"Connect to {target.Server}. The passcode is used for this connection only. Leave it blank to use the DeployR sign-in flow.",
            TextWrapping = TextWrapping.Wrap
        });
        content.Children.Add(password);
        dialogOpen = true;
        try
        {
            var dialog = new ContentDialog
            {
                XamlRoot = Root.XamlRoot, RequestedTheme = Root.RequestedTheme, Title = "Connect destination",
                Content = content, PrimaryButtonText = "Connect", CloseButtonText = "Cancel",
                DefaultButton = ContentDialogButton.Close
            };
            return await dialog.ShowAsync() == ContentDialogResult.Primary ? password.Password : null;
        }
        finally { password.Password = ""; dialogOpen = false; }
    }

    private static string TransferText(JsonObject item, string property)
    {
        var value = item[property]?.GetValue<string>();
        return !string.IsNullOrWhiteSpace(value) ? value : throw new InvalidDataException($"Transfer response is missing {property}.");
    }

    private async Task<ContentDialogResult> ShowTransferDialogAsync(string title, string text, string primary, string? secondary = null,
        IReadOnlyList<(string Text, bool HideWhenFiltered)>? reviewLines = null, bool localExport = false)
    {
        dialogOpen = true;
        try
        {
            var body = new TextBlock { Text = text, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true };
            AutomationProperties.SetAutomationId(body, "TransferConfirmationText");
            var scroll = new ScrollViewer { MaxHeight = 400, Content = body };
            UIElement content = scroll;
            if (reviewLines is not null)
            {
                var hideBuiltIns = new CheckBox { Content = "Hide built-in references", IsChecked = true };
                AutomationProperties.SetAutomationId(hideBuiltIns, "HideBuiltInReferences");
                void UpdateReview()
                {
                    var hide = hideBuiltIns.IsChecked == true;
                    var hiddenCount = hide ? reviewLines.Count(line => line.HideWhenFiltered) : 0;
                    var visibleLines = reviewLines.Where(line => !hide || !line.HideWhenFiltered).Select(line => line.Text);
                    var hiddenNote = hiddenCount > 0
                        ? localExport ? $"\n\n{hiddenCount} built-in reference(s) hidden." : $"\n\n{hiddenCount} available built-in reference(s) hidden; unavailable references remain visible."
                        : "";
                    body.Text = text + "\n\n" + string.Join("\n", visibleLines) + hiddenNote +
                        (localExport ? "\n\nFailed exports may leave partial files. Continue?" :
                        "\n\nImports are not transactional. A failure or cancellation can leave destination items partially changed. Continue?");
                }
                hideBuiltIns.Checked += (_, _) => UpdateReview();
                hideBuiltIns.Unchecked += (_, _) => UpdateReview();
                UpdateReview();
                var panel = new StackPanel { Spacing = 8 };
                panel.Children.Add(hideBuiltIns);
                panel.Children.Add(scroll);
                content = panel;
            }
            var dialog = new ContentDialog
            {
                XamlRoot = Root.XamlRoot, RequestedTheme = Root.RequestedTheme, Title = title,
                Content = content,
                PrimaryButtonText = primary, SecondaryButtonText = secondary ?? "",
                CloseButtonText = "Cancel", DefaultButton = ContentDialogButton.Close
            };
            return await dialog.ShowAsync();
        }
        finally { dialogOpen = false; }
    }

    private async Task ReviewTransferAsync(CancellationToken token)
    {
        var source = settings.Server;
        var toFolder = TransferToFolder.IsChecked == true;
        var target = TransferDestination.SelectedItem as ServerProfile;
        if (!connected) throw new InvalidOperationException("Connect the source server first.");
        if (!toFolder && (target is null || transferConnection is null || target.Id != transferDestinationProfileId ||
            !SameServer(target.Server, transferConnection.Server) || SameServer(source, target.Server)))
            throw new InvalidOperationException("Connect two different source and destination servers first.");
        var destination = TransferFolderPath.Text.Trim();
        if (toFolder && !Path.IsPathFullyQualified(destination))
            throw new InvalidOperationException("Choose an absolute export folder on this computer.");
        if (transferSourceInventoryServer is null || !SameServer(source, transferSourceInventoryServer))
            throw new InvalidOperationException("Refresh the source inventory first.");
        var selected = transferSourceItems.Where(item => item.Selected).Select(item => new { type = item.Type, id = item.Id }).ToArray();
        if (selected.Length == 0) throw new InvalidOperationException("Select at least one source item.");

        var prepared = await RunOperationAsync("TransferPrepare", new { server = source, settings.ModulePath, items = selected }, token);
        var planPath = TransferText(prepared, "planPath");
        if (!SameServer(TransferText(prepared, "sourceServer"), source) || prepared["items"] is not JsonArray preparedItems)
            throw new InvalidDataException("The prepared transfer does not match the selected source.");
        var plannedKeys = preparedItems.Select(node => TransferText(node as JsonObject ??
            throw new InvalidDataException("The prepared transfer contains an invalid item."), "key")).ToHashSet(StringComparer.OrdinalIgnoreCase);
        if (plannedKeys.Count != preparedItems.Count || selected.Any(item => !plannedKeys.Contains($"{item.type}/{item.id}")))
            throw new InvalidDataException($"The prepared transfer is incomplete. Staging retained at {planPath}.");

        if (toFolder)
        {
            var items = preparedItems.Select(node =>
            {
                var item = node as JsonObject ?? throw new InvalidDataException("The prepared export contains an invalid item.");
                var builtIn = item["builtIn"]?.GetValue<bool>() ?? false;
                if (TransferText(item, "type") == "ContentItem" && TransferText(item, "id").Equals(EnrollmentTokenId, StringComparison.OrdinalIgnoreCase))
                    return ($"Not exported: enrollment token ({EnrollmentTokenId}). Configure it separately on the destination.", false);
                return ($"{(builtIn ? "Required built-in (not exported)" : "Export")}: {TransferText(item, "type")} - {TransferText(item, "name")} ({TransferText(item, "id")})", builtIn);
            }).ToArray();
            var text = $"Source: {source}\nDestination folder: {destination}\n\n" +
                $"{selected.Length} selected; {preparedItems.Count - selected.Length} dependencies. " +
                "Custom content includes all versions as compressed WIMs. Built-in content is not exported and must exist on the import server. " +
                "Script-generated references cannot be detected automatically.";
            if (await ShowTransferDialogAsync("Confirm local export", text, "Export", reviewLines: items, localExport: true) != ContentDialogResult.Primary)
            {
                Notify("Export cancelled", $"Staging retained at {planPath}.", InfoBarSeverity.Informational);
                return;
            }
            var exported = await RunOperationAsync("TransferExport",
                new { server = source, settings.ModulePath, planPath, destination, confirmed = true }, token);
            var folder = TransferText(exported, "folder");
            if (!Directory.Exists(folder)) throw new InvalidDataException("The export folder is not accessible.");
            var tokenNote = plannedKeys.Contains($"ContentItem/{EnrollmentTokenId}") ? " Enrollment tokens are not exported." : "";
            Notify("Export complete", $"Saved to {folder}. Staging retained at {planPath}.{tokenNote}", InfoBarSeverity.Success);
            return;
        }

        if (target is null) throw new InvalidOperationException("Select a destination server.");
        var review = await RunTransferDestinationAsync("TransferPreflight", new { server = target.Server, settings.ModulePath, planPath }, token);
        if (!SameServer(TransferText(review, "sourceServer"), source) ||
            !SameServer(TransferText(review, "destinationServer"), target.Server) ||
            !string.Equals(TransferText(review, "planPath"), planPath, StringComparison.OrdinalIgnoreCase) ||
            review["items"] is not JsonArray reviewedItems)
            throw new InvalidDataException($"The destination returned an invalid review. Staging retained at {planPath}.");
        var decisions = new List<object>();
        var reviewLines = new List<(string Text, bool HideWhenFiltered)>();
        var reviewedKeys = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var node in reviewedItems)
        {
            token.ThrowIfCancellationRequested();
            var item = node as JsonObject ?? throw new InvalidDataException("The destination review contains an invalid item.");
            var key = TransferText(item, "key");
            var type = TransferText(item, "type");
            var id = TransferText(item, "id");
            var name = TransferText(item, "name");
            var action = TransferText(item, "action");
            var conflict = TransferText(item, "conflict");
            var stateToken = TransferText(item, "stateToken");
            var dependency = item["isDependency"]?.GetValue<bool>() ?? throw new InvalidDataException("The destination review is missing dependency status.");
            var readOnly = item["readOnly"]?.GetValue<bool>() ?? throw new InvalidDataException("The destination review is missing read-only status.");
            var builtIn = item["builtIn"]?.GetValue<bool>() ?? throw new InvalidDataException("The destination review is missing built-in status.");
            if (!Guid.TryParse(id, out _) || key != $"{type}/{id}" || !plannedKeys.Contains(key) || !reviewedKeys.Add(key))
                throw new InvalidDataException("The destination review contains an unexpected or duplicate item.");
            if (builtIn)
            {
                var enrollmentToken = type == "ContentItem" && id.Equals(EnrollmentTokenId, StringComparison.OrdinalIgnoreCase);
                if (!dependency || !readOnly || type is not ("ContentItem" or "StepDefinition") ||
                    !((action == "Reuse" && conflict == "BuiltInAvailable" && !enrollmentToken) ||
                      (action == "Skip" && conflict == "BuiltInUnavailable" && !enrollmentToken) ||
                      (action == "Omit" && conflict == "EnrollmentTokenExcluded" && enrollmentToken)))
                    throw new InvalidDataException("The destination returned an invalid built-in dependency.");
                var reason = item["reason"]?.GetValue<string>() ?? "";
                if (action is "Skip" or "Omit" && string.IsNullOrWhiteSpace(reason))
                    throw new InvalidDataException("The destination omitted the reason for an unavailable built-in dependency.");
                decisions.Add(new { key, action, stateToken });
                reviewLines.Add((action == "Omit"
                    ? $"Not transferred: {name} ({id}) - {reason}"
                    : action == "Reuse"
                    ? $"Use destination built-in: {type} - {name} ({id})"
                    : $"Unavailable built-in: {type} - {name} ({id}) - {reason} Dependent items will be blocked.", action == "Reuse"));
                continue;
            }
            if (action == "Review")
            {
                if (conflict == "SameId" && !readOnly)
                {
                    var existingName = item["existingName"]?.GetValue<string>() ?? "";
                    var choice = await ShowTransferDialogAsync("Review destination conflict",
                        $"{type}: {name}\nID: {id}\nDestination name: {existingName}\n\n" +
                        "This ID already exists with different metadata. Overwrite it, skip it, or cancel the transfer. " +
                        "Skipping a required dependency blocks items that depend on it.", "Overwrite", "Skip");
                    if (choice == ContentDialogResult.None) { Notify("Transfer cancelled", $"No destination changes were made. Staging retained at {planPath}.", InfoBarSeverity.Informational); return; }
                    action = choice == ContentDialogResult.Primary ? "Overwrite" : "Skip";
                }
                else if (conflict == "SameNameDifferentId")
                {
                    if (item["nameConflicts"] is not JsonArray names || names.Count == 0)
                        throw new InvalidDataException("The destination review omitted the conflicting items.");
                    var conflicts = string.Join("\n", names.Select(node =>
                    {
                        var existing = node as JsonObject ?? throw new InvalidDataException("Invalid destination name conflict.");
                        return $"{TransferText(existing, "name")} ({TransferText(existing, "id")})";
                    }));
                    // A reason means the other items are in this transfer's selection, not on the destination.
                    var duplicateReason = item["reason"]?.GetValue<string>() ?? "";
                    var choice = string.IsNullOrWhiteSpace(duplicateReason)
                        ? await ShowTransferDialogAsync("Review destination name conflict",
                            $"{type}: {name}\nSource ID: {id}\n\nThe destination has the same name with a different ID:\n{conflicts}\n\n" +
                            "This item cannot safely overwrite or duplicate that item. Skip it or cancel and resolve the conflict on the destination. " +
                            "Skipping a required dependency blocks its dependents.", "Skip")
                        : await ShowTransferDialogAsync("Review duplicate name in this transfer",
                            $"{type}: {name}\nSource ID: {id}\n\n{duplicateReason}\nOther selected items with this name:\n{conflicts}\n\n" +
                            "Skip it, or cancel and rename the duplicates on the source so each name is unique. " +
                            "Skipping a required dependency blocks its dependents.", "Skip");
                    if (choice != ContentDialogResult.Primary) { Notify("Transfer cancelled", $"No destination changes were made. Staging retained at {planPath}.", InfoBarSeverity.Informational); return; }
                    action = "Skip";
                }
                else if (conflict == "ReadOnlyMissing" || (conflict == "SameId" && readOnly))
                {
                    var explanation = conflict == "ReadOnlyMissing"
                        ? "This read-only source item does not exist on the destination and cannot be created."
                        : "The destination item is read-only and differs from the source; it cannot be overwritten.";
                    var choice = await ShowTransferDialogAsync("Review read-only item",
                        $"{type}: {name}\nID: {id}\n\n{explanation} Skip it or cancel and resolve the difference on the destination. " +
                        "Skipping a required dependency blocks its dependents.", "Skip");
                    if (choice != ContentDialogResult.Primary) { Notify("Transfer cancelled", $"No destination changes were made. Staging retained at {planPath}.", InfoBarSeverity.Informational); return; }
                    action = "Skip";
                }
                else throw new InvalidDataException("The destination returned an unknown conflict type.");
            }
            else if (!((action == "Create" && conflict == "None") || (action == "Reuse" && conflict == "SameId")))
                throw new InvalidDataException("The destination returned an invalid transfer action.");
            decisions.Add(new { key, action, stateToken });
            reviewLines.Add(($"{action}: {type} - {name} ({id}){(dependency ? " [dependency]" : "")}", false));
        }
        if (!reviewedKeys.SetEquals(plannedKeys)) throw new InvalidDataException("The destination review omitted one or more prepared items.");
        var summary = $"Source: {source}\nDestination: {target.Server}\nStaging: {planPath}\n\n" +
            $"{selected.Length} selected; {reviewedKeys.Count - selected.Length} dependencies. Built-in content and steps are not transferred. " +
            "All custom content versions are included as compressed exports. " +
            "References created dynamically by scripts cannot be detected automatically; review those separately.";
        if (await ShowTransferDialogAsync("Confirm server transfer", summary, "Transfer", reviewLines: reviewLines) != ContentDialogResult.Primary)
        {
            Notify("Transfer cancelled", $"No destination changes were made. Staging retained at {planPath}.", InfoBarSeverity.Informational);
            return;
        }
        var result = await RunTransferDestinationAsync("TransferApply",
            new { server = target.Server, settings.ModulePath, planPath, confirmed = true, decisions }, token);
        if (result["success"] is null || result["stagingRetained"] is null || result["results"] is not JsonArray results)
            throw new InvalidDataException($"The destination returned an incomplete transfer result. Inspect the destination and staging at {planPath} before retrying.");
        var resultKeys = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var resultStatuses = new List<string>();
        var lines = results.Select(node =>
        {
            var item = node as JsonObject ?? throw new InvalidDataException("The destination returned an invalid transfer result.");
            var key = TransferText(item, "key");
            var status = TransferText(item, "status");
            if (!reviewedKeys.Contains(key) || !resultKeys.Add(key) ||
                status is not ("Applied" or "Reused" or "NotTransferred" or "Skipped" or "Blocked" or "Failed") ||
                (status == "NotTransferred" && !key.Equals($"ContentItem/{EnrollmentTokenId}", StringComparison.OrdinalIgnoreCase)) ||
                (status is "Applied" or "Reused" && key.Equals($"ContentItem/{EnrollmentTokenId}", StringComparison.OrdinalIgnoreCase)))
                throw new InvalidDataException($"The destination returned an invalid result. Inspect the destination and staging at {planPath}.");
            resultStatuses.Add(status);
            var error = item["error"]?.GetValue<string>();
            var note = item["note"]?.GetValue<string>();
            return $"{status}: {key}{(string.IsNullOrWhiteSpace(error) ? "" : $" - {error}")}{(string.IsNullOrWhiteSpace(note) ? "" : $" - {note}")}";
        }).ToArray();
        var succeeded = result["success"]!.GetValue<bool>();
        var retained = result["stagingRetained"]!.GetValue<bool>();
        if (!resultKeys.SetEquals(reviewedKeys) || succeeded != resultStatuses.All(status => status is "Applied" or "Reused" or "NotTransferred"))
            throw new InvalidDataException($"The destination returned an inconsistent result. Inspect the destination and staging at {planPath}.");
        var detail = string.Join("\n", lines);
        if (retained) detail += $"\nStaging retained at {planPath}.";
        var cleanupWarning = result["cleanupWarning"]?.GetValue<string>();
        if (!string.IsNullOrWhiteSpace(cleanupWarning)) detail += $"\n{cleanupWarning}";
        ActivityBox.Text += $"\nTransfer results:\n{detail}";
        Notify(succeeded ? "Transfer complete" : "Transfer incomplete",
            succeeded ? (retained ? $"Items transferred. {cleanupWarning}" : "Items transferred successfully. Refresh the destination list to see changes.") +
                (resultStatuses.Contains("NotTransferred") ? " Enrollment tokens are not transferred." : "") :
            $"Some items were skipped, blocked, or failed. The destination may be partially changed. Review Activity and staging at {planPath}.",
            succeeded && !retained ? InfoBarSeverity.Success : InfoBarSeverity.Warning);
    }

    private async void TransferReview_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async token =>
    {
        await ReviewTransferAsync(token);
    });
}
