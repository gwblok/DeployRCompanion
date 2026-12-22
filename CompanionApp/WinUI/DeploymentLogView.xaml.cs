using System.Diagnostics;
using System.Globalization;
using Microsoft.UI;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Media;
using Ellipse = Microsoft.UI.Xaml.Shapes.Ellipse;
using Windows.ApplicationModel.DataTransfer;
using Windows.UI;
using static DeployRCompanion.DeploymentLogAnalysis;

namespace DeployRCompanion;

/// <summary>Shows one analyzed deployment in four sections: overview, task sequence steps, downloads, and the files in the log ZIP.</summary>
public sealed partial class DeploymentLogView : UserControl
{
    private const int MaximumRows = 20;
    private const int MaximumAttention = 25;
    // A step's download progress can run to thousands of lines; past this the log file itself is the better tool.
    private const int MaximumLines = 5000;
    private DeploymentLogAnalysis? analysis;
    private readonly Dictionary<DeploymentActivity, Expander> stepExpanders = new(ReferenceEqualityComparer.Instance);

    public DeploymentLogView()
    {
        InitializeComponent();
        ActualThemeChanged += (_, _) => Render();
    }

    public void Show(DeploymentLogAnalysis value)
    {
        analysis = null;
        StepProblemsOnly.IsChecked = false;
        StepShowNotRun.IsChecked = false;
        StepSort.SelectedIndex = 0;
        StepsSection.IsExpanded = DownloadSection.IsExpanded = FilesSection.IsExpanded = false;
        OverviewSection.IsExpanded = true;
        analysis = value;
        Render();
    }

    // The first three categorical colors stay distinguishable with color vision deficiency in both themes.
    private SolidColorBrush Series(int index) => new((ActualTheme == ElementTheme.Dark, index) switch
    {
        (false, 0) => Color.FromArgb(255, 0x25, 0x7D, 0xE0),
        (false, 1) => Color.FromArgb(255, 0xF4, 0x72, 0x30),
        (false, 2) => Color.FromArgb(255, 0x00, 0xB8, 0x94),
        (false, _) => Color.FromArgb(255, 0x8A, 0x8A, 0x8A),
        (true, 0) => Color.FromArgb(255, 0x33, 0x8C, 0xED),
        (true, 1) => Color.FromArgb(255, 0xE7, 0x66, 0x24),
        (true, 2) => Color.FromArgb(255, 0x00, 0xA8, 0x88),
        (true, _) => Color.FromArgb(255, 0x9A, 0x9A, 0x9A)
    });

    private static Brush ThemeBrush(string key) => (Brush)Application.Current.Resources[key];
    private static string Time(DeploymentLogAnalysis run, DateTimeOffset value, string format) =>
        run.ToDisplay(value).ToString(format, CultureInfo.CurrentCulture);

    private void Render()
    {
        if (analysis is not { } run) return;
        var log = run.Log;
        RunTitle.Text = $"{run.ComputerName} - {run.TaskSequenceName}";
        var started = log?.FirstEntry ?? run.Start;
        var ended = log is null ? run.End : log.TaskSequenceEnd ?? log.LastEntry;
        RunDetail.Text = $"Status: {run.Status} | {Time(run, started, "g")} to {Time(run, ended, "t")}, " +
            (run.IsDeviceZone ? $"device time ({run.DisplayZone.StandardName})" : "this PC's time") +
            (log is null ? $" | {DeployRLog.FileName} was not found, so log details are not shown" : "") +
            (run.HasSteps ? "" : " | No completed step results are available");
        RenderOverview(run);
        RenderSteps(run);
        RenderDownloads(run);
        RenderFiles(run);
    }

    private void RenderOverview(DeploymentLogAnalysis run)
    {
        var log = run.Log;
        var hardware = string.Join(" ", new[] { log?.Variable("MAKE"), log?.Variable("MODEL") }.Where(value => !string.IsNullOrWhiteSpace(value)));
        var problems = run.Findings.Count(item => item.Severity != DeploymentFindingSeverity.Info);
        OverviewSummary.Text = string.Join(" | ", new[]
        {
            $"{run.Status} in {Duration(log?.TotalSeconds ?? run.TotalSeconds)}",
            hardware.Length > 0 ? hardware : null,
            problems == 0 ? "Nothing needs attention" : $"{problems} {(problems == 1 ? "finding needs" : "findings need")} attention"
        }.Where(value => value is not null));
        RenderTiles(run);
        RenderBreakdown(run);
        RenderInfo(run);
        RenderAttention(run);
        RenderFindings(run);
    }

    private void RenderTiles(DeploymentLogAnalysis run)
    {
        Tiles.Children.Clear();
        Tiles.ColumnDefinitions.Clear();
        void Add(string label, string value, string detail)
        {
            var content = new StackPanel();
            content.Children.Add(Secondary(label));
            content.Children.Add(new TextBlock { Text = value, FontSize = 26, FontWeight = FontWeights.SemiBold, TextWrapping = TextWrapping.Wrap });
            content.Children.Add(Secondary(detail));
            var card = new Border { Style = (Style)Resources["LogCard"], Child = content };
            Grid.SetColumn(card, Tiles.ColumnDefinitions.Count);
            Tiles.ColumnDefinitions.Add(new ColumnDefinition());
            Tiles.Children.Add(card);
        }
        var log = run.Log;
        if (log is not null)
            Add("Total time", Duration(log.TotalSeconds), "From DeployR starting to the end of the task sequence");
        else
            Add(run.HasSteps ? "Deployment time" : "Download window", Duration(run.TotalSeconds), run.HasSteps ? "First step to last step" : "First download to last download");
        if (log is not null)
            Add("Restarts", log.Restarts.ToString(CultureInfo.CurrentCulture),
                $"{Duration(log.RestartSeconds)} restarting" + (log.UnexpectedRestarts > 0 ? $", {log.UnexpectedRestarts} not requested by DeployR" : ""));
        else
            Add("Time downloading", Duration(run.DownloadSeconds), $"{Percent(run.DownloadSeconds, run.TotalSeconds):0}% of the time shown");
        if (run.HasSteps)
            Add("Failed steps", run.FailedCount.ToString(CultureInfo.CurrentCulture), $"{run.SkippedCount} skipped");
        if (run.HasDownloads)
            Add("From peers or cache", $"{run.SavedPercent:0}%", $"{Size(run.SourceBytes)} of {Size(run.TotalBytes)} came from the server");
        else if (log?.DownloadEfficiency is { } efficiency)
            Add("From peers or cache", $"{efficiency:0}%", $"{Size(log.DownloadTotalBytes ?? 0)} downloaded");
    }

