using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Microsoft.Windows.Storage.Pickers;
using Windows.ApplicationModel.DataTransfer;

namespace DeployRCompanion;

// A pop-out terminal-style view of the real PowerShell commands the companion worker runs.
public sealed partial class PowerShellConsoleWindow : Window
{
    private static readonly Windows.UI.Color PromptColor = Windows.UI.Color.FromArgb(255, 78, 201, 176);
    private static readonly Windows.UI.Color CommandColor = Windows.UI.Color.FromArgb(255, 235, 235, 235);
    private static readonly Windows.UI.Color CommentColor = Windows.UI.Color.FromArgb(255, 106, 153, 85);
    private static readonly Windows.UI.Color HeaderColor = Windows.UI.Color.FromArgb(255, 86, 156, 214);
    private static readonly Windows.UI.Color GoodColor = Windows.UI.Color.FromArgb(255, 78, 201, 100);
    private static readonly Windows.UI.Color BadColor = Windows.UI.Color.FromArgb(255, 244, 99, 99);
    private static readonly Windows.UI.Color WarnColor = Windows.UI.Color.FromArgb(255, 229, 192, 123);

    private bool refreshQueued;
    private bool ready;
    private bool userChoseTab;
    private bool programmaticTab;
    // Hub positions of the entries already shown, so each batch only appends what is new.
    private long shownFirst = -1;
    private long shownNext;
    private string shownOperation = "";
    private bool showingPlaceholder;

    public PowerShellConsoleWindow(ElementTheme theme, string examples, string examplesStatus)
    {
        InitializeComponent();
        AppWindow.SetIcon(Path.Combine(AppContext.BaseDirectory, "Assets", "DeployRCompanion.ico"));
        ExtendsContentIntoTitleBar = true;
        SetTitleBar(ConsoleTitleBar);
        SystemBackdrop = new MicaBackdrop();
        AppWindow.Resize(new Windows.Graphics.SizeInt32(980, 640));
        Root.ActualThemeChanged += (_, _) => UpdateTitleBarTheme();
        ApplyTheme(theme);
        SetExamples(examples, examplesStatus);
        // The scroll extent still describes the previous batch until WinUI measures the new text.
        ConsoleText.SizeChanged += (_, _) => FollowLatest();
        ConsoleScroll.SizeChanged += (_, _) => FollowLatest();
        FollowBox.Checked += (_, _) => FollowLatest();
        // The constructor picks the first tab; XAML marks none so loading cannot override this choice.
        ShowTab(live: CommandTraceHub.Count > 0);
        ready = true;
        CommandTraceHub.Changed += QueueRefresh;
        Closed += (_, _) => CommandTraceHub.Changed -= QueueRefresh;
        Render();
    }

    // Follows the theme chosen in Companion settings, including the caption buttons on the custom title bar.
    public void ApplyTheme(ElementTheme theme)
    {
        Root.RequestedTheme = theme;
        UpdateTitleBarTheme();
    }

    private void UpdateTitleBarTheme()
    {
        var dark = Root.ActualTheme == ElementTheme.Dark;
        var logoUri = new Uri(dark ? "ms-appx:///Assets/DeployRCompanion.Dark.png" : "ms-appx:///Assets/DeployRCompanion.png");
        if (TitleBarLogo.Source is not BitmapImage bitmap || bitmap.UriSource != logoUri)
            TitleBarLogo.Source = new BitmapImage(logoUri);
        if (!AppWindowTitleBar.IsCustomizationSupported()) return;
        var bar = AppWindow.TitleBar;
        bar.ButtonBackgroundColor = Colors.Transparent;
        bar.ButtonInactiveBackgroundColor = Colors.Transparent;
        bar.ButtonForegroundColor = dark ? Colors.White : Colors.Black;
        bar.ButtonHoverForegroundColor = bar.ButtonForegroundColor;
        bar.ButtonInactiveForegroundColor = Colors.Gray;
        bar.ButtonHoverBackgroundColor = dark
            ? Windows.UI.Color.FromArgb(32, 255, 255, 255)
            : Windows.UI.Color.FromArgb(16, 0, 0, 0);
    }

