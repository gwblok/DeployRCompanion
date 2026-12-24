using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace DeployRCompanion;

public sealed partial class MainWindow
{
    private string BootstrapBackupFolder => Path.Combine(store.DataRoot, "BootstrapBackups");

    private void UpdateBootstrapActions()
    {
        if (loading) return;
        ServerBootstrapBar.Visibility = serverSection == "boot" ? Visibility.Visible : Visibility.Collapsed;
        var local = UsingLocalServer;
        BootstrapEdit.IsEnabled = connected && !busy && local && serverSection == "boot";
        BootstrapStatus.Text = local
            ? "Bootstrap.json is added to each boot image when it is generated. Regenerate the images after changing it."
            : "To edit Bootstrap.json, run Companion on the DeployR server itself.";
    }

    private async void BootstrapEdit_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async token =>
    {
        if (!connected || !UsingLocalServer || serverSection != "boot")
            throw new InvalidOperationException("Connect to the local DeployR server and open x64 boot images first.");
        var file = BootstrapFile.Read(BootstrapFile.DefaultPath);
        var tasks = await ReadBootstrapTaskSequencesAsync(token);
        if (await ShowBootstrapEditorAsync(file, tasks) is not { } variables) return;
        if (variables.SequenceEqual(file.Variables))
        {
            Notify("No changes to save", "Bootstrap.json already has these values.", InfoBarSeverity.Informational);
            return;
        }
        var backup = file.Save(variables, BootstrapBackupFolder);
        ActivityBox.Text += $"\nBootstrap.json saved. Previous version: {backup}";

        await RefreshServerInventoryAsync(token);
        var images = serverItems.ToArray();
        if (images.Length > 0 && await AskAsync("Regenerate boot images?",
                $"Bootstrap.json is saved. Existing boot images still contain the old settings.\n\nServer: {settings.Server}\nBoot images:\n" +
                string.Join("\n", images.Select(image => $"- {image.Name}")) +
                "\n\nQueue a full regeneration of all of them now? Generation continues on the server.",
                "Regenerate all", "Later") == ContentDialogResult.Primary)
        {
            foreach (var image in images) await RequestBootRegenerationAsync(image, token);
            Notify("Bootstrap.json saved", $"Regeneration requested for {images.Length} boot image(s). Refresh server to monitor their status.\nPrevious version: {backup}",
                InfoBarSeverity.Success);
            return;
        }
        Notify("Bootstrap.json saved", $"Regenerate the boot images to use the new settings.\nPrevious version: {backup}", InfoBarSeverity.Warning);
    });

    private async Task<List<ServerInventoryItem>> ReadBootstrapTaskSequencesAsync(CancellationToken token)
    {
        var result = await RunOperationAsync("Inventory", new { settings.Server, settings.ModulePath, section = "tasks" }, token);
        return result.Deserialize<ServerInventory>(CompanionJson.Options)?.Items
            ?? throw new InvalidDataException("The server did not return its task sequences.");
    }

    private async Task<IReadOnlyList<BootstrapVariable>?> ShowBootstrapEditorAsync(BootstrapFile file, List<ServerInventoryItem> tasks)
    {
        var rows = new List<(string Name, FrameworkElement Element, Func<string> Read)>();
        var list = new StackPanel { Spacing = 14 };
        var problem = new TextBlock { TextWrapping = TextWrapping.Wrap };
        AutomationProperties.SetAutomationId(problem, "BootstrapProblem");
        var secretWarning = new InfoBar
        {
            Severity = InfoBarSeverity.Warning, IsClosable = false, Title = "Passwords here are not protected",
            Message = "Anyone who can reach the server can download a boot image and read this file. Remove passwords and tokens unless you accept that risk."
        };
        var dialog = new ContentDialog
        {
            XamlRoot = Root.XamlRoot, RequestedTheme = Root.RequestedTheme, Title = "Edit Bootstrap.json",
            PrimaryButtonText = "Save", CloseButtonText = "Cancel", DefaultButton = ContentDialogButton.Close
        };
        dialog.Resources["ContentDialogMaxWidth"] = 760.0;

        IReadOnlyList<BootstrapVariable> Current() => rows.Select(row => new BootstrapVariable(row.Name, row.Read())).ToArray();
        void Refresh()
        {
            var current = Current();
            var text = BootstrapFile.Validate(current);
            problem.Text = text ?? "";
            problem.Visibility = text is null ? Visibility.Collapsed : Visibility.Visible;
            dialog.IsPrimaryButtonEnabled = text is null;
            secretWarning.IsOpen = current.Any(item => item.Value.Length > 0 && BootstrapVariableCatalog.IsSecret(item.Name));
        }
        void AddRow(string name, string value)
        {
            var info = BootstrapVariableCatalog.Find(name);
            var (editor, read) = CreateBootstrapEditor(name, value, info, tasks, Refresh);
            AutomationProperties.SetName(editor, name);
            AutomationProperties.SetAutomationId(editor, $"Bootstrap_{name}");
            var remove = new Button { Content = new FontIcon { Glyph = "\uE74D", FontSize = 14 }, VerticalAlignment = VerticalAlignment.Bottom };
            AutomationProperties.SetName(remove, $"Remove {name}");
            ToolTipService.SetToolTip(remove, $"Remove {name}");
            var row = new Grid { ColumnSpacing = 8, RowSpacing = 4 };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            row.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            var label = new TextBlock { TextWrapping = TextWrapping.Wrap };
            label.Inlines.Add(new Microsoft.UI.Xaml.Documents.Run { Text = name, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold });
            label.Inlines.Add(new Microsoft.UI.Xaml.Documents.Run
            {
                Text = info is null ? "  Custom variable" : info.SetByDeployR ? $"  {info.Description}; DeployR may replace this value" : $"  {info.Description}"
            });
            Grid.SetColumnSpan(label, 2);
            Grid.SetRow(editor, 1);
            Grid.SetRow(remove, 1);
            Grid.SetColumn(remove, 1);
            row.Children.Add(label);
            row.Children.Add(editor);
            row.Children.Add(remove);
            rows.Add((name, row, read));
            remove.Click += (_, _) =>
            {
                rows.RemoveAll(item => ReferenceEquals(item.Element, row));
                list.Children.Remove(row);
                Refresh();
            };
            list.Children.Add(row);
        }

        var includeAutomatic = new CheckBox { Content = "Also list variables that DeployR sets itself" };
        var search = new AutoSuggestBox { Header = "Add a variable", PlaceholderText = "Search the documented variables, or type your own name" };
        AutomationProperties.SetAutomationId(search, "BootstrapAddName");
        var add = new Button { Content = "Add", VerticalAlignment = VerticalAlignment.Bottom };
        AutomationProperties.SetAutomationId(add, "BootstrapAdd");
        void Suggest() => search.ItemsSource =
            BootstrapVariableCatalog.Search(search.Text, rows.Select(row => row.Name), includeAutomatic.IsChecked == true).ToList();
        void Add()
        {
            var name = search.Text.Trim();
            if (name.Length == 0) return;
            var info = BootstrapVariableCatalog.Find(name);
            name = info?.Name ?? name;
            // Check the name alone; the value is entered in the new row.
            var error = rows.Any(row => row.Name.Equals(name, StringComparison.OrdinalIgnoreCase)) ? $"'{name}' is already in the list."
                : name.Equals("DISKnSECTORSIZE", StringComparison.OrdinalIgnoreCase) ? "Replace n with a disk number, for example DISK0SECTORSIZE."
                : BootstrapFile.ValidateName(name);
            if (error is not null)
            {
                problem.Text = error;
                problem.Visibility = Visibility.Visible;
                return;
            }
            AddRow(name, info?.Kind switch
            {
                BootstrapValueKind.Boolean => "true",
                BootstrapValueKind.Choice => info.Choices![0],
                _ => ""
            });
            search.Text = "";
            Refresh();
        }
        search.GotFocus += (_, _) => { Suggest(); search.IsSuggestionListOpen = true; };
        search.TextChanged += (_, change) => { if (change.Reason == AutoSuggestionBoxTextChangeReason.UserInput) Suggest(); };
        search.SuggestionChosen += (_, chosen) => search.Text = ((BootstrapVariableInfo)chosen.SelectedItem).Name;
        search.TextMemberPath = nameof(BootstrapVariableInfo.Name);
        search.QuerySubmitted += (_, _) => Add();
        includeAutomatic.Click += (_, _) => Suggest();
        add.Click += (_, _) => Add();

        var addRow = new Grid { ColumnSpacing = 8 };
        addRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        addRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(add, 1);
        addRow.Children.Add(search);
        addRow.Children.Add(add);

        foreach (var (name, value) in file.Variables) AddRow(name, value);
        var content = new StackPanel { Spacing = 14, Padding = new Thickness(0, 0, 16, 0) };
        content.Children.Add(new TextBlock
        {
            Text = $"{file.Path}\nCompanion backs up the current file before saving. If \"Automatically update Bootstrap.json file\" is on in the DeployR server settings, " +
                   "DeployR can update the server address in this file itself.",
            TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true
        });
        content.Children.Add(secretWarning);
        content.Children.Add(list);
        content.Children.Add(addRow);
        content.Children.Add(includeAutomatic);
        content.Children.Add(new HyperlinkButton { Content = "Variable reference in the DeployR documentation", NavigateUri = new Uri(BootstrapVariableCatalog.ReferenceUrl) });
        var layout = new StackPanel { Spacing = 10, Width = 660 };
        layout.Children.Add(new ScrollViewer { MaxHeight = 440, Content = content });
        layout.Children.Add(problem);
        dialog.Content = layout;
        Refresh();

        dialogOpen = true;
        try { return await dialog.ShowAsync() == ContentDialogResult.Primary ? Current() : null; }
        finally { dialogOpen = false; }
    }

    private static (Control Editor, Func<string> Read) CreateBootstrapEditor(string name, string value, BootstrapVariableInfo? info,
        List<ServerInventoryItem> tasks, Action changed)
    {
        if (BootstrapVariableCatalog.IsSecret(name))
        {
            var password = new PasswordBox { Password = value };
            password.PasswordChanged += (_, _) => changed();
            return (password, () => password.Password);
        }
        // Each entry pairs the label with the exact text to save; an unlisted current value is kept as its own entry.
        List<(string Label, string Value)> choices = info?.Kind switch
        {
            BootstrapValueKind.Boolean => [("true", "true"), ("false", "false")],
            BootstrapValueKind.Choice => info.Choices!.Select(choice => (choice, choice)).ToList(),
            BootstrapValueKind.TaskSequence => tasks.SelectMany(task => task.Versions.Select(version =>
                ($"{task.Name} - v{version.VersionNo} ({version.Status.Replace('_', ' ')})", $"{task.Id}:{version.VersionNo}"))).ToList(),
            _ => []
        };
        if (choices.Count > 0)
        {
            var selected = choices.FindIndex(choice => choice.Value.Equals(value, StringComparison.OrdinalIgnoreCase));
            if (selected >= 0) choices[selected] = (choices[selected].Label, value);
            else if (value.Length > 0)
            {
                choices.Insert(0, (info!.Kind == BootstrapValueKind.TaskSequence ? $"{value} (not found on this server)" : value, value));
                selected = 0;
            }
            var combo = new ComboBox
            {
                ItemsSource = choices.Select(choice => choice.Label).ToList(), SelectedIndex = selected,
                PlaceholderText = "Choose a value", HorizontalAlignment = HorizontalAlignment.Stretch
            };
            combo.SelectionChanged += (_, _) => changed();
            return (combo, () => combo.SelectedIndex < 0 ? "" : choices[combo.SelectedIndex].Value);
        }
        var box = new TextBox { Text = value };
        var shown = box.Text;
        box.TextChanged += (_, _) => changed();
        return (box, () => BootstrapFile.EditedValue(value, shown, box.Text, info is not null));
    }
}