    private void RenderBreakdown(DeploymentLogAnalysis run)
    {
        BreakdownRows.Children.Clear();
        BreakdownCard.Visibility = run.Log is null ? Visibility.Collapsed : Visibility.Visible;
        if (run.Log is not { } log) return;
        var total = Math.Max(1, log.TotalSeconds);
        // The web prompt is normally shown before the task sequence starts, so it is part of the time before it.
        var promptBefore = Math.Min(log.WebPromptSeconds, log.PreparationSeconds);
        var rows = new (string Label, double Seconds, int Color, string Detail)[]
        {
            ("Starting DeployR", log.PreparationSeconds - promptBefore, 3, "From the first line in DeployR.log to the start of the task sequence, without the web prompt"),
            ("Waiting at the web prompt", log.WebPromptSeconds, 1, "Time the custom web page was on screen before someone continued"),
            ("Running steps", Math.Max(0, log.TotalSeconds - log.PreparationSeconds - log.RestartSeconds - (log.WebPromptSeconds - promptBefore)), 0,
                "Time the task sequence was running, without restarts"),
            ("Downloading content", run.DownloadSeconds, 1, "Time steps spent getting their content, part of the time running steps"),
            ("Restarting", log.RestartSeconds, 2, $"{log.Restarts} {(log.Restarts == 1 ? "restart" : "restarts")}, from DeployR stopping to DeployR starting again")
        };
        foreach (var (label, seconds, color, detail) in rows)
            BreakdownRows.Children.Add(ChartRow(label, [(seconds, Series(color)), (total - seconds, null)], Duration(seconds),
                $"{label}\n{Duration(seconds)}, {Percent(seconds, total):0}% of the total\n{detail}"));
        BreakdownRows.Children.Add(AxisRow(Enumerable.Range(0, 5).Select(index => index == 0 ? "0" : Duration(total * index / 4)).ToArray()));
    }

