using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.Windows.Storage.Pickers;

namespace DeployRCompanion;

public sealed partial class MainWindow
{
    private StepDefinitionDraft stepDraft = new();
    private string suggestedStepType = "";
    private string savedStep = "";
    private bool StepBuilderDirty => StepSnapshot() != savedStep;
    private bool loadingStep;

    // Comparing content avoids false changes from the TextChanged events that TextBox raises while it loads.
    private string StepSnapshot() => System.Text.Json.JsonSerializer.Serialize(new
    {
        stepDraft.Id, Name = StepBuilderName.Text, Description = StepBuilderDescription.Text, Type = StepBuilderType.Text,
        Note = StepBuilderVersionNote.Text, Tags = StepBuilderTags.Text, State = StepBuilderState.SelectedIndex,
        Script = StepBuilderScript.Text, stepDraft.Options
    });

    private void UpdateStepBuilderActions()
    {
        if (loading) return;
        StepBuilderPane.IsEnabled = !busy;
        StepBuilderImport.IsEnabled = connected && !busy;
        var index = StepBuilderOptions.SelectedIndex;
        StepBuilderEditOption.IsEnabled = StepBuilderRemoveOption.IsEnabled = index >= 0;
        StepBuilderMoveUp.IsEnabled = index > 0;
        StepBuilderMoveDown.IsEnabled = index >= 0 && index < stepDraft.Options.Count - 1;
        StepBuilderStatus.Text = $"Step ID: {stepDraft.Id}{(StepBuilderDirty ? " | Unsaved changes" : "")}" +
            (connected ? "" : "\nConnect to DeployR to import this step. You can save its files without a connection.");
    }

    private void CaptureStepDraft()
    {
        stepDraft.Name = StepBuilderName.Text.Trim();
        stepDraft.Description = StepBuilderDescription.Text.Trim();
        stepDraft.TypeName = StepBuilderType.Text.Trim();
        stepDraft.VersionDescription = StepBuilderVersionNote.Text.Trim();
        stepDraft.Tags = StepBuilderTags.Text.Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
            .Distinct(StringComparer.OrdinalIgnoreCase).ToList();
        stepDraft.Status = (string)((ComboBoxItem)StepBuilderState.SelectedItem).Tag;
        stepDraft.Script = StepBuilderScript.Text;
    }

    private void ShowStepDraft(StepDefinitionDraft draft)
    {
        loadingStep = true;
        try
        {
            stepDraft = draft;
            StepBuilderName.Text = draft.Name;
            StepBuilderDescription.Text = draft.Description;
            StepBuilderType.Text = draft.TypeName;
            StepBuilderVersionNote.Text = draft.VersionDescription;
            StepBuilderTags.Text = string.Join(", ", draft.Tags);
            StepBuilderState.SelectedIndex = draft.Status == "Active" ? 1 : 0;
            StepBuilderScript.Text = draft.Script;
            suggestedStepType = StepDefinitionDraft.SuggestTypeName(draft.Name);
            ShowStepOptions(-1);
        }
        finally { loadingStep = false; }
        savedStep = StepSnapshot();
        UpdateStepBuilderActions();
    }

    private void ShowStepOptions(int selected)
    {
        StepBuilderOptions.ItemsSource = stepDraft.Options.ToList();
        StepBuilderOptions.SelectedIndex = selected;
        StepBuilderNoOptions.Visibility = stepDraft.Options.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        UpdateStepBuilderActions();
    }

    private void StepBuilder_Changed(object sender, object args)
    {
        if (loading || loadingStep) return;
        if (ReferenceEquals(sender, StepBuilderName) && StepBuilderType.Text == suggestedStepType)
            StepBuilderType.Text = suggestedStepType = StepDefinitionDraft.SuggestTypeName(StepBuilderName.Text);
        UpdateStepBuilderActions();
    }

    private void StepBuilderOptions_SelectionChanged(object sender, SelectionChangedEventArgs args) => UpdateStepBuilderActions();

    private async Task<bool> ConfirmDiscardStepAsync() => !StepBuilderDirty ||
        await AskAsync("Discard unsaved changes?", "The current step has changes that are not saved to a file.", "Discard") == ContentDialogResult.Primary;

    private async void StepBuilderNew_Click(object sender, RoutedEventArgs args)
    {
        if (await ConfirmDiscardStepAsync()) ShowStepDraft(new StepDefinitionDraft());
    }

