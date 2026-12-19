using System.Diagnostics;
using System.Globalization;
using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace DeployRCompanion;

public sealed partial class MainWindow
{
    public sealed record AutomationJobRow(AutomationJob Job, AutomationTaskStatus? Task, bool Verified, string? RunnerWarning = null)
    {
        public string Name => Job.Name;
        public string State => Task is null ? "Task missing" : Task.Running ? Task.State : Task.Enabled ? "Enabled" : "Disabled";
        public string Schedule => Job.Schedule;
        public string NextRun => Task is { Enabled: true } ? Task.NextRun?.ToString("g") ?? "Not scheduled" : "Not scheduled";
        public string LastResult => Task?.LastRun is null ? "Not run" : Task.Running ? Task.State :
            Task.LastResult == 0 ? "Successful" : $"0x{unchecked((uint)Task.LastResult):X8}";
        public string Details => $"{Job.Schedule}\n{Job.ApplicationSummary}\nVersion handling: {Job.VersionMode}; status: {Job.VersionStatus}\n{Task?.Summary ?? "Task missing - save to recreate"}\nSYSTEM check: {(Verified ? "Passed for saved configuration" : "Required")}" +
            (RunnerWarning is null ? "" : $"\n{RunnerWarning}");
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
    private Task? automationRefresh;
    private enum AutomationView { List, Details, Editor }
    private AutomationView automationView;
    private string automationEditorBaseline = "";
    private bool AutomationEditorIsDirty => automationView == AutomationView.Editor &&
        AutomationEditorSnapshot() != automationEditorBaseline;

    private void InitializeAutomation()
    {
        AutomationName.MaxLength = AutomationJob.MaxNameLength;
        foreach (var app in ApplicationPackage.Catalog)
        {
            var selected = new CheckBox { Content = app.Name };
            AutomationProperties.SetAutomationId(selected, $"AutomationSelect_{app.Id}");
            var architecture = new ComboBox { Header = "Architecture", ItemsSource = ApplicationPackage.NewArchitectures, SelectedIndex = 0, MinWidth = 100 };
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
            selected.Checked += (_, _) => UpdateAutomationDraft();
            selected.Unchecked += (_, _) => UpdateAutomationDraft();
            architecture.SelectionChanged += (_, _) => UpdateAutomationDraft();
            language.SelectionChanged += (_, _) => UpdateAutomationDraft();
        }
        AutomationName.TextChanged += (_, _) => UpdateAutomationDraft();
        AutomationFrequency.SelectionChanged += (_, _) =>
        {
            AutomationDay.IsEnabled = AutomationFrequency.SelectedIndex == 1;
            UpdateAutomationDraft();
        };
        foreach (var combo in new[] { AutomationDay, AutomationVersionMode, AutomationVersionStatus })
            combo.SelectionChanged += (_, _) => UpdateAutomationDraft();
        AutomationTime.SelectedTimeChanged += (_, _) => UpdateAutomationDraft();
        AutomationRetention.ValueChanged += (_, _) => UpdateAutomationDraft();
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
        // A refresh already in flight (usually the timer) may hold a stale selection; wait for it, then refresh again.
        while (automationRefresh is { IsCompleted: false } pending)
        {
            try { await pending; }
            catch (Exception) { /* The caller that started that refresh reports its failure. */ }
        }
        var refresh = RefreshAutomationCoreAsync(token);
        automationRefresh = refresh;
        await refresh;
    }

