namespace DeployRCompanion;

public enum BootstrapValueKind { Text, Boolean, Number, Choice, Secret, TaskSequence }

public sealed record BootstrapVariableInfo(string Name, string Description, BootstrapValueKind Kind = BootstrapValueKind.Text,
    string[]? Choices = null, bool SetByDeployR = false)
{
    public override string ToString() => $"{Name} - {Description}";
}

/// <summary>
/// The variables listed in the DeployR 1.4 reference pages "Task Sequence variables", "Download and peering variables"
/// and "Configure Keyboard Language". Read-only variables (leading underscore) are listed but cannot be added.
/// </summary>
public static class BootstrapVariableCatalog
{
    public const string ReferenceUrl = "https://documentation.2pintsoftware.com/deployr/reference/task-sequence-variables";

    private static BootstrapVariableInfo Text(string name, string description) => new(name, description);
    private static BootstrapVariableInfo Flag(string name, string description) => new(name, description, BootstrapValueKind.Boolean);
    private static BootstrapVariableInfo Number(string name, string description) => new(name, description, BootstrapValueKind.Number);
    private static BootstrapVariableInfo Secret(string name, string description) => new(name, description, BootstrapValueKind.Secret);
    private static BootstrapVariableInfo Choice(string name, string description, params string[] choices) =>
        new(name, description, BootstrapValueKind.Choice, choices);

