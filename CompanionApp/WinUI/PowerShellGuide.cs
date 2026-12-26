using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.ApplicationModel.DataTransfer;

namespace DeployRCompanion;

public sealed partial class MainWindow
{
    private readonly StringBuilder powerShellHistory = new();
    private string currentPageTag = "home";

    private string examplesText = "";
    private string examplesStatus = "";

    private void LoadPowerShellGuidePage(string? tag)
    {
        currentPageTag = tag ?? "home";
        powerShellHistory.Clear();
        examplesText = PowerShellGuideCatalog.ForPage(
            currentPageTag, settings.Server, settings.ModulePath, settings.DashboardUrl);
        examplesStatus = "Standalone PowerShell examples for this section. Review placeholders and warnings before running.";
        consoleWindow?.SetExamples(examplesText, examplesStatus);
    }

    private void RecordPowerShellAction(string action, object request)
    {
        var entry = PowerShellGuideCatalog.ForAction(action, request, settings.Server, settings.ModulePath);
        AppendPowerShellEntry(entry.Title, entry.Script, entry.Note);
    }

    private void RecordPowerShellStep(string key)
    {
        var entry = PowerShellGuideCatalog.ForStep(key, settings.Server, settings.ModulePath, settings.DashboardUrl);
        AppendPowerShellEntry(entry.Title, entry.Script, entry.Note);
    }

    private void AppendPowerShellEntry(string title, string script, string note)
    {
        if (string.IsNullOrWhiteSpace(script)) return;
        if (powerShellHistory.Length > 0) powerShellHistory.AppendLine();
        powerShellHistory.AppendLine($"# {DateTime.Now:HH:mm:ss} - {title}");
        if (!string.IsNullOrWhiteSpace(note))
            powerShellHistory.AppendLine($"# Note: {note}");
        powerShellHistory.AppendLine(script.Trim());
        if (powerShellHistory.Length > 30000)
            powerShellHistory.Remove(0, powerShellHistory.Length - 30000);
        examplesText = PowerShellGuideCatalog.ForPage(
            currentPageTag, settings.Server, settings.ModulePath, settings.DashboardUrl) +
            Environment.NewLine + Environment.NewLine + "# Recent action equivalents" + Environment.NewLine +
            powerShellHistory;
        examplesStatus = "Examples only; the Live tab shows what Companion actually ran. Passcodes, tokens, and Dashboard credentials are omitted.";
        consoleWindow?.SetExamples(examplesText, examplesStatus);
    }

    private PowerShellConsoleWindow? consoleWindow;

    // One PowerShell window: examples for the current page plus the live commands Companion runs.
    private void PowerShellGuideToggle_Click(object sender, RoutedEventArgs args)
    {
        if (consoleWindow is not null)
        {
            consoleWindow.Activate();
            return;
        }
        consoleWindow = new PowerShellConsoleWindow(Root.RequestedTheme, examplesText, examplesStatus);
        consoleWindow.Closed += (_, _) => consoleWindow = null;
        consoleWindow.Activate();
    }
}

internal static class PowerShellGuideCatalog
{
    internal sealed record Entry(string Title, string Script, string Note = "");

    // PowerShell treats the typographic single quotes as quote characters too, so each must be doubled inside a literal string.
    internal static string Quote(string value) => "'" + System.Text.RegularExpressions.Regex.Replace(value, "['\u2018\u2019\u201A\u201B]", "$0$0") + "'";

    private static JsonObject ToJson(object request) =>
        JsonSerializer.SerializeToNode(request, request.GetType(), CompanionJson.Options) as JsonObject ?? [];

    private static string GetString(JsonObject request, string name, string fallback = "") =>
        request[name] is JsonValue value && value.TryGetValue<string>(out var result) ? result : fallback;

    private static string Connection(string server, string modulePath) =>
        $"$server = {Quote(server)}\n" +
        $"$modulePath = {Quote(modulePath)}\n" +
        "Import-Module -Name $modulePath -ErrorAction Stop\n" +
        "Connect-DeployR -Url $server -Passcode (Read-Host 'DeployR passcode' -MaskInput)";