    private async Task RefreshAutomationCoreAsync(CancellationToken token)
    {
        refreshingAutomation = true;
        try
        {
            if (registryConnection is null)
            {
                AutomationManage.IsEnabled = false;
                AutomationAvailability.Text = registryWarning ?? "Scheduled Tasks are available only on the DeployR server. Remote task creation is not supported.";
                AutomationSummary.Text = "Run Companion as administrator on the server to create tasks and view reports.";
                return;
            }
            if (!AutomationEnvironment.IsAdministrator)
            {
                AutomationManage.IsEnabled = false;
                AutomationAvailability.Text = "Run DeployR Companion as administrator on the DeployR server to manage Scheduled Tasks and read protected logs.";
                AutomationSummary.Text = "Tasks run as Local SYSTEM independently of the signed-in user.";
                return;
            }
            AutomationEnvironment.RequireServer();
            if (AutomationEnvironment.HasLegacyData)
            {
                AutomationManage.IsEnabled = false;
                AutomationAvailability.Text = $"Legacy automation data exists at {AutomationEnvironment.LegacyDataRoot}. An administrator must migrate it to {AutomationEnvironment.DataRoot} before managing tasks.";
                AutomationSummary.Text = "This version does not migrate legacy data. Existing tasks and logs have not been changed.";
                return;
            }
            AutomationEnvironment.RequireSecureData();
            AutomationAvailability.Text = $"Local server: {registryConnection.Server} | Task Scheduler: {AutomationTaskScheduler.FolderPath} | Logs: {automationStore.Root}\nThese tasks use this server's registry connection, not the selected server profile.";
            var snapshot = await ReadAutomationSnapshotAsync(token);
            // Read the selection after the snapshot so a click made while it loaded is not reverted.
            var selectedId = (AutomationJobs.SelectedItem as AutomationJobRow)?.Job.Id;
            var selectedRunId = (AutomationHistory.SelectedItem as AutomationRun)?.Id;
            var rows = snapshot.jobs.Select(job => new AutomationJobRow(job, snapshot.tasks.SingleOrDefault(task => task.Id == job.Id),
                snapshot.runs.FirstOrDefault(run => run.JobId == job.Id && job.MatchesFingerprint(run.ConfigurationHash) &&
                    run.Kind == "Verification") is { Outcome: "Succeeded", Finished: not null, Identity: "S-1-5-18" },
                snapshot.runnerWarnings.GetValueOrDefault(job.Id))).ToList();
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
            UpdateAutomationDetails();
            AutomationEmpty.Visibility = rows.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
            var orphaned = snapshot.tasks.Where(task => !task.Id.StartsWith("Verify-", StringComparison.Ordinal) &&
                !snapshot.jobs.Any(job => job.Id == task.Id)).Select(task => task.Id).ToArray();
            var oldRunners = rows.Where(row => row.RunnerWarning is not null).Select(row => row.Name).ToArray();
            AutomationSummary.Text = $"{rows.Count} task(s), {snapshot.tasks.Count(task => task.Enabled && !task.Id.StartsWith("Verify-", StringComparison.Ordinal))} enabled, " +
                $"{snapshot.tasks.Count(task => task.Running)} running. Reports refresh every 15 seconds." +
                (oldRunners.Length == 0 ? "" : $"\n{OldRunnerSummary(oldRunners.Length)}: {string.Join(", ", oldRunners)}") +
                (orphaned.Length == 0 ? "" : $"\nUnmanaged tasks in this folder (not modified): {string.Join(", ", orphaned)}") +
                (snapshot.warnings.Count == 0 ? "" : $"\nSkipped {snapshot.warnings.Count} unreadable file(s):\n{string.Join("\n", snapshot.warnings.Take(5))}" +
                    (snapshot.warnings.Count > 5 ? "\n..." : ""));
            var recent = snapshot.runs.Where(run => run.Kind == "Update" && run.Started >= DateTimeOffset.UtcNow.AddDays(-7))
                .SelectMany(run => run.Applications.Where(app => app.Outcome == "Updated").Select(app =>
                    $"{run.Started.ToLocalTime():g}: {app.Name} -> {app.AvailableVersion}, DeployR v{app.ContentVersion} ({app.ContentStatus}) [{run.JobName}]")).Take(15).ToArray();
            AutomationRecent.Text = recent.Length == 0 ? "No recorded updates in the last 7 days." : string.Join(Environment.NewLine, recent);
            AutomationManage.IsEnabled = true;
            automationTimer?.Start();
        }
        finally { refreshingAutomation = false; }
    }

