namespace DeployRCompanion;

public static class ServerConnectionDiagnostics
{
    public static string Hostname(string server, string fallback) =>
        Uri.TryCreate(server, UriKind.Absolute, out var uri) && uri.Scheme is "http" or "https" && uri.Host.Length > 0
            ? uri.Host : fallback;

    public static string DescribeLocalService(string status) => status switch
    {
        "Stopped" => "The local DeployR service (DeployRService) is stopped and cannot accept connections. Start it in Windows Services, then select Connect.",
        "Paused" => "The local DeployR service (DeployRService) is paused. Resume it in Windows Services, then select Connect.",
        "Running" => "The local DeployR service (DeployRService) is running. A stopped service is not the cause; check the original connection error for authentication, certificate, URL, or network problems.",
        "StartPending" or "ContinuePending" => $"The local DeployR service (DeployRService) is starting or resuming ({status}). Wait for Running, then select Connect.",
        "StopPending" or "PausePending" => $"The local DeployR service (DeployRService) is stopping or pausing ({status}) and may not accept connections. Check Windows Services.",
        _ => throw new InvalidDataException($"The DeployRService status check returned an unexpected state: '{status}'.")
    };
}