    private async void StepBuilderOpen_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async _ =>
    {
        if (!await ConfirmDiscardStepAsync()) return;
        var picker = new FileOpenPicker(AppWindow.Id);
        picker.FileTypeFilter.Add(".json");
        if (await picker.PickSingleFileAsync() is { } file) ShowStepDraft(StepDefinitionDraft.Load(file.Path));
    }, disconnectOnCancel: false);

    private async void StepBuilderAddOption_Click(object sender, RoutedEventArgs args)
    {
        if (await EditStepOptionAsync(null) is not { } option) return;
        stepDraft.Options.Add(option);
        await StepOptionsChangedAsync(stepDraft.Options.Count - 1);
    }

    private async void StepBuilderEditOption_Click(object sender, RoutedEventArgs args)
    {
        var index = StepBuilderOptions.SelectedIndex;
        if (index < 0 || await EditStepOptionAsync(stepDraft.Options[index]) is not { } option) return;
        stepDraft.Options[index] = option;
        await StepOptionsChangedAsync(index);
    }

    private async void StepBuilderRemoveOption_Click(object sender, RoutedEventArgs args)
    {
        var index = StepBuilderOptions.SelectedIndex;
        if (index < 0) return;
        stepDraft.Options.RemoveAt(index);
        await StepOptionsChangedAsync(-1);
    }

    private async void StepBuilderMove_Click(object sender, RoutedEventArgs args)
    {
        var from = StepBuilderOptions.SelectedIndex;
        var to = from + (ReferenceEquals(sender, StepBuilderMoveUp) ? -1 : 1);
        if (from < 0 || to < 0 || to >= stepDraft.Options.Count) return;
        (stepDraft.Options[from], stepDraft.Options[to]) = (stepDraft.Options[to], stepDraft.Options[from]);
        await StepOptionsChangedAsync(to);
    }

    /// <summary>Keeps the generated option block in step with the list; a script without that block is left alone.</summary>
    private async Task StepOptionsChangedAsync(int selected)
    {
        CaptureStepDraft();
        ShowStepOptions(selected);
        if (stepDraft.Script.Length > 0)
        {
            if (stepDraft.UpdateScript(stepDraft.Script) is { } script) StepBuilderScript.Text = script;
            else await AskAsync("Update the script yourself",
                "This script has no option block generated by Companion, so it was not changed. Read the changed options in your own code, or choose Generate script to start again.",
                "OK", "Close");
        }
        UpdateStepBuilderActions();
    }

    private async void StepBuilderGenerate_Click(object sender, RoutedEventArgs args)
    {
        CaptureStepDraft();
        if (stepDraft.Name.Length == 0)
        {
            Notify("Enter a step name", "The generated script uses the step's name, description, and options.", InfoBarSeverity.Warning);
            return;
        }
        if (stepDraft.Script.Trim().Length > 0 && await AskAsync("Replace the script?",
                "This replaces the whole script, including code you added. Option changes already update the generated block without this.",
                "Replace script") != ContentDialogResult.Primary) return;
        StepBuilderScript.Text = stepDraft.NewScript();
        UpdateStepBuilderActions();
    }

    private async Task<StepSaveResult> SaveStepDraftAsync(CancellationToken token)
    {
        CaptureStepDraft();
        if (stepDraft.Validate() is { } problem) throw new InvalidDataException(problem);
        var saved = stepDraft.Save(await ResolveStorageAsync("StepBuilder", token));
        savedStep = StepSnapshot();
        return saved;
    }

    private async void StepBuilderSave_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async token =>
    {
        var saved = await SaveStepDraftAsync(token);
        Notify("Step files saved", $"{saved.Folder}\nUse Open to continue editing its StepDefinition.json later.", InfoBarSeverity.Success);
    }, disconnectOnCancel: false);

    private async void StepBuilderImport_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async token =>
    {
        if (!connected) throw new InvalidOperationException("Connect to DeployR before importing the step.");
        var saved = await SaveStepDraftAsync(token);
        var review = await RunOperationAsync("StepBuilderCheck", new { settings.Server, settings.ModulePath, sourceFile = saved.ImportFile }, token);
        string Read(string name) => review[name]?.GetValue<string>() ?? throw new InvalidDataException("The step review is incomplete.");
        var (hash, serverHash, action, existingName) = (Read("hash"), Read("serverHash"), Read("action"), Read("existingName"));
        var matches = (review["nameMatches"]?.AsArray() ?? []).Select(match =>
            (Id: match!["id"]!.GetValue<string>(), Name: match["name"]!.GetValue<string>())).ToArray();
        var update = action == "Update";
        var message = $"Server: {settings.Server}\nStep: {stepDraft.Name}\nID: {stepDraft.Id}\nStatus: {stepDraft.Status.Replace('_', ' ')}\n" +
            $"Options: {stepDraft.Options.Count}\nScript: {saved.ScriptFile}\n\n" +
            (update ? $"This replaces the existing step definition '{existingName}', including changes made to it in DeployR. " +
                      "Task sequences keep their own copy of the old script until you update the step in them."
                : "This creates a new step definition on the server.") +
            (matches.Length == 0 ? "" : $"\n\nOther step definitions already use this name:\n{string.Join("\n", matches.Select(match => $"- {match.Name} ({match.Id})"))}");
        if (await AskAsync(update ? "Update step definition?" : "Import step definition?", message, update ? "Update" : "Import") != ContentDialogResult.Primary) return;
        await RunOperationAsync("StepBuilderPublish", new
        {
            settings.Server, settings.ModulePath, sourceFile = saved.ImportFile, hash, serverHash, expectedAction = action, existingName,
            nameMatchIds = matches.Select(match => match.Id).ToArray(), confirmed = true
        }, token);
        Notify(update ? "Step definition updated" : "Step definition imported",
            $"{stepDraft.Name} is on {settings.Server}. Test it in a task sequence before setting it to Active.\nFiles: {saved.Folder}", InfoBarSeverity.Success);
    });

    private async Task<StepOption?> EditStepOptionAsync(StepOption? option)
    {
        var name = new TextBox { Header = "Variable name", MaxLength = 64, Text = option?.Name ?? "", PlaceholderText = "For example PauseDays" };
        var displayName = new TextBox { Header = "Display name", MaxLength = 100, Text = option?.DisplayName ?? "" };
        var description = new TextBox { Header = "Description", MaxLength = 500, TextWrapping = TextWrapping.Wrap, Text = option?.Description ?? "" };
        var type = new ComboBox
        {
            Header = "Type", ItemsSource = StepOptionType.All, HorizontalAlignment = HorizontalAlignment.Stretch,
            SelectedIndex = Math.Max(0, Array.FindIndex(StepOptionType.All, item => item.Id == option?.Type))
        };
        var required = new CheckBox { Content = "Required", IsChecked = option?.Required ?? false };
        var choices = new TextBox
        {
            Header = "Choices, one per line: value or value=display name", AcceptsReturn = true, MinHeight = 90,
            Text = string.Join("\r", option?.Choices.Select(choice => choice.Value == choice.DisplayName ? choice.Value : $"{choice.Value}={choice.DisplayName}") ?? [])
        };
        var defaultText = new TextBox { Header = "Default value", AcceptsReturn = false, Text = option?.DefaultValue ?? "" };
        var defaultFlag = new CheckBox { Content = "Yes by default", IsChecked = option?.DefaultValue == "true" };
        var problem = new TextBlock { TextWrapping = TextWrapping.Wrap };
        foreach (var (control, id) in new (FrameworkElement, string)[]
        {
            (name, "Name"), (displayName, "DisplayName"), (description, "Description"), (type, "Type"), (required, "Required"),
            (choices, "Choices"), (defaultText, "Default"), (defaultFlag, "DefaultFlag"), (problem, "Problem")
        }) AutomationProperties.SetAutomationId(control, $"StepOption{id}");

        var fields = new StackPanel { Spacing = 12, Width = 460 };
        foreach (var control in new FrameworkElement[] { name, displayName, description, type, required, choices, defaultText, defaultFlag, problem })
            fields.Children.Add(control);
        var dialog = new ContentDialog
        {
            XamlRoot = Root.XamlRoot, RequestedTheme = Root.RequestedTheme, Title = option is null ? "Add option" : "Edit option",
            Content = new ScrollViewer { MaxHeight = 460, Content = fields, Padding = new Thickness(0, 0, 16, 0) },
            PrimaryButtonText = option is null ? "Add" : "Save", CloseButtonText = "Cancel", DefaultButton = ContentDialogButton.Primary
        };
        StepOption Read()
        {
            var id = ((StepOptionType)type.SelectedItem).Id;
            return new StepOption(name.Text.Trim(), displayName.Text.Trim(), description.Text.Trim(), id, required.IsChecked == true,
                id switch { "Boolean" => defaultFlag.IsChecked == true ? "true" : "false", "Content" => "", _ => defaultText.Text.Trim() },
                id == "DropDownList" ? StepChoice.Parse(choices.Text) : [], option?.ContentPurpose ?? "Other");
        }
        void Refresh()
        {
            var draft = Read();
            choices.Visibility = draft.Type == "DropDownList" ? Visibility.Visible : Visibility.Collapsed;
            defaultFlag.Visibility = draft.Type == "Boolean" ? Visibility.Visible : Visibility.Collapsed;
            defaultText.Visibility = draft.Type is "Boolean" or "Content" ? Visibility.Collapsed : Visibility.Visible;
            var error = StepDefinitionDraft.ValidateOption(draft) ??
                (stepDraft.Options.Any(other => !ReferenceEquals(other, option) && other.Name.Equals(draft.Name, StringComparison.OrdinalIgnoreCase))
                    ? $"The variable name '{draft.Name}' is used by another option." : null);
            problem.Text = error ?? "";
            dialog.IsPrimaryButtonEnabled = error is null;
        }
        foreach (var box in new[] { name, displayName, description, choices, defaultText }) box.TextChanged += (_, _) => Refresh();
        type.SelectionChanged += (_, _) => Refresh();
        foreach (var box in new[] { required, defaultFlag }) box.Click += (_, _) => Refresh();
        Refresh();
        dialogOpen = true;
        try { return await dialog.ShowAsync() == ContentDialogResult.Primary ? Read() : null; }
        finally { dialogOpen = false; }
    }
}