    private Task<(List<AutomationJob> jobs, List<AutomationTaskStatus> tasks, List<AutomationRun> runs, List<string> warnings,
        Dictionary<string, string?> runnerWarnings)> ReadAutomationSnapshotAsync(CancellationToken token) =>
        Task.Run(() =>
        {
            token.ThrowIfCancellationRequested();
            var warnings = new List<string>();
            var jobs = automationStore.LoadJobs(warnings);
            var tasks = new AutomationTaskScheduler().List();
            var runs = automationStore.LoadRuns(warnings: warnings);
            foreach (var run in runs.Where(run => run.Finished is null))
            {
                var taskId = run.Kind == "Verification" ? $"Verify-{run.JobId}" : run.JobId;
                if (!tasks.Any(task => task.Id == taskId && task.Running)) run.Outcome = "Interrupted (no completion recorded)";
            }
            // Saved tasks keep the runner copy installed when they were saved; compare it with the runner in this build.
            var bundledRunner = CompanionUpdate.ReadFileVersion(Path.Combine(AppContext.BaseDirectory, "Runner", AutomationEnvironment.RunnerFileName));
            var runnerWarnings = new Dictionary<string, string?>(StringComparer.Ordinal);
            foreach (var job in jobs) runnerWarnings[job.Id] = CompanionUpdate.RunnerWarning(CompanionUpdate.ReadFileVersion(job.RunnerPath), bundledRunner);
            return (jobs, tasks, runs, warnings, runnerWarnings);
        }, token);

    private static string OldRunnerSummary(int count) =>
        $"{count} task(s) use a missing or older automation runner than this Companion build. Select each task, then Edit task and save to install the new runner, then verify SYSTEM again";

    private void ShowAutomationEditor(AutomationJob? job)
    {
        editingAutomationId = job?.Id;
        AutomationEditorTitle.Text = job is null ? "New scheduled task" : $"Edit: {job.Name}";
        AutomationSave.Content = job is null ? "Create task (disabled)" : "Save changes (disables task)";
        AutomationSaveHint.Text = job is null
            ? "Create the task disabled, then Verify SYSTEM and Enable. No existing task will be changed."
            : "Saving changes disables this task. Verify SYSTEM and Enable again before it can run.";
        AutomationName.Text = job?.Name ?? "";
        AutomationFrequency.SelectedIndex = job?.Frequency == "Weekly" ? 1 : 0;
        AutomationDay.SelectedIndex = job?.DayOfWeek ?? 1;
        AutomationTime.SelectedTime = new TimeSpan(job?.Hour ?? 2, job?.Minute ?? 0, 0);
        AutomationRetention.Value = job?.RetentionDays ?? 30;
        AutomationVersionMode.SelectedIndex = job?.VersionMode == "Overwrite" ? 1 : 0;
        AutomationVersionStatus.SelectedIndex = job?.VersionStatus == "Active" ? 1 : 0;
        foreach (var fields in automationAppFields)
        {
            var app = job?.Applications.SingleOrDefault(app => app.AppId == fields.Definition.Id);
            fields.Selected.IsChecked = app is not null;
            fields.Architecture.ItemsSource = app is not null && app.Architecture != "x64"
                ? new[] { "x64", app.Architecture } : ApplicationPackage.NewArchitectures;
            fields.Architecture.SelectedItem = app?.Architecture ?? "x64";
            fields.Language.SelectedItem = fields.Definition.Localized ? app?.Language ?? "en-US" : "Not applicable";
            fields.ContentId = app?.ContentId ?? "";
            fields.Binding.Text = app is null ? "Existing item resolved when saved." : $"Bound content GUID: {app.ContentId}";
        }
        automationEditorBaseline = AutomationEditorSnapshot();
        SetAutomationView(AutomationView.Editor);
        UpdateAutomationDraft();
        AutomationName.Focus(FocusState.Programmatic);
    }

    private string AutomationEditorSnapshot() => JsonSerializer.Serialize(new
    {
        AutomationName.Text, Frequency = AutomationFrequency.SelectedIndex, Day = AutomationDay.SelectedIndex,
        Time = AutomationTime.SelectedTime, Retention = AutomationRetention.Value.ToString(CultureInfo.InvariantCulture),
        VersionMode = AutomationVersionMode.SelectedIndex, VersionStatus = AutomationVersionStatus.SelectedIndex,
        Applications = automationAppFields.Select(fields => new
        {
            fields.Selected.IsChecked, Architecture = fields.Architecture.SelectedIndex,
            Language = fields.Language.SelectedIndex, fields.ContentId
        })
    }, CompanionJson.Options);

    private void UpdateAutomationDraft()
    {
        if (automationView != AutomationView.Editor) return;
        AutomationEditorState.Text = editingAutomationId is null ? "New task | Not saved yet" :
            AutomationEditorIsDirty ? "Editing saved task | Unsaved changes" : "Editing saved task | No changes";
    }