    internal static string ForPage(string tag, string server, string modulePath, string dashboardUrl)
    {
        var connected = Connection(server, modulePath);
        var sample = tag switch
        {
            "home" =>
                "Get-DeployRMetadata -Type ContentItem | Select-Object name, contentItemPurpose, contentItemType",
            "steps" =>
                "Get-DeployRMetadata -Type StepDefinition | Select-Object id, name, readOnly",
            "step-builder" =>
                "Import-DeployRStepDefinition -SourceFile '<StepBuilder folder>\\<step>\\Import\\<step-guid>.json'\n" +
                "Get-DeployRMetadata -Type StepDefinition | Where-Object readOnly -ne $true | Select-Object id, name, typeName",
            "applications" =>
                "$item = Get-DeployRApplication | Where-Object name -eq 'Example application'\n" +
                "if ($item) { $item.versions | Select-Object versionNo, status, description, tags }",
            "winget" =>
                "Import-Module Microsoft.WinGet.Client -ErrorAction Stop\n" +
                "Find-WinGetPackage -Query 'example' -Source winget -Count 20",
            "office" =>
                "$item = Get-DeployRApplication | Where-Object name -eq 'Microsoft Office 365'\n" +
                "if ($item) { $item.versions | Select-Object versionNo, status, description }\n" +
                "# Office Deployment Tool download and local package preparation are separate steps.",
            "tasks" =>
                "Get-DeployRTaskSequence | Select-Object id, name",
            "driver-packs" =>
                "Get-DeployRDriverPack | Where-Object name -like 'Driver Pack - * - WinPE' |\n" +
                "    ForEach-Object { Get-DeployRDriverPackVersion -ContentItemId $_.id -Status Any } |\n" +
                "    Select-Object name, versionNo, status, description, contentSize",
            "stifler-application" =>
                "Get-DeployRApplication | Where-Object name -like '*StifleR*' | Select-Object id, name",
            "server-steps" =>
                "Get-DeployRMetadata -Type StepDefinition | Where-Object readOnly -ne $true | Select-Object id, name, typeName",
            "server-content" =>
                "Get-DeployRMetadata -Type ContentItem | Select-Object id, name, contentItemType, contentItemPurpose",
            "server-boot" =>
                "Get-DeployRMetadata -Type BootImage | Where-Object { $_.platform -eq 'Windows' -and $_.architecture -eq 'x64' } | Select-Object id, name, status, lastGeneratedStatus",
            "server-edit" =>
                "$item = Get-DeployRMetadata -Type ContentItem -Id '<content-item-guid>'\n" +
                "$item.tags = @('ExampleTag')\n" +
                "Set-DeployRMetadata -Type ContentItem -Object $item",
            "scheduled" =>
                "Get-ScheduledTask -TaskPath '\\DeployR Companion\\' | ForEach-Object {\n" +
                "    $info = Get-ScheduledTaskInfo -TaskName $_.TaskName -TaskPath $_.TaskPath\n" +
                "    [pscustomobject]@{ TaskName = $_.TaskName; State = $_.State; NextRun = $info.NextRunTime }\n" +
                "}\n# Companion registers tasks as SYSTEM and uses DeployRCompanion.Runner.exe --run <job-id>.",
            "scripts" =>
                "# Scripts are not currently imported by Companion.\n" +
                "# Browse the DeployR Companion Scripts repository and run a reviewed script separately.",
            "full-backup" =>
                "# Server backups are local-server maintenance. Review the service interruption before proceeding.\n" +
                "$settings = Get-ItemProperty -LiteralPath 'HKLM:\\SOFTWARE\\2Pint Software\\DeployR\\GeneralSettings' -ErrorAction Stop\n" +
                "$contentRoot = if ($settings.ContentLocation) { [Environment]::ExpandEnvironmentVariables($settings.ContentLocation) } else { Join-Path $env:ProgramData '2Pint Software\\DeployR' }\n" +
                "[pscustomobject]@{ DatabaseType = $settings.SqlConnectionBy; ContentRoot = $contentRoot }\n" +
                "Get-Service -Name 'DeployRService' -ErrorAction Stop | Select-Object Name, Status\n" +
                "# DeployR database and registry are always backed up; content and other local products are optional.",
            "transfer" =>
                "Export-DeployRContentItem -Id '<content-item-guid>' -DestinationFolder 'C:\\DeployRExport' -Compressed\n" +
                "# Use the matching DeployR export/import cmdlets for task sequences and step definitions.",
            "troubleshooting-prerequisites" =>
                "$server = (Get-ItemProperty -LiteralPath 'HKLM:\\SOFTWARE\\2Pint Software\\DeployR\\GeneralSettings').ClientURL\n" +
                "$serverHost = ([uri]$server).DnsSafeHost\n" +
                "Test-NetConnection -ComputerName $serverHost -Port 7281\n" +
                "Get-Service -Name 'DeployRService' -ErrorAction SilentlyContinue",
            "troubleshooting-databases" =>
                "$settings = Get-ItemProperty -LiteralPath 'HKLM:\\SOFTWARE\\2Pint Software\\DeployR\\GeneralSettings'\n" +
                "Get-ChildItem -Path Cert:\\LocalMachine\\My | Where-Object Thumbprint -eq $settings.CertificateThumbprint |\n" +
                "    Select-Object Subject, NotAfter, HasPrivateKey",
            "troubleshooting-boot" =>
                "Get-DeployRMetadata -Type BootImage | Where-Object { $_.platform -eq 'Windows' -and $_.architecture -eq 'x64' } |\n" +
                "    Select-Object name, status, lastGeneratedStatus, relativePath",
            "troubleshooting-events" =>
                "$start = (Get-Date).AddDays(-3)\n" +
                "$logs = Get-WinEvent -ListLog 'TwoPintSoftware-*' -ErrorAction SilentlyContinue | Where-Object RecordCount\n" +
                "Get-WinEvent -FilterHashtable @{ LogName = $logs.LogName; Level = 1, 2, 3; StartTime = $start } -MaxEvents 2000 -ErrorAction SilentlyContinue |\n" +
                "    Group-Object LogName, Id | Sort-Object Count -Descending | Select-Object Count, Name\n" +
                "Get-WinEvent -FilterHashtable @{ LogName = 'Application'; ProviderName = '.NET Runtime', 'Application Error'; Level = 1, 2, 3; StartTime = $start } -ErrorAction SilentlyContinue |\n" +
                "    Select-Object TimeCreated, ProviderName, Id, LevelDisplayName",
            "troubleshooting-platformr" =>
                "$api = (Get-ItemProperty -LiteralPath 'HKLM:\\SOFTWARE\\2Pint Software\\DeployR\\GeneralSettings').StifleRServerApiUrl.TrimEnd('/') + '/api'\n" +
                "Invoke-RestMethod -Uri \"$api/license/\" -UseDefaultCredentials | Select-Object name, type, expirationDate, nodes\n" +
                "Invoke-RestMethod -Uri \"$api/infrastructureService\" -UseDefaultCredentials |\n" +
                "    Select-Object friendlyName, hostname, type, status, online, heartbeatDate\n" +
                "# Status 50 means approved. PlatformR is the upcoming name for the StifleR core services.",
            "deployment-logs" =>
                "$settings = Get-ItemProperty -LiteralPath 'HKLM:\\SOFTWARE\\2Pint Software\\DeployR\\GeneralSettings'\n" +
                "$contentRoot = if ($settings.ContentLocation) { [Environment]::ExpandEnvironmentVariables($settings.ContentLocation) } else { Join-Path $env:ProgramData '2Pint Software\\DeployR' }\n" +
                "Get-ChildItem -LiteralPath (Join-Path $contentRoot 'Logs') -Filter '*.zip' | Where-Object Name -Match '^\\d{8}_\\d{6}_.+\\.zip$' |\n" +
                "    Sort-Object Name -Descending | Select-Object Name, Length, LastWriteTime\n" +
                "# Extract a log ZIP, then read its deployment results.\n" +
                "$folder = Read-Host 'Folder with the extracted DeployR logs'\n" +
                "$steps = Join-Path $folder 'DeployR-StepResults.json'\n" +
                "$downloads = Join-Path $folder 'DeployR-DownloadStats.json'\n" +
                "$log = Join-Path $folder 'DeployR.log'\n" +
                "# DeployR.log is the fullest record: each step, its result, restarts, and the final return code (times are UTC).\n" +
                "if (Test-Path -LiteralPath $log) {\n" +
                "    Select-String -LiteralPath $log -Pattern 'Executing |Step result:|Final return code' | ForEach-Object {\n" +
                "        if ($_.Line -match '<!\\[LOG\\[(.*?)\\]LOG\\]!><time=\"([^.]+)') { '{0}  {1}' -f $Matches[2], $Matches[1] }\n" +
                "    }\n" +
                "}\n" +
                "if (Test-Path -LiteralPath $steps) { (Get-Content -LiteralPath $steps -Raw | ConvertFrom-Json).Steps | Select-Object StepName, State, StartTime, EndTime, ReturnCode }\n" +
                "if (Test-Path -LiteralPath $downloads) { (Get-Content -LiteralPath $downloads -Raw | ConvertFrom-Json).Contents | Select-Object ContentName, TotalBytes, ElapsedSeconds, SpeedMbps, Retries }\n" +
                "if (-not ((Test-Path -LiteralPath $log) -or (Test-Path -LiteralPath $steps) -or (Test-Path -LiteralPath $downloads))) { throw 'No DeployR deployment logs found.' }",
            "osd-history" =>
                "# Companion saves one JSON summary and one log ZIP for each collected deployment.\n" +
                "$history = Join-Path $env:ProgramData 'DeployRCompanion\\OSDHistory'\n" +
                "$runs = Get-ChildItem -LiteralPath $history -Filter '*.json' | ForEach-Object { Get-Content -LiteralPath $_.FullName -Raw | ConvertFrom-Json }\n" +
                "$runs | Group-Object status | Select-Object Name, Count\n" +
                "$runs | Sort-Object collected -Descending | Select-Object computerName, collected, taskSequence, status, seconds, totalBytes, peerBytes, startedBy",
            "product-updates" =>
                "Get-Service | Where-Object DisplayName -Like '*2Pint*' | Select-Object Name, Status, StartType\n" +
                "# Companion offers 2Pint product ZIPs saved in this folder as upgrades, and copies newer ZIPs from your Downloads folder into it.\n" +
                "Get-ChildItem -LiteralPath (Join-Path $env:ProgramData 'DeployRCompanion\\ProductZips') -Filter '*.zip' -ErrorAction SilentlyContinue | Select-Object Name, Length, LastWriteTime\n" +
                "# Review vendor release notes and verify backups before installing server updates.",
            "support" =>
                "Get-Module -ListAvailable DeployR.Utility | Select-Object Name, Version, Path\n" +
                "Get-Command -Module DeployR.Utility | Sort-Object Name",
            "settings" =>
                "Get-ItemProperty -LiteralPath 'HKLM:\\SOFTWARE\\2Pint Software\\DeployR\\GeneralSettings' |\n" +
                "    Select-Object ClientURL, DashboardURL, ContentLocation\n" +
                "# Companion's UI preferences and saved profiles are local app settings, not DeployR cmdlets.",
            _ =>
                "# This section is planned and has no Companion action yet."
        };
        var title = tag switch
        {
            "home" => "Home and server overview",
            "steps" => "Step definitions",
            "step-builder" => "Step builder",
            "applications" => "Applications",
            "winget" => "WinGet applications",
            "office" => "Office",
            "tasks" => "Task sequences",
            "driver-packs" => "WinPE driver packs",
            "stifler-application" => "StifleR application",
            "server-steps" => "Custom step definitions",
            "server-content" => "Content items",
            "server-boot" => "Windows x64 boot images",
            "server-edit" => "Bulk edit content",
            "scheduled" => "Scheduled tasks",
            "scripts" => "Scripts",
            "full-backup" => "Server backup",
            "transfer" => "Server transfer",
            "troubleshooting-prerequisites" => "Troubleshooting - Prerequisites",
            "troubleshooting-databases" => "Troubleshooting - Databases & certificates",
            "troubleshooting-boot" => "Troubleshooting - Boot images & content",
            "troubleshooting-events" => "Troubleshooting - Event logs",
            "deployment-logs" => "Deployment analysis",
            "osd-history" => "OSD history",
            "troubleshooting-platformr" => "Troubleshooting - PlatformR Status",
            "product-updates" => "Product updates",
            "support" => "Support",
            "settings" => "Settings",
            _ => "DeployR Companion"
        };
        var local = tag is "winget" or "scheduled" or "full-backup" or "product-updates" or "settings" or
            "troubleshooting-prerequisites" or "troubleshooting-databases" or "troubleshooting-events" or "troubleshooting-platformr" or
            "deployment-logs" or "osd-history";
        var prefix = local
            ? $"# PowerShell example for {title}.\n# Review the target computer and required privileges before running.\n"
            : $"# PowerShell example for {title}.\n# This is a separate example; running it does not operate Companion.\n{connected}\n\n";
        if (tag == "office" && !string.IsNullOrWhiteSpace(dashboardUrl))
            prefix += $"# Companion's Office workflow also uses its configured Dashboard: {Quote(dashboardUrl)}.\n";
        return prefix + sample;
    }