    private void RenderInfo(DeploymentLogAnalysis run)
    {
        InfoCards.Children.Clear();
        InfoCards.ColumnDefinitions.Clear();
        InfoCards.RowDefinitions.Clear();
        InfoCards.Visibility = run.Log is null ? Visibility.Collapsed : Visibility.Visible;
        if (run.Log is not { } log) return;
        string? V(string name) => log.Variable(name) is { } value && !string.IsNullOrWhiteSpace(value) ? value.Trim() : null;
        string? YesNo(string name) => V(name) switch
        {
            { } value when value.Equals("True", StringComparison.OrdinalIgnoreCase) => "Yes",
            { } value when value.Equals("False", StringComparison.OrdinalIgnoreCase) => "No",
            var value => value
        };
        string? Number(string name, double divisor, string unit) =>
            double.TryParse(V(name), NumberStyles.Float, CultureInfo.InvariantCulture, out var value) ? $"{value / divisor:0.##} {unit}" : V(name);
        static string? Join(string separator, params string?[] values)
        {
            var present = values.Where(value => value is not null).ToList();
            return present.Count > 0 ? string.Join(separator, present) : null;
        }
        var type = YesNo("ISVM") == "Yes" ? "Virtual machine" : YesNo("ISLAPTOP") == "Yes" ? "Laptop" : YesNo("ISTABLET") == "Yes" ? "Tablet"
            : YesNo("ISSERVER") == "Yes" ? "Server" : YesNo("ISDESKTOP") == "Yes" ? "Desktop" : null;
        var wifi = YesNo("HASWIFI");
        var adapters = V("WIFIINTERFACECOUNT");
        var cards = new (string Title, (string Label, string? Value)[] Rows)[]
        {
            ("Device", [
                ("Computer name", V("COMPUTERNAME")), ("Make", V("MAKE")), ("Model", V("MODEL")), ("Product", V("PRODUCT")),
                ("Serial number", V("SERIALNUMBER")), ("Asset tag", V("ASSETTAG")), ("UUID", V("UUID")),
                ("Type", Join(", ", type, V("CHASSIS") is { } chassis ? $"chassis {chassis}" : null)),
                ("Memory", Number("MEMORY", 1024, "GB")), ("Processor", Join(", ", V("ARCHITECTURE"), Number("PROCESSORSPEED", 1000, "GHz"))),
                ("Firmware", Join(", ", V("SETUPMODE") ?? (YesNo("ISUEFI") == "Yes" ? "UEFI" : YesNo("ISUEFI") == "No" ? "BIOS" : null), V("CSPVERSION"))),
                ("On battery", YesNo("ISONBATTERY")), ("Virtual machine host", V("PHYSICALHOSTNAME")), ("Virtual machine name", V("VIRTUALMACHINENAME"))]),
            ("Network", [
                ("IP address", V("IPADDRESS001")), ("Default gateway", V("DEFAULTGATEWAY001")), ("MAC address", V("MACADDRESS001")),
                ("Wi-Fi", wifi == "Yes" && adapters is not null ? $"Yes ({adapters} {(adapters == "1" ? "adapter" : "adapters")})" : wifi),
                ("Started from PXE", YesNo("ISPXE")), ("Proxy", V("DEPLOYRPROXY")), ("Peering", YesNo("PEERING")),
                ("StifleR network", V("_STIFLERNETWORKID"))]),
            ("Deployment", [
                ("Task sequence", V("DEPLOYRTASKSEQUENCENAME") ?? log.TaskSequenceName),
                ("Version", V("DEPLOYRTASKSEQUENCEVERSIONNO")), ("Task sequence ID", V("DEPLOYRTASKSEQUENCEID")),
                ("Description", V("DEPLOYRTASKSEQUENCEDESCRIPTION")), ("DeployR server", Join(", ", V("DEPLOYRHOST"), V("DEPLOYRSERVERTYPE"))),
                ("Started by", V("DEPLOYRUSER")), ("Boot media", V("_MEDIATYPE")), ("Finish action", V("FINISHACTION")),
                ("Operating system", Join(" ", V("OSIMAGENAME"), V("OSIMAGERELEASE"), V("OSIMAGEVERSION") is { } version ? $"({version})" : null)),
                ("Edition", V("OSIMAGEEDITIONID")), ("Languages", Join(", ", V("OSIMAGELANGUAGES"), V("UILANGUAGE") is { } ui ? $"UI {ui}" : null)),
                ("Time zone", V("TIMEZONE")), ("Driver packs", V("DRIVERPACKCOUNT")),
                // The profile is a large JSON document; whether one was applied is what matters here.
                ("Autopilot profile", V("AUTOPILOTPROFILE") is null ? null : "Set")]),
            ("Versions", [
                ("DeployR client", V("DEPLOYRCLIENTVERSION")), ("DeployR server", V("DEPLOYRSERVERVERSION")),
                ("Windows PE", V("WINPEBUILDINFO")), ("StifleR client", V("_STIFLERCLIENTVERSION"))])
        };
        var shown = cards.Select(card => (card.Title, Rows: card.Rows.Where(row => row.Value is not null).Select(row => (row.Label, row.Value!)).ToList()))
            .Where(card => card.Rows.Count > 0).ToList();
        InfoCards.ColumnDefinitions.Add(new ColumnDefinition());
        InfoCards.ColumnDefinitions.Add(new ColumnDefinition());
        for (var index = 0; index < shown.Count; index++)
        {
            if (index % 2 == 0) InfoCards.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            var content = new StackPanel { Spacing = 8 };
            content.Children.Add(new TextBlock { Text = shown[index].Title, FontWeight = FontWeights.SemiBold });
            content.Children.Add(Facts(shown[index].Rows));
            var card = new Border { Style = (Style)Resources["LogCard"], Child = content };
            AutomationProperties.SetName(card, shown[index].Title);
            Grid.SetRow(card, index / 2);
            Grid.SetColumn(card, index % 2);
            InfoCards.Children.Add(card);
        }
    }

    private void RenderAttention(DeploymentLogAnalysis run)
    {
        AttentionRows.Children.Clear();
        AttentionCard.Visibility = run.Log is null ? Visibility.Collapsed : Visibility.Visible;
        if (run.Log is not { } log) return;
        // Download progress warnings are routine retries inside the download engine.
        var entries = log.Problems.Where(entry => !entry.IsDownloadDetail).ToList();
        if (entries.Count == 0)
        {
            AttentionRows.Children.Add(new TextBlock { Text = "No warnings or errors were logged." });
            return;
        }
        var steps = run.Steps.Where(item => item.Step?.Log is not null)
            .ToDictionary(item => item.Step!.Log!, item => item, ReferenceEqualityComparer.Instance);
        foreach (var entry in entries.Take(MaximumAttention))
        {
            var row = new Grid { ColumnSpacing = 10 };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.ColumnDefinitions.Add(new ColumnDefinition());
            row.Children.Add(LevelIcon(entry.Level));
            var time = Secondary(Time(run, entry.Time, "T"));
            time.Margin = new Thickness(0, 2, 0, 0);
            Grid.SetColumn(time, 1);
            row.Children.Add(time);
            var text = new StackPanel();
            if (log.StepOf(entry) is { } step && steps.TryGetValue(step, out var activity))
            {
                var link = new HyperlinkButton { Content = step.Name, Padding = new Thickness(0) };
                AutomationProperties.SetName(link, $"Show step {step.Name}");
                link.Click += (_, _) => ShowStep(activity);
                text.Children.Add(link);
            }
            text.Children.Add(new TextBlock { Text = FirstLine(entry.Message), TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true });
            Grid.SetColumn(text, 2);
            row.Children.Add(text);
            AttentionRows.Children.Add(row);
        }
        if (entries.Count > MaximumAttention)
            AttentionRows.Children.Add(Secondary($"{entries.Count - MaximumAttention} more. Turn on Problems only under Task sequence steps to see every step with a warning or error."));
    }

    private static string FirstLine(string text)
    {
        var line = text.Split('\n', 2)[0].Trim();
        return line.Length > 300 ? line[..300] + "..." : line;
    }