    private void SetAutomationView(AutomationView view)
    {
        automationView = view;
        AutomationListPane.Visibility = view == AutomationView.List ? Visibility.Visible : Visibility.Collapsed;
        AutomationDetailsPane.Visibility = view == AutomationView.Details ? Visibility.Visible : Visibility.Collapsed;
        AutomationEditorPane.Visibility = view == AutomationView.Editor ? Visibility.Visible : Visibility.Collapsed;
        if (view == AutomationView.Details) UpdateAutomationDetails();
    }

    private void ShowAutomationList()
    {
        loadingAutomation = true;
        try { AutomationJobs.SelectedItem = null; }
        finally { loadingAutomation = false; }
        SetAutomationView(AutomationView.List);
    }

    private void UpdateAutomationDetails()
    {
        if (AutomationJobs.SelectedItem is not AutomationJobRow row)
        {
            if (automationView == AutomationView.Details) ShowAutomationList();
            return;
        }
        AutomationDetailsTitle.Text = row.Name;
        AutomationDetailsState.Text = $"Existing task | {row.State}";
        AutomationSavedConfiguration.Text = $"{row.Job.Schedule}\n\nApplications: {row.Job.ApplicationSummary}\n\n" +
            $"{row.Job.VersionHandling}\n\nKeep completed logs and downloads: {row.Job.RetentionDays} days\n" +
            $"Download SourceRepo: {(row.Job.SourceRepo.Length == 0 ? "ProgramData" : row.Job.SourceRepo)}\n\n" +
            $"{row.Task?.Summary ?? "Task missing - select Edit task and save to recreate it."}";
        AutomationVerification.Title = row.Verified ? "SYSTEM access verified" : "SYSTEM verification required";
        AutomationVerification.Severity = row.Verified ? InfoBarSeverity.Success : InfoBarSeverity.Warning;
        AutomationVerification.Message = row.Verified
            ? "Read-only SYSTEM checks passed for the saved configuration. Upload permission is checked during an actual update."
            : "Verify SYSTEM before enabling this task. After editing and saving, verification is required again.";
        AutomationRunnerWarning.Message = row.RunnerWarning ?? "";
        AutomationRunnerWarning.IsOpen = row.RunnerWarning is not null;
        var running = row.Task?.Running == true;
        AutomationEdit.IsEnabled = !running;
        AutomationVerify.IsEnabled = row.Task is not null && !running;
        AutomationEnable.IsEnabled = row.Verified && row.Task is { Enabled: false } && !running;
        AutomationDisable.IsEnabled = row.Task?.Enabled == true;
        AutomationRun.IsEnabled = row.Verified && row.Task is { Enabled: true } && !running;
        AutomationStop.IsEnabled = running;
        AutomationDelete.IsEnabled = !running;
    }

    private async Task<bool> ConfirmDiscardAutomationAsync()
    {
        if (!AutomationEditorIsDirty) return true;
        if (dialogOpen) return false;
        return await AskAsync("Discard unsaved task changes?",
            "Your task changes have not been saved. Discard them and leave this form? Saved tasks will not be changed.",
            "Discard changes", "Keep editing") == ContentDialogResult.Primary;
    }

    private AutomationJob SelectedAutomationJob() => (AutomationJobs.SelectedItem as AutomationJobRow)?.Job
        ?? throw new InvalidOperationException("Select a saved task first.");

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

    private void AutomationEdit_Click(object sender, RoutedEventArgs args) => ShowAutomationEditor(SelectedAutomationJob());

    private void AutomationBack_Click(object sender, RoutedEventArgs args) => ShowAutomationList();

    private async void AutomationCancel_Click(object sender, RoutedEventArgs args)
    {
        if (!await ConfirmDiscardAutomationAsync()) return;
        if (editingAutomationId is not null && AutomationJobs.SelectedItem is AutomationJobRow)
            SetAutomationView(AutomationView.Details);
        else ShowAutomationList();
    }