    // Messages from this window appear here; the main window's banner is hidden behind it.
    private void Notify(string title, string message, InfoBarSeverity severity)
    {
        ConsoleInfo.Title = title;
        ConsoleInfo.Message = message;
        ConsoleInfo.Severity = severity;
        ConsoleInfo.IsOpen = true;
    }

    public void SetExamples(string text, string status)
    {
        ExamplesText.Text = text;
        ExamplesStatus.Text = status;
    }

    private void ShowTab(bool live)
    {
        programmaticTab = true;
        try
        {
            LivePanel.Visibility = live ? Visibility.Visible : Visibility.Collapsed;
            ExamplesPanel.Visibility = live ? Visibility.Collapsed : Visibility.Visible;
            TabBar.SelectedItem = live ? LiveTab : ExamplesTab;
        }
        finally { programmaticTab = false; }
    }

    private void TabBar_SelectionChanged(SelectorBar sender, SelectorBarSelectionChangedEventArgs args)
    {
        if (!ready || programmaticTab) return;
        var live = ReferenceEquals(sender.SelectedItem, LiveTab);
        // Selection events can arrive after the tab was set in code; only a real change counts as the person's choice.
        if (sender.SelectedItem is null || live == (LivePanel.Visibility == Visibility.Visible)) return;
        LivePanel.Visibility = live ? Visibility.Visible : Visibility.Collapsed;
        ExamplesPanel.Visibility = live ? Visibility.Collapsed : Visibility.Visible;
        // Once the person picks a tab themselves, stop switching to Live automatically.
        userChoseTab = true;
        // Live skips updates while hidden; catch up with everything that arrived meanwhile.
        if (live) Render();
    }

    private void CopyExamples_Click(object sender, RoutedEventArgs args)
    {
        var data = new DataPackage();
        data.SetText(ExamplesText.Text);
        Clipboard.SetContent(data);
        Notify("PowerShell examples copied", "Review the target, prerequisites, and comments before running copied commands.", InfoBarSeverity.Success);
    }

    private void QueueRefresh()
    {
        if (refreshQueued) return;
        refreshQueued = true;
        // Entries are published from the polling loop; always render on the UI thread, at most once per tick.
        if (!DispatcherQueue.TryEnqueue(() =>
            {
                refreshQueued = false;
                // New commands bring the Live tab forward until the person chooses a tab themselves.
                if (!userChoseTab && ExamplesPanel.Visibility == Visibility.Visible && CommandTraceHub.Count > 0) ShowTab(live: true);
                if (LivePanel.Visibility == Visibility.Visible) Render();
            }))
            refreshQueued = false;
    }