    private static readonly BootstrapVariableInfo[] Settable =
    [
        // Startup and task sequence selection
        Text("DeployRHost", "Address of the DeployR server"),
        Flag("ShowHosts", "Let the user choose when several DeployR servers are listed (1.4.2651.3300 or later)"),
        new("TSID", "Task sequence to start without asking", BootstrapValueKind.TaskSequence),
        Text("TaskSequenceFilter", "PowerShell filter for the task sequences offered, such as $_.Tags -contains 'Standard'"),
        Flag("Debug", "Open a PowerShell console as soon as Windows PE starts"),
        Text("ComputerName", "Name for the computer; random when not set"),
        Text("KeyboardLayoutPE", "Keyboard layout in Windows PE, as a language code"),
        Text("CustomWebUrl", "Web page shown before the task sequence starts; ignored when TSID is set"),
        Text("CustomUI", "Program to run before the task sequence starts"),
        Text("CustomUIArgs", "Arguments for the CustomUI program"),
        Choice("DeployRUITheme", "Color theme of the DeployR client", "light", "dark"),
        Number("ProgressTimeout", "Seconds before the final progress window closes; 300 when not set"),
        Choice("FinishAction", "What to do when the task sequence ends", "reboot", "shutdown", "logoff", "reseal", "resealshutdown"),
        Flag("EnableDebugger", "Task sequence debugger in the progress window (Enterprise); on when not set"),
        Flag("EnableTools", "Tools menu in the progress window; on when not set"),
        Flag("TSDebugMode", "Pause in the debugger after the current step"),
        Flag("UploadLogs", "Upload logs to the server at the end; on when not set"),
        Text("DeployRPowerPlan", "GUID of the power plan to use after the task sequence"),
        // Sign-in and network
        Text("Domain", "Default domain for Windows sign-in"),
        Text("DeployRAuthCertIssuer", "Issuer of the client certificate to use; the server setting takes precedence"),
        Flag("SkipInternetCheck", "Skip the check for a Wi-Fi sign-in page"),
        Text("SSID", "Wi-Fi network to join in Windows PE; also needs WifiPassword"),
        Secret("WifiPassword", "Password for the Wi-Fi network"),
        Text("DeployRProxy", "Proxy server address and port"),
        Text("DeployRProxyBypass", "Host names that bypass the proxy, separated by commas"),
        Text("DeployRProxyUser", "User name for the proxy server"),
        Secret("DeployRProxyPassword", "Password for the proxy server"),
        Text("DeployRUserName", "User name for downloads that need HTTP sign-in"),
        Secret("DeployRPassword", "Password for downloads that need HTTP sign-in"),
        Text("DeployRExtraHeaders", "Extra HTTP headers for downloads, as a JSON object"),
        Text("DeployRApiUrl", "2Pint cloud service address; change only when 2Pint support asks"),
        // Downloads
        Choice("Peering", "BranchCache peer-to-peer downloads; true when not set", "true", "false", "NoCache"),
        Number("DeployRDownloadRetryCount", "Retries for a failed download; 5 when not set"),
        Number("DeployRDownloadRetryDelay", "Seconds between download retries; 15 when not set"),
        Number("DeployRHttpTimeout", "HTTP timeout in milliseconds"),
        Number("DeployRTcpConnectTimeout", "Connection timeout in milliseconds"),
        // DeployR spells this name with a single "l" before "el".
        Number("DeployRParalellHttpStreams", "Parallel HTTP streams for one file"),
        Number("DeployRParallelLowThroughputThresholdMbps", "Speed in Mbps below which parallel streams are used"),
        Flag("DeployRDisableTlsValidation", "Skip checking the web server's certificate; lowers security"),
        Number("DeployRWebServiceTimeout", "Seconds to wait for the DeployR server; 300 when not set"),
        Number("DeployRRestRetryCount", "Attempts for a DeployR server call; 5 when not set"),
        Number("DeployRRestRetryDelay", "Seconds between DeployR server attempts; 15 when not set"),
        // BranchCache tuning
        Flag("DeployR_DLPeerRandomStart", "Start peering at a random point in the file; on when not set"),
        Flag("DeployR_DLFastAccessProtocol", "Download quickly from a few peers with the full file"),
        Flag("DeployR_DLPreCache", "Download content only to share it with peers"),
        Number("DeployR_DLCacheMaxCopies", "Local copies above which content is not cached"),
        Text("DeployR_DLAggressiveness", "Download tuning JSON supplied by 2Pint support"),
        Flag("DeployR_DLForeground", "Download at foreground priority; on when not set"),
        Number("DeployR_DLMaxConnections", "Parallel connections for a download; 23 when not set"),
        Number("DeployR_DLMaxParallelPCCRR", "Parallel requests to peers"),
        Number("DeployR_DLPCCRRTimeout", "Peer request timeout in milliseconds; 15000 when not set"),
        Number("DeployR_DLHttpTimeout", "Source download timeout in milliseconds; 30000 when not set"),
        Number("DeployR_DLPeerBlockMinTimeout", "Shortest time to avoid an unreachable peer, in milliseconds"),
        Number("DeployR_DLPeerBlockMaxTimeout", "Longest time to avoid an unreachable peer, in milliseconds"),
        // Windows and Linux settings, normally set in the task sequence
        Text("InputLocale", "Keyboard language for Windows, such as fr-FR"),
        Text("SystemLocale", "System language, such as fr-FR"),
        Text("UILanguage", "Display language, such as fr-FR"),
        Text("UserLocale", "Regional format, such as fr-FR"),
        Text("TimeZone", "Windows time zone name, such as Romance Standard Time"),
        Text("ProductKey", "Windows product key"),
        Text("HomePage", "Home page written to unattend.xml"),
        Secret("AdminPassword", "Local Administrator password; prefer the DeployR vault"),
        Text("JoinAccount", "Account that joins Linux devices to Active Directory"),
        Secret("JoinPassword", "Password for JoinAccount; prefer the DeployR vault"),
        Flag("RetainAutoLogon", "Keep the automatic sign-in settings at the end"),
        Text("MCCServer", "Microsoft Connected Cache server for updates"),
        Text("WSUSServer", "WSUS server address for updates")
    ];