    internal static Entry ForAction(string action, object requestObject, string configuredServer, string modulePath)
    {
        var request = ToJson(requestObject);
        var server = GetString(request, "server", configuredServer);
        var id = GetString(request, "contentId");
        var section = GetString(request, "section");
        var name = GetString(request, "name", "Example application");
        var script = action switch
        {
            "Connect" => Connection(server, modulePath),
            "Refresh" =>
                "$catalogUri = 'https://raw.githubusercontent.com/gwblok/DeployRCompanion/main/StepDefinitions/StepDefinitions.json'\n" +
                "Invoke-RestMethod -Uri $catalogUri -TimeoutSec 60",
            "ClientInfo" =>
                $"$modulePath = {Quote(GetString(request, "modulePath", modulePath))}\n" +
                "Import-Module -Name $modulePath -ErrorAction Stop\n" +
                "Get-Module DeployR.Utility | Select-Object Name, Version, Path\n" +
                "Get-Command -Module DeployR.Utility | Select-Object -First 10 Name",
            "SetupClient" =>
                "# Companion downloads and extracts the official DeployR client WIM locally using Windows imaging APIs.\n" +
                "# This is a local administrator operation; the copied WIM and staging folders are managed by Companion.",
            "Inventory" => InventoryCommand(section, id),
            "EditInventory" => "Get-DeployRMetadata -Type ContentItem | ForEach-Object {\n" +
                               "    Get-DeployRMetadata -Type ContentItem -Id $_.id\n}",
            "DeleteContent" => DeleteCommand(GetString(request, "contentId"), GetString(request, "name")),
            "EditContent" => EditCommand(request),
            "Preflight" => "Get-DeployRMetadata -Type StepDefinition | Select-Object id, name\n" +
                           "Get-DeployRMetadata -Type ContentItem | Select-Object id, name\n" +
                           "# Review source definitions and referenced content before importing.",
            "Import" => "Import-DeployRStepDefinition -SourceFile '<reviewed-step-definition.json>'\n" +
                        "# Import referenced content separately when it is not already present.",
            "StepBuilderCheck" => "Get-DeployRMetadata -Type StepDefinition | Select-Object id, name, readOnly",
            "StepBuilderPublish" =>
                (GetString(request, "expectedAction") == "Update"
                    ? $"$definition = Get-Content -LiteralPath {Quote(GetString(request, "sourceFile"))} -Raw | ConvertFrom-Json\nSet-DeployRMetadata -Type StepDefinition -Object $definition"
                    : $"Import-DeployRStepDefinition -SourceFile {Quote(GetString(request, "sourceFile"))}"),
            "TaskSequenceRefreshScan" =>
                "Get-DeployRMetadata -Type TaskSequence | ForEach-Object {\n" +
                "    Get-DeployRMetadata -Type TaskSequence -Id $_.id -Export\n}\n" +
                "# Read-only. Compares each step made from a catalog step definition with that definition on the server.",
            "TaskSequenceRefreshApply" =>
                "$version = '<task-sequence version JSON with refreshed scripts>'\n" +
                "Invoke-DeployRRestMethod -RelativeUri '/v1/TaskSequence/<id>/Versions/<versionNo>' -Method PUT -Body $version\n" +
                "# Companion backs up each task sequence first, reads every saved version back, and restores it if it differs.",
            "OfficeStatus" or "ApplicationStatus" =>
                $"Get-DeployRApplication | Where-Object name -eq {Quote(name)} | ForEach-Object {{ $_.versions | Select-Object versionNo, status, description, tags }}",
            "OfficeCheck" or "ApplicationCheck" or "StifleRClientCheck" =>
                $"Get-DeployRApplication | Where-Object name -eq {Quote(name)} | Select-Object id, name, versions",
            "WinGetCheck" =>
                "# Companion checks the package ID, item name, existing versions, and architecture before publishing.\n" +
                $"Get-DeployRMetadata -Type ContentItem | Where-Object name -eq {Quote(name)}",
            "WinGetUpload" =>
                "# Companion verifies the installer hash, captures a local WIM, rechecks the item, and appends an In Development version.\n" +
                "# See the Live tab for the actual DeployR.Utility commands.",
            "ApplicationUpload" => UploadCommand(request, "application"),
            "DashboardApplicationUpload" =>
                "# This operation uploads through the StifleR Dashboard API, not DeployR.Utility.\n" +
                "# Companion's Dashboard credentials and tokens are intentionally omitted.\n" +
                "# Use the Dashboard's supported upload/API workflow; do not substitute DeployR Utility calls.",
            "OfficeUpload" => UploadCommand(request, "Office"),
            "StifleRClientUpload" => UploadCommand(request, "StifleR Client"),
            "WinPEDriverStatus" =>
                "Get-DeployRDriverPack | Where-Object name -in 'Driver Pack - HP - WinPE', 'Driver Pack - Dell - WinPE', 'Driver Pack - Panasonic - WinPE', 'Driver Pack - Lenovo - WinPE' |\n" +
                "    ForEach-Object { Get-DeployRDriverPackVersion -ContentItemId $_.id -Status Any } |\n" +
                "    Select-Object name, versionNo, status, description, lastModifiedDate, contentSize\n" +
                "# Read-only. Companion reads the pack version from descriptions it wrote when publishing.",
            "WinPEDriverCheck" =>
                "Get-DeployRDriverPack | Select-Object id, name, versions",
            "WinPEDriverPrepare" =>
                "# Download and extract the selected vendor's WinPE pack to a reviewed staging folder.\n" +
                "Get-ChildItem -LiteralPath '<prepared-driver-folder>' -Filter '*.inf' -Recurse | Select-Object -First 10 FullName",
            "WinPEDriverPublish" => UploadCommand(request, "WinPE driver pack"),
            "TransferInventory" =>
                "Get-DeployRTaskSequence | Select-Object id, name\n" +
                "Get-DeployRMetadata -Type ContentItem | Select-Object id, name\n" +
                "Get-DeployRMetadata -Type StepDefinition | Select-Object id, name",
            "TransferPrepare" =>
                "# Review the selected task sequences, content items, step definitions, and dependencies.\n" +
                "Export-DeployRContentItem -Id '<content-item-guid>' -DestinationFolder 'C:\\DeployRExport' -Compressed",
            "TransferExport" =>
                "Export-DeployRContentItem -Id '<content-item-guid>' -DestinationFolder 'C:\\DeployRExport' -Compressed",
            "ProductStatus" =>
                "Get-Service | Where-Object DisplayName -Like '*2Pint*' | Select-Object Name, Status, StartType\n" +
                "# Companion also offers 2Pint product ZIPs from this folder and copies newer ZIPs from your Downloads folder into it.\n" +
                $"Get-ChildItem -LiteralPath {Quote(GetString(request, "zipFolder", "<Companion-ZIP-folder>"))} -Filter '*.zip' -ErrorAction SilentlyContinue | Select-Object Name, Length, LastWriteTime",
            "ProductUpgrade" =>
                "# Companion downloads and verifies vendor packages before launching their installers.\n" +
                "# For a product ZIP, extract it to a reviewed folder first: Expand-Archive -LiteralPath '<product>.zip' -DestinationPath '<reviewed-folder>'\n" +
                "# Review release notes and take verified backups before running an installer.\n" +
                "$installer = '<verified-vendor-installer.msi>'\n" +
                "$signature = Get-AuthenticodeSignature -FilePath $installer\n" +
                "if ($signature.Status -ne 'Valid') { throw 'Installer signature is not valid.' }\n" +
                "$confirm = Read-Host 'Type INSTALL after reviewing the package and backups'\n" +
                "if ($confirm -ceq 'INSTALL') { Start-Process -FilePath $installer -ArgumentList '/qn /norestart' -Wait -PassThru }",
            "ProductCleanup" =>
                "# Lists what Companion would consider; this example removes nothing.\n" +
                $"Get-ChildItem -LiteralPath {Quote(GetString(request, "zipFolder", "<Companion-ZIP-folder>"))} -Filter '*.zip' -ErrorAction SilentlyContinue | Select-Object Name, Length, LastWriteTime\n" +
                $"Get-ChildItem -LiteralPath {Quote(GetString(request, "downloadPath", "<Companion-package-folder>"))} -Directory -Recurse -Depth 1 -ErrorAction SilentlyContinue | Select-Object FullName",
            "ScheduledSave" => ScheduledSaveCommand(request),
            "ScheduledEnable" => ScheduledTaskCommand("Enable-ScheduledTask", request),
            "ScheduledDisable" => ScheduledTaskCommand("Disable-ScheduledTask", request),
            "ScheduledRun" => ScheduledTaskCommand("Start-ScheduledTask", request),
            "ScheduledStop" => ScheduledTaskCommand("Stop-ScheduledTask", request),
            "ScheduledDelete" => ScheduledDeleteCommand(request),
            "ScheduledVerify" =>
                "# Companion creates a temporary SYSTEM verification task and waits for its result.\n" +
                "Get-ScheduledTask -TaskPath '\\DeployR Companion\\' | Select-Object TaskName, State",
            "BackupStatus" =>
                "$settings = Get-ItemProperty -LiteralPath 'HKLM:\\SOFTWARE\\2Pint Software\\DeployR\\GeneralSettings' -ErrorAction Stop\n" +
                "$contentRoot = if ($settings.ContentLocation) { [Environment]::ExpandEnvironmentVariables($settings.ContentLocation) } else { Join-Path $env:ProgramData '2Pint Software\\DeployR' }\n" +
                "[pscustomobject]@{ DatabaseType = $settings.SqlConnectionBy; ContentRoot = $contentRoot }\n" +
                "Get-Service -Name 'DeployRService' -ErrorAction Stop | Select-Object Name, Status",
            "BackupCreate" =>
                "Backup-SqlDatabase -ServerInstance '<sql-instance>' -Database '<database>' -BackupFile '<backup-file.bak>' -CopyOnly -Checksum\n" +
                "# SQLite and ESE databases require offline copies; stop the owning service only after reviewing the impact.",
            "FullBackupCreate" =>
                "Backup-SqlDatabase -ServerInstance '<sql-instance>' -Database '<database>' -BackupFile '<backup-file.bak>' -CopyOnly -Checksum\n" +
                "reg.exe export 'HKEY_LOCAL_MACHINE\\SOFTWARE\\2Pint Software\\DeployR' '<backup-folder>\\DeployR-Registry.reg' /y\n" +
                "robocopy '<DeployR-content-root>' '<backup-content-root>' /E /COPY:DAT /DCOPY:DAT /R:2 /W:2",
            "StifleRClientStatus" =>
                "# Companion checks installed StifleR Server versions, vendor release metadata, and cached client bundles.\n" +
                "# The exact workflow uses Companion-specific local helpers; no standalone command is claimed here.",
            "StifleRClientPrepare" =>
                "# List MSI candidates in a reviewed cache; Companion selects and signature-validates a specific client bundle.\n" +
                "Get-ChildItem -LiteralPath '<StifleR-cache-root>' -Filter '*.msi' -Recurse | Select-Object FullName, Length",
            "ServiceStatus" => "Get-Service -Name 'DeployRService' -ErrorAction Stop | Select-Object Name, Status, StartType",
            _ => ""
        };
        var note = action switch
        {
            "ApplicationUpload" => "Companion prepares vendor installers and captures the package locally in C#. This shows the DeployR.Utility create/append upload equivalent; version-1 overwrite policy may differ.",
            "OfficeUpload" => "Office Deployment Tool download and WIM preparation are local Companion steps. This shows a DeployR.Utility publishing example; version-1 overwrite policy may differ.",
            "StifleRClientUpload" => "The MSI/settings package is prepared locally first. Review names, install switches, status, and tags before running.",
            "WinPEDriverPublish" => "Driver discovery/extraction is vendor-specific. This example starts from an already prepared driver folder.",
            "ProductUpgrade" => "This is an installer invocation example, not the verified Companion upgrade workflow. Confirm package signature and vendor-specific switches first.",
            "ProductCleanup" => "Companion keeps the two newest versions of each 2Pint product and, after you confirm, removes older ZIPs and extracted installers from the ZIP folder and the current package folder. Your Downloads folder is never touched. This listing is a read-only approximation.",
            "DashboardApplicationUpload" => "Companion uses the authenticated Dashboard API for this workflow. The equivalent is intentionally not fabricated; this panel does not expose credentials or tokens.",
            "ScheduledSave" => "Standalone example only. Replace the runner path with the verified installed DeployRCompanion.Runner.exe path and review the job ID and schedule. Companion also validates and saves the task configuration.",
            "ScheduledDelete" => "This removes the Windows scheduled task. Companion additionally removes its saved job configuration; run logs and DeployR content are retained.",
            "ScheduledVerify" => "Companion uses a temporary SYSTEM task and waits for the completion report; this read-only listing is not a full verification equivalent.",
            "StifleRClientStatus" => "This combines local software inventory, cached release data, and DeployR status; the comment is not a runnable equivalent.",
            "BackupCreate" or "FullBackupCreate" => "Replace placeholders and select the database-specific procedure. Companion also validates paths, service state, and database type.",
            "TransferPrepare" or "TransferExport" => "This illustrates exporting one content item; Companion also resolves dependencies and requires review before transfer.",
            _ => ""
        };
        var needsDeployR = action is not ("Connect" or "ProductStatus" or "ProductUpgrade" or "ProductCleanup" or "BackupStatus" or "BackupCreate" or "FullBackupCreate" or
            "StifleRClientPrepare" or "WinPEDriverPrepare" or "ServiceStatus" or
            "DashboardApplicationUpload" or "ScheduledSave" or "ScheduledEnable" or "ScheduledDisable" or "ScheduledRun" or "ScheduledStop" or "ScheduledDelete" or "ScheduledVerify" or
            "ClientInfo" or "Refresh" or "SetupClient");
        var header = needsDeployR ? Connection(server, modulePath) + "\n\n" : "";
        return new Entry(action, header + script, note);
    }

