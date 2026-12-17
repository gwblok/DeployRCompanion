using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace DeployRCompanion;

public sealed partial class MainWindow
{
    private const string CompanionUpdateOperation = "DeployR Companion update check";

    private void ShowCompanionVersion()
    {
        TitleBarVersion.Text = CompanionUpdate.IsDevelopmentBuild ? "Development build" : $"v{CompanionUpdate.CurrentDisplay}";
        ToolTipService.SetToolTip(TitleBarVersion, CompanionUpdate.Description);
    }

    // Runs on every launch without blocking other work. Failures are logged and never interrupt the person.
    private async Task CheckCompanionUpdateAsync()
    {
        if (CompanionUpdate.IsDevelopmentBuild)
        {
            CommandTraceHub.Publish([new CommandTraceEntry(DateTimeOffset.Now, "Note",
                "Skipped the GitHub update check: this development build has no release version.", "", CompanionUpdateOperation)]);
            return;
        }
        var current = CompanionUpdate.CurrentDisplay;
        CommandTraceHub.Publish([
            new CommandTraceEntry(DateTimeOffset.Now, "Command", $"$release = Invoke-RestMethod -Uri '{CompanionUpdate.LatestReleaseApi}'",
                "Ask GitHub for the newest published DeployR Companion release. GitHub leaves out drafts and preview releases.", CompanionUpdateOperation),
            new CommandTraceEntry(DateTimeOffset.Now, "Command", $"([version]$release.tag_name.TrimStart('v')) -gt [version]'{current}'",
                "Compare that release with the version running now. True means an update is available.", CompanionUpdateOperation)
        ]);
        string result;
        try
        {
            var release = await CompanionUpdate.GetLatestAsync(CancellationToken.None);
            if (closing) return;
            if (release is null) result = "No DeployR Companion release is published on GitHub yet.";
            else if (CompanionUpdate.IsNewer(release, CompanionUpdate.CurrentVersion))
            {
                ShowCompanionUpdate(release);
                result = $"DeployR Companion {release.DisplayVersion} is available on GitHub. This is {current}.";
            }
            else result = $"DeployR Companion {current} is up to date. The latest GitHub release is {release.DisplayVersion}.";
        }
        catch (Exception exception)
        {
            // Any failure is only reported: the check is informational and must never interrupt startup.
            var reason = exception is OperationCanceledException ? "GitHub did not answer within 15 seconds." : exception.Message;
            result = $"WARNING: The DeployR Companion update check did not complete: {reason}";
        }
        if (closing) return;
        // Recorded in the PowerShell console only: running operations replace the activity log text.
        CommandTraceHub.Publish([new CommandTraceEntry(DateTimeOffset.Now, "Result", result, "", CompanionUpdateOperation)]);
    }

    private void ShowCompanionUpdate(CompanionRelease release)
    {
        CompanionUpdateBanner.Title = $"DeployR Companion {release.DisplayVersion} is available";
        CompanionUpdateBanner.Message = $"You are running {CompanionUpdate.CurrentDisplay}. To update, close Companion and extract the new ZIP " +
            $"over {AppContext.BaseDirectory.TrimEnd(Path.DirectorySeparatorChar)}. Settings and ProgramData are kept.";
        CompanionUpdateNotes.NavigateUri = release.ReleasePage;
        CompanionUpdateDownload.NavigateUri = release.Download;
        CompanionUpdateDownload.Visibility = release.Download is null ? Visibility.Collapsed : Visibility.Visible;
        CompanionUpdateBanner.IsOpen = true;
    }
}