    // Set while DeployR runs: a value in Bootstrap.json can be replaced or can confuse the client.
    private static readonly (string Source, string Names)[] Automatic =
    [
        ("Set by DeployR",
            "Anonymous DeployR_Process DeployRAuthAppID DeployRAuthDeviceFlow DeployRAuthTenantID DeployRAuthWindowsAuthentication DeployRClientVersion " +
            "DeployRCompletedSteps DeployRRoot DeployRServerType DeployRServerVersion DeployRTaskSequenceDescription DeployRTaskSequenceID " +
            "DeployRTaskSequenceName DeployRTaskSequenceVersionID DeployRTaskSequenceVersionNo DeployRToken DeployRUser DeployRUserRole " +
            "DeployRUserRoles001 DeployRUserTenantID DevelopmentMode GatherLocalOnly HasWifi Inline PSModulePath Script UUID WifiInterfaceCount WinPEBuildInfo"),
        ("Detected on the device",
            "Architecture AssetTag BaseBoardProduct Chassis CSPVersion DefaultGateway001 InOOBE IPAddress001 IPAddress002 iPXEWS_URL iPXEWS_TokenID " +
            "iPXEWS_UUIDGUID iPXEWS_RequestID iPXEWS_StatusID iPXEWS_ReportFlags IsDesktop IsLaptop IsMedia IsOnBattery IsPXE IsServer IsServerCoreOS " +
            "IsServerOS IsSFF IsTablet IsUEFI IsUSBMedia IsVM IsWindowsPE MACAddress001 Make MakeAlias Manufacturer Memory Model ModelAlias " +
            "OSCurrentBuild OSCurrentVersion OSSKU OSVersion PhysicalHostName ProcessorSpeed Product PXEURL SerialNumber SetupMode SupportsSLAT " +
            "SystemAlias SystemSKU VirtualMachineID VirtualMachineName"),
        ("Set by a task sequence step",
            "AutopilotProfile CaptureDisplayVersion CaptureEditionID CaptureProductName CaptureUBR CaptureVersion DISKnSECTORSIZE DriverPackCount " +
            "MessageBoxResult OpenSUSEInstalled OSDStartTime OSDTargetSystemDrive OSImage OSImageArchitecture OSImageBuild OSImageEditionID " +
            "OSImageLanguages OSImageName OSImageRelease OSImageUBR OSImageVersion ProcessorArchitecture RHELInstalled SMSTSRebootRequested " +
            "SMSTSRetryRequested SysprepCleaned TPMInitReboot UbuntuInstalled UpgradeCheck WindowsUpdateRetries WorkingDir"),
        ("Read-only in DeployR",
            "_Content-name _ContentFile-name _ContentMetadata-name _ContentVersionMetadata-name _ContinueMethod _DeployRContent _DeployRDebugLogging " +
            "_DeployRLogPath _DeployRProgress _DeployRState _DeployRTaskSequenceRun _Encrypt _LastActionSucceeded _LastActionRetCode _MediaType " +
            "_SequenceState _SMSTSLogPath _StifleRAgentID _StifleRNetworkID _StifleRMOMServers _StifleRRedLeaderBandwidth _StifleRBITSBandwidth " +
            "_StifleRDOBandwidth _StifleRInternetBandwidth _StifleRMOMBypassList _StifleRReportOnly _StifleRClientVersion _Suspended _Sysprepped " +
            "_TSIdentifier _UITSDebug _VariablePort _VariableSocket")
    ];

    public static IReadOnlyList<BootstrapVariableInfo> All { get; } =
    [
        .. Settable,
        .. Automatic.SelectMany(group => group.Names.Split(' ').Select(name => new BootstrapVariableInfo(name, group.Source, SetByDeployR: true)))
    ];

    public static BootstrapVariableInfo? Find(string name) =>
        All.FirstOrDefault(item => item.Name.Equals(name, StringComparison.OrdinalIgnoreCase));

    /// <summary>Secrets by name as well as by type, so custom variables such as "ApiToken" are masked too.</summary>
    public static bool IsSecret(string name) => Find(name)?.Kind == BootstrapValueKind.Secret || BootstrapFile.IsSecret(name);

    public static IEnumerable<BootstrapVariableInfo> Search(string text, IEnumerable<string> used, bool includeAutomatic)
    {
        var taken = used.ToHashSet(StringComparer.OrdinalIgnoreCase);
        var words = text.Split(' ', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        return All.Where(item => (includeAutomatic || !item.SetByDeployR) && !taken.Contains(item.Name) &&
            words.All(word => item.ToString().Contains(word, StringComparison.OrdinalIgnoreCase)));
    }
}