    internal static Entry ForStep(string key, string server, string modulePath, string dashboardUrl)
    {
        var script = key switch
        {
            "application-package" =>
                "Get-AuthenticodeSignature -FilePath '<downloaded-installer>' | Select-Object Status, SignerCertificate\n" +
                "Get-FileHash -LiteralPath '<downloaded-installer>' -Algorithm SHA256",
            "office-package" =>
                "& '<Office-Deployment-Tool-setup.exe>' /download '<configuration.xml>'\n" +
                "# Companion packages the downloaded source; do not use /configure unless you intend to install Office locally.",
            "winpe-prepare" =>
                "Get-ChildItem -LiteralPath '<prepared-driver-folder>' -Filter '*.inf' -Recurse | Select-Object -First 10 FullName",
            "backup-copy" =>
                "Copy-Item -LiteralPath '<database-backup-file>' -Destination '<backup-folder>' -Force",
            "scheduled-task" =>
                "Get-ScheduledTask -TaskPath '\\DeployR Companion\\' | Select-Object TaskName, State",
            "transfer-review" =>
                "Get-DeployRMetadata -Type ContentItem | Select-Object id, name",
            "stifler-package" =>
                "Get-FileHash -LiteralPath '<StifleR-ClientApp-x64.msi>' -Algorithm SHA256",
            _ => ""
        };
        var note = key switch
        {
            "application-package" => "Companion performs the download and WIM creation in C#; these PowerShell commands verify the prepared payload.",
            "office-package" => "The Office Deployment Tool command downloads the configured files. Companion's local WIM creation is a separate packaging step.",
            "winpe-prepare" => "Vendor download and extraction switches depend on the selected manufacturer and package release.",
            "backup-copy" => "A file copy is not a transactionally consistent database backup; use the database's native backup method.",
            _ => ""
        };
        return new Entry(key, script, note);
    }