    private void RenderFindings(DeploymentLogAnalysis run)
    {
        FindingRows.Children.Clear();
        if (run.Findings.Count == 0) FindingRows.Children.Add(new TextBlock { Text = "Nothing stood out in this deployment." });
        foreach (var finding in run.Findings)
        {
            var row = new Grid { ColumnSpacing = 10 };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.ColumnDefinitions.Add(new ColumnDefinition());
            // Same palette as the Troubleshooting results.
            row.Children.Add(new Ellipse
            {
                Width = 9, Height = 9, Margin = new Thickness(0, 6, 0, 0), VerticalAlignment = VerticalAlignment.Top,
                Fill = new SolidColorBrush(finding.Severity switch
                {
                    DeploymentFindingSeverity.Problem => Colors.IndianRed,
                    DeploymentFindingSeverity.Warning => Colors.Goldenrod,
                    _ => Colors.Gray
                })
            });
            var text = new StackPanel { Spacing = 2 };
            text.Children.Add(new TextBlock { Text = $"{finding.Severity} | {finding.Title}", FontWeight = FontWeights.SemiBold, TextWrapping = TextWrapping.Wrap });
            text.Children.Add(new TextBlock { Text = finding.Detail, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true });
            text.Children.Add(new TextBlock { Text = $"What to do: {finding.Advice}", TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true });
            Grid.SetColumn(text, 1);
            row.Children.Add(text);
            FindingRows.Children.Add(row);
        }
    }

    private void RenderSteps(DeploymentLogAnalysis run)
    {
        StepsSection.Visibility = run.HasSteps ? Visibility.Visible : Visibility.Collapsed;
        if (!run.HasSteps) return;
        var ran = run.Steps.Where(item => item.Ran && !item.IsGroup).ToList();
        var longest = ran.MaxBy(item => item.Seconds);
        StepsSummary.Text = string.Join(" | ", new[]
        {
            $"{ran.Count} steps ran",
            $"{run.FailedCount} failed",
            $"{run.SkippedCount} skipped",
            longest is null ? null : $"Longest: {longest.Name} ({Duration(longest.Seconds)})"
        }.Where(value => value is not null));
        RenderTimeline(run);
        RenderStepList();
    }

    private void StepFilter_Changed(object sender, RoutedEventArgs args) => RenderStepList();

    private void RenderStepList()
    {
        if (analysis is not { HasSteps: true } run || StepList is null) return;
        StepList.Children.Clear();
        stepExpanders.Clear();
        var longest = StepSort.SelectedIndex == 1;
        var problemsOnly = StepProblemsOnly.IsChecked == true;
        IEnumerable<DeploymentActivity> items = run.Steps.Where(item => StepShowNotRun.IsChecked == true || item.Ran);
        if (problemsOnly) items = items.Where(IsProblem);
        if (longest) items = items.Where(item => !item.IsGroup).OrderByDescending(item => item.Seconds);
        var list = items.ToList();
        // Indenting shows the groups only when every step is listed in run order.
        foreach (var item in list) StepList.Children.Add(StepExpander(run, item, longest || problemsOnly ? 0 : item.Depth));
        StepListNote.Text = list.Count == 0 ? "No steps match these options."
            : $"{list.Count} of {run.Steps.Count} steps and groups shown." + (run.Log is null ? "" : " Expand a step for its details and log lines.");
    }

    private static bool IsProblem(DeploymentActivity item) =>
        item.State is "Failed" or "Interrupted" or "Incomplete" || !string.IsNullOrWhiteSpace(item.Step?.ErrorMessage) ||
        item.Step?.Log?.Lines.Any(line => line.Level != DeployRLogLevel.Info && !line.IsDownloadDetail) == true;