    private async void AutomationJob_Changed(object sender, SelectionChangedEventArgs args)
    {
        if (loadingAutomation || AutomationJobs.SelectedItem is not AutomationJobRow) return;
        SetAutomationView(AutomationView.Details);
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
            : "Select a run to view its results. This task has no selected run.";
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
            SourceRepo = UsingLocalServer ? SourceRepoBox.Text.Trim()
                : settings.ServerProfiles.FirstOrDefault(profile => SameServer(profile.Server, connection.Server))?.SourceRepo ?? "",
            Frequency = AutomationFrequency.SelectedIndex == 1 ? "Weekly" : "Daily", DayOfWeek = AutomationDay.SelectedIndex,
            Hour = time.Hours, Minute = time.Minutes, RetentionDays = checked((int)AutomationRetention.Value),
            VersionMode = AutomationVersionMode.SelectedIndex switch
            {
                0 => "Append", 1 => "Overwrite", _ => throw new InvalidDataException("Choose Append or Overwrite for content version handling.")
            },
            VersionStatus = AutomationVersionStatus.SelectedIndex switch
            {
                0 => "In Development", 1 => "Active", _ => throw new InvalidDataException("Choose In Development or Active for uploaded version status.")
            },
            Applications = automationAppFields.Where(fields => fields.Selected.IsChecked == true).Select(fields => new AutomationApplication
            {
                AppId = fields.Definition.Id, ContentId = fields.ContentId.Length == 0 ? Guid.Empty.ToString() : fields.ContentId,
                Architecture = (string)fields.Architecture.SelectedItem, Language = fields.Definition.Localized ? (string)fields.Language.SelectedItem : ""
            }).ToList()
        };
        job.Validate(requireRunner: false);
        automationStore.ValidateJobName(job);
        if (await AskAsync(editingAutomationId is null ? "Create disabled task?" : "Save task changes?",
            $"Save '{job.Name}' for {job.ApplicationSummary}?\n\n{job.Schedule}. Keep completed runs for {job.RetentionDays} days.\n\n{job.VersionHandling}\n\nThis installs the headless runner under Program Files and creates/replaces a disabled SYSTEM task. Existing tasks are disabled on edit. No applications are uploaded until you verify, enable, and run the saved task.",
            editingAutomationId is null ? "Create task" : "Save changes") != ContentDialogResult.Primary) return;
        RecordPowerShellAction("ScheduledSave", new
        {
            id = job.Id, name = job.Name, job.Frequency, job.Hour, job.Minute,
            dayOfWeek = ((System.DayOfWeek)job.DayOfWeek).ToString()
        });
        await Task.Run(async () =>
        {
            AutomationEnvironment.SecureDirectory(automationStore.Root, readableByUsers: true);
            var scheduler = new AutomationTaskScheduler();
            job.RunnerPath = scheduler.InstallRunner(Path.Combine(AppContext.BaseDirectory, "Runner"));
            var managementDirectory = Path.Combine(automationStore.Root, "Management", Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(managementDirectory);
            using (var backend = new AutomationBackend(job, managementDirectory,
                text => File.AppendAllText(Path.Combine(managementDirectory, "activity.log"), text + Environment.NewLine), requireSystem: false))
            {
                await backend.VerifyEnvironmentAsync(token);
                foreach (var app in job.Applications)
                {
                    if (app.ContentId == Guid.Empty.ToString()) app.ContentId = await backend.ResolveAsync(app.Name, token);
                    await backend.CheckAsync(app, token);
                }
            }
            // Save the job before the task so a failure cannot leave the task bound to a runner the job file does not name.
            var previous = File.Exists(automationStore.JobPath(job.Id)) ? automationStore.LoadJob(job.Id) : null;
            automationStore.SaveJob(job);
            try { scheduler.Register(job, owner: previous); }
            catch (Exception exception)
            {
                try
                {
                    if (previous is null) File.Delete(automationStore.JobPath(job.Id));
                    else automationStore.RestoreJob(previous);
                }
                catch (Exception rollback)
                {
                    throw new InvalidOperationException($"{exception.Message}\nThe previous job file could not be restored: {rollback.Message}", exception);
                }
                throw;
            }
        }, token);
        await RefreshAutomationAsync(token);
        var rows = (IEnumerable<AutomationJobRow>)AutomationJobs.ItemsSource;
        loadingAutomation = true;
        try { AutomationJobs.SelectedItem = rows.SingleOrDefault(row => row.Job.Id == job.Id); }
        finally { loadingAutomation = false; }
        SetAutomationView(AutomationView.Details);
        await RefreshAutomationAsync(token);
        Notify("Task saved and disabled", "Verify SYSTEM access, then enable the task. App Settings were not saved or changed.", InfoBarSeverity.Success);
    });