    private static string ScheduledTaskCommand(string command, JsonObject request)
    {
        var name = GetString(request, "name", "<task-name>");
        return $"{command} -TaskPath '\\DeployR Companion\\' -TaskName {Quote(name)}";
    }

    private static string ScheduledDeleteCommand(JsonObject request)
    {
        var id = GetString(request, "id", "<job-id>");
        var name = GetString(request, "name", "<task-name>");
        return $"$jobId = {Quote(id)}\n" +
            $"$taskName = {Quote(name)}\n" +
            "$confirmation = Read-Host 'Type the exact task ID to permanently delete the task and saved configuration'\n" +
            "if ($confirmation -cne $jobId) { throw 'Confirmation did not match; nothing was deleted.' }\n" +
            "$configuration = Join-Path $env:ProgramData \"DeployRCompanion\\Automation\\Jobs\\$jobId.json\"\n" +
            "if (-not (Test-Path -LiteralPath $configuration -PathType Leaf)) { throw 'Saved job configuration was not found; nothing was deleted.' }\n" +
            "$job = Get-Content -LiteralPath $configuration -Raw | ConvertFrom-Json\n" +
            "if ($job.Id -cne $jobId -or [string]::IsNullOrWhiteSpace($job.RunnerPath)) { throw 'Saved job identity is invalid; nothing was deleted.' }\n" +
            "$task = Get-ScheduledTask -TaskPath '\\DeployR Companion\\' -TaskName $taskName -ErrorAction SilentlyContinue\n" +
            "if ($task) {\n" +
            "    if (@($task.Actions).Count -ne 1 -or $task.Actions[0].Execute -ine $job.RunnerPath -or\n" +
            "        $task.Actions[0].Arguments -cne \"--run $jobId\" -or $task.Principal.UserId -notin @('SYSTEM', 'S-1-5-18', 'NT AUTHORITY\\SYSTEM')) {\n" +
            "        throw 'Task does not match the saved Companion job; nothing was deleted.'\n" +
            "    }\n" +
            "    Unregister-ScheduledTask -TaskPath '\\DeployR Companion\\' -TaskName $taskName -Confirm:$false\n" +
            "}\nRemove-Item -LiteralPath $configuration -Force";
    }

