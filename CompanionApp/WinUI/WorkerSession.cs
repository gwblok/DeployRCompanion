using System.Diagnostics;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace DeployRCompanion;

public sealed class WorkerUnavailableException(string message) : IOException(message);

public sealed record DashboardCredentials(string Username, string Password);

public sealed class WorkerSession(string workerPath, string dataRoot, bool containProcessTree = false) : IDisposable
{
    private readonly AutomationProcessJob? processJob = containProcessTree ? new AutomationProcessJob() : null;
    private Process? process;
    private readonly StringBuilder diagnostics = new();
    private readonly object outputLock = new();
    private bool running;

    public async Task<WorkerResult> RunAsync(string action, object request, string passcode, bool resetConnection,
        IProgress<string> progress, CancellationToken cancellationToken, DashboardCredentials? dashboardCredentials = null)
    {
        if (running) throw new InvalidOperationException("Another companion operation is already running.");
        running = true;
        try
        {
            var run = Path.Combine(dataRoot, "Runs", $"{DateTime.Now:yyyyMMdd-HHmmss}-{Guid.NewGuid():N}");
            Directory.CreateDirectory(run);
            await File.WriteAllTextAsync(Path.Combine(run, "request.json"),
                JsonSerializer.Serialize(request, CompanionJson.Options), cancellationToken);
            Start();
            lock (outputLock) diagnostics.Clear();
            var command = JsonSerializer.Serialize(new { action, workDirectory = run, passcode, resetConnection, dashboardCredentials });
            await process!.StandardInput.WriteLineAsync(command.AsMemory(), cancellationToken);
            await process.StandardInput.FlushAsync(cancellationToken);
            var completionPath = Path.Combine(run, "completion.json");
            var activityPath = Path.Combine(run, "activity.log");
            var trace = new CommandTraceReader(Path.Combine(run, "commands.log"), action);
            var traced = false;
            void PublishTrace()
            {
                var fresh = trace.ReadNew();
                if (fresh.Count == 0) return;
                traced = true;
                CommandTraceHub.Publish(fresh);
            }
            try
            {
                while (!File.Exists(completionPath))
                {
                    cancellationToken.ThrowIfCancellationRequested();
                    if (process.HasExited)
                        throw new WorkerUnavailableException($"The PowerShell worker exited. {RecentOutput()}");
                    await ReportActivityAsync(activityPath, progress, cancellationToken);
                    PublishTrace();
                    await Task.Delay(200, cancellationToken);
                }
                await ReportActivityAsync(activityPath, progress, cancellationToken);
                PublishTrace();
            }
            catch (Exception exception) when (traced)
            {
                var text = exception is OperationCanceledException ? "Cancelled." : $"Stopped: {exception.Message}";
                CommandTraceHub.Publish([new CommandTraceEntry(DateTimeOffset.Now, "Result", text, "", action)]);
                throw;
            }
            var completion = JsonSerializer.Deserialize<WorkerCompletion>(
                await File.ReadAllTextAsync(completionPath, cancellationToken), CompanionJson.Options)
                ?? throw new InvalidDataException("The worker returned an empty completion.");
            if (traced)
                CommandTraceHub.Publish([new CommandTraceEntry(DateTimeOffset.Now, "Result",
                    completion.Success ? "Completed." : $"Failed: {completion.ErrorMessage}", "", action)]);
            JsonObject? result = null;
            if (completion.Success)
            {
                result = JsonNode.Parse(await File.ReadAllTextAsync(Path.Combine(run, "result.json"), cancellationToken)) as JsonObject
                    ?? throw new InvalidDataException("The worker returned an invalid result.");
            }
            return new WorkerResult(run, completion, result);
        }
        finally { running = false; }
    }

    private void Start()
    {
        if (process is { HasExited: false }) return;
        process?.Dispose();
        if (!File.Exists(workerPath)) throw new FileNotFoundException("The portable app's Worker folder is missing. Copy the complete release folder.", workerPath);
        var powerShell = containProcessTree ? AutomationEnvironment.PowerShellPath : "pwsh.exe";
        if (containProcessTree) AutomationEnvironment.RequireTrustedPath(powerShell);
        var info = new ProcessStartInfo(powerShell)
        {
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardInputEncoding = new UTF8Encoding(false),
            StandardOutputEncoding = WorkerOutput.ConsoleEncoding,
            StandardErrorEncoding = WorkerOutput.ConsoleEncoding
        };
        foreach (var argument in new[] { "-NoLogo", "-NoProfile", "-NonInteractive", "-File", workerPath, "-Action", "Session", "-WorkDirectory", dataRoot })
            info.ArgumentList.Add(argument);
        process = new Process { StartInfo = info };
        process.OutputDataReceived += CaptureOutput;
        process.ErrorDataReceived += CaptureOutput;
        try
        {
            if (!process.Start()) throw new WorkerUnavailableException("Could not start the PowerShell worker.");
            processJob?.Add(process);
        }
        catch (Exception exception) when (exception is System.ComponentModel.Win32Exception or InvalidOperationException or WorkerUnavailableException)
        {
            // Never leave a half-started process behind; the next call would otherwise hit HasExited on it.
            try { if (!process.HasExited) process.Kill(entireProcessTree: true); } catch (InvalidOperationException) { }
            process.Dispose();
            process = null;
            if (exception is WorkerUnavailableException) throw;
            throw new WorkerUnavailableException(exception is System.ComponentModel.Win32Exception
                ? $"PowerShell 7 (pwsh.exe) could not start. Install PowerShell 7 and check PATH. {exception.Message}"
                : $"The PowerShell worker could not be started. {exception.Message}");
        }
        process.BeginOutputReadLine();
        process.BeginErrorReadLine();
    }

    private void CaptureOutput(object sender, DataReceivedEventArgs args)
    {
        if (args.Data is null) return;
        lock (outputLock)
        {
            diagnostics.AppendLine(WorkerOutput.Plain(args.Data));
            if (diagnostics.Length > 32768) diagnostics.Remove(0, diagnostics.Length - 32768);
        }
    }

    private string RecentOutput()
    {
        lock (outputLock) return diagnostics.ToString();
    }

    private async Task ReportActivityAsync(string path, IProgress<string> progress, CancellationToken cancellationToken)
    {
        var text = "";
        if (File.Exists(path))
        {
            await using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            using var reader = new StreamReader(stream);
            text = await reader.ReadToEndAsync(cancellationToken);
        }
        var output = RecentOutput();
        if (text.Length > 0 || output.Length > 0)
            progress.Report(text + Environment.NewLine + output);
    }

    public void Stop()
    {
        if (process is null) return;
        if (!process.HasExited)
        {
            // End only this worker; do not terminate its sign-in browser or other PowerShell sessions.
            process.Kill();
            if (!process.WaitForExit(5000)) throw new IOException("The companion worker did not exit after cancellation.");
        }
        process.Dispose();
        process = null;
    }

    public void Dispose()
    {
        // Dispose often runs while a cancellation is propagating; a failed stop must not replace that exception.
        // Disposing the process job (when present) still terminates the contained worker tree.
        try { Stop(); }
        catch (Exception exception) when (exception is IOException or InvalidOperationException or System.ComponentModel.Win32Exception) { }
        finally { processJob?.Dispose(); }
    }
}