    private async void AutomationVerify_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async token =>
    {
        RequireAutomationManagement();
        var job = SelectedAutomationJob();
        RecordPowerShellAction("ScheduledVerify", new { id = job.Id, name = job.Name });
        var run = await Task.Run(() => new AutomationTaskScheduler().VerifyAsync(job, automationStore, token), token);
        await RefreshAutomationAsync(token);
        if (run.Outcome != "Succeeded")
            throw new InvalidOperationException($"SYSTEM verification failed. {run.Error}\n{string.Join("\n", run.Applications.Where(app => app.Outcome == "Failed").Select(app => app.Summary))}");
        Notify("SYSTEM access verified", "Read-only checks passed. You can enable the saved task. Upload write permission will be verified during the first actual update.", InfoBarSeverity.Success);
    });

    private async Task ManageAutomationAsync(string powerShellAction, Action<AutomationTaskScheduler, AutomationJob> action, CancellationToken token)
    {
        RequireAutomationManagement();
        var job = SelectedAutomationJob();
        RecordPowerShellAction(powerShellAction, new { id = job.Id, name = job.Name });
        await Task.Run(() => action(new AutomationTaskScheduler(), job), token);
        await RefreshAutomationAsync(token);
    }

    private async void AutomationEnable_Click(object sender, RoutedEventArgs args) =>
        await ExecuteAsync(token => ManageAutomationAsync("ScheduledEnable", (scheduler, job) => scheduler.SetEnabled(job, true), token));
    private async void AutomationDisable_Click(object sender, RoutedEventArgs args) =>
        await ExecuteAsync(token => ManageAutomationAsync("ScheduledDisable", (scheduler, job) => scheduler.SetEnabled(job, false), token));
    private async void AutomationRun_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async token =>
    {
        var job = SelectedAutomationJob();
        if (await AskAsync("Run saved task?", $"Run '{job.Name}' now? Newer installers will be downloaded and uploaded.\n\n{job.VersionHandling}\n\nThis uses the saved application choices and version handling.", "Run now") == ContentDialogResult.Primary)
            await ManageAutomationAsync("ScheduledRun", (scheduler, saved) => scheduler.Run(saved), token);
    });
    private async void AutomationStop_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async token =>
    {
        var job = SelectedAutomationJob();
        if (await AskAsync("Stop scheduled update?", $"Stop '{job.Name}'? Completed updates remain. Stopping an upload can leave an incomplete version; review its run log and server content before retrying.", "Stop task") == ContentDialogResult.Primary)
            await ManageAutomationAsync("ScheduledStop", (scheduler, saved) => scheduler.Stop(saved), token);
    });
    private async void AutomationDelete_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(async token =>
    {
        RequireAutomationManagement();
        var job = SelectedAutomationJob();
        if (await AskAsync("Delete scheduled task?", $"Delete '{job.Name}' and its saved configuration? DeployR content and existing run logs are retained.", "Delete task") != ContentDialogResult.Primary) return;
        RecordPowerShellAction("ScheduledDelete", new { id = job.Id, name = job.Name });
        var warning = await Task.Run<string?>(() =>
        {
            var scheduler = new AutomationTaskScheduler();
            var tasks = scheduler.List();
            if (tasks.Any(task => task.Id == job.Id)) scheduler.Delete(job);
            File.Delete(automationStore.JobPath(job.Id));
            // A verification task left by an interrupted check would otherwise remain after its job is gone.
            if (!tasks.Any(task => task.Id == $"Verify-{job.Id}")) return null;
            try
            {
                scheduler.Delete(job, verification: true);
                return null;
            }
            catch (InvalidOperationException exception) { return exception.Message; }
        }, token);
        ShowAutomationList();
        await RefreshAutomationAsync(token);
        if (warning is not null)
            Notify("Verification task not removed", $"Remove 'Verify-{job.Id}' in Windows Task Scheduler ({AutomationTaskScheduler.FolderPath}). {warning}", InfoBarSeverity.Warning);
    });

    private async void AutomationOpenLogs_Click(object sender, RoutedEventArgs args) => await ExecuteAsync(_ =>
    {
        RequireAutomationManagement();
        if (!Directory.Exists(automationStore.Root)) throw new DirectoryNotFoundException("No automation logs yet. Create a task first.");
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