    private static string ScheduledSaveCommand(JsonObject request)
    {
        var id = GetString(request, "id", "<job-id>");
        var name = GetString(request, "name", "<task-name>");
        var runner = GetString(request, "runnerPath", "<verified-installed-runner-path>");
        var hour = request["hour"]?.GetValue<int>() ?? 9;
        var minute = request["minute"]?.GetValue<int>() ?? 0;
        var time = $"{hour:00}:{minute:00}";
        var trigger = GetString(request, "frequency", "Daily") == "Weekly"
            ? $"New-ScheduledTaskTrigger -Weekly -At '{time}' -DaysOfWeek {GetString(request, "dayOfWeek", "Monday")}"
            : $"New-ScheduledTaskTrigger -Daily -At '{time}'";
        return $"$taskName = {Quote(name)}\n" +
            $"$runner = {Quote(runner)}\n" +
            $"$jobId = {Quote(id)}\n" +
            "$action = New-ScheduledTaskAction -Execute $runner -Argument \"--run $jobId\" -WorkingDirectory (Split-Path $runner)\n" +
            $"$trigger = {trigger}\n" +
            "$principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest\n" +
            "$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Hours 2) -MultipleInstances IgnoreNew -RestartCount 2 -RestartInterval (New-TimeSpan -Minutes 15)\n" +
            "$confirmation = Read-Host 'Type CREATE to register this task disabled'\n" +
            "if ($confirmation -cne 'CREATE') { throw 'Confirmation did not match; task was not created.' }\n" +
            "Register-ScheduledTask -TaskPath '\\DeployR Companion\\' -TaskName $taskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings\n" +
            "Disable-ScheduledTask -TaskPath '\\DeployR Companion\\' -TaskName $taskName";
    }

