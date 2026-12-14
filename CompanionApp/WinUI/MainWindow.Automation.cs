using System.Diagnostics;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace DeployRCompanion;

public sealed partial class MainWindow
{
    public sealed record AutomationJobRow(AutomationJob Job, AutomationTaskStatus? Task, bool Verified)
    {
        public string Name => Job.Name;
        public string Details => $"{Job.Schedule}\n{Job.ApplicationSummary}\n{Task?.Summary ?? "Task missing - save to recreate"}\nSYSTEM check: {(Verified ? "Passed for saved configuration" : "Required")}";
    }

    private sealed record AutomationAppFields(ApplicationDefinition Definition, CheckBox Selected, ComboBox Architecture, ComboBox Language, TextBlock Binding)
    {
        public string ContentId { get; set; } = "";
    }

    private readonly AutomationStore automationStore = new(AutomationEnvironment.DataRoot);
    private readonly List<AutomationAppFields> automationAppFields = [];
    private DispatcherTimer? automationTimer;
    private string? editingAutomationId;
    private bool loadingAutomation;
    private bool refreshingAutomation;

    private void InitializeAutomation()
    {
        foreach (var app in ApplicationPackage.Catalog)
        {
            var selected = new CheckBox { Content = app.Name };
            AutomationProperties.SetAutomationId(selected, $"AutomationSelect_{app.Id}");
            var architecture = new ComboBox { Header = "Architecture", ItemsSource = app.Architectures, SelectedIndex = 0, MinWidth = 100 };
            AutomationProperties.SetAutomationId(architecture, $"AutomationArchitecture_{app.Id}");
            var language = new ComboBox
            {
                Header = "Language", ItemsSource = app.Localized ? new[] { "en-US", "de", "fr", "es-ES" } : new[] { "Not applicable" },
                SelectedIndex = 0, IsEnabled = app.Localized, MinWidth = 120
            };
            AutomationProperties.SetAutomationId(language, $"AutomationLanguage_{app.Id}");
            var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12 };
            row.Children.Add(architecture);
            row.Children.Add(language);
            var binding = new TextBlock { Text = "Existing item resolved when saved.", FontSize = 12, IsTextSelectionEnabled = true, TextWrapping = TextWrapping.Wrap };
            var panel = new StackPanel { Spacing = 6 };
            panel.Children.Add(selected);
            panel.Children.Add(row);
            panel.Children.Add(binding);
            AutomationApplicationFields.Children.Add(panel);
            automationAppFields.Add(new AutomationAppFields(app, selected, architecture, language, binding));
        }
        automationTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(15) };
        automationTimer.Tick += async (_, _) =>
        {
            if (AutomationPane.Visibility != Visibility.Visible || busy || refreshingAutomation) return;
            await RefreshAutomationPageAsync();
        };
        automationTimer.Start();
    }

    private async Task RefreshAutomationPageAsync()
    {
        try { await RefreshAutomationAsync(CancellationToken.None); }
        catch (Exception exception)
        {
            automationTimer?.Stop();
            AutomationManage.IsEnabled = false;
            AutomationAvailability.Text = $"Could not load local Scheduled Tasks: {exception.Message}";
            Notify("Scheduled Tasks refresh failed", exception.Message, InfoBarSeverity.Error);
        }
    }

    private async Task RefreshAutomationAsync(CancellationToken token)
    {
        if (refreshingAutomation) return;
        refreshingAutomation = true;
        try
        {
            if (registryConnection is null)
            {
                AutomationManage.IsEnabled = false;
                AutomationAvailability.Text = registryWarning ?? "Scheduled Tasks are available only on the DeployR server. Remote task creation is not supported.";
                AutomationSummary.Text = "Run Companion as administrator on the server to create jobs and view protected reports.";
                return;
            }
            if (!AutomationEnvironment.IsAdministrator)
            {
                AutomationManage.IsEnabled = false;
                AutomationAvailability.Text = "Run DeployR Companion as administrator on the DeployR server to manage Scheduled Tasks and read protected logs.";
                AutomationSummary.Text = "Jobs run as Local SYSTEM independently of the signed-in user.";
                return;
            }
            AutomationEnvironment.RequireServer();
            AutomationEnvironment.RequireSecureData();
            AutomationAvailability.Text = $"Local server: {registryConnection.Server} | Task Scheduler: {AutomationTaskScheduler.FolderPath} | Logs: {automationStore.Root}\nThese jobs use this server's registry connection, not the selected server profile.";
            var selectedId = (AutomationJobs.SelectedItem as AutomationJobRow)?.Job.Id;
            var selectedRunId = (AutomationHistory.SelectedItem as AutomationRun)?.Id;
            var snapshot = await Task.Run(() =>
            {
                token.ThrowIfCancellationRequested();
                var jobs = automationStore.LoadJobs();
                var tasks = new AutomationTaskScheduler().List();
                var runs = automationStore.LoadRuns();
                foreach (var run in runs.Where(run => run.Finished is null))
                {
                    var taskId = run.Kind == "Verification" ? $"Verify-{run.JobId}" : run.JobId;
                    if (!tasks.Any(task => task.Id == taskId && task.Running)) run.Outcome = "Interrupted (no completion recorded)";
                }
                return (jobs, tasks, runs);
            }, token);
            var rows = snapshot.jobs.Select(job => new AutomationJobRow(job, snapshot.tasks.SingleOrDefault(task => task.Id == job.Id),
                snapshot.runs.FirstOrDefault(run => run.JobId == job.Id && run.ConfigurationHash == job.Fingerprint &&
                    run.Kind == "Verification") is { Outcome: "Succeeded", Finished: not null, Identity: "S-1-5-18" })).ToList();
            loadingAutomation = true;
            try
            {
                AutomationJobs.ItemsSource = rows;
                AutomationJobs.SelectedItem = rows.SingleOrDefault(row => row.Job.Id == selectedId);
                var runs = selectedId is null ? [] : snapshot.runs.Where(run => run.JobId == selectedId).Take(100).ToList();
                AutomationHistory.ItemsSource = runs;
                AutomationHistory.SelectedItem = runs.FirstOrDefault(run => run.Id == selectedRunId) ?? runs.FirstOrDefault();
            }
            finally { loadingAutomation = false; }
            ShowAutomationReport();
            var orphaned = snapshot.tasks.Where(task => !task.Id.StartsWith("Verify-", StringComparison.Ordinal) &&
                !snapshot.jobs.Any(job => job.Id == task.Id)).Select(task => task.Id).ToArray();
            AutomationSummary.Text = $"{rows.Count} job(s), {snapshot.tasks.Count(task => task.Enabled && !task.Id.StartsWith("Verify-", StringComparison.Ordinal))} enabled, " +
                $"{snapshot.tasks.Count(task => task.Running)} running. Reports refresh every 15 seconds." +
                (orphaned.Length == 0 ? "" : $"\nUnmanaged tasks in this folder (not modified): {string.Join(", ", orphaned)}");
            var recent = snapshot.runs.Where(run => run.Kind == "Update" && run.Started >= DateTimeOffset.UtcNow.AddDays(-7))
                .SelectMany(run => run.Applications.Where(app => app.Outcome == "Updated").Select(app =>
                    $"{run.Started.ToLocalTime():g}: {app.Name} -> {app.AvailableVersion}, DeployR v{app.ContentVersion} (In Development) [{run.JobName}]")).Take(15).ToArray();
            AutomationRecent.Text = recent.Length == 0 ? "No recorded updates in the last 7 days." : string.Join(Environment.NewLine, recent);
            AutomationManage.IsEnabled = true;
            automationTimer?.Start();
        }
        finally { refreshingAutomation = false; }
    }

    private void ShowAutomationEditor(AutomationJob? job)
    {
        editingAutomationId = job?.Id;
        AutomationEditorTitle.Text = job is null ? "Create update job" : $"Edit: {job.Name}";
        AutomationName.Text = job?.Name ?? "";
        AutomationFrequency.SelectedIndex = job?.Frequency == "Weekly" ? 1 : 0;
        AutomationDay.SelectedIndex = job?.DayOfWeek ?? 1;
        AutomationTime.SelectedTime = new TimeSpan(job?.Hour ?? 2, job?.Minute ?? 0, 0);
        AutomationRetention.Value = job?.RetentionDays ?? 30;
        foreach (var fields in automationAppFields)
        {
            var app = job?.Applications.SingleOrDefault(app => app.AppId == fields.Definition.Id);
            fields.Selected.IsChecked = app is not null;
            fields.Architecture.SelectedItem = app?.Architecture ?? fields.Definition.Architectures[0];
            fields.Language.SelectedItem = fields.Definition.Localized ? app?.Language ?? "en-US" : "Not applicable";
            fields.ContentId = app?.ContentId ?? "";
            fields.Binding.Text = app is null ? "Existing item resolved when saved." : $"Bound content GUID: {app.ContentId}";
        }
    }

    private AutomationJob SelectedAutomationJob() => (AutomationJobs.SelectedItem as AutomationJobRow)?.Job
        ?? throw new InvalidOperationException("Select a saved job first.");

    private static void RequireAutomationManagement()
    {
        AutomationEnvironment.RequireAdministrator();
        AutomationEnvironment.RequireServer();
        AutomationEnvironment.RequireSecureData();
    }

    private async void AutomationRefresh_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(RefreshAutomationAsync);

    private void AutomationNew_Click(object sender, RoutedEventArgs args)
    {
        AutomationJobs.SelectedItem = null;
        AutomationHistory.ItemsSource = null;
        AutomationReport.Text = "";
        ShowAutomationEditor(null);
    }

    private async void AutomationJob_Changed(object sender, SelectionChangedEventArgs args)
    {
        if (loadingAutomation || AutomationJobs.SelectedItem is not AutomationJobRow row) return;
        ShowAutomationEditor(row.Job);
        await ExecuteAsync(RefreshAutomationAsync);
    }

    private void AutomationHistory_Changed(object sender, SelectionChangedEventArgs args)
    {
        if (!loadingAutomation) ShowAutomationReport();
    }

    private void ShowAutomationReport()
    {
        AutomationReport.Text = AutomationHistory.SelectedItem is AutomationRun run
            ? $"{run.Summary}\nStarted: {run.Started.ToLocalTime():O}\nFinished: {run.Finished?.ToLocalTime().ToString("O") ?? "Not recorded"}\n" +
                $"Identity: {run.Identity}\n{run.Error}\n\n{string.Join(Environment.NewLine, run.Applications.Select(app => app.Summary))}\n\n" +
                $"Log: {Path.Combine(automationStore.RunDirectory(run), "activity.log")}"
            : "Select a saved job and a run to view results.";
    }

    private async void AutomationSave_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async token =>
    {
        RequireAutomationManagement();
        var connection = AutomationEnvironment.RequireServer();
        var time = AutomationTime.SelectedTime ?? throw new InvalidDataException("Choose a start time.");
        if (!double.IsFinite(AutomationRetention.Value) || AutomationRetention.Value != Math.Truncate(AutomationRetention.Value))
            throw new InvalidDataException("Enter a whole number of retention days.");
        var job = new AutomationJob
        {
            Id = editingAutomationId ?? Guid.NewGuid().ToString("N"), Name = AutomationName.Text.Trim(), Server = connection.Server,
            Frequency = AutomationFrequency.SelectedIndex == 1 ? "Weekly" : "Daily", DayOfWeek = AutomationDay.SelectedIndex,
            Hour = time.Hours, Minute = time.Minutes, RetentionDays = checked((int)AutomationRetention.Value),
            Applications = automationAppFields.Where(fields => fields.Selected.IsChecked == true).Select(fields => new AutomationApplication
            {
                AppId = fields.Definition.Id, ContentId = fields.ContentId.Length == 0 ? Guid.Empty.ToString() : fields.ContentId,
                Architecture = (string)fields.Architecture.SelectedItem, Language = fields.Definition.Localized ? (string)fields.Language.SelectedItem : ""
            }).ToList()
        };
        job.Validate(requireRunner: false);
        if (await AskAsync("Save disabled update job?", $"Save '{job.Name}' for {job.ApplicationSummary}?\n\n{job.Schedule}. Keep completed runs for {job.RetentionDays} days. This installs the headless runner under Program Files and creates/replaces a disabled SYSTEM task. Existing tasks are disabled on edit. No applications are uploaded until you verify, enable, and run the saved job.", "Save job") != ContentDialogResult.Primary) return;
        await Task.Run(async () =>
        {
            AutomationEnvironment.SecureDirectory(automationStore.Root);
            var scheduler = new AutomationTaskScheduler();
            job.RunnerPath = scheduler.InstallRunner(Path.Combine(AppContext.BaseDirectory, "Runner"));
            var managementDirectory = Path.Combine(automationStore.Root, "Management", Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(managementDirectory);
            using (var backend = new AutomationBackend(job, managementDirectory,
                text => File.WriteAllText(Path.Combine(managementDirectory, "activity.log"), text), requireSystem: false))
            {
                await backend.VerifyEnvironmentAsync(token);
                foreach (var app in job.Applications)
                {
                    if (app.ContentId == Guid.Empty.ToString()) app.ContentId = await backend.ResolveAsync(app.Name, token);
                    await backend.CheckAsync(app, token);
                }
            }
            scheduler.Register(job);
            automationStore.SaveJob(job);
        }, token);
        await RefreshAutomationAsync(token);
        var rows = (IEnumerable<AutomationJobRow>)AutomationJobs.ItemsSource;
        loadingAutomation = true;
        AutomationJobs.SelectedItem = rows.Single(row => row.Job.Id == job.Id);
        loadingAutomation = false;
        ShowAutomationEditor(job);
        await RefreshAutomationAsync(token);
        Notify("Job saved and disabled", "Verify SYSTEM access, then enable the job. App Settings were not saved or changed.", InfoBarSeverity.Success);
    });

    private async void AutomationVerify_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async token =>
    {
        RequireAutomationManagement();
        var job = SelectedAutomationJob();
        var run = await Task.Run(() => new AutomationTaskScheduler().VerifyAsync(job, automationStore, token), token);
        await RefreshAutomationAsync(token);
        if (run.Outcome != "Succeeded")
            throw new InvalidOperationException($"SYSTEM verification failed. {run.Error}\n{string.Join("\n", run.Applications.Where(app => app.Outcome == "Failed").Select(app => app.Summary))}");
        Notify("SYSTEM access verified", "Read-only checks passed. You can enable the saved job. Upload write permission will be verified during the first actual update.", InfoBarSeverity.Success);
    });

    private async Task ManageAutomationAsync(Action<AutomationTaskScheduler, AutomationJob> action, CancellationToken token)
    {
        RequireAutomationManagement();
        var job = SelectedAutomationJob();
        await Task.Run(() => action(new AutomationTaskScheduler(), job), token);
        await RefreshAutomationAsync(token);
    }

    private async void AutomationEnable_Click(object sender, RoutedEventArgs args) =>
        await ExecuteAsync(token => ManageAutomationAsync((scheduler, job) => scheduler.SetEnabled(job, true), token));
    private async void AutomationDisable_Click(object sender, RoutedEventArgs args) =>
        await ExecuteAsync(token => ManageAutomationAsync((scheduler, job) => scheduler.SetEnabled(job, false), token));
    private async void AutomationRun_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async token =>
    {
        var job = SelectedAutomationJob();
        if (await AskAsync("Run saved update job?", $"Run '{job.Name}' now? Newer installers will be downloaded and uploaded as new versions In Development. This uses the saved application choices, not unsaved editor changes.", "Run now") == ContentDialogResult.Primary)
            await ManageAutomationAsync((scheduler, saved) => scheduler.Run(saved), token);
    });
    private async void AutomationStop_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async token =>
    {
        if (await AskAsync("Stop scheduled update?", "Completed updates remain. Stopping an upload can leave an incomplete version; review its run log and server content before retrying.", "Stop job") == ContentDialogResult.Primary)
            await ManageAutomationAsync((scheduler, job) => scheduler.Stop(job), token);
    });
    private async void AutomationDelete_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async token =>
    {
        RequireAutomationManagement();
        var job = SelectedAutomationJob();
        if (await AskAsync("Delete scheduled update job?", $"Delete '{job.Name}' and its task? DeployR content and existing run logs are retained.", "Delete job") != ContentDialogResult.Primary) return;
        await Task.Run(() =>
        {
            var scheduler = new AutomationTaskScheduler();
            if (scheduler.List().Any(task => task.Id == job.Id)) scheduler.Delete(job);
            File.Delete(automationStore.JobPath(job.Id));
        }, token);
        ShowAutomationEditor(null);
        AutomationJobs.SelectedItem = null;
        await RefreshAutomationAsync(token);
    });

    private async void AutomationOpenLogs_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(_ =>
    {
        RequireAutomationManagement();
        if (!Directory.Exists(automationStore.Root)) throw new DirectoryNotFoundException("No automation logs yet. Save a job first.");
        Process.Start(new ProcessStartInfo(automationStore.Root) { UseShellExecute = true });
        return Task.CompletedTask;
    });

    private async void AutomationOpenRunLog_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(_ =>
    {
        RequireAutomationManagement();
        var run = AutomationHistory.SelectedItem as AutomationRun ?? throw new InvalidOperationException("Select a run first.");
        var path = Path.Combine(automationStore.RunDirectory(run), "activity.log");
        if (!File.Exists(path)) throw new FileNotFoundException("This run has no activity log. Review the report and Task Scheduler last result.", path);
        Process.Start(new ProcessStartInfo(path) { UseShellExecute = true });
        return Task.CompletedTask;
    });
}
