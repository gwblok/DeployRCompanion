using System.Security.Principal;
using DeployRCompanion;

try
{
    if (args.Length != 2 || args[0] is not ("--run" or "--verify"))
        throw new ArgumentException("Usage: DeployRMarket.Runner.exe --run|--verify <job-id>");
    AutomationEnvironment.RequireAdministrator();
    AutomationEnvironment.RequireTrustedPath(Environment.ProcessPath!);
    if (!WindowsIdentity.GetCurrent().IsSystem)
        throw new UnauthorizedAccessException("Run this command through the SYSTEM scheduled task.");
    var store = new AutomationStore(AutomationEnvironment.DataRoot);
    AutomationEnvironment.RequireSecureData();
    AutomationStore.EnsureNoLinks(store.Root);
    var job = store.LoadJob(args[1]);
    if (!string.Equals(job.RunnerPath, Environment.ProcessPath, StringComparison.OrdinalIgnoreCase))
        throw new InvalidDataException("The job is bound to another runner installation. Save and verify it again.");
    using var timeout = new CancellationTokenSource(TimeSpan.FromMinutes(110));
    Console.CancelKeyPress += (_, e) => { e.Cancel = true; timeout.Cancel(); };
    return await new AutomationEngine(store).RunAsync(job, args[0] == "--verify", WindowsIdentity.GetCurrent().User!.Value,
        (directory, log) => new AutomationBackend(job, directory, log), timeout.Token);
}
catch (Exception exception)
{
    Console.Error.WriteLine(exception);
    try
    {
        AutomationEnvironment.RequireSecureData();
        if (Directory.Exists(AutomationEnvironment.DataRoot))
            File.AppendAllText(Path.Combine(AutomationEnvironment.DataRoot, "runner-errors.log"),
                $"{DateTimeOffset.Now:O} {exception}{Environment.NewLine}");
    }
    catch (Exception loggingException) { Console.Error.WriteLine($"Could not write runner diagnostics: {loggingException}"); }
    return 1;
}