    private static string InventoryCommand(string section, string id)
    {
        if (section == "steps") return "Get-DeployRMetadata -Type StepDefinition | Select-Object id, name, readOnly";
        if (section == "boot") return "Get-DeployRMetadata -Type BootImage | Where-Object { $_.platform -eq 'Windows' -and $_.architecture -eq 'x64' } | Select-Object id, name, status, lastGeneratedStatus";
        if (section == "content" && Guid.TryParse(id, out _))
            return $"Get-DeployRMetadata -Type ContentItem -Id {Quote(id)} | Select-Object id, name, tags, versions";
        return "Get-DeployRMetadata -Type ContentItem | Select-Object id, name, contentItemType, contentItemPurpose";
    }

    private static string DeleteCommand(string id, string name) =>
        $"$item = Get-DeployRMetadata -Type ContentItem -Id {Quote(id)}\n" +
        $"if ($null -eq $item -or $item.name -cne {Quote(name)}) {{ throw 'Selected item changed; refresh and review it.' }}\n" +
        $"$item.versions | Select-Object versionNo, status\n" +
        $"$confirmation = Read-Host {Quote($"Type the exact item name '{name}' to permanently delete it")}\n" +
        $"if ($confirmation -ceq {Quote(name)}) {{ Remove-DeployRMetadata -Type ContentItem -Object $item }} else {{ Write-Warning 'Deletion cancelled.' }}";