    private Expander StepExpander(DeploymentLogAnalysis run, DeploymentActivity item, int depth)
    {
        var header = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Padding = new Thickness(0, 4, 0, 4) };
        header.Children.Add(StateIcon(item.State));
        header.Children.Add(new TextBlock { Text = item.Name, VerticalAlignment = VerticalAlignment.Center,
            FontWeight = item.IsGroup ? FontWeights.SemiBold : FontWeights.Normal });
        var facts = string.Join(" | ", new[]
        {
            string.IsNullOrEmpty(item.State) ? null : item.State,
            item.IsGroup ? "group" : null,
            item.Ran ? Time(run, item.Start, "T") : null,
            item.Ran ? Duration(item.Seconds) : null,
            item.Step?.ReturnCode is { } code && !item.IsGroup ? $"code {code}" : null,
            item.Step?.RestartRequested == true ? "restart" : null,
            item.Step?.Log?.Interrupted == true ? "unexpected restart" : null
        }.Where(value => value is not null));
        var detail = Secondary(facts);
        detail.VerticalAlignment = VerticalAlignment.Center;
        detail.TextWrapping = TextWrapping.NoWrap;
        header.Children.Add(detail);
        var expander = new Expander
        {
            Header = header,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Margin = new Thickness(depth * 24, 0, 0, 0)
        };
        AutomationProperties.SetName(expander, $"{item.Name}, {facts}");
        if (item.Step?.Log?.Path is { } path) ToolTipService.SetToolTip(header, path);
        // Building every step's log lines up front would make large logs slow to open.
        expander.Expanding += (_, _) => expander.Content ??= StepBody(run, item);
        stepExpanders[item] = expander;
        return expander;
    }

    private StackPanel StepBody(DeploymentLogAnalysis run, DeploymentActivity item)
    {
        var step = item.Step!;
        var log = step.Log;
        var body = new StackPanel { Spacing = 12 };
        body.Children.Add(Facts(new (string Label, string? Value)[]
        {
            ("Path", log?.Path ?? step.TaskSequencePhase),
            ("State", item.State),
            ("Started", item.Ran ? Time(run, item.Start, "G") : null),
            ("Ended", item.Ran ? Time(run, item.End, "G") : null),
            ("Duration", item.Ran ? Duration(item.Seconds) : null),
            ("Running time", log is { Runs: > 1 } ? $"{Duration(log.ActiveSeconds)} without restarts, over {log.Runs} runs" : null),
            ("Preparing and downloading", item.DownloadSeconds >= 0.5 ? Duration(item.DownloadSeconds) : null),
            ("Return code", item.IsGroup ? null : step.ReturnCode?.ToString(CultureInfo.InvariantCulture)),
            ("Error", step.ErrorMessage),
            ("Restart", string.Join(" ", new[]
            {
                step.RestartRequested ? "The step asked DeployR to restart the device." : null,
                log?.Interrupted == true ? "The device restarted while this step was running, and DeployR ran it again." : null
            }.Where(text => text is not null))),
            ("Content", log is { Content.Count: > 0 } ? string.Join(", ", log.Content.Distinct(StringComparer.OrdinalIgnoreCase)) : null),
            ("Step ID", log?.Id)
        }.Where(row => !string.IsNullOrWhiteSpace(row.Value)).Select(row => (row.Label, row.Value!)).ToList()));

        var downloads = run.Downloads.Where(download => string.Equals(download.StepName, item.Name, StringComparison.OrdinalIgnoreCase)).ToList();
        if (downloads.Count > 0)
        {
            body.Children.Add(new TextBlock { Text = "Downloads", FontWeight = FontWeights.SemiBold });
            body.Children.Add(DownloadRows(downloads));
        }
        if (log is not { Lines.Count: > 0 }) return body;

        var title = new Grid { ColumnSpacing = 12 };
        title.ColumnDefinitions.Add(new ColumnDefinition());
        title.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        title.Children.Add(new TextBlock { Text = $"Log lines ({log.Lines.Count})", FontWeight = FontWeights.SemiBold, VerticalAlignment = VerticalAlignment.Center });
        var copy = new Button { Content = "Copy log lines" };
        AutomationProperties.SetName(copy, $"Copy log lines for {item.Name}");
        copy.Click += (_, _) =>
        {
            var package = new DataPackage();
            package.SetText(string.Join(Environment.NewLine, log.Lines.Select(line =>
                $"{Time(run, line.Time, "yyyy-MM-dd HH:mm:ss")} {(line.Level == DeployRLogLevel.Info ? "" : $"[{line.Level}] ")}{line.Message}")));
            Clipboard.SetContent(package);
            copy.Content = "Copied";
        };
        Grid.SetColumn(copy, 1);
        title.Children.Add(copy);
        body.Children.Add(title);

        var lines = log.Lines.Count > MaximumLines ? log.Lines.GetRange(0, MaximumLines) : log.Lines;
        for (var start = 0; start < lines.Count;)
        {
            var downloadDetail = lines[start].IsDownloadDetail;
            var end = start;
            while (end < lines.Count && lines[end].IsDownloadDetail == downloadDetail) end++;
            var segment = lines.GetRange(start, end - start);
            if (downloadDetail)
            {
                var nested = new Expander
                {
                    Header = $"{segment.Count} download progress {(segment.Count == 1 ? "line" : "lines")}",
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    HorizontalContentAlignment = HorizontalAlignment.Stretch
                };
                nested.Expanding += (_, _) => nested.Content ??= LineBlock(run, segment);
                body.Children.Add(nested);
            }
            else body.Children.Add(LineBlock(run, segment));
            start = end;
        }
        if (log.Lines.Count > MaximumLines)
            body.Children.Add(Secondary($"The first {MaximumLines} lines are shown. Open {DeployRLog.FileName} under Log files for the rest."));
        return body;
    }

    private static RichTextBlock LineBlock(DeploymentLogAnalysis run, List<DeployRLogEntry> lines)
    {
        var block = new RichTextBlock
        {
            FontFamily = new FontFamily("Cascadia Mono, Consolas"),
            FontSize = 12,
            TextWrapping = TextWrapping.Wrap,
            IsTextSelectionEnabled = true
        };
        var secondary = ThemeBrush("TextFillColorSecondaryBrush");
        foreach (var line in lines)
        {
            var paragraph = new Paragraph { Margin = new Thickness(0, 0, 0, 2) };
            paragraph.Inlines.Add(new Run { Text = Time(run, line.Time, "HH:mm:ss") + "  ", Foreground = secondary });
            var message = new Run { Text = line.Message };
            if (line.Level == DeployRLogLevel.Error) message.Foreground = ThemeBrush("SystemFillColorCriticalBrush");
            else if (line.Level == DeployRLogLevel.Warning) message.Foreground = ThemeBrush("SystemFillColorCautionBrush");
            paragraph.Inlines.Add(message);
            block.Blocks.Add(paragraph);
        }
        return block;
    }

    /// <summary>Opens the steps section on a step, listing every step first if the current options hide it.</summary>
    private void ShowStep(DeploymentActivity activity)
    {
        if (!stepExpanders.ContainsKey(activity))
        {
            var current = analysis;
            analysis = null;
            StepProblemsOnly.IsChecked = false;
            StepShowNotRun.IsChecked = true;
            StepSort.SelectedIndex = 0;
            analysis = current;
            RenderStepList();
        }
        if (!stepExpanders.TryGetValue(activity, out var expander)) return;
        StepsSection.IsExpanded = true;
        expander.IsExpanded = true;
        // The expander has no position until the section around it is laid out.
        DispatcherQueue.TryEnqueue(DispatcherQueuePriority.Low,
            () => expander.StartBringIntoView(new BringIntoViewOptions { VerticalAlignmentRatio = 0, AnimationDesired = true }));
    }

    private static FontIcon StateIcon(string state)
    {
        var (glyph, brush, name) = state switch
        {
            "Success" => ("\uE73E", "SystemFillColorSuccessBrush", "Succeeded"),
            "Failed" => ("\uEA39", "SystemFillColorCriticalBrush", "Failed"),
            "Interrupted" or "Incomplete" or "InProgress" => ("\uE7BA", "SystemFillColorCautionBrush", state),
            _ => ("\uE738", "TextFillColorSecondaryBrush", string.IsNullOrEmpty(state) ? "Unknown" : state)
        };
        var icon = new FontIcon { Glyph = glyph, FontSize = 14, Foreground = ThemeBrush(brush), VerticalAlignment = VerticalAlignment.Center };
        AutomationProperties.SetName(icon, name);
        return icon;
    }

    private static FontIcon LevelIcon(DeployRLogLevel level)
    {
        var icon = new FontIcon
        {
            Glyph = level == DeployRLogLevel.Error ? "\uEA39" : "\uE7BA",
            FontSize = 14,
            Margin = new Thickness(0, 3, 0, 0),
            VerticalAlignment = VerticalAlignment.Top,
            Foreground = ThemeBrush(level == DeployRLogLevel.Error ? "SystemFillColorCriticalBrush" : "SystemFillColorCautionBrush")
        };
        AutomationProperties.SetName(icon, level.ToString());
        return icon;
    }

    private void RenderTimeline(DeploymentLogAnalysis run)
    {
        TimelineRows.Children.Clear();
        FillLegend(TimelineLegend, "Step work", "Downloading", "No step running");
        var shown = run.Timeline.Where(item => item.Seconds > 0 && item.Seconds >= run.TotalSeconds * 0.01)
            .OrderByDescending(item => item.Seconds).Take(MaximumRows).OrderBy(item => item.Start).ToList();
        foreach (var item in shown)
        {
            var parts = new List<(double, Brush?)> { ((item.Start - run.Start).TotalSeconds, null) };
            var position = item.Start;
            // Without download statistics only the total is known, so it is drawn at the start of the step.
            var downloads = item.Downloads.Count > 0 || item.DownloadSeconds <= 0 ? item.Downloads
                : new[] { new DeploymentInterval(item.Start, item.Start.AddSeconds(item.DownloadSeconds)) };
            foreach (var download in downloads.Where(download => download.Seconds >= 1))
            {
                // Step times are whole seconds, so a shorter gap is only rounding.
                if ((download.Start - position).TotalSeconds >= 1) parts.Add(((download.Start - position).TotalSeconds, Series(0)));
                parts.Add((download.Seconds, Series(1)));
                position = download.End;
            }
            parts.Add(((item.End - position).TotalSeconds, Series(item.Step is null ? 2 : 0)));
            parts.Add(((run.End - item.End).TotalSeconds, null));
            TimelineRows.Children.Add(ChartRow(item.Name, parts, Duration(item.Seconds),
                $"{item.Name}\n{Time(run, item.Start, "T")} to {Time(run, item.End, "T")}\n{Duration(item.Seconds)}, {Percent(item.Seconds, run.TotalSeconds):0}% of the time from the first step to the last" +
                (item.DownloadSeconds >= 0.5 ? $"\nDownloading: {Duration(item.DownloadSeconds)}" : "")));
        }
        TimelineRows.Children.Add(AxisRow(Enumerable.Range(0, 5).Select(index => index == 0 ? "0" : Duration(run.TotalSeconds * index / 4)).ToArray()));
        var hidden = run.Timeline.Where(item => item.Seconds > 0).Except(shown).ToList();
        TimelineNote.Text = "Bars show when each step ran, in order, from the first step to the last." +
            (hidden.Count == 0 ? "" : $" {hidden.Count} shorter entries, {Duration(hidden.Sum(item => item.Seconds))} in total, are not drawn; they are in the list below.");
    }

    private void RenderDownloads(DeploymentLogAnalysis run)
    {
        var log = run.Log;
        DownloadSection.Visibility = run.HasDownloads || log?.DownloadTotalBytes is not null ? Visibility.Visible : Visibility.Collapsed;
        DownloadSummary.Text = run.HasDownloads
            ? $"{run.Downloads.Count} {(run.Downloads.Count == 1 ? "download" : "downloads")}, {Size(run.TotalBytes)}, {run.SavedPercent:0}% from peers or cache"
            : log?.DownloadTotalBytes is { } bytes ? $"{Size(bytes)} downloaded" + (log.DownloadEfficiency is { } saved ? $", {saved:0}% from peers or cache" : "") : "";

        TotalsRows.Children.Clear();
        TotalsCard.Visibility = log?.DownloadTotalBytes is null ? Visibility.Collapsed : Visibility.Visible;
        if (log?.DownloadTotalBytes is { } total)
        {
            var cache = log.DownloadCacheBytes ?? 0;
            var peers = log.DownloadPeerBytes ?? 0;
            TotalsRows.Children.Add(Facts(new (string Label, string? Value)[]
            {
                ("Total", Size(total)),
                ("From peers", Size(peers)),
                ("From the local cache", Size(cache)),
                ("From the DeployR server", Size(Math.Max(0, total - cache - peers))),
                ("Efficiency", log.DownloadEfficiency is { } efficiency ? $"{efficiency:0}%" : null)
            }.Where(row => row.Value is not null).Select(row => (row.Label, row.Value!)).ToList()));
        }

        SourceRows.Children.Clear();
        SpeedRows.Children.Clear();
        var shown = run.Downloads.Where(item => item.TotalBytes >= SignificantBytes)
            .OrderByDescending(item => item.TotalBytes).Take(MaximumRows).ToList();
        SourceCard.Visibility = SpeedCard.Visibility = shown.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        DownloadTableCard.Visibility = run.Downloads.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        DownloadNote.Text = run.HasDownloads ? "" : $"{DownloadStatsFile} was not found, so the sources and speed of each download are not shown.";
        DownloadNote.Visibility = run.HasDownloads ? Visibility.Collapsed : Visibility.Visible;
        DownloadTable.Children.Clear();
        if (run.Downloads.Count > 0) DownloadTable.Children.Add(DownloadRows(run.Downloads));
        if (shown.Count == 0) return;
        FillLegend(SourceLegend, "Peers", "DeployR server", "Local cache");
        var fastest = Math.Max(1, shown.Max(item => item.SpeedMbps));
        foreach (var item in shown)
        {
            var detail = $"{item.Name}\nDuring {item.StepName}\nPeers: {Size(item.PeerBytes)}\nDeployR server: {Size(item.SourceBytes)}\nLocal cache: {Size(item.CacheBytes)}\n" +
                $"{Duration(item.ElapsedSeconds)} at {item.SpeedMbps:0.#} Mbps";
            SourceRows.Children.Add(ChartRow(item.Name,
                [(item.PeerBytes, Series(0)), (item.SourceBytes, Series(1)), (item.CacheBytes, Series(2))], Size(item.TotalBytes), detail));
            SpeedRows.Children.Add(ChartRow(item.Name,
                [(item.SpeedMbps, Series(0)), (fastest - item.SpeedMbps, null)], $"{item.SpeedMbps:0.#} Mbps", detail));
        }
        SourceRows.Children.Add(AxisRow("0%", "25%", "50%", "75%", "100%"));
        SpeedRows.Children.Add(AxisRow(Enumerable.Range(0, 5).Select(index => index == 0 ? "0" : $"{fastest * index / 4:0.#} Mbps").ToArray()));
        var hidden = run.Downloads.Count - shown.Count;
        SourceNote.Text = hidden == 0 ? "" : $"{hidden} smaller {(hidden == 1 ? "download is" : "downloads are")} not drawn. See All downloads.";
        SourceNote.Visibility = hidden == 0 ? Visibility.Collapsed : Visibility.Visible;
    }

    private static StackPanel DownloadRows(IEnumerable<DeploymentDownload> downloads)
    {
        var table = new StackPanel();
        double[] widths = [3, 2.4, 1.1, 1.1, 1.1, 1.1, 1, 1.2, 1.2];
        table.Children.Add(TableRow(widths, true, "Content", "Step", "Size", "Peers", "Server", "Cache", "Time", "Speed", "Retries"));
        foreach (var item in downloads)
            table.Children.Add(TableRow(widths, false, item.Name, item.StepName ?? "", Size(item.TotalBytes), Size(item.PeerBytes), Size(item.SourceBytes),
                Size(item.CacheBytes), Duration(item.ElapsedSeconds), $"{item.SpeedMbps:0.#} Mbps", item.Retries.ToString(CultureInfo.CurrentCulture)));
        return table;
    }

    private static bool IsZip(DeploymentLogAnalysis run) =>
        run.Source is { } source && Path.GetExtension(source).Equals(".zip", StringComparison.OrdinalIgnoreCase);

    private void RenderFiles(DeploymentLogAnalysis run)
    {
        FileList.Children.Clear();
        FilesStatus.Visibility = Visibility.Collapsed;
        FilesSection.Visibility = run.Files.Count > 0 && run.Source is not null ? Visibility.Visible : Visibility.Collapsed;
        if (FilesSection.Visibility == Visibility.Collapsed) return;
        var zip = IsZip(run);
        FilesTitle.Text = zip ? "Log files in this ZIP" : "Log files in this folder";
        AutomationProperties.SetName(FilesSection, FilesTitle.Text);
        FilesSummary.Text = $"{run.Files.Count} {(run.Files.Count == 1 ? "file" : "files")}, {Size(run.Files.Sum(file => file.Size))}";
        FilesOpenFolderText.Text = zip ? "Extract all and open folder" : "Open folder";
        foreach (var file in run.Files)
        {
            var row = new Grid { ColumnSpacing = 12, Padding = new Thickness(0, 4, 0, 4) };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(3, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(2, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(90) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.Children.Add(new TextBlock { Text = file.Name, VerticalAlignment = VerticalAlignment.Center, TextWrapping = TextWrapping.Wrap });
            var folder = Secondary(Path.GetDirectoryName(file.RelativePath) ?? "");
            folder.VerticalAlignment = VerticalAlignment.Center;
            Grid.SetColumn(folder, 1);
            row.Children.Add(folder);
            var size = Secondary(Size(file.Size));
            size.VerticalAlignment = VerticalAlignment.Center;
            Grid.SetColumn(size, 2);
            row.Children.Add(size);
            var open = new Button { Content = "Open" };
            AutomationProperties.SetName(open, $"Open {file.Name}");
            open.Click += async (_, _) => await OpenFileAsync(run, file);
            Grid.SetColumn(open, 3);
            row.Children.Add(open);
            FileList.Children.Add(row);
        }
    }

    private async Task OpenFileAsync(DeploymentLogAnalysis run, DeploymentLogFile file)
    {
        try
        {
            var path = await Task.Run(() => run.LocalCopy(file));
            try { Process.Start(new ProcessStartInfo(path) { UseShellExecute = true })?.Dispose(); }
            // Log files often have no associated app.
            catch (System.ComponentModel.Win32Exception) { Process.Start(new ProcessStartInfo("notepad.exe") { ArgumentList = { path } })?.Dispose(); }
            FilesStatus.Visibility = Visibility.Collapsed;
        }
        catch (Exception exception)
        {
            FilesStatus.Text = $"Could not open {file.Name}: {exception.Message}";
            FilesStatus.Visibility = Visibility.Visible;
        }
    }

    private async void FilesOpenFolder_Click(object sender, RoutedEventArgs args)
    {
        if (analysis is not { Source: { } source } run) return;
        try
        {
            var zip = IsZip(run);
            var folder = zip ? await Task.Run(() => run.Files.Select(run.LocalCopy).Select(Path.GetDirectoryName).LastOrDefault()) : source;
            if (folder is null) return;
            Process.Start(new ProcessStartInfo("explorer.exe") { ArgumentList = { folder } })?.Dispose();
            FilesStatus.Text = zip ? $"Extracted to {folder}" : "";
            FilesStatus.Visibility = zip ? Visibility.Visible : Visibility.Collapsed;
        }
        catch (Exception exception)
        {
            FilesStatus.Text = $"Could not open the files: {exception.Message}";
            FilesStatus.Visibility = Visibility.Visible;
        }
    }

    /// <summary>A two-column list of labels and selectable values.</summary>
    private Grid Facts(IReadOnlyList<(string Label, string Value)> rows)
    {
        var grid = new Grid { ColumnSpacing = 16, RowSpacing = 4 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition());
        for (var index = 0; index < rows.Count; index++)
        {
            grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            var label = Secondary(rows[index].Label);
            label.TextWrapping = TextWrapping.NoWrap;
            Grid.SetRow(label, index);
            grid.Children.Add(label);
            var value = new TextBlock { Text = rows[index].Value, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true };
            AutomationProperties.SetName(value, $"{rows[index].Label}: {rows[index].Value}");
            Grid.SetRow(value, index);
            Grid.SetColumn(value, 1);
            grid.Children.Add(value);
        }
        return grid;
    }

    /// <summary>One labeled bar. Parts without a brush are empty space; all rows of a chart share one total.</summary>
    private static Grid ChartRow(string label, List<(double Value, Brush? Fill)> parts, string value, string tooltip)
    {
        var row = ChartGrid();
        // A transparent background makes the whole row a tooltip target, not just the bar.
        row.Background = new SolidColorBrush(Colors.Transparent);
        row.MinHeight = 28;
        var name = new TextBlock { Text = label, TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center };
        row.Children.Add(name);
        var bar = new Grid { Height = 16, VerticalAlignment = VerticalAlignment.Center };
        foreach (var (size, fill) in parts)
        {
            if (size <= 0) continue;
            var column = new ColumnDefinition { Width = new GridLength(size, GridUnitType.Star) };
            if (fill is not null)
            {
                column.MinWidth = 3;
                var part = new Border { Background = fill, CornerRadius = new CornerRadius(2), Margin = new Thickness(0, 0, 1, 0) };
                Grid.SetColumn(part, bar.ColumnDefinitions.Count);
                bar.Children.Add(part);
            }
            bar.ColumnDefinitions.Add(column);
        }
        Grid.SetColumn(bar, 1);
        row.Children.Add(bar);
        var amount = new TextBlock { Text = value, VerticalAlignment = VerticalAlignment.Center };
        Grid.SetColumn(amount, 2);
        row.Children.Add(amount);
        ToolTipService.SetToolTip(row, tooltip);
        AutomationProperties.SetName(bar, tooltip.Replace("\n", ", "));
        AutomationProperties.SetAccessibilityView(bar, AccessibilityView.Content);
        return row;
    }

    private Grid AxisRow(params string[] labels)
    {
        var row = ChartGrid();
        var axis = new Grid();
        for (var index = 0; index < labels.Length - 1; index++)
        {
            axis.ColumnDefinitions.Add(new ColumnDefinition());
            var tick = Secondary(labels[index]);
            tick.Padding = new Thickness(4, 0, 0, 0);
            var line = new Border { Style = (Style)Resources["LogGridline"], Child = tick };
            Grid.SetColumn(line, index);
            axis.Children.Add(line);
        }
        Grid.SetColumn(axis, 1);
        row.Children.Add(axis);
        var last = Secondary(labels[^1]);
        last.Padding = new Thickness(4, 0, 0, 0);
        var end = new Border { Style = (Style)Resources["LogGridline"], Child = last, Margin = new Thickness(-12, 0, 0, 0) };
        Grid.SetColumn(end, 2);
        row.Children.Add(end);
        return row;
    }

    private static Grid ChartGrid()
    {
        var grid = new Grid { ColumnSpacing = 12 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(230) });
        grid.ColumnDefinitions.Add(new ColumnDefinition());
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(90) });
        return grid;
    }

    private void FillLegend(StackPanel legend, params string[] names)
    {
        legend.Children.Clear();
        for (var index = 0; index < names.Length; index++)
        {
            var item = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
            item.Children.Add(new Border { Width = 12, Height = 12, CornerRadius = new CornerRadius(2), Background = Series(index), VerticalAlignment = VerticalAlignment.Center });
            item.Children.Add(Secondary(names[index]));
            legend.Children.Add(item);
        }
    }

    private static Grid TableRow(double[] widths, bool header, params string[] cells)
    {
        var row = new Grid { ColumnSpacing = 12, Padding = new Thickness(0, 4, 0, 4) };
        for (var index = 0; index < cells.Length; index++)
        {
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(widths[index], GridUnitType.Star) });
            var cell = new TextBlock { Text = cells[index], FontSize = 12, TextWrapping = TextWrapping.Wrap,
                FontWeight = header ? FontWeights.SemiBold : FontWeights.Normal };
            Grid.SetColumn(cell, index);
            row.Children.Add(cell);
        }
        return row;
    }

    private TextBlock Secondary(string text) => new() { Text = text, Style = (Style)Resources["LogSecondary"] };
}