    // Appends entries published since the last render. A full rebuild happens only when entries were trimmed or
    // cleared, or when the filter changes.
    private void Render(bool rebuild = false)
    {
        var slice = CommandTraceHub.ReadFrom(shownNext);
        if (rebuild || slice.First != shownFirst)
        {
            slice = CommandTraceHub.ReadFrom(0);
            ConsoleText.Blocks.Clear();
            shownFirst = slice.First;
            shownOperation = "";
            showingPlaceholder = false;
        }
        shownNext = slice.Next;
        var commandsOnly = CommandsOnlyBox.IsChecked == true;
        foreach (var entry in slice.Entries)
        {
            if (commandsOnly && entry.Kind != "Command") continue;
            if (!commandsOnly && entry.Operation != shownOperation && entry.Operation.Length > 0)
            {
                shownOperation = entry.Operation;
                AddLine(Line([($"# ---- {entry.Time:HH:mm:ss}  {entry.Operation} ----", HeaderColor, true)], 10));
            }
            switch (entry.Kind)
            {
                case "Command":
                    if (!commandsOnly && entry.Why.Length > 0)
                        AddLine(Line([($"# {entry.Why}", CommentColor, false)], 4));
                    AddLine(Line([("PS> ", PromptColor, true), (entry.Text, CommandColor, false)], 0));
                    break;
                case "Note":
                    AddLine(Line([($"# {entry.Text}", CommentColor, false)], 0));
                    break;
                default:
                    var color = entry.Text.StartsWith("Completed", StringComparison.Ordinal) ? GoodColor
                        : entry.Text.StartsWith("Cancelled", StringComparison.Ordinal) ? WarnColor : BadColor;
                    AddLine(Line([($"# {entry.Text}", color, false)], 0));
                    break;
            }
        }
        if (ConsoleText.Blocks.Count == 0)
        {
            ConsoleText.Blocks.Add(Line([("# Waiting for an operation. Run something in Companion and its PowerShell appears here.", CommentColor, false)], 0));
            showingPlaceholder = true;
        }
    }

    private void AddLine(Paragraph paragraph)
    {
        if (showingPlaceholder)
        {
            ConsoleText.Blocks.Clear();
            showingPlaceholder = false;
        }
        ConsoleText.Blocks.Add(paragraph);
    }

    private void FollowLatest()
    {
        if (FollowBox.IsChecked == true && ConsoleScroll.ScrollableHeight > 0)
            ConsoleScroll.ChangeView(null, ConsoleScroll.ScrollableHeight, null, true);
    }

    private static Paragraph Line(IEnumerable<(string Text, Windows.UI.Color Color, bool Bold)> parts, double topMargin)
    {
        var paragraph = new Paragraph { Margin = new Thickness(0, topMargin, 0, 0) };
        foreach (var (text, color, bold) in parts)
            paragraph.Inlines.Add(new Run
            {
                Text = text,
                Foreground = new SolidColorBrush(color),
                FontWeight = bold ? FontWeights.SemiBold : FontWeights.Normal
            });
        return paragraph;
    }

    private string BuildScript() => CommandTraceScript.Build(CommandTraceHub.Snapshot(), CommandsOnlyBox.IsChecked == true);

    private void CopyScript_Click(object sender, RoutedEventArgs args)
    {
        if (!CommandTraceHub.Snapshot().Any(entry => entry.Kind == "Command"))
        {
            Notify("No commands yet", "Run an operation in Companion first, then copy the script.", InfoBarSeverity.Informational);
            return;
        }
        var data = new DataPackage();
        data.SetText(BuildScript());
        Clipboard.SetContent(data);
        Notify("Script copied", "Review the commands and the DeployR server before running them.", InfoBarSeverity.Success);
    }

    private async void SaveScript_Click(object sender, RoutedEventArgs args)
    {
        if (!CommandTraceHub.Snapshot().Any(entry => entry.Kind == "Command"))
        {
            Notify("No commands yet", "Run an operation in Companion first, then save the script.", InfoBarSeverity.Informational);
            return;
        }
        try
        {
            var picker = new FileSavePicker(AppWindow.Id) { SuggestedFileName = $"Repeat-CompanionCommands-{DateTime.Now:yyyyMMdd-HHmmss}" };
            picker.FileTypeChoices.Add("PowerShell script", [".ps1"]);
            var file = await picker.PickSaveFileAsync();
            if (file is null) return;
            await File.WriteAllTextAsync(file.Path, BuildScript(), new System.Text.UTF8Encoding(true));
            Notify("Script saved", file.Path, InfoBarSeverity.Success);
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
        {
            Notify("Could not save the script", exception.Message, InfoBarSeverity.Error);
        }
    }

    private void Clear_Click(object sender, RoutedEventArgs args) => CommandTraceHub.Clear();

    private void Filter_Changed(object sender, RoutedEventArgs args) => Render(rebuild: true);
}