    private static string EditCommand(JsonObject request)
    {
        var status = GetString(request, "status");
        var tagMode = GetString(request, "tagMode");
        var version = "";
        if (request["targets"] is JsonArray targets && targets.Count > 0 && targets[0] is JsonObject target)
        {
            var id = GetString(target, "contentId");
            if (target["versionNo"] is JsonValue versionValue && versionValue.TryGetValue<int>(out var versionNo))
            {
                version = $"$version = Get-DeployRMetadata -Type ContentItemVersion -Id {Quote(id)} -Version {versionNo}\n";
                if (!string.IsNullOrWhiteSpace(status)) version += $"$version.status = {Quote(status)}\n";
                if (tagMode != "None") version += "$version.tags = @('ExampleTag') # Replace with the selected tag operation\n";
                version += "Set-DeployRMetadata -Type ContentItemVersion -Object $version";
            }
            else
            {
                version = $"$item = Get-DeployRMetadata -Type ContentItem -Id {Quote(id)}\n" +
                    "$item.tags = @('ExampleTag') # Replace with the selected tag operation\n" +
                    "Set-DeployRMetadata -Type ContentItem -Object $item";
            }
        }
        return string.IsNullOrWhiteSpace(version)
            ? "$item = Get-DeployRMetadata -Type ContentItem -Id '<content-item-guid>'\n" +
              "$item.tags = @('ExampleTag')\nSet-DeployRMetadata -Type ContentItem -Object $item"
            : version;
    }

    private static string UploadCommand(JsonObject request, string label)
    {
        var id = GetString(request, "existingId");
        var name = GetString(request, "name", label);
        var folder = GetString(request, "contentFolder", GetString(request, "folder", "<prepared-content-folder>"));
        var versionTags = request["versionTags"] is JsonArray tags
            ? string.Join(", ", tags.Select(tag => Quote(tag?.GetValue<string>() ?? "")))
            : "";
        var installCommand = GetString(request, "installationCommand", "msiexec.exe /i <installer-file> /qn /norestart");
        var description = GetString(request, "applicationVersion", GetString(request, "version", "1.0"));
        var purpose = label == "WinPE driver pack" ? "DriverPack" : "Application";
        var status = label == "WinPE driver pack" ? "Active" : GetString(request, "versionStatus", "In_Development");
        var driver = label == "WinPE driver pack"
            ? $"\n    -DriverManufacturer {Quote(GetString(request, "make", "Vendor"))} `\n    -DriverModel 'WinPE' `"
            : "";
        var itemExpression = Guid.TryParse(id, out _)
            ? $"$item = Get-DeployRContentItem -Id {Quote(id)}"
            : $"$item = New-DeployRContentItem -Name {Quote(name)} -Type Folder -Purpose {purpose}";
        return itemExpression + "\n" +
            "$version = New-DeployRContentItemVersion `\n" +
            "    -ContentItemId $item.id `\n" +
            $"    -Status {status} `{driver}\n" +
            $"    -Description {Quote(description)} `\n" +
            $"    -InstallationCommandLine {Quote(installCommand)} `\n" +
            $"    -Tags @({versionTags}) `\n" +
            $"    -SourceFolder {Quote(folder)}\n" +
            "$version | Select-Object contentItemId, versionNo, status, contentSize";
    }
}
