#Requires -Version 7.0

<#
.SYNOPSIS
    Exercises the published WinUI app with an isolated data folder and mock server.
.DESCRIPTION
    Requires an interactive Windows desktop, PowerShell 7 in STA mode, and a published x64
    WinUI app. Tests actual native controls, conflict dialogs, theme persistence,
    saved-passcode compatibility, cancellation, and connection status. No real
    DeployR server is contacted except for read-only local discovery with BackupOnly. BackgroundProductCheckOnly reads
    the local server URL from the registry but uses a mock server. Office and application status checks require internet
    access to public release metadata; no Office payload or installer is downloaded.
    Temporary settings, the per-run HKCU settings key and mock server data are removed. The published app requires
    administrator rights, so run the tests from an elevated session.
.PARAMETER ExePath
    Path to the published DeployRCompanion.exe.
.PARAMETER ServerProfilesOnly
    Run only the focused server-profile UI checks against isolated mock settings.
.PARAMETER PersistenceOnly
    Verify explicit Settings saves, server profiles, persistent Office profiles, and session-only app/step selections.
.PARAMETER ScheduledTasksOnly
    Verify task list/details/editor navigation, draft isolation, and discard prompts without saving or changing tasks.
.PARAMETER ScreenshotDirectory
    Optional absolute folder for screenshots of the app and its PowerShell window.
.PARAMETER NavigationOnly
    Verify category headings, offline deployment analysis and its log list, coming-soon pages, and startup/disconnect navigation against the mock server.
.PARAMETER BackupOnly
    Check local read-only database discovery and backup settings; requires DeployR on this computer.
.PARAMETER TransferOnly
    Verify independent source and destination connections and conflict review without importing.
.PARAMETER ApplicationTagsOnly
    Verify visible automation-required version tags, selector changes, and server-tag refresh behavior.
.PARAMETER ApplicationLookupOnly
    Verify individual lookup and update errors remain on their cards with a concise warning.
.PARAMETER OfficeStatusOnly
    Verify noticeable Office comparison banners and official release notes without publishing content.
.PARAMETER HelpOnly
    Verify the shared help pane, page navigation, contextual links, and responsive layout.
.PARAMETER WinPEOnly
    Verify remote WinPE preparation controls, scratch-path guidance and the read-only server status cards without downloading drivers.
.PARAMETER BootCommandOnly
    Verify the selected boot image's regeneration command, confirmation, and mock request.
.PARAMETER ContentDeleteOnly
    Verify content deletion confirmation and cancellation against a mock server.
.PARAMETER ContentDetailsOnly
    Verify content metadata, version expansion, and activation against a mock server.
.PARAMETER ServerSearchOnly
    Verify inventory search state and the step contribution selection and review against fixtures.
.PARAMETER ContentBulkEditOnly
    Verify grouped item and version selection, review, and bulk edits against a mock server.
.PARAMETER BackgroundProductCheckOnly
    Verify local auto-connect and navigation while a simulated product check is delayed.
    Requires local DeployR registry settings; all server operations use a mock module.
.PARAMETER PowerShellGuideOnly
    Check the Examples and Live tabs, mock imports, script copy, and credential redaction.
    The copy checks replace the clipboard with fixture text.
.EXAMPLE
    pwsh -STA -NoProfile -File .\Tests\WinUI.Settings.Tests.ps1
.NOTES
    Author: Copilot
    Created: 2026-12-11
    Change History:
    2026-12-22 - Verify Diagnostics sits between the server navigation and Automation.
    2026-12-22 - Verify the DeployR.log overview, steps, and log files sections on a deployment sub-page.
    2026-12-22 - Verify the deployment log list, filtering, and per-log sub-pages from a fixture Logs folder.
    2026-12-22 - Verify deployment analysis can be opened without a server connection.
    2026-12-20 - Verify GitHub contribution selection and review on the connected custom steps page.
    2026-12-19 - Verify the Step definitions NEW badge, catalog sorting, and retained search and selection.
    2026-12-19 - Verify the Event logs page blocks checks for a remote profile and shows its 3-day window only on that page.
    2026-12-19 - Verify the Troubleshooting sub-pages block checks for a remote profile and show the Event logs placeholder.
    2026-12-19 - Verify the Troubleshooting page blocks checks for a remote profile.
    2026-12-19 - Verify content-type filtering in inventory and bulk editing.
    2026-12-19 - Verify Git, Chrome, Brave, and LibreOffice application commands.
    2026-12-19 - Verify Obsidian and Sysinternals application commands.
    2026-12-19 - Verify WinDirStat and x64-only new application selections.
    2026-12-19 - Verify the PowerToys application card and machine-wide installer command.
    2026-12-19 - Verify the Remote Desktop Manager application card and MSI command.
    2026-12-18 - Verify Server backup navigation and removal of the database-only page.
    2026-12-18 - Verify full backup defaults and detected SQL History availability.
    2026-12-18 - Verify optional content and product controls on the full backup page.
    2026-12-18 - Verify the Office configuration label and profile guidance.
    2026-12-18 - Verify contextual help for passcodes, step definitions, boot regeneration, and product upgrades.
    2026-12-18 - Verify the shared help guide, page-specific scrolling, and contextual help links.
    2026-12-18 - Verify the Applications parent only expands or collapses, retaining the current page.
    2026-12-18 - Verify the Office guide opens, explains variants, preserves selections, and closes.
    2026-12-18 - Verify Office navigation, the Home shortcut, and clearing application warnings on WinGet navigation.
    2026-12-18 - Verify Office review uses the connected DeployR server without a Dashboard URL or sign-in.
    2026-12-17 - Verify startup connection and independent product checks with a delayed mock worker.
    2026-12-17 - Verify grouped bulk-edit selection, review, filtering, and all-version updates.
    2026-12-17 - Verify server inventory searches reset when navigating between sections.
    2026-12-17 - Verify compact content details and version information visible without scrolling.
    2026-12-17 - Verify complete content details and version expansion and activation.
    2026-12-17 - Verify application-specific lookup and update details and concise warning summaries.
    2026-12-17 - Verify enrollment-token omission is visible and does not fail transfers.
    2026-12-17 - Verify boot-image regeneration confirmation, cancellation and selected-image request.
    2026-12-17 - Verify the title bar shows the build version.
    2026-12-17 - Wait for the bulk-edit rows to be exposed by title before selecting them, and for the Office profile selector after a selection.
    2026-12-19 - Use registry-only test settings and verify the data folder is locked.
    2026-12-17 - Verify the WinPE page shows HP, Dell and Panasonic packs already on the server, refreshes them, and clears them on disconnect.
    2026-12-16 - Verify the displayed PowerShell trace and copied script against mock imports, and wait for native layout, filtering and control refreshes.
    2026-12-16 - Verify the PowerShell window brings Live forward for new commands, reopens on Live, and shows the Connect example once.
    2026-12-16 - Verify the PowerShell examples and live console share one pop-out window.
    2026-12-16 - Parse the product ZIP and cleanup PowerShell guide examples and verify the ZIP folder guidance and remote-disabled ZIP actions.
    2026-12-16 - Parse displayed PowerShell guide examples for syntax errors.
    2026-12-16 - Verify the section-aware PowerShell learning panel and secret redaction.
    2026-12-16 - Verify content-item deletion confirmation and cancellation.
    2026-12-16 - Verify pending boot images show their actual generation status.
    2026-12-16 - Verify the remote boot-image regeneration command and selection behavior.
    2026-12-16 - Verify remote WinPE preparation gating and local scratch-path guidance.
    2026-12-15 - Verify application command previews identify filenames as examples.
    2026-12-15 - Verify remote application confirmation proceeds without Dashboard sign-in.
    2026-12-15 - Verify full backup discovery and local-folder exports without touching product services.
    2026-12-15 - Verify the backup page and removal of the restore navigation.
    2026-12-15 - Verify built-in review filtering and visible missing-dependency warnings.
    2026-12-15 - Verify built-in content is hidden and automatically reused as a destination dependency.
    2026-12-15 - Verify source profile switching, connection isolation, and same-server protection on the transfer page.
    2026-12-15 - Verify the server transfer page, independent connections, conflict review, and disconnected action gates.
    2026-12-15 - Verify WinPE manufacturer selection and remote preparation/publishing gates.
    2026-12-14 - Verify step catalog source and descriptions, and accurately label the not-yet-implemented scripts source.
    2026-12-14 - Verify prominent Office build comparison states and changes since uploaded build from Microsoft release notes.
    2026-12-14 - Verify plain language-code tags, legacy tag loading, and stale language replacement.
    2026-12-14 - Verify explicit StifleR config saves, server-isolated drafts, and restoring ProgramData copies after restart.
    2026-12-11 - Verify the native WinUI app and existing worker operate together.
    2026-12-11 - Verify connection-gated server navigation and boot-image content references.
    2026-12-11 - Verify selected content-item details show item and version tags.
    2026-12-11 - Verify boot-image content links select the referenced content item.
    2026-12-11 - Verify activation and confirmed bulk tag/status edits on explicitly selected rows.
    2026-12-12 - Verify Office page navigation and working-folder settings.
    2026-12-12 - Verify Office product, language, exclusion, and license controls.
    2026-12-13 - Verify the Office dashboard sign-in prompt can be cancelled.
    2026-12-13 - Verify Office selections persist and restore across app launches.
    2026-12-13 - Verify the optional new-version setting defaults off and is restored.
    2026-12-13 - Verify connected Office status and online builds, refresh, failures, and disconnect clearing.
    2026-12-13 - Verify all four Office profiles, editable suffixes, independent selections, and restart persistence.
    2026-12-13 - Verify the server's Unix-second Office update date displays in local time.
    2026-12-13 - Verify application cards, passcode-authenticated preflight, and cancellation before uploads.
    2026-12-13 - Verify existing application tags load and remain removed after refresh.
    2026-12-13 - Verify Companion window branding, executable, data folder, and renamed worker scripts.
    2026-12-13 - Verify the Support page lists GitHub and Office destinations.
    2026-12-13 - Verify startup auto-connect requires an explicit opt-in and saved credentials.
    2026-12-13 - Verify remote application uploads prompt for Dashboard credentials.
    2026-12-13 - Verify server profiles, switching, default startup, and removing a profile.
    2026-12-14 - Verify URL field copy shortcuts and connection URL pre-filling.
    2026-12-14 - Verify explicit-only Settings persistence and reset application/step selections on restart.
    2026-12-14 - Verify the Scheduled Tasks page and local-server management gate without modifying Task Scheduler.
    2026-12-14 - Verify Scheduled Tasks sits under Automation below the server navigation.
    2026-12-14 - Verify fixed categories, planned feature pages, and navigation around nonselectable headers.
    2026-12-14 - Verify per-server SourceRepo persistence and server-local product update gating.
    2026-12-14 - Verify application automation tags follow architecture/language while preserving editable custom tags.
    2026-12-14 - Verify shared-data recovery remains available when automation management is blocked and can be cancelled.
    2026-12-14 - Verify the bundled official StifleR SVG loads on its application page.
    2026-12-14 - Verify the executable and running window use the supplied Companion artwork.
    2026-12-14 - Verify Home startup, connection-aware quick actions, update availability gating, and Home after disconnect.
    2026-12-14 - Verify Scripts follows Scheduled Tasks under Automation rather than Content Creation.
    2026-12-14 - Verify Home distinguishes draft SourceRepo preferences from ProgramData and loads a singleton server tag.
    2026-12-14 - Verify Home FQDN labeling, decoded transparent light/dark logos, and honest remote-service diagnostics.
    2026-12-14 - Verify the full sidebar brand, including its final R, fits inside the navigation pane in both themes.
    2026-12-14 - Verify scheduled version handling defaults to Append, resets for new jobs, and removes preparation controls.
    2026-12-14 - Verify uploaded version status defaults to In Development, allows Active, and resets for new jobs.
    2026-12-14 - Verify separate saved-task/details/editor views, explicit editing, cancel/navigation/close guards, and refresh-safe drafts without changing saved tasks.
    2026-12-14 - Verify the StifleR navigation icon decodes a contrasting monochrome asset in both themes.
    2026-12-14 - Verify the StifleR client editor, settings file/paste validation, remote publishing gate, and light/dark layout.
#>

[CmdletBinding()]
param(
    [string]$ExePath = (Join-Path (Split-Path $PSScriptRoot) 'WinUI\artifacts\win-x64\DeployRCompanion.exe'),
    [switch]$ServerProfilesOnly,
    [switch]$PersistenceOnly,
    [switch]$ScheduledTasksOnly,
    [switch]$NavigationOnly,
    [switch]$BackupOnly,
    [switch]$TransferOnly,
    [switch]$ApplicationTagsOnly,
    [switch]$ApplicationLookupOnly,
    [switch]$OfficeStatusOnly,
    [switch]$HelpOnly,
    [switch]$WinPEOnly,
    [switch]$BootCommandOnly,
    [switch]$ContentDeleteOnly,
    [switch]$ContentDetailsOnly,
    [switch]$ServerSearchOnly,
    [switch]$ContentBulkEditOnly,
    [switch]$BackgroundProductCheckOnly,
    [switch]$PowerShellGuideOnly,
    [string]$ScreenshotDirectory
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient
Add-Type @'
using System;
using System.Runtime.InteropServices;
[StructLayout(LayoutKind.Sequential)]
public struct NavigationTestPoint { public int X, Y; }
public static class NavigationTestMouse {
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr window);
    [DllImport("user32.dll")] public static extern bool GetCursorPos(out NavigationTestPoint point);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern void mouse_event(uint flags, uint dx, uint dy, uint data, UIntPtr extraInfo);
}
'@
if ($ScreenshotDirectory) {
    if (-not [IO.Path]::IsPathFullyQualified($ScreenshotDirectory)) { throw 'ScreenshotDirectory must be an absolute path.' }
    [void][IO.Directory]::CreateDirectory($ScreenshotDirectory)
    Add-Type -AssemblyName System.Drawing
    Add-Type @'
using System;
using System.Runtime.InteropServices;
[StructLayout(LayoutKind.Sequential)]
public struct TaskPreviewBounds { public int Left, Top, Right, Bottom; }
public static class TaskPreviewWindow {
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr window);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("dwmapi.dll")] public static extern int DwmGetWindowAttribute(
        IntPtr window, int attribute, out TaskPreviewBounds bounds, int size);
}
'@
}
if (-not (Test-Path -LiteralPath $ExePath -PathType Leaf)) { throw 'Publish the WinUI app before running its UI tests.' }
$root = Join-Path ([IO.Path]::GetTempPath()) "DeployRCompanionWinUITests-$([guid]::NewGuid().ToString('N'))"
$data = Join-Path $root 'DeployRCompanion'
$originalProgramData = $env:ProgramData
$originalFixture = $env:COMPANION_NATIVE_UI_ROOT
$originalSettingsKey = $env:DEPLOYRCOMPANION_TEST_SETTINGS_KEY
$originalDeploymentLogs = $env:DEPLOYRCOMPANION_TEST_DEPLOYMENT_LOGS
$originalHttpsProxy = $env:HTTPS_PROXY
$originalNoProxy = $env:NO_PROXY
$process = $null
$proxyGuard = $null
$env:ProgramData = $root
$env:COMPANION_NATIVE_UI_ROOT = $root
if ($ApplicationLookupOnly) {
    $proxyGuard = [Net.Sockets.Socket]::new([Net.Sockets.AddressFamily]::InterNetwork, [Net.Sockets.SocketType]::Stream, [Net.Sockets.ProtocolType]::Tcp)
    $proxyGuard.Bind([Net.IPEndPoint]::new([Net.IPAddress]::Loopback, 0))
    $env:HTTPS_PROXY = "http://127.0.0.1:$($proxyGuard.LocalEndPoint.Port)"
    $env:NO_PROXY = 'product-details.mozilla.org,api.github.com,download.videolan.org'
}
# The app normally keeps settings in HKLM; this per-run HKCU key keeps the tests away from the real settings.
$settingsKey = "Software\2Pint Community\DeployRCompanionTests\$([guid]::NewGuid().ToString('N'))"
$env:DEPLOYRCOMPANION_TEST_SETTINGS_KEY = $settingsKey
# Honored only with the test settings key; stands in for the DeployR content library's Logs folder.
$deploymentLogFolder = Join-Path $root 'DeployRLogs'
$env:DEPLOYRCOMPANION_TEST_DEPLOYMENT_LOGS = $deploymentLogFolder
$definitionId = 'f773b057-22c4-4a8e-bbcc-a98919189b9e'

function New-DeploymentLogFixture {
    $null = New-Item -ItemType Directory -Path $deploymentLogFolder -Force
    $steps = '{"RunId":"run-1","ComputerName":"CLIENT","Status":"Success","Steps":[' +
        '{"StepName":"Apply OS","State":"Success","StartTime":"2026-12-18T08:00:00Z","EndTime":"2026-12-18T08:20:00Z","ReturnCode":0},' +
        '{"StepName":"Install certificate","State":"Failed","StartTime":"2026-12-18T08:20:00Z","EndTime":"2026-12-18T08:20:05Z","ReturnCode":1111}]}'
    $entry = { param($Time, $Message, $Type = 1) "<![LOG[$Message]LOG]!><time=""$Time.000+000"" date=""12-18-2026"" component=""Test"" context="""" type=""$Type"" thread=""0"" file=""Test.cs:1"">`n" }
    $log = -join @(
        (& $entry '08:00:00' "Setting COMPUTERNAME = 'CLIENT' (Public), was ''"),
        (& $entry '08:00:00' "Setting MAKE = 'Contoso' (Public), was ''"),
        (& $entry '08:00:00' "Setting MODEL = 'Lab 1000' (Public), was ''"),
        (& $entry '08:00:30' '========== Task Sequence Start =========='),
        (& $entry '08:00:30' 'Begin execution of Task Sequence Lab TS with run ID 11111111-1111-1111-1111-111111111111'),
        (& $entry '08:00:30' 'Initializing step Name=Apply OS ID=00000000-0000-0000-0000-00000000000a'),
        (& $entry '08:00:30' 'Executing Lab TS - Apply OS'),
        (& $entry '08:00:30' '---------- Step Start ----------'),
        (& $entry '08:20:00' 'Step result: Success'),
        (& $entry '08:20:00' '---------- Step End ----------'),
        (& $entry '08:20:00' 'Initializing step Name=Install certificate ID=00000000-0000-0000-0000-00000000000b'),
        (& $entry '08:20:00' 'Executing Lab TS - Install certificate'),
        (& $entry '08:20:00' '---------- Step Start ----------'),
        (& $entry '08:20:05' 'Certificate store was not found' 3),
        (& $entry '08:20:05' 'Step result: Failed'),
        (& $entry '08:20:05' '---------- Step End ----------'),
        (& $entry '08:20:05' 'Final return code = 1111')
    )
    Add-Type -AssemblyName System.IO.Compression
    foreach ($name in @('20261218_084537_CLIENT.zip', '20261216_082227_MN-Z2G4-2PL-01.zip')) {
        $zip = [IO.Compression.ZipFile]::Open((Join-Path $deploymentLogFolder $name), [IO.Compression.ZipArchiveMode]::Create)
        try {
            $files = [ordered]@{ 'Logs/DeployR-StepResults.json' = $steps }
            if ($name -like '*CLIENT*') { $files['Logs/DeployR.log'] = $log }
            foreach ($file in $files.GetEnumerator()) {
                $writer = [IO.StreamWriter]::new($zip.CreateEntry($file.Key).Open())
                try { $writer.Write($file.Value) } finally { $writer.Dispose() }
            }
        } finally { $zip.Dispose() }
    }
    Set-Content -LiteralPath (Join-Path $deploymentLogFolder 'Sync.log') -Value 'not a deployment log'
}

function Get-SettingsText {
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($settingsKey)
    if ($null -eq $key) { throw "The app has not saved settings to HKCU\$settingsKey." }
    try { [string]$key.GetValue('Settings', $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames) }
    finally { $key.Dispose() }
}

function Set-SettingsText([string]$Text) {
    $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($settingsKey, $true)
    try { $key.SetValue('Settings', $Text, [Microsoft.Win32.RegistryValueKind]::String) }
    finally { $key.Dispose() }
}

function Remove-EmptySettingsKey([string]$Path) {
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($Path)
    if ($null -eq $key) { return }
    $empty = $key.SubKeyCount -eq 0 -and $key.ValueCount -eq 0
    $key.Dispose()
    if ($empty) { [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKey($Path, $false) }
}

function Get-GuideWindow {
    # Never inspect or close a PowerShell window belonging to another running copy.
    $condition = [Windows.Automation.AndCondition]::new(
        [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ProcessIdProperty, $script:process.Id),
        [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty, 'DeployR Companion - PowerShell'))
    $guides = [Windows.Automation.AutomationElement]::RootElement.FindAll([Windows.Automation.TreeScope]::Children, $condition)
    if ($guides.Count -gt 1) { throw 'Companion opened multiple PowerShell windows.' }
    if ($guides.Count -eq 1) { return $guides[0] }
}

function Find-Control {
    param($Parent, [string]$Property, [string]$Value)
    if ($null -eq $Parent) { return $null }
    # The PowerShell examples and live console live in their own pop-out window, not the main window.
    if ($Property -eq 'Id' -and $Value -match '^(PowerShellGuide(Text|Status|Copy)|Console)') { $Parent = Get-GuideWindow; if ($null -eq $Parent) { return $null } }
    $propertyId = if ($Property -eq 'Id') { [Windows.Automation.AutomationElement]::AutomationIdProperty } else { [Windows.Automation.AutomationElement]::NameProperty }
    $condition = [Windows.Automation.PropertyCondition]::new($propertyId, $Value)
    return $Parent.FindFirst([Windows.Automation.TreeScope]::Descendants, $condition)
}

function Save-TaskScreenshot {
    param($Window, [string]$Name)
    if (-not $ScreenshotDirectory) { return }
    $handle = [IntPtr]$Window.Current.NativeWindowHandle
    [void][TaskPreviewWindow]::SetForegroundWindow($handle)
    for ($i = 0; $i -lt 50 -and [TaskPreviewWindow]::GetForegroundWindow() -ne $handle; $i++) {
        Start-Sleep -Milliseconds 100
    }
    Start-Sleep -Milliseconds 300
    if ([TaskPreviewWindow]::GetForegroundWindow() -ne $handle) { throw 'The preview window is not foreground; no screenshot was taken.' }
    $bounds = [TaskPreviewBounds]::new()
    $result = [TaskPreviewWindow]::DwmGetWindowAttribute($handle, 9, [ref]$bounds, [Runtime.InteropServices.Marshal]::SizeOf($bounds))
    if ($result -ne 0) { throw "Could not read the visible window frame for the screenshot: $result." }
    $bitmap = [Drawing.Bitmap]::new(($bounds.Right - $bounds.Left), ($bounds.Bottom - $bounds.Top))
    try {
        $graphics = [Drawing.Graphics]::FromImage($bitmap)
        try {
            $graphics.CopyFromScreen($bounds.Left, $bounds.Top, 0, 0, $bitmap.Size)
        } finally { $graphics.Dispose() }
        $bitmap.Save((Join-Path $ScreenshotDirectory "$Name.png"), [Drawing.Imaging.ImageFormat]::Png)
    } finally { $bitmap.Dispose() }
}

function Wait-EnabledControl {
    param($Window, [string]$Property, [string]$Value)
    # A refresh can replace the automation element while the page is disabled.
    for ($i = 0; $i -lt 100; $i++) {
        $control = Find-Control $Window $Property $Value
        if ($null -ne $control -and $control.Current.IsEnabled) { return $control }
        Start-Sleep -Milliseconds 100
    }
    throw "Control '$Value' did not become available."
}

function Invoke-Control {
    param($Window, [string]$Property, [string]$Value)
    $control = Wait-EnabledControl $Window $Property $Value
    $control.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
}

function Wait-Text {
    param($Window, [string]$Id, [string]$Pattern, [int]$TimeoutSeconds = 20)
    for ($i = 0; $i -lt ($TimeoutSeconds * 5); $i++) {
        $control = Find-Control $Window 'Id' $Id
        if ($null -ne $control) {
            $value = $null
            $text = if ($control.TryGetCurrentPattern([Windows.Automation.ValuePattern]::Pattern, [ref]$value)) { $value.Current.Value } else { $control.Current.Name }
            if ($text -like $Pattern) { return }
        }
        Start-Sleep -Milliseconds 200
    }
    throw "Control '$Id' did not match '$Pattern'. Last text: $text"
}

function Wait-HelpSection {
    param($Window, [string]$Key)
    for ($i = 0; $i -lt 100; $i++) {
        $heading = Find-Control $Window 'Id' "HelpSection_$Key"
        $scroll = Find-Control $Window 'Id' 'HelpScroll'
        if ($null -ne $heading -and $null -ne $scroll -and -not $heading.Current.IsOffscreen) {
            $bounds = $heading.Current.BoundingRectangle
            $viewport = $scroll.Current.BoundingRectangle
            if ($bounds.Top -ge ($viewport.Top - 3) -and $bounds.Top -lt $viewport.Bottom) { return }
        }
        Start-Sleep -Milliseconds 100
    }
    throw "Help did not scroll to the '$Key' section."
}

function Assert-PowerShellGuideParses {
    param($Window)
    $control = Find-Control $Window 'Id' 'PowerShellGuideText'
    $value = $null
    if ($null -eq $control -or -not $control.TryGetCurrentPattern([Windows.Automation.ValuePattern]::Pattern, [ref]$value)) {
        throw 'Could not read the PowerShell guide text for syntax validation.'
    }
    $tokens = $null
    $errors = $null
    [void][System.Management.Automation.Language.Parser]::ParseInput($value.Current.Value, [ref]$tokens, [ref]$errors)
    if ($errors.Count -gt 0) {
        throw "PowerShell guide has a syntax error: $($errors[0].Message)"
    }
}

function Wait-LiveText {
    param($Window, [string]$Pattern)
    for ($i = 0; $i -lt 100; $i++) {
        $control = Find-Control $Window 'Id' 'ConsoleText'
        if ($null -ne $control -and -not $control.Current.IsOffscreen) {
            $text = $control.GetCurrentPattern([Windows.Automation.TextPattern]::Pattern).DocumentRange.GetText(-1)
            if ($text -like '*fixture-ui-passcode*') { throw 'The Live tab exposed the mock passcode.' }
            if ($text -like $Pattern) { return $text }
        }
        Start-Sleep -Milliseconds 100
    }
    throw "The visible Live tab did not match '$Pattern'."
}

function Assert-PowerShellCatalogActionsParse {
    $assemblyPath = [IO.Path]::ChangeExtension($ExePath, '.dll')
    $assembly = [Reflection.Assembly]::LoadFrom($assemblyPath)
    $catalog = $assembly.GetType('DeployRCompanion.PowerShellGuideCatalog', $true)
    $method = $catalog.GetMethod('ForAction', [Reflection.BindingFlags]'Static, NonPublic')
    $cases = @(
        @{ Action = 'ScheduledSave'; Request = @{ id = '0123456789abcdef0123456789abcdef'; name = 'Test job'; frequency = 'Weekly'; hour = 23; minute = 30; dayOfWeek = 'Wednesday' } },
        @{ Action = 'ScheduledDelete'; Request = @{ id = '0123456789abcdef0123456789abcdef'; name = 'Test job' } },
        @{ Action = 'ApplicationUpload'; Request = @{ name = 'Example app'; applicationVersion = '1.2.3'; versionTags = @('Example') } },
        @{ Action = 'WinPEDriverPublish'; Request = @{ name = 'Example driver pack'; make = 'Example Vendor'; versionTags = @('WinPE') } },
        @{ Action = 'DeleteContent'; Request = @{ contentId = 'd819ff51-72a1-4e3c-bdf3-fcb69cf1bbab'; name = 'Example content' } },
        @{ Action = 'ProductStatus'; Request = @{ server = 'https://example.test:7281'; zipFolder = "C:\Users\O'Brien\DeployRCompanion\ProductZips" } },
        @{ Action = 'ProductUpgrade'; Request = @{ server = 'https://example.test:7281' } },
        @{ Action = 'ProductCleanup'; Request = @{ mode = 'Preview'; zipFolder = "C:\Users\O'Brien\DeployRCompanion\ProductZips"; downloadPath = "C:\Users\O'Brien\DeployRCompanion\Packages" } }
    )
    foreach ($case in $cases) {
        $entry = $method.Invoke($null, [object[]]@($case.Action, $case.Request, 'https://example.test:7281', 'C:\DeployR\DeployR.Utility.psd1'))
        $scriptText = $entry.GetType().GetProperty('Script').GetValue($entry)
        $tokens = $null
        $errors = $null
        [void][System.Management.Automation.Language.Parser]::ParseInput($scriptText, [ref]$tokens, [ref]$errors)
        if ($errors.Count -gt 0) {
            throw "$($case.Action) generated invalid PowerShell: $($errors[0].Message)"
        }
    }
}

function Wait-HiddenControl {
    param($Window, [string]$Id)
    for ($i = 0; $i -lt 100; $i++) {
        $control = Find-Control $Window 'Id' $Id
        if ($null -eq $control -or $control.Current.IsOffscreen) { return }
        Start-Sleep -Milliseconds 100
    }
    throw "Control '$Id' remained visible."
}

function Invoke-DialogAction {
    param($Window, [string]$Title, [string]$Button)
    for ($i = 0; $i -lt 100; $i++) {
        $titleControl = Find-Control $Window 'Name' $Title
        $dialogParent = $titleControl
        while ($null -ne $dialogParent) {
            $buttonControl = Find-Control $dialogParent 'Name' $Button
            if ($null -ne $buttonControl -and $buttonControl.Current.IsEnabled) {
                $buttonControl.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
                return
            }
            $dialogParent = [Windows.Automation.TreeWalker]::RawViewWalker.GetParent($dialogParent)
        }
        Start-Sleep -Milliseconds 200
    }
    throw "Dialog '$Title' with '$Button' did not appear."
}

function Set-Field {
    param($Window, [string]$Id, [string]$Value)
    $control = Wait-EnabledControl $Window 'Id' $Id
    $scrollItem = $null
    if ($control.TryGetCurrentPattern([Windows.Automation.ScrollItemPattern]::Pattern, [ref]$scrollItem)) { $scrollItem.ScrollIntoView() }
    $control.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).SetValue($Value)
    Wait-Text $Window $Id $Value
}

function Select-Navigation {
    param($Window, [string]$Property, [string]$Value)
    if ($Property -eq 'Id' -and $Value -in @('OfficeNav', 'CustomApplicationsNav', 'WinGetApplicationsNav')) {
        $parent = Wait-EnabledControl $Window 'Id' 'ApplicationsNav'
        $expand = $parent.GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern)
        if ($expand.Current.ExpandCollapseState -eq [Windows.Automation.ExpandCollapseState]::Collapsed) { $expand.Expand() }
    }
    if ($Property -eq 'Id' -and $Value -like 'Troubleshooting?*Nav') {
        $parent = Wait-EnabledControl $Window 'Id' 'TroubleshootingNav'
        $expand = $parent.GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern)
        if ($expand.Current.ExpandCollapseState -eq [Windows.Automation.ExpandCollapseState]::Collapsed) { $expand.Expand() }
    }
    if ($Property -eq 'Id' -and $Value -like 'DeploymentLogNav_*') {
        $parent = Wait-EnabledControl $Window 'Id' 'DeploymentLogsNav'
        $expand = $parent.GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern)
        if ($expand.Current.ExpandCollapseState -eq [Windows.Automation.ExpandCollapseState]::Collapsed) { $expand.Expand() }
    }
    $control = Wait-EnabledControl $Window $Property $Value
    $scrollItem = $null
    if ($control.Current.IsOffscreen -and
        $control.TryGetCurrentPattern([Windows.Automation.ScrollItemPattern]::Pattern, [ref]$scrollItem)) {
        $scrollItem.ScrollIntoView()
    }
    $control.GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
    if ($Property -eq 'Name' -and $Value -eq 'Settings') { Wait-Text $Window 'ServerBox' '*' }
}

function Click-NavigationLabel {
    param($Window, $Bounds)
    if (-not [NavigationTestMouse]::SetForegroundWindow([IntPtr]$Window.Current.NativeWindowHandle)) {
        throw 'Could not bring the test window to the foreground.'
    }
    $previous = [NavigationTestPoint]::new()
    if (-not [NavigationTestMouse]::GetCursorPos([ref]$previous)) { throw 'Could not get the cursor position.' }
    try {
        if (-not [NavigationTestMouse]::SetCursorPos([int]($Bounds.Left + $Bounds.Width / 2), [int]($Bounds.Top + $Bounds.Height / 2))) {
            throw 'Could not position the cursor over the navigation label.'
        }
        [NavigationTestMouse]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero)
        [NavigationTestMouse]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero)
    }
    finally {
        [void][NavigationTestMouse]::SetCursorPos($previous.X, $previous.Y)
    }
}

function Assert-NavigationOrder {
    param($Window, [string[]]$Names)
    $conditions = [Windows.Automation.Condition[]]@($Names | ForEach-Object {
        [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty, $_)
    })
    $elements = $Window.FindAll([Windows.Automation.TreeScope]::Descendants, [Windows.Automation.OrCondition]::new($conditions))
    $actualNames = @($elements | ForEach-Object { $_.Current.Name })
    if (($actualNames -join '|') -ne ($Names -join '|')) {
        throw "Expected navigation order '$($Names -join ', ')'; found '$($actualNames -join ', ')'."
    }
}

function Toggle-Checkbox {
    param($Window, [string]$Id)
    $control = Find-Control $Window 'Id' $Id
    for ($i = 0; $i -lt 100 -and $null -eq $control; $i++) {
        Start-Sleep -Milliseconds 100
        $control = Find-Control $Window 'Id' $Id
    }
    if ($null -eq $control -and $Id -like 'Office*') {
        $anchor = Find-Control $Window 'Id' 'OfficeLanguage'
        $parent = if ($null -ne $anchor) { [Windows.Automation.TreeWalker]::RawViewWalker.GetParent($anchor) }
        while ($null -ne $parent) {
            $scroll = $null
            if ($parent.TryGetCurrentPattern([Windows.Automation.ScrollPattern]::Pattern, [ref]$scroll) -and $scroll.Current.VerticallyScrollable) {
                foreach ($percent in @(0, 25, 50, 75, 100)) {
                    $scroll.SetScrollPercent(-1, $percent)
                    Start-Sleep -Milliseconds 100
                    $control = Find-Control $Window 'Id' $Id
                    if ($null -ne $control) { break }
                }
                break
            }
            $parent = [Windows.Automation.TreeWalker]::RawViewWalker.GetParent($parent)
        }
    }
    if ($null -eq $control) { throw "Checkbox '$Id' was not found." }
    for ($i = 0; $i -lt 100 -and -not $control.Current.IsEnabled; $i++) { Start-Sleep -Milliseconds 100 }
    if (-not $control.Current.IsEnabled) { throw "Checkbox '$Id' did not become available." }
    $control.GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern).Toggle()
}

function Open-Applications {
    param($Window)
    Select-Navigation $Window 'Id' 'CustomApplicationsNav'
    Wait-Text $Window 'ApplicationSelect_firefox' '*'
    $refresh = Find-Control $Window 'Id' 'ApplicationsRefresh'
    for ($i = 0; $i -lt 300 -and -not $refresh.Current.IsEnabled; $i++) {
        Start-Sleep -Milliseconds 100
    }
    if (-not $refresh.Current.IsEnabled) { throw 'Application version refresh did not finish.' }
}

function Select-ComboValue {
    param($Window, [string]$Id, [string]$Value)
    $combo = Wait-EnabledControl $Window 'Id' $Id
    $scrollItem = $null
    if ($combo.TryGetCurrentPattern([Windows.Automation.ScrollItemPattern]::Pattern, [ref]$scrollItem)) { $scrollItem.ScrollIntoView() }
    try { $combo.GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern).Expand() }
    catch { throw "Could not expand '$Id': $($_.Exception.Message)" }
    try { (Find-Control $Window 'Name' $Value).GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select() }
    catch { throw "Could not select '$Value' in '$Id': $($_.Exception.Message)" }
    if ($combo.Current.IsEnabled) { $combo.GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern).Collapse() }
}

function Wait-ComboSelection {
    param($Window, [string]$Id, [string]$Expected)
    $actual = ''
    for ($i = 0; $i -lt 100; $i++) {
        $combo = Find-Control $Window 'Id' $Id
        if ($null -ne $combo) {
            $selected = $combo.GetCurrentPattern([Windows.Automation.SelectionPattern]::Pattern).Current.GetSelection()
            $actual = if ($selected.Count -eq 1) { $selected[0].Current.Name } else { '' }
            if ($actual -eq $Expected) { return }
        }
        Start-Sleep -Milliseconds 100
    }
    throw "Combo '$Id' did not select '$Expected'. Last selection: '$actual'."
}

function Assert-X64Only {
    param($Window, [string]$Id)
    $combo = Wait-EnabledControl $Window 'Id' $Id
    $scrollItem = $null
    if ($combo.TryGetCurrentPattern([Windows.Automation.ScrollItemPattern]::Pattern, [ref]$scrollItem)) { $scrollItem.ScrollIntoView() }
    $expand = $combo.GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern)
    $expand.Expand()
    try {
        $items = $combo.FindAll([Windows.Automation.TreeScope]::Descendants,
            [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ControlTypeProperty, [Windows.Automation.ControlType]::ListItem))
        if ($items.Count -ne 1 -or $items[0].Current.Name -ne 'x64') { throw "Combo '$Id' offers a non-x64 architecture." }
    } finally { $expand.Collapse() }
}

function Test-ApplicationTags {
    param($Window, [string]$Root)
    Open-Applications $Window
    (Wait-EnabledControl $Window 'Id' 'Application_rdm').GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern).Expand()
    Wait-ComboSelection $Window 'ApplicationArchitecture_rdm' 'x64'
    Assert-X64Only $Window 'ApplicationArchitecture_rdm'
    Wait-Text $Window 'ApplicationInstallHint_rdm' '*msiexec.exe /i "installer-filename.msi" /qn /norestart'
    Wait-Text $Window 'ApplicationVersionTags_rdm' 'Windows, x64'
    (Wait-EnabledControl $Window 'Id' 'Application_powertoys').GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern).Expand()
    Wait-ComboSelection $Window 'ApplicationArchitecture_powertoys' 'x64'
    Assert-X64Only $Window 'ApplicationArchitecture_powertoys'
    Wait-Text $Window 'ApplicationInstallHint_powertoys' '*"installer-filename.exe" /quiet /norestart'
    Wait-Text $Window 'ApplicationVersionTags_powertoys' 'Windows, x64'
    (Wait-EnabledControl $Window 'Id' 'Application_windirstat').GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern).Expand()
    Wait-ComboSelection $Window 'ApplicationArchitecture_windirstat' 'x64'
    Assert-X64Only $Window 'ApplicationArchitecture_windirstat'
    Wait-Text $Window 'ApplicationInstallHint_windirstat' '*msiexec.exe /i "installer-filename.msi" /qn /norestart'
    Wait-Text $Window 'ApplicationVersionTags_windirstat' 'Windows, x64'
    (Wait-EnabledControl $Window 'Id' 'Application_obsidian').GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern).Expand()
    Wait-ComboSelection $Window 'ApplicationArchitecture_obsidian' 'x64'
    Wait-Text $Window 'ApplicationInstallHint_obsidian' '*"installer-filename.exe" /S /allusers'
    (Wait-EnabledControl $Window 'Id' 'Application_sysinternals').GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern).Expand()
    Wait-ComboSelection $Window 'ApplicationArchitecture_sysinternals' 'x64'
    Wait-Text $Window 'ApplicationInstallHint_sysinternals' "*Expand-Archive*SysinternalsSuite.zip*C:\SysInternals*"
    (Wait-EnabledControl $Window 'Id' 'Application_git').GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern).Expand()
    Wait-ComboSelection $Window 'ApplicationArchitecture_git' 'x64'
    Wait-Text $Window 'ApplicationInstallHint_git' '*"installer-filename.exe" /SP- /VERYSILENT /SUPPRESSMSGBOXES /NORESTART'
    (Wait-EnabledControl $Window 'Id' 'Application_chrome').GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern).Expand()
    Wait-ComboSelection $Window 'ApplicationArchitecture_chrome' 'x64'
    Wait-Text $Window 'ApplicationInstallHint_chrome' '*msiexec.exe /i "installer-filename.msi" /qn /norestart'
    (Wait-EnabledControl $Window 'Id' 'Application_brave').GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern).Expand()
    Wait-ComboSelection $Window 'ApplicationArchitecture_brave' 'x64'
    Wait-Text $Window 'ApplicationInstallHint_brave' '*"installer-filename.exe" /silent /install'
    (Wait-EnabledControl $Window 'Id' 'Application_libreoffice').GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern).Expand()
    Wait-ComboSelection $Window 'ApplicationArchitecture_libreoffice' 'x64'
    Wait-Text $Window 'ApplicationInstallHint_libreoffice' '*msiexec.exe /i "installer-filename.msi" /qn /norestart'
    (Wait-EnabledControl $Window 'Id' 'Application_vscode').GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern).Expand()
    Assert-X64Only $Window 'ApplicationArchitecture_vscode'
    Wait-Text $Window 'ApplicationInstallHint_vscode' 'Example installation command (actual filename is determined at download):*'
    Wait-Text $Window 'ApplicationVersionTags_vscode' 'Windows, x64'
    Wait-Text $Window 'ApplicationAutomationTags_vscode' '*Scheduled Tasks*version tags: x64.*'
    Set-Field $Window 'ApplicationVersionTags_vscode' 'Pilot, X64, Windows, x64'
    (Find-Control $Window 'Id' 'ApplicationItemTags_vscode').SetFocus()
    Wait-Text $Window 'ApplicationVersionTags_vscode' 'Pilot, Windows, x64'
    if ((Find-Control $Window 'Id' 'ApplicationAutomationTags_vscode').Current.Name -like '*Language:*') {
        throw 'Nonlocalized applications must not require a language tag.'
    }

    @{
        id = 'd819ff51-72a1-4e3c-bdf3-fcb69cf1bbab'; name = 'Firefox'
        contentItemType = 'Folder'; contentItemPurpose = 'Application'; lastModifiedDate = 1797210152
        tags = @('Existing item')
    } | ConvertTo-Json | Set-Content (Join-Path $Root 'server-content-item.json')
    @(@{ versionNo = 1; contentSize = 1234; description = 'Application version: 1.0'
        tags = @('Existing version', 'x86', 'Language:de') }) |
        ConvertTo-Json -AsArray | Set-Content (Join-Path $Root 'server-content-versions.json')
    Invoke-Control $Window 'Id' 'ConnectButton'
    Wait-Text $Window 'ConnectionText' 'Connected to https://example.test:7281*'
    Open-Applications $Window
    (Find-Control $Window 'Id' 'Application_firefox').GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern).Expand()
    Wait-Text $Window 'ApplicationItemTags_firefox' 'Existing item'
    Wait-Text $Window 'ApplicationVersionTags_firefox' 'Existing version, Windows, x64, en-US'
    Wait-ComboSelection $Window 'ApplicationArchitecture_firefox' 'x64'
    Assert-X64Only $Window 'ApplicationArchitecture_firefox'
    Select-ComboValue $Window 'ApplicationLanguage_firefox' 'de'
    Wait-Text $Window 'ApplicationVersionTags_firefox' 'Existing version, Windows, x64, de'
    Wait-Text $Window 'ApplicationAutomationTags_firefox' '*version tags: x64, de.*'
    Save-TaskScreenshot $Window 'application-tags'
    Select-ComboValue $Window 'ApplicationLanguage_firefox' 'es-ES'
    Wait-Text $Window 'ApplicationVersionTags_firefox' 'Existing version, Windows, x64, es-ES'
    Select-ComboValue $Window 'ApplicationLanguage_firefox' 'de'
    Set-Field $Window 'ApplicationVersionTags_firefox' 'Pilot, en-US, Language:fr, de, Windows, x86'
    (Find-Control $Window 'Id' 'ApplicationItemTags_firefox').SetFocus()
    Wait-Text $Window 'ApplicationVersionTags_firefox' 'Pilot, Windows, x64, de'
    (Find-Control $Window 'Id' 'ApplicationVersionTags_firefox').SetFocus()
    Set-Field $Window 'ApplicationVersionTags_firefox' ''
    (Find-Control $Window 'Id' 'ApplicationItemTags_firefox').SetFocus()
    Wait-Text $Window 'ApplicationVersionTags_firefox' 'Windows, x64, de'
    Invoke-Control $Window 'Id' 'ApplicationsRefresh'
    Open-Applications $Window
    Wait-Text $Window 'ApplicationVersionTags_firefox' 'Windows, x64, de'
    Wait-Text $Window 'ApplicationVersionTags_vscode' 'Pilot, Windows, x64'
    if (Test-Path (Join-Path $Root 'writes.log')) { throw 'Editing application tags wrote to the server.' }
    Close-Window $Window
    Write-Host 'PASS: Application version tags follow architecture/language, preserve custom edits across refresh, and explain scheduled auto-update requirements'
}

function Test-OfficeStatus {
    param($Window, [string]$Root)
    Select-Navigation $Window 'Id' 'OfficeNav'
    Wait-Text $Window 'OfficeUpdateBanner' 'Connect to compare Office builds'
    Invoke-Control $Window 'Id' 'HelpToggle'
    Wait-HelpSection $Window 'office'
    Wait-Text $Window 'HelpText_office-profiles' '*separate*not versions of the same item*'
    Select-ComboValue $Window 'OfficeProfile' 'Variant 1'
    Wait-Text $Window 'OfficeName' 'Microsoft Office 365 variant 1'
    Select-ComboValue $Window 'OfficeProfile' 'Default'
    Wait-Text $Window 'OfficeName' 'Microsoft Office 365'
    Invoke-Control $Window 'Id' 'HelpClose'
    Wait-HiddenControl $Window 'HelpHeading'
    Invoke-Control $Window 'Id' 'HelpToggle'
    Wait-HelpSection $Window 'office'
    Invoke-Control $Window 'Id' 'HelpToggle'
    Wait-HiddenControl $Window 'HelpHeading'
    $transform = $null
    if ($Window.TryGetCurrentPattern([Windows.Automation.TransformPattern]::Pattern, [ref]$transform) -and $transform.Current.CanResize) {
        $originalBounds = $Window.Current.BoundingRectangle
        try {
            $transform.Resize(1000, 800)
            Start-Sleep -Milliseconds 500
            Invoke-Control $Window 'Id' 'HelpToggle'
            Wait-HelpSection $Window 'office'
            Save-TaskScreenshot $Window 'office-help-narrow'
            $scroll = (Wait-EnabledControl $Window 'Id' 'HelpScroll').GetCurrentPattern([Windows.Automation.ScrollPattern]::Pattern)
            if (-not $scroll.Current.VerticallyScrollable) { throw 'The guide did not scroll in a narrow window.' }
            $scroll.SetScrollPercent(-1, 100)
            Wait-HelpSection $Window 'unavailable'
            Invoke-Control $Window 'Id' 'HelpClose'
            Wait-HiddenControl $Window 'HelpHeading'
        }
        finally { $transform.Resize($originalBounds.Width, $originalBounds.Height) }
    }
    if ((Find-Control $Window 'Id' 'OfficeChanges').Current.IsEnabled) { throw 'Office changes were enabled without compared builds.' }
    @{
        id = 'd819ff51-72a1-4e3c-bdf3-fcb69cf1bbab'; name = 'Microsoft Office 365'
        contentItemType = 'Folder'; contentItemPurpose = 'Application'; lastModifiedDate = 1797210152
    } | ConvertTo-Json | Set-Content (Join-Path $Root 'server-content-item.json')
    $versionsPath = Join-Path $Root 'server-content-versions.json'
    @(@{ versionNo = 1; contentSize = 1234; description = 'Office build 16.0.20625.20206' }) |
        ConvertTo-Json -AsArray | Set-Content $versionsPath
    Invoke-Control $Window 'Id' 'ConnectButton'
    Wait-Text $Window 'ConnectionText' 'Connected to*'
    Wait-Text $Window 'OfficeOnlineStatus' 'Available online build (Current): 16.0.*'
    $onlineText = (Find-Control $Window 'Id' 'OfficeOnlineStatus').Current.Name
    $online = [version]([regex]::Match($onlineText, '\d+\.\d+\.\d+\.\d+').Value)
    if ($online -le [version]'16.0.20625.20206') { throw 'The focused Office fixture requires a newer online build.' }
    Select-Navigation $Window 'Name' 'Settings'
    Set-Field $Window 'DashboardBox' ''
    Select-Navigation $Window 'Id' 'OfficeNav'
    foreach ($theme in @('Light', 'Dark')) {
        Select-Navigation $Window 'Name' 'Settings'
        Select-ComboValue $Window 'ThemeBox' $theme
        Select-Navigation $Window 'Id' 'OfficeNav'
        Wait-Text $Window 'OfficeUpdateBanner' 'Office update available'
        $banner = Find-Control $Window 'Id' 'OfficeUpdateBanner'
        if ($banner.Current.ItemStatus -ne 'Warning' -or $banner.Current.IsOffscreen -or $banner.Current.BoundingRectangle.Height -lt 60) {
            throw "The Office update warning was not prominent and initially visible in $theme mode."
        }
        Save-TaskScreenshot $Window "office-status-$theme"
        Invoke-Control $Window 'Id' 'HelpToggle'
        Wait-HelpSection $Window 'office'
        Save-TaskScreenshot $Window "office-help-$theme"
        Invoke-Control $Window 'Id' 'HelpClose'
        Wait-HiddenControl $Window 'HelpHeading'
    }
    Invoke-Control $Window 'Id' 'OfficeChanges'
    Wait-Text $Window 'OfficeChangesRange' "*Uploaded: 16.0.20625.20206*Online (Current): $online*"
    Wait-Text $Window "OfficeChangeBuild_$online" "Build $online*"
    Wait-Text $Window 'OfficeChangesCoverage' '*generic fixes*'
    Invoke-DialogAction $Window 'Office changes since uploaded build' 'Close'
    foreach ($case in @(
        @{ Build = $online.ToString(); Title = 'Office is up to date'; Severity = 'Success' },
        @{ Build = [version]::new($online.Major, $online.Minor, $online.Build, $online.Revision + 1).ToString()
            Title = 'Uploaded Office build is newer'; Severity = 'Informational' },
        @{ Build = ''; Title = 'Uploaded Office build unknown'; Severity = 'Warning' }
    )) {
        @(@{ versionNo = 1; contentSize = 1234; description = if ($case.Build) { "Office build $($case.Build)" } else { 'No build recorded' } }) |
            ConvertTo-Json -AsArray | Set-Content $versionsPath
        Invoke-Control $Window 'Id' 'OfficeStatusRefresh'
        Wait-Text $Window 'OfficeUpdateBanner' $case.Title
        if ((Find-Control $Window 'Id' 'OfficeUpdateBanner').Current.ItemStatus -ne $case.Severity -or
            (Find-Control $Window 'Id' 'OfficeChanges').Current.IsEnabled) {
            throw "Office comparison state '$($case.Title)' had the wrong severity or enabled unavailable changes."
        }
    }
    Select-ComboValue $Window 'OfficeProfile' 'Variant 1'
    Wait-Text $Window 'OfficeUpdateBanner' 'Office content not created'
    if ((Find-Control $Window 'Id' 'OfficeChanges').Current.IsEnabled) { throw 'A missing Office item enabled changes without a baseline.' }
    Invoke-Control $Window 'Id' 'OfficeBuildButton'
    Invoke-DialogAction $Window 'Build and upload Office?' 'Cancel'
    Select-ComboValue $Window 'OfficeProfile' 'Default'
    Wait-Text $Window 'OfficeUpdateBanner' 'Uploaded Office build unknown'
    Set-Field $Window 'OfficeXmlPath' (Join-Path $Root 'missing-office.xml')
    Wait-Text $Window 'OfficeUpdateBanner' 'Refresh Office status'
    Invoke-Control $Window 'Id' 'OfficeStatusRefresh'
    Wait-Text $Window 'OfficeUpdateBanner' 'Office comparison unavailable'
    if ((Find-Control $Window 'Id' 'OfficeChanges').Current.IsEnabled) { throw 'Failed Office comparisons retained stale change details.' }
    Invoke-Control $Window 'Name' 'Disconnect'
    Select-Navigation $Window 'Id' 'OfficeNav'
    Wait-Text $Window 'OfficeUpdateBanner' 'Connect to compare Office builds'
    if (Test-Path (Join-Path $Root 'writes.log')) { throw 'Office status or release-note inspection wrote to the server.' }
    Close-Window $Window
    Write-Host 'PASS: prominent light/dark Office updates, official changes since uploaded build, equal/newer/unknown/missing/error/disconnected states, and no server writes'
}

function Start-Window {
    $script:process = Start-Process -FilePath $ExePath -PassThru
    $condition = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ProcessIdProperty, $script:process.Id)
    for ($i = 0; $i -lt 100; $i++) {
        Start-Sleep -Milliseconds 200
        if ($script:process.HasExited) { throw "The native app exited during startup: $($script:process.ExitCode)" }
        $windows = [Windows.Automation.AutomationElement]::RootElement.FindAll([Windows.Automation.TreeScope]::Children, $condition)
        foreach ($candidate in $windows) {
            if ($candidate.Current.Name -ne 'DeployR Companion') { continue }
            if ($null -ne (Find-Control $candidate 'Id' 'ConnectButton')) {
                Write-Host "LAUNCH: $(Get-Date -Format o) | $($candidate.Current.Name) | PID $($script:process.Id) | $($script:process.Path)"
                return $candidate
            }
        }
    }
    $diagnostic = foreach ($candidate in $windows) {
        if ($candidate.Current.Name -ne 'DeployR Companion') { continue }
        $textCondition = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ControlTypeProperty, [Windows.Automation.ControlType]::Text)
        $texts = @($candidate.FindAll([Windows.Automation.TreeScope]::Descendants, $textCondition) | ForEach-Object { $_.Current.Name })
        "$($candidate.Current.Name): $($texts -join ' | ')"
    }
    throw "The WinUI window did not appear. $($diagnostic -join '; ')"
}

function Close-Window {
    param($Window)
    for ($i = 0; $i -lt 50; $i++) {
        if ((Find-Control $Window 'Id' 'ConnectButton').Current.IsEnabled) { break }
        Start-Sleep -Milliseconds 100
    }
    $Window.GetCurrentPattern([Windows.Automation.WindowPattern]::Pattern).Close()
    if (-not $script:process.WaitForExit(10000)) { throw 'The native app could not close normally.' }
    if ($script:process.ExitCode -ne 0) { throw "The native app exited with code $($script:process.ExitCode)." }
    $script:process.Dispose()
    $script:process = $null
}

function Start-Import {
    param($Window)
    Invoke-Control $Window 'Id' 'ImportButton'
    Invoke-DialogAction $Window 'Import selected steps?' 'Scan & import'
}

function Select-CatalogStep {
    param($Window, [string]$Search, [string]$Name)
    Set-Field $Window 'SearchBox' $Search
    # TextChanged replaces the list after the search field reflects the new value.
    $list = Find-Control $Window 'Id' 'CatalogList'
    $condition = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ControlTypeProperty, [Windows.Automation.ControlType]::ListItem)
    for ($i = 0; $i -lt 50; $i++) {
        $rows = $list.FindAll([Windows.Automation.TreeScope]::Descendants, $condition)
        if ($rows.Count -eq 1 -and $rows[0].Current.Name -eq $Name -and -not $rows[0].Current.IsOffscreen) {
            $rows[0].GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
            Wait-Text $Window 'SelectionText' '1 step(s) selected'
            return
        }
        Start-Sleep -Milliseconds 100
    }
    throw "Search for '$Search' did not show exactly one selectable step named '$Name'."
}

function Test-ConnectionUrlCopy {
    param($Window)
    Select-Navigation $Window 'Name' 'Settings'
    Add-Type -AssemblyName System.Windows.Forms
    $previousClipboard = [System.Windows.Forms.Clipboard]::GetDataObject()
    try {
        foreach ($field in @(
            @('ServerBox', 'https://example.test:7281'), @('DashboardBox', 'https://example.test/Dashboard')
        )) {
            $control = Find-Control $Window 'Id' $field[0]
            $control.SetFocus()
            [System.Windows.Forms.SendKeys]::SendWait('^a')
            [System.Windows.Forms.SendKeys]::SendWait('^c')
            Start-Sleep -Milliseconds 300
            if ([System.Windows.Forms.Clipboard]::GetText() -ne $field[1]) {
                throw "Ctrl+C did not copy the selected URL from '$($field[0])'."
            }
        }
    }
    finally {
        if ($null -ne $previousClipboard) { [System.Windows.Forms.Clipboard]::SetDataObject($previousClipboard, $true) }
        else { [System.Windows.Forms.Clipboard]::Clear() }
    }
    Write-Host 'PASS: Ctrl+A and Ctrl+C copy the editable DeployR and Dashboard URLs'
}

function Test-ServerProfiles {
    param($Window)
    Select-Navigation $Window 'Name' 'Settings'
    Invoke-Control $Window 'Id' 'ConnectButton'
    Wait-Text $Window 'ConnectionText' 'Connected to https://example.test:7281*'
    Set-Field $Window 'ServerProfileNameBox' 'Original server'
    Set-Field $Window 'SourceRepoBox' (Join-Path $root 'original-server-repo')
    Invoke-Control $Window 'Id' 'SaveButton'
    $savedBeforeAdd = Get-SettingsText
    Invoke-Control $Window 'Id' 'AddServerButton'
    Wait-Text $Window 'ServerBox' 'https://'
    Wait-Text $Window 'DashboardBox' 'https://'
    Wait-Text $Window 'SourceRepoBox' ''
    Wait-Text $Window 'ConnectionText' 'Not connected*'
    if ((Get-SettingsText) -ne $savedBeforeAdd) {
        throw 'Adding a server profile implicitly saved settings.'
    }
    Set-Field $Window 'ServerProfileNameBox' 'Second server'
    Set-Field $Window 'SourceRepoBox' (Join-Path $root 'second-server-repo')
    Set-Field $Window 'ServerBox' 'https://second.example.test:7281'
    Wait-Text $Window 'DashboardBox' 'https://second.example.test:9000/Dashboard'
    Set-Field $Window 'ServerBox' 'https://renamed.example.test:7443'
    Wait-Text $Window 'DashboardBox' 'https://renamed.example.test:9000/Dashboard'
    Set-Field $Window 'DashboardBox' 'https://second.example.test:9000'
    Set-Field $Window 'ServerBox' 'https://second.example.test:7281'
    Wait-Text $Window 'DashboardBox' 'https://second.example.test:9000'
    Invoke-Control $Window 'Id' 'DefaultServerButton'
    Wait-Text $Window 'DefaultServerText' 'Startup default: Second server'
    if ((Get-SettingsText) -ne $savedBeforeAdd) {
        throw 'Making a server the default implicitly saved settings.'
    }
    Invoke-Control $Window 'Id' 'SaveButton'
    Select-ComboValue $Window 'ServerProfilePicker' 'Original server'
    Wait-Text $Window 'ServerBox' 'https://example.test:7281'
    Wait-Text $Window 'SourceRepoBox' (Join-Path $root 'original-server-repo')
    Wait-Text $Window 'ConnectionText' 'Not connected*'
    Close-Window $Window
    $Window = Start-Window
    Wait-Text $Window 'VersionText' '*Module: 9.8.7*'
    Select-Navigation $Window 'Name' 'Settings'
    Wait-Text $Window 'ServerProfileNameBox' 'Second server'
    Wait-Text $Window 'ServerBox' 'https://second.example.test:7281'
    Wait-Text $Window 'DashboardBox' 'https://second.example.test:9000'
    Wait-Text $Window 'SourceRepoBox' (Join-Path $root 'second-server-repo')
    Invoke-Control $Window 'Id' 'RemoveServerButton'
    Invoke-DialogAction $Window 'Remove server profile?' 'Remove'
    Wait-Text $Window 'ServerProfileNameBox' 'Original server'
    Invoke-Control $Window 'Id' 'SaveButton'
    Close-Window $Window
    Write-Host 'PASS: adding, switching, default startup, and removing server profiles without retaining the previous connection'
    Write-Host 'PASS: HTTPS pre-fills, same-host Dashboard suggestions, and preserving manual Dashboard URLs across edits and restarts'
}

function Test-Persistence {
    param($Window)
    $savedBeforeConnect = Get-SettingsText
    Select-Navigation $Window 'Name' 'Settings'
    Set-Field $Window 'ServerProfileNameBox' 'Unsaved name'
    Set-Field $Window 'SourceRepoBox' (Join-Path $root 'unsaved-source-repo')
    Select-ComboValue $Window 'ThemeBox' 'Light'
    Toggle-Checkbox $Window 'SavePasscodeBox'
    Invoke-Control $Window 'Id' 'ConnectButton'
    Wait-Text $Window 'ConnectionText' 'Connected to https://example.test:7281*'
    if ((Get-SettingsText) -ne $savedBeforeConnect) {
        throw 'Connect persisted unsaved Settings edits.'
    }
    Invoke-Control $Window 'Name' 'Disconnect'
    Wait-Text $Window 'ConnectionText' 'Disconnected - select Connect to sign in again'
    Select-Navigation $Window 'Id' 'OfficeNav'
    $officeProfiles = @('Default', 'Variant 1', 'Variant 2', 'Variant 3')
    foreach ($profile in $officeProfiles) {
        Select-ComboValue $Window 'OfficeProfile' $profile
        Set-Field $Window 'OfficeCompany' "Retained $profile"
    }
    $savedAfterOffice = Get-SettingsText
    $officeSettings = $savedAfterOffice | ConvertFrom-Json
    if ($officeSettings.theme -ne 'Dark' -or -not $officeSettings.savePasscode -or
        $officeSettings.downloadPath -ne (Join-Path $root 'downloads')) {
        throw 'Office auto-save persisted unsaved Settings edits.'
    }
    Open-Applications $Window
    Toggle-Checkbox $Window 'ApplicationSelect_firefox'
    Toggle-Checkbox $Window 'ApplicationSelect_thunderbird'
    (Find-Control $Window 'Id' 'Application_firefox').GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern).Expand()
    Select-ComboValue $Window 'ApplicationLanguage_firefox' 'de'
    Set-Field $Window 'ApplicationItemTags_firefox' 'Session-only tags'
    Toggle-Checkbox $Window 'ApplicationNewVersion_firefox'
    Select-Navigation $Window 'Id' 'StepsNav'
    $list = Find-Control $Window 'Id' 'CatalogList'
    $itemCondition = [Windows.Automation.PropertyCondition]::new(
        [Windows.Automation.AutomationElement]::ControlTypeProperty, [Windows.Automation.ControlType]::ListItem)
    if ((Find-Control $Window 'Id' 'StepsNav').Current.ItemStatus -ne 'New step definitions available' -or
        $list.FindFirst([Windows.Automation.TreeScope]::Descendants, $itemCondition).Current.Name -ne 'WMI Explorer fixture') {
        throw 'The recent catalog entry did not show the NEW badge and appear first.'
    }
    Select-ComboValue $Window 'CatalogSort' 'Name (A-Z)'
    if ($list.FindFirst([Windows.Automation.TreeScope]::Descendants, $itemCondition).Current.Name -ne 'Other fixture') {
        throw 'The alphabetical catalog sort did not move the other entry first.'
    }
    Set-Field $Window 'SearchBox' 'WMI'
    Wait-Text $Window 'CatalogCount' '1 of 2 step definitions'
    $row = $list.FindFirst([Windows.Automation.TreeScope]::Descendants, $itemCondition)
    $row.GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
    Wait-Text $Window 'SelectionText' '1 step(s) selected'
    Select-ComboValue $Window 'CatalogSort' 'Newest first'
    Wait-Text $Window 'SearchBox' 'WMI'
    Wait-Text $Window 'CatalogCount' '1 of 2 step definitions'
    Wait-Text $Window 'SelectionText' '1 step(s) selected'
    Close-Window $Window
    if ((Get-SettingsText) -ne $savedAfterOffice) {
        throw 'Application/step selection or closing the app saved settings.'
    }

    $Window = Start-Window
    Wait-Text $Window 'VersionText' '*Module: 9.8.7*'
    Select-Navigation $Window 'Id' 'StepsNav'
    Wait-Text $Window 'SearchBox' ''
    Wait-Text $Window 'SelectionText' 'No steps selected'
    Select-Navigation $Window 'Name' 'Settings'
    Wait-Text $Window 'ServerProfileNameBox' 'https://example.test:7281'
    Wait-Text $Window 'SourceRepoBox' ''
    Select-Navigation $Window 'Id' 'OfficeNav'
    foreach ($profile in $officeProfiles) {
        Select-ComboValue $Window 'OfficeProfile' $profile
        Wait-Text $Window 'OfficeCompany' "Retained $profile"
    }
    Open-Applications $Window
    foreach ($id in @('ApplicationSelect_firefox', 'ApplicationSelect_thunderbird')) {
        $checkbox = Find-Control $Window 'Id' $id
        if ($checkbox.GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern).Current.ToggleState -ne
            [Windows.Automation.ToggleState]::Off) {
            throw "Application checkbox '$id' was restored after relaunch."
        }
    }
    (Find-Control $Window 'Id' 'Application_firefox').GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern).Expand()
    Wait-Text $Window 'ApplicationItemTags_firefox' ''
    $architecture = (Find-Control $Window 'Id' 'ApplicationArchitecture_firefox').GetCurrentPattern(
        [Windows.Automation.SelectionPattern]::Pattern).Current.GetSelection()
    if ($architecture[0].Current.Name -ne 'x64' -or
        (Find-Control $Window 'Id' 'ApplicationNewVersion_firefox').GetCurrentPattern(
            [Windows.Automation.TogglePattern]::Pattern).Current.ToggleState -ne [Windows.Automation.ToggleState]::Off) {
        throw 'Application architecture/version options were restored after relaunch.'
    }
    Toggle-Checkbox $Window 'ApplicationSelect_firefox'
    Select-Navigation $Window 'Name' 'Settings'
    Set-Field $Window 'ServerProfileNameBox' 'Explicitly saved'
    Set-Field $Window 'SourceRepoBox' (Join-Path $root 'saved-source-repo')
    Invoke-Control $Window 'Id' 'SaveButton'
    Set-Field $Window 'SourceRepoBox' 'invalid-unsaved-path'
    Close-Window $Window
    $Window = Start-Window
    Wait-Text $Window 'VersionText' '*Module: 9.8.7*'
    Select-Navigation $Window 'Name' 'Settings'
    Wait-Text $Window 'ServerProfileNameBox' 'Explicitly saved'
    Wait-Text $Window 'SourceRepoBox' (Join-Path $root 'saved-source-repo')
    Open-Applications $Window
    if ((Find-Control $Window 'Id' 'ApplicationSelect_firefox').GetCurrentPattern(
            [Windows.Automation.TogglePattern]::Pattern).Current.ToggleState -ne [Windows.Automation.ToggleState]::Off) {
        throw 'Save settings persisted an application selection.'
    }
    Select-Navigation $Window 'Id' 'OfficeNav'
    foreach ($profile in $officeProfiles) {
        Select-ComboValue $Window 'OfficeProfile' $profile
        Wait-Text $Window 'OfficeCompany' "Retained $profile"
    }
    Close-Window $Window
    Write-Host 'PASS: only Save settings commits Settings edits; Connect and exit do not save drafts'
    Write-Host 'PASS: all four Office profiles persist while application options and step selections reset across launches'
}

try {
    $module = Join-Path $root 'client\PSModules\DeployR.Utility'
    New-Item -ItemType Directory -Path $module, $data -Force | Out-Null
    "@{ ModuleVersion = '9.8.7'; RootModule = 'DeployR.Utility.psm1' }" | Set-Content (Join-Path $module 'DeployR.Utility.psd1')
    @'
$script:authenticated = $false
function Connect-DeployR {
    [CmdletBinding()] param($Url, $Passcode)
    if (Test-Path (Join-Path $env:COMPANION_NATIVE_UI_ROOT 'connection-rejected')) { throw 'Fixture authentication rejected.' }
    if (Test-Path (Join-Path $env:COMPANION_NATIVE_UI_ROOT 'local-server')) {
        if ($Url -ne (Get-Content (Join-Path $env:COMPANION_NATIVE_UI_ROOT 'local-server') -Raw).Trim()) { throw 'Fixture authentication rejected.' }
        if (Test-Path (Join-Path $env:COMPANION_NATIVE_UI_ROOT 'product-checks.log')) { throw 'The product check started before the connection.' }
        Add-Content (Join-Path $env:COMPANION_NATIVE_UI_ROOT 'connect.log') 'connect'
        $script:authenticated = $true
        return
    }
    if ($Url -eq 'https://waiting.test:7281') {
        'waiting' | Set-Content (Join-Path $env:COMPANION_NATIVE_UI_ROOT 'waiting')
        Start-Sleep -Seconds 120
    }
    if ($Url -ne 'https://example.test:7281' -or $Passcode -ne 'fixture-ui-passcode') { throw 'Fixture authentication rejected.' }
    Add-Content (Join-Path $env:COMPANION_NATIVE_UI_ROOT 'connect.log') 'connect'
    $script:authenticated = $true
}
function Get-DeployRMetadata {
    [CmdletBinding()] param($Type, $Id, $Version, [switch]$Export)
    if (-not $script:authenticated) { throw 'Fixture authentication was lost.' }
    if ($Type -eq 'StepDefinition') {
        $items = Get-Content (Join-Path $env:COMPANION_NATIVE_UI_ROOT 'server-steps.json') -Raw | ConvertFrom-Json
        if ($Export) { return $items | Where-Object id -eq $Id | ConvertTo-Json -Depth 10 }
        $items
    }
    elseif ($Type -eq 'ContentItem') {
        if (Test-Path (Join-Path $env:COMPANION_NATIVE_UI_ROOT 'application-server-failure')) { throw 'Fixture server inventory failed.' }
        if (Test-Path (Join-Path $env:COMPANION_NATIVE_UI_ROOT 'content-deleted')) {
            if ($Id) { throw [Net.Http.HttpRequestException]::new('Fixture content not found.', $null, [Net.HttpStatusCode]::NotFound) }
            return
        }
        $winPEStatus = Join-Path $env:COMPANION_NATIVE_UI_ROOT 'winpe-status.json'
        if (Test-Path $winPEStatus) {
            Add-Content (Join-Path $env:COMPANION_NATIVE_UI_ROOT 'winpe-reads.log') $(if ($Id) { "item:$Id" } else { 'list' })
            $items = @(Get-Content $winPEStatus -Raw | ConvertFrom-Json)
            if ($Id) { return $items | Where-Object id -eq $Id }
            return $items
        }
        $item = Get-Content (Join-Path $env:COMPANION_NATIVE_UI_ROOT 'server-content-item.json') -Raw | ConvertFrom-Json
        $extraPath = Join-Path $env:COMPANION_NATIVE_UI_ROOT 'server-content-extra.json'
        if (Test-Path $extraPath) {
            $extra = Get-Content $extraPath -Raw | ConvertFrom-Json
            if ($Id -eq $extra.id) { return $extra }
            if (-not $Id) { return $item, $extra }
        }
        if ($Id) {
            $item | Add-Member -NotePropertyName versions -NotePropertyValue @(
                Get-Content (Join-Path $env:COMPANION_NATIVE_UI_ROOT 'server-content-versions.json') -Raw | ConvertFrom-Json
            ) -Force
        }
        return $item
    }
    elseif ($Type -eq 'ContentItemVersion') {
        Get-Content (Join-Path $env:COMPANION_NATIVE_UI_ROOT 'server-content-versions.json') -Raw | ConvertFrom-Json |
            Where-Object versionNo -eq $Version
    }
    elseif ($Type -eq 'BootImage') {
        [pscustomobject]@{
            id = '00000003-0000-0000-0000-000000000001'; name = 'Windows PE x64'
            architecture = 'x64'; platform = 'Windows'; status = 'Pending'
            relativePath = 'Content/Boot/winpe_amd64.wim'; lastGeneratedStatus = 'Generating...'
            driversContentItem = 'd819ff51-72a1-4e3c-bdf3-fcb69cf1bbab:1'
        }
        if (Test-Path (Join-Path $env:COMPANION_NATIVE_UI_ROOT 'second-boot')) {
            [pscustomobject]@{
                id = '00000003-0000-0000-0000-000000000002'; name = 'Windows PE x64 alternate'
                architecture = 'x64'; platform = 'Windows'; status = 'Generated'
                relativePath = 'Content/Boot/alternate.wim'; lastGeneratedStatus = 'Generated'
            }
        }
    }
}
function Remove-DeployRMetadata {
    [CmdletBinding()] param($Type, $Object)
    if (-not $script:authenticated -or $Type -ne 'ContentItem' -or $Object.id -ne 'd819ff51-72a1-4e3c-bdf3-fcb69cf1bbab') {
        throw 'Unexpected fixture content deletion.'
    }
    Add-Content (Join-Path $env:COMPANION_NATIVE_UI_ROOT 'writes.log') "delete:$($Object.id)"
    'deleted' | Set-Content (Join-Path $env:COMPANION_NATIVE_UI_ROOT 'content-deleted')
}
function Invoke-DeployRRestMethod {
    [CmdletBinding()] param($RelativeUri, $Method)
    if (-not $script:authenticated -or $Method -ne 'POST' -or
        $RelativeUri -ne '/v1/BootImage/00000003-0000-0000-0000-000000000002/Generate?regenerate=true') {
        throw 'Unexpected fixture regeneration request.'
    }
    Add-Content (Join-Path $env:COMPANION_NATIVE_UI_ROOT 'writes.log') "regenerate:$RelativeUri"
}
function Invoke-WebRequest {
    [CmdletBinding()] param($Uri, $Headers, $OutFile, $TimeoutSec)
    if ($Uri -notlike '*/StepDefJSONs/first.json') { throw 'Unexpected fixture download.' }
    Copy-Item (Join-Path $env:COMPANION_NATIVE_UI_ROOT 'definition.json') -Destination $OutFile
}
function Import-DeployRStepDefinition {
    [CmdletBinding()] param($SourceFile, [switch]$Force)
    if ($Force) { throw 'Unexpected forced create.' }
    $item = Get-Content $SourceFile -Raw | ConvertFrom-Json
    Add-Content (Join-Path $env:COMPANION_NATIVE_UI_ROOT 'writes.log') "create:$($item.id)"
}
function Set-DeployRMetadata {
    [CmdletBinding()] param($Type, $Object)
    if (Test-Path (Join-Path $env:COMPANION_NATIVE_UI_ROOT 'forbidden')) {
        throw [Net.Http.HttpRequestException]::new('Fixture write forbidden.', $null, [Net.HttpStatusCode]::Forbidden)
    }
    if ($Type -eq 'ContentItem') {
        $Object | ConvertTo-Json -Depth 20 | Set-Content (Join-Path $env:COMPANION_NATIVE_UI_ROOT 'server-content-item.json')
        Add-Content (Join-Path $env:COMPANION_NATIVE_UI_ROOT 'metadata-writes.log') 'item'
        return
    }
    if ($Type -eq 'ContentItemVersion') {
        $versions = @(Get-Content (Join-Path $env:COMPANION_NATIVE_UI_ROOT 'server-content-versions.json') -Raw | ConvertFrom-Json)
        $versions = @($versions | ForEach-Object { if ($_.versionNo -eq $Object.versionNo) { $Object } else { $_ } })
        ConvertTo-Json -InputObject $versions -Depth 20 | Set-Content (Join-Path $env:COMPANION_NATIVE_UI_ROOT 'server-content-versions.json')
        Add-Content (Join-Path $env:COMPANION_NATIVE_UI_ROOT 'metadata-writes.log') "version:$($Object.versionNo)"
        return
    }
    Add-Content (Join-Path $env:COMPANION_NATIVE_UI_ROOT 'writes.log') "update:$($Object.id)"
}
'@ | Set-Content (Join-Path $module 'DeployR.Utility.psm1')
if ($ServerSearchOnly) {
    @'
function Invoke-RestMethod {
    param($Uri, $Headers, $TimeoutSec)
    if ($Uri -ne 'https://raw.githubusercontent.com/gwblok/DeployRCompanion/main/StepDefinitions/StepDefinitions.json') {
        throw "Unexpected GitHub request: $Uri"
    }
    Get-Content (Join-Path $env:COMPANION_NATIVE_UI_ROOT 'server-step-catalog.json') -Raw | ConvertFrom-Json
}
'@ | Add-Content -LiteralPath (Join-Path $module 'DeployR.Utility.psm1')
}
if ($TransferOnly) {
    @'
$script:server = ''
$script:id = 'f773b057-22c4-4a8e-bbcc-a98919189b9e'
function Connect-DeployR {
[CmdletBinding()] param($Url, $Passcode)
if (($Url -eq 'https://example.test:7281' -and $Passcode -eq 'fixture-ui-passcode') -or
    ($Url -eq 'https://alternate.test:7281' -and $Passcode -eq 'fixture-alternate-passcode') -or
    ($Url -eq 'https://destination.test:7281' -and $Passcode -eq 'fixture-destination-passcode')) {
    $script:server = $Url
    Add-Content (Join-Path $env:COMPANION_NATIVE_UI_ROOT 'transfer-connect.log') $Url
} else { throw 'Fixture authentication rejected.' }
}
function Get-DeployRMetadata {
[CmdletBinding()] param($Type, $Id, [switch]$Export)
if (-not $script:server) { throw 'Fixture authentication was lost.' }
if ($Type -eq 'ContentItem') {
    $custom = [pscustomobject]@{ id = 'd819ff51-72a1-4e3c-bdf3-fcb69cf1bbab'; name = 'Content fixture'; readOnly = $false }
    $enrollmentToken = [pscustomobject]@{ id = '00000000-0000-0000-0000-000000000007'; name = 'DeployR Entra ID join bulk enrollment token'; readOnly = $false }
    $builtIn = [pscustomobject]@{
        id = '00000000-0000-0000-0000-000000000002'; name = 'DeployR Windows content'; readOnly = $true
        versions = @(@{ id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'; versionNo = 1
            hash = if ($script:server -eq 'https://destination.test:7281') { 'destination' } else { 'source' } })
    }
    $items = if ($script:server -eq 'https://destination.test:7281' -and
        (Test-Path (Join-Path $env:COMPANION_NATIVE_UI_ROOT 'destination-missing-builtin'))) { @($custom, $enrollmentToken) } else { @($custom, $builtIn, $enrollmentToken) }
    if ($Id) { return $items | Where-Object id -eq $Id }
    return $items
}
if ($Type -ne 'StepDefinition') { return }
$item = [pscustomobject]@{
    id = $script:id
    name = if ($script:server -eq 'https://example.test:7281') { 'Source fixture' }
           elseif ($script:server -eq 'https://alternate.test:7281') { 'Alternate fixture' }
           else { 'Destination fixture' }
    versions = @(@{ versionNo = 1; options = @(@{
        name = 'content'; type = 'Content'; defaultValue = '00000000-0000-0000-0000-000000000002:1'
    }, @{
        name = 'token'; type = 'Content'; defaultValue = '00000000-0000-0000-0000-000000000007:1'
    }) })
    readOnly = ($script:server -eq 'https://destination.test:7281' -and
                (Test-Path (Join-Path $env:COMPANION_NATIVE_UI_ROOT 'destination-readonly')))
}
$targetPath = Join-Path $env:COMPANION_NATIVE_UI_ROOT 'transferred-step.json'
if ($script:server -eq 'https://destination.test:7281' -and (Test-Path -LiteralPath $targetPath)) {
    $item = Get-Content -LiteralPath $targetPath -Raw | ConvertFrom-Json
}
if ($Id -and $Id -ne $script:id) { throw 'Unexpected fixture ID.' }
if ($Export) { return ($item | ConvertTo-Json -Depth 20 -Compress) }
return $item
}
function Export-DeployRContentItem {
[CmdletBinding()] param($Id, $DestinationFolder, [switch]$Compressed)
throw 'Unexpected content export.'
}
function Export-DeployRStepDefinition {
[CmdletBinding()] param($Id, $DestinationFolder)
Get-DeployRMetadata -Type StepDefinition -Id $Id | ConvertTo-Json -Depth 20 |
    Set-Content -LiteralPath (Join-Path $DestinationFolder "$Id.json")
}
function Invoke-DeployRRestMethod {
    [CmdletBinding()] param($RelativeUri, $Method, $Body)
    if ($script:server -ne 'https://destination.test:7281' -or $Method -ne 'PUT' -or $RelativeUri -ne "/v1/StepDefinition/$script:id") {
    throw 'Unexpected transfer write.'
    }
    Set-Content -LiteralPath (Join-Path $env:COMPANION_NATIVE_UI_ROOT 'transferred-step.json') -Value $Body
    Add-Content (Join-Path $env:COMPANION_NATIVE_UI_ROOT 'writes.log') $RelativeUri
}
'@ | Set-Content (Join-Path $module 'DeployR.Utility.psm1')
}
    Copy-Item (Join-Path $PSHOME 'pwsh.exe') (Join-Path $root 'client\TwoPint.DeployR.ClientEngine.dll')
    $step = @{ id = $definitionId; name = 'WMI Explorer fixture' }
    $step | ConvertTo-Json | Set-Content (Join-Path $root 'definition.json')
    $step | ConvertTo-Json | Set-Content (Join-Path $root 'server-steps.json')
    @{
        id = 'd819ff51-72a1-4e3c-bdf3-fcb69cf1bbab'; name = 'WinPE Driver Pack'
        contentItemType = 'Folder'; contentItemPurpose = 'Drivers'; tags = @('WinPE', 'Drivers')
    } | ConvertTo-Json | Set-Content (Join-Path $root 'server-content-item.json')
    @(
        @{ id = [guid]::NewGuid().ToString(); contentItemId = 'd819ff51-72a1-4e3c-bdf3-fcb69cf1bbab'; versionNo = 1; status = 'Active'; tags = @('production') }
        @{ id = [guid]::NewGuid().ToString(); contentItemId = 'd819ff51-72a1-4e3c-bdf3-fcb69cf1bbab'; versionNo = 2; status = 'In_Development'; tags = @() }
    ) | ConvertTo-Json -Depth 10 | Set-Content (Join-Path $root 'server-content-versions.json')
    if ($WinPEOnly) {
        # HP has a current and an older Companion-published version, Dell was added by hand, and Panasonic is missing until Refresh.
        $winPEItems = @(
            @{
                id = '6a1c1d1e-1111-4a4a-9a9a-000000000001'; name = 'Driver Pack - HP - WinPE'
                contentItemType = 'Folder'; contentItemPurpose = 'DriverPack'
                versions = @(
                    @{ versionNo = 1; status = 1; contentSize = 900; lastModifiedDate = 1765000000; driverManufacturer = 'HP'; driverModel = 'WinPE'
                        description = 'WinPE HP driver pack 3.30; source: https://hpia.hpcloud.hp.com/downloads/driverpackcatalog/fixture-330.exe' }
                    @{ versionNo = 2; status = 0; contentSize = 1000; lastModifiedDate = '2026-12-10T15:30:00Z'; driverManufacturer = 'HP'; driverModel = 'WinPE'
                        description = 'WinPE HP driver pack 3.40; source: https://hpia.hpcloud.hp.com/downloads/driverpackcatalog/fixture-340.exe' }
                )
            }
            @{
                id = '6a1c1d1e-1111-4a4a-9a9a-000000000002'; name = 'Driver Pack - Dell - WinPE'
                contentItemType = 'Folder'; contentItemPurpose = 'DriverPack'
                versions = @(@{ versionNo = 1; status = 'Active'; contentSize = 500; lastModifiedDate = ''; driverManufacturer = 'Dell'; driverModel = 'WinPE'
                    description = 'Dell WinPE drivers imported by hand' })
            }
        )
        ConvertTo-Json -InputObject $winPEItems -Depth 10 | Set-Content (Join-Path $root 'winpe-status.json')
    }
    @{ stepDefinitions = @(
        @{ id = $definitionId; name = $step.name; description = 'Installs a fixture utility for browsing WMI.'; addedAt = [datetime]::UtcNow.AddDays(-1).ToString('o'); jsonFile = 'StepDefJSONs/first.json'; referencedContentItems = @() },
        @{ id = '753771ea-0a3b-4e34-9931-301e0971c3c3'; name = 'Other fixture'; jsonFile = 'StepDefJSONs/second.json'; referencedContentItems = @() }
    ) } | ConvertTo-Json -Depth 10 | Set-Content (Join-Path $data 'StepDefinitions.json')
    $fixtureSettings = @{
        server = 'https://example.test:7281'; dashboardUrl = 'https://example.test/Dashboard'; downloadPath = (Join-Path $root 'downloads')
        modulePath = $module; theme = 'Dark'; alwaysOverwrite = $false; savePasscode = $true
        protectedPasscode = ('fixture-ui-passcode' | ConvertTo-SecureString -AsPlainText -Force | ConvertFrom-SecureString)
    }
    if ($BackupOnly -or $BackgroundProductCheckOnly) {
        $fixtureSettings.server = [string](Get-ItemPropertyValue -LiteralPath 'HKLM:\SOFTWARE\2Pint Software\DeployR\GeneralSettings' -Name 'ClientURL' -ErrorAction Stop)
        if (-not $fixtureSettings.server) { throw 'A local DeployR ClientURL is required for this test.' }
    }
    if ($BackgroundProductCheckOnly) {
        $fixtureSettings.server | Set-Content (Join-Path $root 'local-server')
        $fixtureSettings.defaultServerProfileId = 'local'
        $fixtureSettings.selectedServerProfileId = 'local'
        $fixtureSettings.serverProfiles = @(
            @{ id = 'local'; name = 'Local fixture'; server = $fixtureSettings.server }
            @{ id = 'remote'; name = 'Remote fixture'; server = 'https://example.test:7281' }
        )
        # Replace only the copied worker, never the supplied publish directory or real server.
        $testPublish = Join-Path $root 'published'
        Copy-Item -LiteralPath (Split-Path $ExePath) -Destination $testPublish -Recurse
        $ExePath = Join-Path $testPublish 'DeployRCompanion.exe'
        @'
function Get-TwoPintProductStatus {
    param($Server, $IncludePreview, $ZipFolder, $DownloadsFolder)
    Add-Content (Join-Path $env:COMPANION_NATIVE_UI_ROOT 'product-checks.log') 'started'
    while (-not (Test-Path (Join-Path $env:COMPANION_NATIVE_UI_ROOT 'release-product-check'))) {
        Start-Sleep -Milliseconds 100
    }
    $failure = Test-Path (Join-Path $env:COMPANION_NATIVE_UI_ROOT 'fail-product-check')
    [pscustomobject]@{
        Id = 'DeployR'; Name = 'DeployR'; InstalledVersion = '1.0'; AvailableVersion = '1.0'
        Channel = 'Stable'; CanUpgrade = $false
        Error = if ($failure) { 'Fixture release check failed.' } else { '' }
    }
}
'@ | Set-Content -LiteralPath (Join-Path $testPublish 'Worker\CompanionProductUpdates.ps1')
    }
    if ($TransferOnly) {
        $fixtureSettings.defaultServerProfileId = 'source'
        $fixtureSettings.selectedServerProfileId = 'source'
        $fixtureSettings.serverProfiles = @(
            @{ id = 'source'; name = 'Source'; server = 'https://example.test:7281'; savePasscode = $true; protectedPasscode = $fixtureSettings.protectedPasscode }
            @{ id = 'destination'; name = 'Destination'; server = 'https://destination.test:7281'; savePasscode = $true
               protectedPasscode = ('fixture-destination-passcode' | ConvertTo-SecureString -AsPlainText -Force | ConvertFrom-SecureString) }
            @{ id = 'alternate'; name = 'Alternate'; server = 'https://alternate.test:7281'; savePasscode = $true
               protectedPasscode = ('fixture-alternate-passcode' | ConvertTo-SecureString -AsPlainText -Force | ConvertFrom-SecureString) }
        )
    }
    Set-SettingsText ($fixtureSettings | ConvertTo-Json -Depth 10)

    $window = Start-Window
    Wait-Text $window 'VersionText' '*Client:*Module: 9.8.7*'
    $dataSecurity = Get-Acl -LiteralPath $data
    $usersCanWrite = $dataSecurity.Access | Where-Object {
        $_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value -eq 'S-1-5-32-545' -and
        ($_.FileSystemRights -band [Security.AccessControl.FileSystemRights]'WriteData, AppendData, Delete, ChangePermissions, TakeOwnership')
    }
    if (-not $dataSecurity.AreAccessRulesProtected -or $usersCanWrite) { throw 'The app did not lock its data folder against writes by Users.' }
    if (-not $BackupOnly) { Write-Host "MOCK: $($fixtureSettings.server) | DeployR.Utility 9.8.7 | isolated settings and data" }
    if ($BackgroundProductCheckOnly) {
        Wait-Text $window 'ConnectionText' 'Connected to *'
        Wait-Text $window 'HomeUpdatesSummary' '*Checking installed and online versions*'
        for ($i = 0; $i -lt 100 -and -not (Test-Path (Join-Path $root 'product-checks.log')); $i++) { Start-Sleep -Milliseconds 100 }
        if (-not (Test-Path (Join-Path $root 'product-checks.log'))) { throw 'The background product check did not start.' }
        if (-not (Find-Control $window 'Id' 'ServerContentNav').Current.IsEnabled) { throw 'Server navigation remained disabled during the product check.' }
        Select-Navigation $window 'Id' 'ServerContentNav'
        Wait-Text $window 'PageTitle' 'Your content items'
        $null = Wait-EnabledControl $window 'Id' 'ServerRefreshButton'
        Select-Navigation $window 'Id' 'ProductUpdatesNav'
        Wait-Text $window 'ProductCheckedAt' '*Checking installed and online versions*'
        (Find-Control $window 'Name' 'Activity & operation log').GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern).Expand()
        Wait-Text $window 'ActivityBox' '*'
        $activity = (Find-Control $window 'Id' 'ActivityBox').GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern)
        Start-Sleep -Seconds 1
        $foregroundActivity = $activity.Current.Value
        Start-Sleep -Seconds 1
        if ($activity.Current.Value -ne $foregroundActivity) { throw 'The background product check replaced the foreground activity log.' }
        foreach ($id in @('ProductRefresh', 'ProductPreview', 'ProductUpgrade', 'ProductCleanup')) {
            if ((Find-Control $window 'Id' $id).Current.IsEnabled) { throw "$id was enabled during the product check." }
        }
        if (@(Get-Content (Join-Path $root 'product-checks.log')).Count -ne 1) { throw 'Navigating started a duplicate product check.' }
        Select-ComboValue $window 'ServerProfilePicker' 'Remote fixture'
        Select-Navigation $window 'Id' 'ProductUpdatesNav'
        Wait-Text $window 'ProductAvailability' '*Remote updates are not supported*'
        Wait-Text $window 'ProductCheckedAt' 'Versions have not been checked.'
        Select-ComboValue $window 'ServerProfilePicker' 'Local fixture'
        Select-Navigation $window 'Id' 'HomeNav'
        Wait-Text $window 'HomeUpdatesSummary' '*Checking installed and online versions*'
        for ($i = 0; $i -lt 100 -and @(Get-Content (Join-Path $root 'product-checks.log')).Count -lt 2; $i++) { Start-Sleep -Milliseconds 100 }
        if (@(Get-Content (Join-Path $root 'product-checks.log')).Count -ne 2) { throw 'The local check did not restart after switching profiles.' }
        'release' | Set-Content (Join-Path $root 'release-product-check')
        Wait-Text $window 'HomeUpdatesSummary' '*All installed products are up to date*'
        if ((Find-Control $window 'Id' 'HomeReviewUpdates').Current.Name -ne 'Open Product updates') { throw 'The Home updates button did not reflect that no updates are available.' }
        Select-Navigation $window 'Id' 'ProductUpdatesNav'
        Wait-Text $window 'ProductCheckedAt' 'Last checked:*'
        Remove-Item -LiteralPath (Join-Path $root 'release-product-check')
        'fail' | Set-Content (Join-Path $root 'fail-product-check')
        Invoke-Control $window 'Id' 'ProductRefresh'
        Wait-Text $window 'ProductCheckedAt' '*Checking installed and online versions*'
        'release' | Set-Content (Join-Path $root 'release-product-check')
        Wait-Text $window 'ProductCheckedAt' '*Version check failed:*Fixture release check failed*'
        Remove-Item -LiteralPath (Join-Path $root 'release-product-check')
        $checkCount = @(Get-Content (Join-Path $root 'product-checks.log')).Count
        Select-Navigation $window 'Id' 'HomeNav'
        Wait-Text $window 'HomeUpdatesSummary' '*Version check incomplete*'
        Select-Navigation $window 'Id' 'ProductUpdatesNav'
        Wait-Text $window 'ProductCheckedAt' '*Version check failed:*Fixture release check failed*'
        if (@(Get-Content (Join-Path $root 'product-checks.log')).Count -ne $checkCount) { throw 'Reviewing the error unexpectedly started another check.' }
        Invoke-Control $window 'Id' 'ProductRefresh'
        Wait-Text $window 'ProductCheckedAt' '*Checking installed and online versions*'
        Close-Window $window
        'reject' | Set-Content (Join-Path $root 'connection-rejected')
        $window = Start-Window
        Wait-Text $window 'HomeUpdatesSummary' '*Checking installed and online versions*'
        if ($null -eq (Find-Control $window 'Name' 'Operation failed')) { throw 'The startup connection failure was cleared by the Home refresh.' }
        if ((Find-Control $window 'Id' 'ServerContentNav').Current.IsEnabled) { throw 'Server navigation was enabled after the connection failed.' }
        Select-Navigation $window 'Name' 'Settings'
        Set-Field $window 'ServerBox' 'https://example.test:7281'
        Select-Navigation $window 'Id' 'ProductUpdatesNav'
        Wait-Text $window 'ProductAvailability' '*Remote updates are not supported*'
        if ((Find-Control $window 'Id' 'ProductRefresh').Current.IsEnabled) { throw 'Changing the server URL left local product controls enabled.' }
        Close-Window $window
        Write-Host 'PASS: connection and navigation precede delayed checks, profile changes cancel stale results, connection and check errors remain visible, and close cancels the worker'
        return
    }
    if ($ContentBulkEditOnly) {
        $id = 'd819ff51-72a1-4e3c-bdf3-fcb69cf1bbab'
        $groupId = "ContentEditGroup_$id"
        $allId = "ContentEditAllVersions_$id"
        $itemId = "ContentEditItem_$id"
        $v1Id = "ContentEditVersion_${id}_1"
        $v2Id = "ContentEditVersion_${id}_2"
        $otherId = 'c819ff51-72a1-4e3c-bdf3-fcb69cf1bbab'
        @{
            id = $otherId; name = 'Other fixture'; contentItemPurpose = 1; tags = @('other')
            versions = @(@{ id = [guid]::NewGuid().ToString(); contentItemId = $otherId; versionNo = 1; status = 'Deprecated'; tags = @('other') })
        } | ConvertTo-Json -Depth 10 | Set-Content (Join-Path $root 'server-content-extra.json')
        Invoke-Control $window 'Id' 'ConnectButton'
        Wait-Text $window 'ConnectionText' 'Connected to https://example.test:7281*'
        Select-Navigation $window 'Id' 'ContentEditNav'
        Wait-Text $window 'ContentEditCount' '0 selected | 2 content item(s) | 3 version(s)'
        Select-ComboValue $window 'ContentEditTypeFilter' 'Driver Pack'
        Wait-Text $window 'ContentEditCount' '0 selected | 1 content item(s) | 2 version(s)'
        Toggle-Checkbox $window $allId
        Wait-Text $window 'ContentEditCount' '2 selected*'
        Select-ComboValue $window 'ContentEditTypeFilter' 'Application'
        Wait-Text $window 'ContentEditCount' '0 selected | 1 content item(s) | 1 version(s)'
        Set-Field $window 'ContentEditSearch' 'no match'
        Wait-Text $window 'ContentEditCount' '0 selected | 0 content item(s) | 0 version(s)'
        Set-Field $window 'ContentEditSearch' ''
        Select-ComboValue $window 'ContentEditTypeFilter' 'All types'
        Wait-Text $window 'ContentEditCount' '0 selected | 2 content item(s) | 3 version(s)'
        $group = (Wait-EnabledControl $window 'Id' $groupId).GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern)
        if ($group.Current.ExpandCollapseState -ne [Windows.Automation.ExpandCollapseState]::Collapsed) {
            throw 'The item did not start collapsed.'
        }
        Toggle-Checkbox $window $allId
        Wait-Text $window 'ContentEditCount' '2 selected*'
        if ((Find-Control $window 'Id' $itemId).GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern).Current.ToggleState -ne [Windows.Automation.ToggleState]::Off) {
            throw 'Selecting all versions selected the item tags.'
        }
        if ((Wait-EnabledControl $window 'Id' "ContentEditAllVersions_$otherId").GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern).Current.ToggleState -ne [Windows.Automation.ToggleState]::Off) {
            throw 'Selecting all versions affected another content item.'
        }
        Toggle-Checkbox $window $itemId
        Wait-Text $window 'ContentEditCount' '3 selected*'
        Toggle-Checkbox $window $itemId
        Wait-Text $window 'ContentEditCount' '2 selected*'
        if ($group.Current.ExpandCollapseState -eq [Windows.Automation.ExpandCollapseState]::Collapsed) { $group.Expand() }
        foreach ($versionId in @($v1Id, $v2Id)) {
            if ((Wait-EnabledControl $window 'Id' $versionId).GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern).Current.ToggleState -ne [Windows.Automation.ToggleState]::On) {
                throw "Selecting all versions missed $versionId."
            }
        }
        Toggle-Checkbox $window $v1Id
        Wait-Text $window 'ContentEditCount' '1 selected*'
        for ($i = 0; $i -lt 50; $i++) {
            $allState = (Find-Control $window 'Id' $allId).GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern).Current.ToggleState
            if ($allState -eq [Windows.Automation.ToggleState]::Off) { break }
            Start-Sleep -Milliseconds 100
        }
        if ($allState -ne [Windows.Automation.ToggleState]::Off) {
            throw "A partial version selection was not shown on the all-versions checkbox; actual state: $allState."
        }
        Wait-Text $window $allId 'Select all versions (1 of 2 selected)'
        Toggle-Checkbox $window $allId
        Wait-Text $window 'ContentEditCount' '2 selected*'
        Toggle-Checkbox $window $allId
        Wait-Text $window 'ContentEditCount' '0 selected*'
        foreach ($versionId in @($v1Id, $v2Id)) {
            if ((Wait-EnabledControl $window 'Id' $versionId).GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern).Current.ToggleState -ne [Windows.Automation.ToggleState]::Off) {
                throw "Clearing all versions left $versionId selected."
            }
        }
        Set-Field $window 'ContentEditSearch' 'production'
        Wait-Text $window 'ContentEditCount' '0 selected | 1 content item(s) | 2 version(s)'
        $group = (Wait-EnabledControl $window 'Id' $groupId).GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern)
        if ($group.Current.ExpandCollapseState -eq [Windows.Automation.ExpandCollapseState]::Collapsed) { $group.Expand() }
        $null = Wait-EnabledControl $window 'Id' $v2Id
        Toggle-Checkbox $window $allId
        Wait-Text $window 'ContentEditCount' '2 selected*'
        Select-ComboValue $window 'ContentEditTagMode' 'Add tags'
        Set-Field $window 'ContentEditTags' 'bulk-all'
        Invoke-Control $window 'Id' 'ContentEditApply'
        $textCondition = [Windows.Automation.PropertyCondition]::new(
            [Windows.Automation.AutomationElement]::ControlTypeProperty, [Windows.Automation.ControlType]::Text)
        $review = $null
        for ($i = 0; $i -lt 100 -and $null -eq $review; $i++) {
            $review = $window.FindAll([Windows.Automation.TreeScope]::Descendants, $textCondition) |
                Where-Object { $_.Current.Name -like '*WinPE Driver Pack - v1*WinPE Driver Pack - v2*' -or
                              $_.Current.Name -like '*WinPE Driver Pack - v2*WinPE Driver Pack - v1*' } | Select-Object -First 1
            if ($null -eq $review) { Start-Sleep -Milliseconds 100 }
        }
        if ($null -eq $review -or $review.Current.Name -like '*WinPE Driver Pack - item tags*') {
            throw 'The review did not list both versions separately without the unselected item.'
        }
        Invoke-DialogAction $window 'Apply content metadata changes?' 'Cancel'
        if (Test-Path (Join-Path $root 'metadata-writes.log')) { throw 'Cancelling the bulk edit made writes.' }
        Invoke-Control $window 'Id' 'ContentEditApply'
        Invoke-DialogAction $window 'Apply content metadata changes?' 'Apply changes'
        Wait-Text $window 'ContentEditCount' '0 selected | 1 content item(s) | 2 version(s)'
        Wait-Text $window 'ActivityBox' '*Updated: 2, unchanged: 0, failed: 0.*'
        $savedItem = Get-Content (Join-Path $root 'server-content-item.json') -Raw | ConvertFrom-Json
        $savedVersions = @(Get-Content (Join-Path $root 'server-content-versions.json') -Raw | ConvertFrom-Json)
        if ('bulk-all' -in $savedItem.tags -or @($savedVersions | Where-Object { 'bulk-all' -notin $_.tags }).Count -ne 0) {
            throw 'The all-version edit changed item tags or failed to update every version.'
        }
        Wait-Text $window 'ContentEditCount' '0 selected | 1 content item(s) | 2 version(s)'
        Select-ComboValue $window 'ContentEditTagMode' 'No tag change'
        Select-ComboValue $window 'ContentEditStatus' 'Active'
        Toggle-Checkbox $window $allId
        Wait-Text $window 'ContentEditCount' '2 selected*'
        Invoke-Control $window 'Id' 'ContentEditApply'
        Invoke-DialogAction $window 'Apply content metadata changes?' 'Apply changes'
        Wait-Text $window 'ActivityBox' '*Updated: 1, unchanged: 1, failed: 0.*'
        $savedVersions = @(Get-Content (Join-Path $root 'server-content-versions.json') -Raw | ConvertFrom-Json)
        if (@($savedVersions | Where-Object status -ne 'Active').Count -ne 0) {
            throw 'The all-version status edit did not activate both versions.'
        }
        Wait-Text $window 'ContentEditCount' '0 selected | 1 content item(s) | 2 version(s)'
        $group = (Wait-EnabledControl $window 'Id' $groupId).GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern)
        if ($group.Current.ExpandCollapseState -eq [Windows.Automation.ExpandCollapseState]::Collapsed) { $group.Expand() }
        Toggle-Checkbox $window $itemId
        Toggle-Checkbox $window $v2Id
        Wait-Text $window 'ContentEditCount' '2 selected*'
        Select-ComboValue $window 'ContentEditStatus' 'In development'
        Select-ComboValue $window 'ContentEditTagMode' 'Add tags'
        Set-Field $window 'ContentEditTags' 'mixed-tag'
        Invoke-Control $window 'Id' 'ContentEditApply'
        Invoke-DialogAction $window 'Apply content metadata changes?' 'Apply changes'
        Wait-Text $window 'ContentEditCount' '0 selected | 1 content item(s) | 2 version(s)'
        Wait-Text $window 'ActivityBox' '*Updated: 2, unchanged: 0, failed: 0.*'
        $savedItem = Get-Content (Join-Path $root 'server-content-item.json') -Raw | ConvertFrom-Json
        $savedVersions = @(Get-Content (Join-Path $root 'server-content-versions.json') -Raw | ConvertFrom-Json)
        if ('mixed-tag' -notin $savedItem.tags -or
            'mixed-tag' -notin ($savedVersions | Where-Object versionNo -eq 2).tags -or
            ($savedVersions | Where-Object versionNo -eq 2).status -ne 'In_Development' -or
            'mixed-tag' -in ($savedVersions | Where-Object versionNo -eq 1).tags -or
            ($savedVersions | Where-Object versionNo -eq 1).status -ne 'Active') {
            throw 'The item and selected-version edit changed the wrong metadata.'
        }
        Write-Host 'PASS: grouped bulk-edit selection, filtering, confirmation, and all-version updates'
        return
    }
    if ($ServerSearchOnly) {
        Invoke-Control $window 'Id' 'ConnectButton'
        Wait-Text $window 'ConnectionText' 'Connected to https://example.test:7281*'
        Select-Navigation $window 'Id' 'ServerContentNav'
        Wait-Text $window 'ServerCount' '1 of 1 server item(s)'
        Select-ComboValue $window 'ServerContentTypeFilter' 'Application'
        Wait-Text $window 'ServerCount' 'No items match your search or filters.'
        Select-ComboValue $window 'ServerContentTypeFilter' 'Driver Pack'
        Wait-Text $window 'ServerCount' '1 of 1 server item(s)'
        Set-Field $window 'ServerSearchBox' 'WinPE Driver Pack'
        Wait-Text $window 'ServerCount' '1 of 1 server item(s)'
        $contentPath = Join-Path $root 'server-content-item.json'
        $content = Get-Content $contentPath -Raw | ConvertFrom-Json
        $content.name = 'Different name'
        $content | ConvertTo-Json | Set-Content $contentPath
        Invoke-Control $window 'Id' 'ServerRefreshButton'
        Wait-Text $window 'ServerCount' 'No items match your search or filters.'
        Wait-Text $window 'ServerSearchBox' 'WinPE Driver Pack'
        Wait-ComboSelection $window 'ServerContentTypeFilter' 'Driver Pack'
        $content.name = 'WinPE Driver Pack'
        $content | ConvertTo-Json | Set-Content $contentPath
        Invoke-Control $window 'Id' 'ServerRefreshButton'
        Wait-Text $window 'ServerCount' '1 of 1 server item(s)'
        Wait-Text $window 'ServerSearchBox' 'WinPE Driver Pack'
        Select-Navigation $window 'Id' 'ServerBootNav'
        Wait-Text $window 'ServerSearchBox' ''
        Wait-Text $window 'ServerDetailText' '*Relative path: Content/Boot/winpe_amd64.wim*'
        Set-Field $window 'ServerSearchBox' 'no matching boot image'
        Wait-Text $window 'ServerCount' 'No items match your search.'
        Select-Navigation $window 'Id' 'ServerStepsNav'
        Wait-Text $window 'ServerSearchBox' ''
        Wait-Text $window 'ServerCount' '1 of 1 server item(s)'
        Wait-Text $window 'StepContributionStatus' 'Catalog status unknown*'
        if ((Find-Control $window 'Id' 'StepContributionExport').Current.IsEnabled) {
            throw 'Export was enabled before checking the public catalog.'
        }
        $contributionIds = @('a69cefc8-9f0f-4b70-a24a-a73daeb16f19', 'adb76879-43cb-4f11-9de8-077a7f0a2c64')
        @{
            stepDefinitions = @(@{ id = $definitionId; name = 'Published under a different name' })
            referencedContentItems = @()
        } | ConvertTo-Json -Depth 10 | Set-Content (Join-Path $root 'server-step-catalog.json')
        @(
            $step
            foreach ($id in $contributionIds) {
                @{ id = $id; name = "Unpublished $id"; description = 'Fixture step description'
                    versions = @(@{ id = [guid]::NewGuid().ToString(); stepDefinitionId = $id; versionNo = 1; options = @() }) }
            }
        ) | ConvertTo-Json -Depth 10 | Set-Content (Join-Path $root 'server-steps.json')
        Invoke-Control $window 'Id' 'ServerRefreshButton'
        Wait-Text $window 'ServerCount' '3 of 3 server item(s)'
        Invoke-Control $window 'Id' 'StepContributionCheck'
        Wait-Text $window 'StepContributionStatus' '2 not in catalog; 0 checked for export*'
        if ((Find-Control $window 'Id' "StepContribution_$definitionId").Current.IsEnabled) {
            throw 'A published GUID was enabled for export after its name changed.'
        }
        Toggle-Checkbox $window 'StepContributionUnpublished'
        Wait-Text $window 'ServerCount' '2 of 3 server item(s)'
        Toggle-Checkbox $window "StepContribution_$($contributionIds[0])"
        Wait-Text $window 'StepContributionStatus' '2 not in catalog; 1 checked for export*'
        Set-Field $window 'ServerSearchBox' $contributionIds[1]
        Wait-Text $window 'ServerCount' '1 of 3 server item(s)'
        Invoke-Control $window 'Id' 'StepContributionSelect'
        Wait-Text $window 'StepContributionStatus' '2 not in catalog; 2 checked for export*'
        Invoke-Control $window 'Id' 'StepContributionExport'
        Invoke-DialogAction $window 'Review step contribution' 'Cancel'
        Wait-Text $window 'StepContributionStatus' '2 not in catalog; 2 checked for export*'
        Set-Field $window 'ServerSearchBox' 'no matching step'
        Wait-Text $window 'ServerCount' 'No items match your search.'
        Select-Navigation $window 'Id' 'ServerContentNav'
        Wait-Text $window 'ServerSearchBox' ''
        Wait-Text $window 'ServerCount' '1 of 1 server item(s)'
        Set-Field $window 'ServerSearchBox' 'WinPE Driver Pack'
        Select-Navigation $window 'Id' 'HomeNav'
        Wait-Text $window 'PageTitle' 'Home'
        Select-Navigation $window 'Id' 'ServerContentNav'
        Wait-Text $window 'ServerSearchBox' ''
        Wait-Text $window 'ServerCount' '1 of 1 server item(s)'
        Write-Host 'PASS: inventory search state, published GUID exclusion, contribution selection, and review cancellation'
        return
    }
    if ($ContentDetailsOnly) {
        @{
            id = 'd819ff51-72a1-4e3c-bdf3-fcb69cf1bbab'; name = 'WinPE Driver Pack'
            contentItemType = 'Folder'; contentItemPurpose = 'Drivers'; tags = @('WinPE', 'Drivers')
            description = 'Generated by DeployR Companion'; versionsCount = 2
            createdDate = 1720555744; lastModifiedDate = 1797569600
            readOnly = $false; flags = 0; futureField = @{ nested = 'item-extra' }
        } | ConvertTo-Json -Depth 10 | Set-Content (Join-Path $root 'server-content-item.json')
        $versions = @(
            @{ id = [guid]::NewGuid().ToString(); contentItemId = 'd819ff51-72a1-4e3c-bdf3-fcb69cf1bbab'; versionNo = 1
                status = 'Active'; tags = @('production'); contentSize = 23639665; description = 'Active description' }
            @{ id = [guid]::NewGuid().ToString(); contentItemId = 'd819ff51-72a1-4e3c-bdf3-fcb69cf1bbab'; versionNo = 2
                status = 'In_Development'; tags = @(); installationCommandLine = 'install /quiet'; futureField = @{ nested = 'version-extra' } }
        )
        ConvertTo-Json -InputObject $versions -Depth 10 | Set-Content (Join-Path $root 'server-content-versions.json')
        Invoke-Control $window 'Id' 'ConnectButton'
        Wait-Text $window 'ConnectionText' 'Connected to https://example.test:7281*'
        Select-Navigation $window 'Id' 'ServerContentNav'
        Wait-Text $window 'ServerCount' '1 of 1 server item(s)'
        $serverList = Find-Control $window 'Id' 'ServerList'
        $itemCondition = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ControlTypeProperty, [Windows.Automation.ControlType]::ListItem)
        $serverList.FindFirst([Windows.Automation.TreeScope]::Descendants, $itemCondition).GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
        Wait-Text $window 'ServerDetailText' '*item-extra*'
        $detailText = (Find-Control $window 'Id' 'ServerDetailText').Current.Name
        $duplicateId = Find-Control $window 'Id' 'ServerDetailId'
        if ([regex]::Matches($detailText, 'd819ff51-72a1-4e3c-bdf3-fcb69cf1bbab').Count -ne 1 -or
            $detailText -match '(?im)^(Name|Read Only|Flags):' -or
            ($null -ne $duplicateId -and -not $duplicateId.Current.IsOffscreen)) {
            throw 'The item details displayed a duplicate ID or name, ReadOnly, or Flags.'
        }
        Wait-Text $window 'ContentVersion_1' 'Active | Tags: production'
        Wait-Text $window 'ContentVersion_2' 'In_Development | Tags: None'
        $active = (Find-Control $window 'Id' 'ContentVersionExpander_1').GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern)
        $inactive = (Find-Control $window 'Id' 'ContentVersionExpander_2').GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern)
        if ($active.Current.ExpandCollapseState -ne [Windows.Automation.ExpandCollapseState]::Expanded -or
            $inactive.Current.ExpandCollapseState -ne [Windows.Automation.ExpandCollapseState]::Collapsed) {
            throw 'The active version should open and the inactive version should remain collapsed.'
        }
        Wait-Text $window 'ContentVersionDetails_1' '*23639665 B*'
        $inactive.Expand()
        Wait-Text $window 'ContentVersionDetails_2' '*install /quiet*'
        Wait-Text $window 'ContentVersionDetails_2' '*version-extra*'
        $inactiveSection = Find-Control $window 'Id' 'ContentVersionExpander_2'
        Invoke-Control $inactiveSection 'Id' 'ActivateVersionButton'
        Invoke-DialogAction $window 'Apply content metadata changes?' 'Cancel'
        if (Test-Path (Join-Path $root 'metadata-writes.log')) { throw 'Cancelling activation wrote metadata.' }
        Invoke-Control $inactiveSection 'Id' 'ActivateVersionButton'
        Invoke-DialogAction $window 'Apply content metadata changes?' 'Apply changes'
        Wait-Text $window 'ContentVersion_2' 'Active | Tags: None'
        if ((Get-Content (Join-Path $root 'metadata-writes.log')) -ne 'version:2') { throw 'Activation did not update only version 2.' }
        $versions[1].status = 'In_Development'
        ConvertTo-Json -InputObject @($versions[1]) -Depth 10 | Set-Content (Join-Path $root 'server-content-versions.json')
        $itemPath = Join-Path $root 'server-content-item.json'
        $singleItem = Get-Content $itemPath -Raw | ConvertFrom-Json
        $singleItem.versionsCount = 1
        $singleItem.futureField = 'item-extra'
        $singleItem | ConvertTo-Json -Depth 10 | Set-Content $itemPath
        Invoke-Control $window 'Id' 'ServerRefreshButton'
        Wait-Text $window 'ServerDetailText' 'Read-only information from your connected DeployR server.'
        Wait-Text $window 'ServerCount' '1 of 1 server item(s)'
        $serverList = Find-Control $window 'Id' 'ServerList'
        $serverList.FindFirst([Windows.Automation.TreeScope]::Descendants, $itemCondition).GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
        Wait-Text $window 'ContentVersion_2' 'In_Development | Tags: None'
        $single = (Find-Control $window 'Id' 'ContentVersionExpander_2').GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern)
        if ($single.Current.ExpandCollapseState -ne [Windows.Automation.ExpandCollapseState]::Expanded) {
            throw 'A single inactive version should open automatically.'
        }
        Wait-Text $window 'ContentVersionDetails_2' '*install /quiet*'
        $scroll = Find-Control $window 'Id' 'ServerDetailScroll'
        $scrollPattern = $scroll.GetCurrentPattern([Windows.Automation.ScrollPattern]::Pattern)
        if ($scrollPattern.Current.VerticallyScrollable) {
            $scrollPattern.SetScrollPercent([Windows.Automation.ScrollPattern]::NoScroll, 0)
        }
        Start-Sleep -Milliseconds 200
        $versionBounds = (Find-Control $window 'Id' 'ContentVersionDetails_2').Current.BoundingRectangle
        $scrollBounds = $scroll.Current.BoundingRectangle
        if ($versionBounds.Top + 12 -gt $scrollBounds.Bottom -or $versionBounds.Top -lt $scrollBounds.Top) {
            throw "Version information is not visible at the top of the details pane. Version top: $($versionBounds.Top); viewport: $($scrollBounds.Top)-$($scrollBounds.Bottom)."
        }
        Select-Navigation $window 'Id' 'ServerBootNav'
        Wait-Text $window 'ServerDetailId' '00000003-0000-0000-0000-000000000001'
        Write-Host 'PASS: compact content details, visible version information, version expansion, and activation'
        return
    }
    if ($ContentDeleteOnly) {
        Invoke-Control $window 'Id' 'ConnectButton'
        Wait-Text $window 'ConnectionText' 'Connected to https://example.test:7281*'
        Select-Navigation $window 'Id' 'ServerContentNav'
        Wait-Text $window 'ServerCount' '1 of 1 server item(s)'
        $serverList = Find-Control $window 'Id' 'ServerList'
        $itemCondition = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ControlTypeProperty, [Windows.Automation.ControlType]::ListItem)
        $serverList.FindFirst([Windows.Automation.TreeScope]::Descendants, $itemCondition).GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
        Wait-Text $window 'ContentVersion_2' 'In_Development | Tags: None'
        Invoke-Control $window 'Id' 'DeleteContentButton'
        $confirmation = "Server: https://example.test:7281`nContent item: WinPE Driver Pack`nID: d819ff51-72a1-4e3c-bdf3-fcb69cf1bbab`nVersions: v1 (Active), v2 (In_Development)`n`nRequest permanent deletion of this content item and all its versions? DeployR determines whether references permit deletion. Companion does not check task sequences, boot images, or other dependencies; check them first. This cannot be undone. Companion will not delete versions individually if DeployR rejects the item deletion."
        for ($i = 0; $i -lt 100 -and $null -eq (Find-Control $window 'Name' $confirmation); $i++) { Start-Sleep -Milliseconds 100 }
        if ($null -eq (Find-Control $window 'Name' $confirmation)) { throw 'The deletion confirmation did not show the server, item, versions, and warnings.' }
        Invoke-DialogAction $window 'Delete content item?' 'Cancel'
        if (Test-Path (Join-Path $root 'writes.log')) { throw 'Cancelling content deletion changed the server.' }
        Invoke-Control $window 'Id' 'DeleteContentButton'
        Invoke-DialogAction $window 'Delete content item?' 'Delete item'
        Wait-Text $window 'ServerCount' 'No items found on the server for this section.'
        if ((Get-Content (Join-Path $root 'writes.log')) -ne 'delete:d819ff51-72a1-4e3c-bdf3-fcb69cf1bbab') {
            throw 'The confirmed deletion did not target exactly the selected content item.'
        }
        Write-Host 'PASS: content deletion requires confirmation and cancellation makes no writes'
        return
    }
    if ($PowerShellGuideOnly) {
        if ($null -ne (Find-Control $window 'Id' 'PowerShellConsoleButton') -or $null -ne (Find-Control $window 'Id' 'PowerShellGuidePanel')) {
            throw 'The separate console button or side panel is still present.'
        }
        Save-TaskScreenshot $window 'home'
        Invoke-Control $window 'Id' 'PowerShellGuideToggle'
        Assert-PowerShellCatalogActionsParse
        Wait-Text $window 'PowerShellGuideText' '*Get-DeployRMetadata -Type ContentItem*'
        Assert-PowerShellGuideParses $window
        $guide = Get-GuideWindow
        Invoke-Control $window 'Id' 'PowerShellGuideToggle'
        Save-TaskScreenshot $guide 'powershell-examples'
        if ((Get-GuideWindow).Current.NativeWindowHandle -ne $guide.Current.NativeWindowHandle) { throw 'PowerShell did not reuse the open window.' }
        Write-Host "PASS: one PowerShell button opens and reuses the Examples window (PID $($guide.Current.ProcessId))"
        Invoke-Control $window 'Id' 'ConnectButton'
        Wait-Text $window 'ConnectionText' 'Connected to https://example.test:7281*'
        # New commands bring the Live tab forward until the person picks a tab themselves.
        $null = Wait-LiveText $window '*Connect-DeployR*Read-Host*MaskInput*Get-DeployRMetadata -Type StepDefinition*Completed.*'
        Save-TaskScreenshot $guide 'powershell-live'
        Write-Host 'PASS: mock Connect brings Live forward with a masked prompt, step inventory and Completed result'
        Select-Navigation $window 'Id' 'ConsoleExamplesTab'
        Wait-Text $window 'PowerShellGuideText' '*Recent action equivalents*- Connect*'
        Wait-Text $window 'PowerShellGuideText' '*Read-Host*MaskInput*'
        Assert-PowerShellGuideParses $window
        # WinUI text boxes store line breaks as a bare carriage return.
        $guideText = (Find-Control $window 'Id' 'PowerShellGuideText').GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).Current.Value -replace "`r`n?", "`n"
        $connectEntry = [regex]::Match($guideText, '(?s)# \d{2}:\d{2}:\d{2} - Connect\n(.*?)(?=\n# \d{2}:\d{2}:\d{2} - |\z)').Groups[1].Value
        if ([regex]::Matches($connectEntry, 'Connect-DeployR').Count -ne 1) { throw 'The Connect example repeats the connection commands.' }
        if ($guideText -like '*fixture-ui-passcode*') {
            throw 'The PowerShell guide exposed the mock passcode.'
        }
        Select-Navigation $window 'Id' 'ServerStepsNav'
        Wait-Text $window 'PowerShellGuideText' '*Get-DeployRMetadata -Type StepDefinition*'
        Assert-PowerShellGuideParses $window
        Select-Navigation $window 'Id' 'ServerBootNav'
        Wait-Text $window 'PowerShellGuideText' '*lastGeneratedStatus*'
        Assert-PowerShellGuideParses $window
        Select-Navigation $window 'Id' 'FullBackupNav'
        Wait-Text $window 'PowerShellGuideText' '*Server backups are local-server maintenance*'
        Assert-PowerShellGuideParses $window
        Select-Navigation $window 'Id' 'ServerTransferNav'
        Wait-Text $window 'PowerShellGuideText' '*Export-DeployRContentItem*'
        Select-Navigation $window 'Id' 'TroubleshootingPrerequisitesNav'
        Wait-Text $window 'PowerShellGuideText' '*Test-NetConnection*'
        Select-Navigation $window 'Id' 'TroubleshootingDatabasesNav'
        Wait-Text $window 'PowerShellGuideText' '*Cert:\LocalMachine\My*'
        Assert-PowerShellGuideParses $window
        Select-Navigation $window 'Id' 'TroubleshootingEventLogsNav'
        Wait-Text $window 'PowerShellGuideText' '*Get-WinEvent*'
        Assert-PowerShellGuideParses $window
        Select-Navigation $window 'Id' 'SupportNav'
        Wait-Text $window 'PowerShellGuideText' '*Get-Command -Module DeployR.Utility*'
        Select-Navigation $window 'Name' 'Settings'
        Wait-Text $window 'PowerShellGuideText' '*HKLM:*DeployR*GeneralSettings*'
        Select-ComboValue $window 'ThemeBox' 'Light'
        Wait-ComboSelection $window 'ThemeBox' 'Light'
        Select-Navigation $window 'Id' 'ScriptsNav'
        Wait-Text $window 'PowerShellGuideText' '*Scripts are not currently imported*'
        Save-TaskScreenshot $guide 'powershell-examples-light'
        Select-Navigation $window 'Id' 'ServerContentNav'
        Wait-Text $window 'ServerCount' '1 of 1 server item(s)'
        Assert-PowerShellGuideParses $window
        $serverList = Find-Control $window 'Id' 'ServerList'
        $itemCondition = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ControlTypeProperty, [Windows.Automation.ControlType]::ListItem)
        $serverList.FindFirst([Windows.Automation.TreeScope]::Descendants, $itemCondition).GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
        Wait-Text $window 'PowerShellGuideText' "*Get-DeployRMetadata -Type ContentItem -Id 'd819ff51-72a1-4e3c-bdf3-fcb69cf1bbab'*"
        Invoke-Control $window 'Id' 'PowerShellGuideCopy'
        $copied = Get-Clipboard -Raw
        if ($copied -notlike '*Get-DeployRMetadata -Type ContentItem -Id*' -or $copied -like '*fixture-ui-passcode*') {
            throw 'Copy did not provide the selected content example without the mock passcode.'
        }
        if ($null -eq (Find-Control $window 'Id' 'ConsoleLiveTab')) { throw 'The PowerShell window has no Live tab.' }
        (Get-GuideWindow).GetCurrentPattern([Windows.Automation.WindowPattern]::Pattern).Close()
        for ($i = 0; $i -lt 50 -and $null -ne (Get-GuideWindow); $i++) { Start-Sleep -Milliseconds 100 }
        if ($null -ne (Get-GuideWindow)) { throw 'The PowerShell window did not close.' }
        Write-Host 'PASS: Examples follows page and content selection, shows Connect once, and copies the selected example without the passcode'
        # Reopening after commands have run starts on the Live tab.
        Invoke-Control $window 'Id' 'PowerShellGuideToggle'
        $null = Wait-LiveText $window '*Connect-DeployR*Get-DeployRMetadata -Type BootImage*Get-DeployRMetadata -Type ContentItem*'
        Write-Host 'PASS: reopening starts on Live with the previous connection, boot and content inventory'

        # Create a new fixture step, then simulate the server denying an overwrite.
        '[]' | Set-Content (Join-Path $root 'server-steps.json')
        Select-Navigation $window 'Id' 'StepsNav'
        Select-CatalogStep $window 'WMI' 'WMI Explorer fixture'
        Save-TaskScreenshot $window 'step-definitions'
        Start-Import $window
        Wait-Text $window 'ActivityBox' '*Import complete.*Created: 1*'
        $null = Wait-LiveText $window '*Invoke-WebRequest*first.json*Import-DeployRStepDefinition*Completed.*'
        Save-TaskScreenshot (Get-GuideWindow) 'powershell-import'
        $scroll = (Find-Control $window 'Id' 'ConsoleScroll').GetCurrentPattern([Windows.Automation.ScrollPattern]::Pattern)
        for ($i = 0; $i -lt 30 -and $scroll.Current.VerticalScrollPercent -lt 99.9; $i++) { Start-Sleep -Milliseconds 100 }
        if ($scroll.Current.VerticalScrollPercent -lt 99.9) { throw "Follow stopped at $($scroll.Current.VerticalScrollPercent)% instead of the import result." }
        Write-Host "PASS: Follow reached the latest import result ($($scroll.Current.VerticalScrollPercent)%)"
        Invoke-Control $window 'Id' 'ConsoleCopyScript'
        $scriptText = Get-Clipboard -Raw
        $errors = $null
        [void][System.Management.Automation.Language.Parser]::ParseInput($scriptText, [ref]$null, [ref]$errors)
        if ($errors.Count -or $scriptText -like '*fixture-ui-passcode*' -or
            $scriptText -notlike '*Connect-DeployR*Read-Host*MaskInput*Invoke-WebRequest*Import-DeployRStepDefinition*') {
            throw 'The copied Live script did not parse or did not contain the expected redacted commands.'
        }
        Write-Host 'PASS: mock step import, download and creation in Live; copied script parses with a masked prompt'
        $step | ConvertTo-Json | Set-Content (Join-Path $root 'server-steps.json')
        'forbidden' | Set-Content (Join-Path $root 'forbidden')
        Start-Import $window
        Invoke-DialogAction $window 'Overwrite matching GUID?' 'Overwrite'
        Wait-Text $window 'ConnectionText' '*Import forbidden (403)'
        $null = Wait-LiveText $window '*Set-DeployRMetadata -Type StepDefinition*Failed:*403*'
        if ((Get-Content (Join-Path $root 'writes.log') -Raw).Trim() -ne "create:$definitionId") { throw 'Unexpected mock server writes.' }
        Save-TaskScreenshot (Get-GuideWindow) 'powershell-denied'
        Write-Host 'PASS: simulated 403 appears as Failed in Live; only the successful create was written'
        Toggle-Checkbox $window 'ConsoleCommandsOnly'
        $filtered = Wait-LiveText $window '*PS> Set-DeployRMetadata -Type StepDefinition*'
        if ($filtered -match '(^|[\r\n])\s*#') { throw 'Commands only retained comments or results.' }
        Save-TaskScreenshot (Get-GuideWindow) 'powershell-filtered'
        Invoke-Control $window 'Id' 'ConsoleClear'
        $empty = Wait-LiveText $window '*Waiting for an operation*'
        if ($empty -like '*PS> *') { throw 'Clear retained commands.' }
        Invoke-Control $window 'Id' 'ConsoleCopyScript'
        $guide = Get-GuideWindow
        Save-TaskScreenshot $guide 'powershell-empty'
        for ($i = 0; $i -lt 30; $i++) {
            $title = Find-Control $guide 'Name' 'No commands yet'
            if ($null -ne $title -and -not $title.Current.IsOffscreen) { break }
            Start-Sleep -Milliseconds 100
        }
        if ($null -eq $title -or $title.Current.IsOffscreen) { throw 'The empty copy notification was not visible in the PowerShell window.' }
        Close-Window $window
        Write-Host 'PASS: Commands only hides comments and results, Clear empties Live, empty copy notifies in the pop-out, and closing Companion exits normally'
        return
    }
    if ($BootCommandOnly) {
        'enabled' | Set-Content (Join-Path $root 'second-boot')
        Invoke-Control $window 'Id' 'ConnectButton'
        Wait-Text $window 'ConnectionText' 'Connected to https://example.test:7281*'
        Select-Navigation $window 'Id' 'ServerBootNav'
        Wait-Text $window 'BootRegenerateCommand' '*00000003-0000-0000-0000-000000000001/Generate?regenerate=true*'
        Wait-Text $window 'ServerDetailText' '*Status: Pending*Last generation status: Generating...*'
        $command = (Find-Control $window 'Id' 'BootRegenerateCommand').GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).Current
        if (-not $command.IsReadOnly -or $command.Value -notlike "*Import-Module -Name '$module'*" -or
            $command.Value -notlike "*Connect-DeployR -Url 'https://example.test:7281'*" -or
            $command.Value -notlike '*Read-Host*MaskInput*' -or
            $command.Value -like '*fixture-ui-passcode*' -or $command.Value -notlike '*-Method POST*') {
            throw 'The manual regeneration command did not contain safe connection and selected-image details.'
        }
        $serverList = Find-Control $window 'Id' 'ServerList'
        $itemCondition = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ControlTypeProperty, [Windows.Automation.ControlType]::ListItem)
        $rows = $serverList.FindAll([Windows.Automation.TreeScope]::Descendants, $itemCondition)
        if ($rows.Count -ne 2) { throw 'Expected two fixture boot images.' }
        $rows[1].GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
        Wait-Text $window 'BootRegenerateCommand' '*00000003-0000-0000-0000-000000000002/Generate?regenerate=true*'
        Invoke-Control $window 'Id' 'BootRegenerateButton'
        $confirmation = "Server: https://example.test:7281`nBoot image: Windows PE x64 alternate`nID: 00000003-0000-0000-0000-000000000002`n`nAssigned content:`nCertificate: Not set`nDrivers: Not set`nStifleR client: Not set`nWindows recovery environment: Not set`nExtra files: Not set`n`nQueue a full regeneration of this boot image? This changes the server. Generation continues on the server; refresh to monitor its status."
        for ($i = 0; $i -lt 100 -and $null -eq (Find-Control $window 'Name' $confirmation); $i++) { Start-Sleep -Milliseconds 100 }
        if ($null -eq (Find-Control $window 'Name' $confirmation)) { throw 'The regeneration confirmation did not show the selected server, image, and assignments.' }
        Invoke-DialogAction $window 'Regenerate boot image?' 'Cancel'
        if (Test-Path (Join-Path $root 'writes.log')) { throw 'Cancelling regeneration changed the server.' }
        Invoke-Control $window 'Id' 'BootRegenerateButton'
        Invoke-DialogAction $window 'Regenerate boot image?' 'Regenerate'
        Wait-Text $window 'ActivityBox' '*DeployR accepted the regeneration request*'
        if ((Get-Content (Join-Path $root 'writes.log')) -ne 'regenerate:/v1/BootImage/00000003-0000-0000-0000-000000000002/Generate?regenerate=true') {
            throw 'The confirmed regeneration did not target the selected boot image.'
        }
        Select-Navigation $window 'Id' 'ServerContentNav'
        Wait-HiddenControl $window 'BootRegenerateCommand'
        Write-Host 'PASS: boot-image command and confirmed regeneration follow the selection; cancellation makes no server changes'
        return
    }
    if ($WinPEOnly) {
        Select-Navigation $window 'Id' 'DriverPacksNav'
        Wait-Text $window 'WinPEAvailability' '*Remote preparation uses temporary files on this computer under*'
        $elevated = ([Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole(
            [Security.Principal.WindowsBuiltInRole]::Administrator)
        if ((Find-Control $window 'Id' 'WinPEPrepare').Current.IsEnabled -ne $elevated) { throw 'Remote WinPE preparation elevation gate was incorrect.' }
        if ((Find-Control $window 'Id' 'WinPEPublish').Current.IsEnabled) { throw 'Publishing was enabled before preparation.' }
        Wait-Text $window 'WinPEServerHP' 'Connect to check'
        Wait-Text $window 'WinPEServerStatus' 'Connect to DeployR to see which WinPE driver packs are already uploaded.'
        if ((Find-Control $window 'Id' 'WinPEServerRefresh').Current.IsEnabled) { throw 'WinPE server refresh was enabled before connecting.' }
        Invoke-Control $window 'Id' 'ConnectButton'
        Wait-Text $window 'ConnectionText' 'Connected to https://example.test:7281*'
        Wait-Text $window 'WinPEAvailability' '*Remote preparation uses temporary files on this computer under*'
        if ((Find-Control $window 'Id' 'WinPEPrepare').Current.IsEnabled -ne $elevated) { throw 'Remote preparation was not available after connecting.' }
        if ((Find-Control $window 'Id' 'WinPEPublish').Current.IsEnabled) { throw 'Publishing was enabled without a prepared pack.' }
        Write-Host 'PASS: remote WinPE preparation control, elevation and connection gates, and local scratch-path guidance'
        # Connecting while the page is open checks the server without any download or preparation.
        Wait-Text $window 'WinPEServerStatus' 'Driver packs on https://example.test:7281 | checked *'
        Wait-Text $window 'WinPEServerHP' '3.40'
        Wait-Text $window 'WinPEServerHPDetail' 'Content version 2 | Active | updated *'
        Wait-Text $window 'WinPEServerHPVersions' '*v1: 3.30 | Deprecated*'
        Wait-Text $window 'WinPEServerDell' 'Version not recorded'
        Wait-Text $window 'WinPEServerDellDetail' '*Content version 1 | Active | update date not recorded*Description: Dell WinPE drivers imported by hand*'
        Wait-Text $window 'WinPEServerPanasonic' 'Not on server'
        Wait-Text $window 'WinPEServerPanasonicDetail' "No 'Driver Pack - Panasonic - WinPE' content item yet. Publishing creates it."
        Wait-Text $window 'WinPEServerLenovo' 'Not on server'
        $reads = @(Get-Content (Join-Path $root 'winpe-reads.log'))
        if (@($reads | Where-Object { $_ -eq 'list' }).Count -ne 1 -or $reads.Count -ne 3) {
            throw "Expected one content list and two item reads for the WinPE status check. Reads: $($reads -join ', ')"
        }
        if ((Test-Path (Join-Path $root 'writes.log')) -or (Test-Path (Join-Path $root 'metadata-writes.log'))) {
            throw 'The WinPE status check changed the server.'
        }
        Save-TaskScreenshot $window 'winpe-server-status'
        Write-Host 'PASS: connecting on the WinPE page shows the HP, Dell and Panasonic packs already on the server, read-only'
        Invoke-Control $window 'Id' 'PowerShellGuideToggle'
        Select-Navigation $window 'Id' 'ConsoleLiveTab'
        $null = Wait-LiveText $window '*Get-DeployRMetadata -Type ContentItem*Completed.*'
        Select-Navigation $window 'Id' 'ConsoleExamplesTab'
        Wait-Text $window 'PowerShellGuideText' "*Get-DeployRDriverPackVersion*WinPEDriverStatus*'Driver Pack - Panasonic - WinPE'*"
        Assert-PowerShellGuideParses $window
        Write-Host 'PASS: the WinPE status check shows its PowerShell in the Live and Examples tabs'
        $panasonic = @{
            id = '6a1c1d1e-1111-4a4a-9a9a-000000000003'; name = 'Driver Pack - Panasonic - WinPE'
            contentItemType = 'Folder'; contentItemPurpose = 'DriverPack'
            versions = @(@{ versionNo = 1; status = 'Active'; contentSize = 700; lastModifiedDate = '2026-12-11T08:00:00Z'; driverManufacturer = 'Panasonic'; driverModel = 'WinPE'
                description = 'WinPE Panasonic driver pack V6.00; source: https://pc-dl.panasonic.co.jp/public/soft_first/fixture.zip' })
        }
        $winPEItems = @(Get-Content (Join-Path $root 'winpe-status.json') -Raw | ConvertFrom-Json) + $panasonic
        ConvertTo-Json -InputObject $winPEItems -Depth 10 | Set-Content (Join-Path $root 'winpe-status.json')
        Invoke-Control $window 'Id' 'WinPEServerRefresh'
        Wait-Text $window 'WinPEServerPanasonic' 'V6.00'
        Wait-Text $window 'WinPEServerPanasonicDetail' 'Content version 1 | Active | updated *'
        Wait-Text $window 'WinPEServerHP' '3.40'
        Write-Host 'PASS: Refresh server status picks up a newly uploaded WinPE driver pack'
        Invoke-Control $window 'Id' 'DisconnectButton'
        Wait-Text $window 'WinPEServerHP' 'Connect to check'
        Wait-Text $window 'WinPEServerPanasonic' 'Connect to check'
        if ((Find-Control $window 'Id' 'WinPEServerRefresh').Current.IsEnabled) { throw 'WinPE server refresh stayed enabled after disconnecting.' }
        Write-Host 'PASS: disconnecting clears the WinPE server status'
        return
    }
    if ($BackupOnly) {
        Wait-Text $window 'ActivityBox' '*Fixture authentication rejected*'
        if ($null -ne (Find-Control $window 'Id' 'DatabaseBackupsNav')) { throw 'The database-only backup page was not removed.' }
        Select-Navigation $window 'Id' 'FullBackupNav'
        Wait-Text $window 'PageTitle' 'Server backup'
        $expectedType = if ($localSettings.SqlConnectionBy -eq 'SQLite') { 'SQLite' } else { 'SQL Server' }
        Wait-Text $window 'FullBackupDatabase' "DeployR database: $expectedType*" 90
        Wait-Text $window 'FullBackupDestination' "*$(Join-Path $data 'Backups')*"
        if (Get-Service -Name 'iPXEWS' -ErrorAction SilentlyContinue) {
            $ipxe = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\2Pint Software\iPXE Anywhere Web Service\GeneralSettings'
            $names = @(Get-SqlDatabase -ServerInstance $ipxe.ConnectionInstance -TrustServerCertificate -ErrorAction Stop |
                Where-Object Name -Like 'iPXEAnywhere*' | Sort-Object Name | ForEach-Object Name)
            if ($names.Count -gt 1) {
                Wait-ComboSelection $window 'FullBackupIpxeDatabase' ''
                Select-ComboValue $window 'FullBackupIpxeDatabase' $names[-1]
                Wait-ComboSelection $window 'FullBackupIpxeDatabase' $names[-1]
            }
        }
        Wait-Text $window 'FullBackupSource' "*$($localSettings.ContentLocation)*"
        Wait-Text $window 'FullBackupDestination' '*DeployR-Full-Backup*'
        $contentToggle = (Find-Control $window 'Id' 'FullBackupContent').GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern)
        if ($contentToggle.Current.ToggleState -ne [Windows.Automation.ToggleState]::Off) { throw 'DeployR content should be excluded by default.' }
        Toggle-Checkbox $window 'FullBackupContent'
        if ($contentToggle.Current.ToggleState -ne [Windows.Automation.ToggleState]::On) { throw 'DeployR content could not be included.' }
        $stiflerOption = Find-Control $window 'Id' 'FullBackupStifleR'
        if ($stiflerOption.Current.IsEnabled) {
            if ($stiflerOption.GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern).Current.ToggleState -ne [Windows.Automation.ToggleState]::On) {
                throw 'Detected StifleR should be selected by default.'
            }
            $historyOption = Find-Control $window 'Id' 'FullBackupStifleRHistory'
            $historyText = (Find-Control $window 'Id' 'FullBackupStifleRHistoryInfo').Current.Name
            if ($historyOption.Current.IsEnabled -ne ($historyText -like 'Configured SQL History:*')) {
                throw 'SQL History availability did not match the detected database.'
            }
            if ($historyOption.Current.IsEnabled -and
                $historyOption.GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern).Current.ToggleState -ne [Windows.Automation.ToggleState]::On) {
                throw 'Detected SQL History should be selected by default.'
            }
            Toggle-Checkbox $window 'FullBackupStifleR'
            if ($historyOption.Current.IsEnabled) { throw 'SQL History remained enabled after deselecting StifleR.' }
        }
        $ipxeOption = Find-Control $window 'Id' 'FullBackupIpxe'
        if ($ipxeOption.Current.IsEnabled) {
            if ($ipxeOption.GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern).Current.ToggleState -ne [Windows.Automation.ToggleState]::On) {
                throw 'Detected iPXE should be selected by default.'
            }
            Toggle-Checkbox $window 'FullBackupIpxe'
            $null = Find-Control $window 'Id' 'FullBackupIpxeDatabase'
        }
        Select-Navigation $window 'Name' 'Settings'
        $newBackupPath = Join-Path $root 'custom-backups'
        Set-Field $window 'BackupPathBox' $newBackupPath
        Invoke-Control $window 'Id' 'SaveButton'
        $saved = Get-SettingsText | ConvertFrom-Json
        if ($saved.backupPath -ne $newBackupPath) { throw 'The backup folder setting was not saved.' }
        Close-Window $window
        Write-Host 'PASS: local database detection, iPXE selection and saved backup folder; no backup was started'
        return
    }
    if ($TransferOnly) {
        Select-Navigation $window 'Id' 'ServerTransferNav'
        Wait-ComboSelection $window 'TransferSource' 'Source'
        Invoke-Control $window 'Id' 'TransferSourceConnect'
        Wait-Text $window 'TransferSourceName' '*example.test:7281*Connected*'
        Select-ComboValue $window 'TransferDestination' 'Destination'
        Invoke-Control $window 'Id' 'TransferDestinationConnect'
        Wait-Text $window 'TransferDestinationStatus' '*destination.test:7281*Connected*'
        Select-Navigation $window 'Id' 'TransferStepsSection'
        $list = Find-Control $window 'Id' 'TransferSourceList'
        $checkboxCondition = [Windows.Automation.AndCondition]::new(
            [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty, 'Source fixture'),
            [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ControlTypeProperty, [Windows.Automation.ControlType]::CheckBox))
        for ($i = 0; $i -lt 100; $i++) {
            $item = $list.FindFirst([Windows.Automation.TreeScope]::Descendants, $checkboxCondition)
            if ($null -ne $item) { break }
            Start-Sleep -Milliseconds 100
        }
        if ($null -eq $item) { throw 'The source step definition was not listed.' }
        $item.GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern).Toggle()
        Wait-Text $window 'TransferSummary' '1 selected*'
        Toggle-Checkbox $window 'TransferToFolder'
        $exportRoot = Join-Path $root 'local-exports'
        Set-Field $window 'TransferFolderPath' $exportRoot
        Invoke-Control $window 'Id' 'TransferReview'
        Wait-Text $window 'TransferConfirmationText' '*Not exported: enrollment token*'
        Invoke-DialogAction $window 'Confirm local export' 'Export'
        for ($i = 0; $i -lt 200; $i++) {
            $exports = @(Get-ChildItem -LiteralPath $exportRoot -Directory -ErrorAction SilentlyContinue)
            if ($exports.Count -eq 1 -and (Test-Path -LiteralPath (Join-Path $exports[0].FullName 'plan.json'))) { break }
            Start-Sleep -Milliseconds 100
        }
        if ($exports.Count -ne 1 -or -not (Test-Path -LiteralPath (Join-Path $exports[0].FullName "StepDefinition\$definitionId\$definitionId.json"))) {
            throw 'The local export did not include the selected step and manifest.'
        }
        Toggle-Checkbox $window 'TransferToFolder'
        Wait-Text $window 'TransferDestinationStatus' '*destination.test:7281*Connected*'
        Select-ComboValue $window 'TransferSource' 'Alternate'
        Wait-ComboSelection $window 'ServerProfilePicker' 'Alternate'
        Wait-Text $window 'TransferSourceName' 'Not connected*'
        Wait-Text $window 'TransferSummary' 'Connect both servers*'
        Wait-Text $window 'TransferDestinationStatus' '*destination.test:7281*Connected*'
        if ((Find-Control $window 'Id' 'TransferReview').Current.IsEnabled) { throw 'A source change retained stale selected items.' }
        Invoke-Control $window 'Id' 'TransferSourceConnect'
        Wait-Text $window 'TransferSourceName' '*alternate.test:7281*Connected*'
        for ($i = 0; $i -lt 100 -and $null -eq (Find-Control $list 'Name' 'Alternate fixture'); $i++) {
            Start-Sleep -Milliseconds 100
        }
        if ($null -eq (Find-Control $list 'Name' 'Alternate fixture')) { throw 'The new source inventory did not load.' }
        if (@(Get-Content (Join-Path $root 'transfer-connect.log') | Where-Object { $_ -eq 'https://destination.test:7281' }).Count -ne 1) {
            throw 'Switching to a different source unnecessarily reconnected the destination.'
        }
        Select-ComboValue $window 'ServerProfilePicker' 'Source'
        Wait-ComboSelection $window 'TransferSource' 'Source'
        Wait-Text $window 'TransferSourceName' 'Not connected*'
        Wait-Text $window 'TransferDestinationStatus' '*destination.test:7281*Connected*'
        Select-ComboValue $window 'TransferSource' 'Destination'
        Wait-ComboSelection $window 'ServerProfilePicker' 'Destination'
        Wait-Text $window 'TransferDestinationStatus' 'Choose another server*'
        if ((Find-Control $window 'Id' 'TransferDestinationConnect').Current.IsEnabled) {
            throw 'The same server could be connected as source and destination.'
        }
        Select-ComboValue $window 'TransferSource' 'Source'
        Wait-ComboSelection $window 'ServerProfilePicker' 'Source'
        Wait-Text $window 'TransferSourceName' 'Not connected*'
        Invoke-Control $window 'Id' 'TransferSourceConnect'
        Wait-Text $window 'TransferSourceName' '*example.test:7281*Connected*'
        Select-ComboValue $window 'TransferDestination' 'Destination'
        Invoke-Control $window 'Id' 'TransferDestinationConnect'
        Wait-Text $window 'TransferDestinationStatus' '*destination.test:7281*Connected*'
        for ($i = 0; $i -lt 100 -and -not $list.Current.IsEnabled; $i++) { Start-Sleep -Milliseconds 100 }
        if (-not $list.Current.IsEnabled) { throw 'The restored source list did not become available.' }
        for ($i = 0; $i -lt 100; $i++) {
            $item = $list.FindFirst([Windows.Automation.TreeScope]::Descendants, $checkboxCondition)
            if ($null -ne $item) { break }
            Start-Sleep -Milliseconds 100
        }
        if ($null -eq $item) { throw 'The restored source step definition was not listed.' }
        $item.GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern).Toggle()
        Wait-Text $window 'TransferSummary' '1 selected*'
        Select-Navigation $window 'Id' 'TransferContentSection'
        if ($null -ne (Find-Control $list 'Name' 'DeployR Windows content')) { throw 'Built-in content appeared in the source selection list.' }
        if ($null -ne (Find-Control $list 'Name' 'DeployR Entra ID join bulk enrollment token')) { throw 'The enrollment token appeared in the source selection list.' }
        $contentCondition = [Windows.Automation.AndCondition]::new(
            [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty, 'Content fixture'),
            [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ControlTypeProperty, [Windows.Automation.ControlType]::CheckBox))
        for ($i = 0; $i -lt 100; $i++) {
            $content = $list.FindFirst([Windows.Automation.TreeScope]::Descendants, $contentCondition)
            if ($null -ne $content) { break }
            Start-Sleep -Milliseconds 100
        }
        if ($null -eq $content) { throw 'The source content item was not listed.' }
        $content.GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern).Toggle()
        Wait-Text $window 'TransferSummary' '2 selected*'
        Select-Navigation $window 'Id' 'TransferStepsSection'
        Wait-Text $window 'TransferSummary' '2 selected*'
        Select-Navigation $window 'Id' 'TransferContentSection'
        for ($i = 0; $i -lt 100; $i++) {
            $content = $list.FindFirst([Windows.Automation.TreeScope]::Descendants, $contentCondition)
            if ($null -ne $content) { break }
            Start-Sleep -Milliseconds 100
        }
        if ($null -eq $content) { throw 'The selected content item disappeared after switching sections.' }
        $content.GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern).Toggle()
        Wait-Text $window 'TransferSummary' '1 selected*'
        Select-Navigation $window 'Id' 'TransferStepsSection'
        Invoke-Control $window 'Id' 'TransferReview'
        Invoke-DialogAction $window 'Review destination conflict' 'Skip'
        Wait-Text $window 'TransferConfirmationText' '*1 available built-in reference(s) hidden*'
        Wait-Text $window 'TransferConfirmationText' '*Not transferred: DeployR Entra ID join bulk enrollment token*'
        if ((Find-Control $window 'Id' 'TransferConfirmationText').Current.Name -like '*Use destination built-in:*') {
            throw 'An available built-in reference was displayed while hidden.'
        }
        $hideBuiltIns = Find-Control $window 'Id' 'HideBuiltInReferences'
        if ($hideBuiltIns.GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern).Current.ToggleState -ne [Windows.Automation.ToggleState]::On) {
            throw 'Built-in references were not hidden by default.'
        }
        Toggle-Checkbox $window 'HideBuiltInReferences'
        Wait-Text $window 'TransferConfirmationText' '*Use destination built-in: ContentItem - DeployR Windows content*'
        Toggle-Checkbox $window 'HideBuiltInReferences'
        Wait-Text $window 'TransferConfirmationText' '*1 available built-in reference(s) hidden*'
        if ((Find-Control $window 'Id' 'TransferConfirmationText').Current.Name -like '*Use destination built-in:*') {
            throw 'The available built-in reference did not hide again.'
        }
        Invoke-DialogAction $window 'Confirm server transfer' 'Cancel'
        if (Test-Path (Join-Path $root 'writes.log')) { throw 'The cancelled transfer wrote to the server.' }
        'missing' | Set-Content (Join-Path $root 'destination-missing-builtin')
        Invoke-Control $window 'Id' 'TransferReview'
        Invoke-DialogAction $window 'Review destination conflict' 'Skip'
        Wait-Text $window 'TransferConfirmationText' '*Unavailable built-in: ContentItem - DeployR Windows content*Dependent items will be blocked*'
        Invoke-DialogAction $window 'Confirm server transfer' 'Cancel'
        Remove-Item -LiteralPath (Join-Path $root 'destination-missing-builtin')
        'readonly' | Set-Content (Join-Path $root 'destination-readonly')
        Invoke-Control $window 'Id' 'TransferReview'
        Invoke-DialogAction $window 'Review read-only item' 'Skip'
        Invoke-DialogAction $window 'Confirm server transfer' 'Cancel'
        Remove-Item -LiteralPath (Join-Path $root 'destination-readonly')
        if (Test-Path (Join-Path $root 'writes.log')) { throw 'Read-only conflict reviews wrote to the server.' }
        Invoke-Control $window 'Id' 'TransferReview'
        Invoke-DialogAction $window 'Review destination conflict' 'Overwrite'
        Invoke-DialogAction $window 'Confirm server transfer' 'Transfer'
        for ($i = 0; $i -lt 100 -and -not (Test-Path (Join-Path $root 'writes.log')); $i++) {
            Start-Sleep -Milliseconds 200
        }
        for ($i = 0; $i -lt 100 -and -not (Find-Control $window 'Id' 'TransferReview').Current.IsEnabled; $i++) {
            Start-Sleep -Milliseconds 200
        }
        if (-not (Find-Control $window 'Id' 'TransferReview').Current.IsEnabled) { throw 'The confirmed transfer did not finish.' }
        $activity = Find-Control $window 'Name' 'Activity & operation log'
        $activity.GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern).Expand()
        Wait-Text $window 'ActivityBox' "*Applied: StepDefinition/$definitionId*"
        Wait-Text $window 'ActivityBox' '*Reused: ContentItem/00000000-0000-0000-0000-000000000002*'
        Wait-Text $window 'ActivityBox' '*NotTransferred: ContentItem/00000000-0000-0000-0000-000000000007*Enrollment tokens are not exported or transferred*'
        if ($null -eq (Find-Control $window 'Name' 'Transfer complete')) { throw 'The transfer was not shown as successful.' }
        Wait-Text $window 'TransferSourceName' '*example.test:7281*Connected*'
        if (@(Get-Content (Join-Path $root 'writes.log')).Count -ne 1 -or
            (Get-Content (Join-Path $root 'transferred-step.json') -Raw | ConvertFrom-Json).name -ne 'Source fixture') {
            throw 'The confirmed conflict overwrite did not reach only the mock destination.'
        }
        $connections = @(Get-Content (Join-Path $root 'transfer-connect.log'))
        if ($connections -notcontains 'https://example.test:7281' -or $connections -notcontains 'https://destination.test:7281') {
            throw 'Both independent server connections were not authenticated.'
        }
        Close-Window $window
        Write-Host 'PASS: independent source/destination sessions, individual conflict review, cancellation, and confirmed mock overwrite'
        return
    }
    if ($HelpOnly) {
        Wait-Text $window 'PageTitle' 'Home'
        $helpButton = Wait-EnabledControl $window 'Id' 'HelpToggle'
        $buttonBounds = $helpButton.Current.BoundingRectangle
        Invoke-Control $window 'Id' 'HelpToggle'
        Wait-HelpSection $window 'home'
        $openedBounds = $helpButton.Current.BoundingRectangle
        if ([Math]::Abs($buttonBounds.Left - $openedBounds.Left) -gt 1 -or
            [Math]::Abs($buttonBounds.Top - $openedBounds.Top) -gt 1) {
            throw 'The Help button moved when the pane opened.'
        }
        foreach ($key in @('home', 'steps', 'applications', 'winget', 'office', 'tasks', 'driver-packs',
                'stifler-application', 'server-steps', 'server-content', 'server-boot', 'server-edit',
                'scheduled', 'scripts', 'full-backup', 'transfer', 'troubleshooting-prerequisites',
                'troubleshooting-databases', 'troubleshooting-boot', 'troubleshooting-platformr', 'troubleshooting-events',
                'product-updates', 'support', 'settings')) {
            if ($null -eq (Find-Control $window 'Id' "HelpSection_$key")) {
                throw "The guide is missing the '$key' section."
            }
        }
        if ($null -ne (Find-Control $window 'Id' 'HelpSection_database-backup')) {
            throw 'The database-only backup help section was not removed.'
        }
        Select-Navigation $window 'Id' 'OfficeNav'
        Wait-Text $window 'PageTitle' 'Office'
        if ((Wait-EnabledControl $window 'Id' 'OfficeProfile').Current.Name -ne 'Office configuration') {
            throw 'The Office configuration selector is not correctly labeled for accessibility.'
        }
        Wait-Text $window 'OfficeProfileGuidance' 'Choose one of four configurations to create or update its Office content item. Each has its own settings and content item.'
        Wait-HelpSection $window 'office'
        Invoke-Control $window 'Id' 'OfficeProfileHelp'
        Wait-Text $window 'ContextHelpDocs' 'Official guide: applications'
        Invoke-Control $window 'Id' 'ContextHelpOpen'
        Wait-HelpSection $window 'office-profiles'
        $scroll = (Wait-EnabledControl $window 'Id' 'HelpScroll').GetCurrentPattern([Windows.Automation.ScrollPattern]::Pattern)
        $scroll.SetScrollPercent(-1, 100)
        Wait-HelpSection $window 'unavailable'
        Select-Navigation $window 'Id' 'WinGetApplicationsNav'
        Wait-Text $window 'PageTitle' 'Applications - WinGet'
        Wait-HelpSection $window 'winget'
        Select-Navigation $window 'Name' 'Settings'
        Wait-HelpSection $window 'settings'
        Invoke-Control $window 'Id' 'PasscodeHelp'
        Wait-Text $window 'ContextHelpDocs' 'Official guide: DeployR passcode authentication'
        Invoke-Control $window 'Id' 'ContextHelpOpen'
        Wait-HelpSection $window 'settings-passcode'
        Select-Navigation $window 'Id' 'StepsNav'
        Wait-HelpSection $window 'steps'
        Invoke-Control $window 'Id' 'StepDefinitionsHelp'
        Wait-Text $window 'ContextHelpDocs' 'Official guide: creating a step definition'
        Invoke-Control $window 'Id' 'ContextHelpOpen'
        Wait-HelpSection $window 'steps'
        Select-Navigation $window 'Id' 'ProductUpdatesNav'
        Wait-HelpSection $window 'product-updates'
        Invoke-Control $window 'Id' 'ProductUpgradeHelp'
        Wait-Text $window 'ContextHelpDocs' 'Official guide: updating DeployR Community'
        Wait-Text $window 'ContextHelpDocsAdditional' 'Official guide: updating DeployR Enterprise'
        Invoke-Control $window 'Id' 'ContextHelpOpen'
        Wait-HelpSection $window 'product-updates'
        Select-Navigation $window 'Id' 'StifleRApplicationNav'
        Wait-Text $window 'PageTitle' 'StifleR application'
        Wait-HelpSection $window 'stifler-application'
        Invoke-Control $window 'Id' 'StifleRSettingsHelp'
        Wait-Text $window 'ContextHelpDocs' 'Official guide: StifleR application content'
        Invoke-Control $window 'Id' 'ContextHelpOpen'
        Wait-HelpSection $window 'stifler-settings'
        Invoke-Control $window 'Id' 'HelpClose'
        Wait-HiddenControl $window 'HelpHeading'
        Invoke-Control $window 'Id' 'StifleRSettingsHelp'
        Invoke-Control $window 'Id' 'ContextHelpOpen'
        Wait-HelpSection $window 'stifler-settings'
        Invoke-Control $window 'Id' 'HelpToggle'
        Wait-HiddenControl $window 'HelpHeading'
        Invoke-Control $window 'Id' 'HelpToggle'
        Wait-HelpSection $window 'stifler-application'
        Select-Navigation $window 'Id' 'DriverPacksNav'
        Wait-HelpSection $window 'driver-packs'
        Invoke-Control $window 'Id' 'WinPEPublishHelp'
        Wait-Text $window 'ContextHelpDocs' 'Official guide: generating Windows PE boot images'
        Invoke-Control $window 'Id' 'ContextHelpOpen'
        Wait-HelpSection $window 'winpe-publish'
        Invoke-Control $window 'Id' 'ConnectButton'
        Wait-Text $window 'ConnectionText' 'Connected to*'
        Select-Navigation $window 'Id' 'ServerBootNav'
        Wait-Text $window 'BootRegenerateCommand' '*regenerate=true*'
        Wait-HelpSection $window 'server-boot'
        Invoke-Control $window 'Id' 'BootRegenerateHelp'
        Wait-Text $window 'ContextHelpDocs' 'Official guide: generating Windows PE boot images'
        Invoke-Control $window 'Id' 'ContextHelpOpen'
        Wait-HelpSection $window 'server-boot'
        Select-Navigation $window 'Id' 'ContentEditNav'
        Wait-HelpSection $window 'server-edit'
        Invoke-Control $window 'Id' 'BulkSelectionHelp'
        Wait-Text $window 'ContextHelpDocs' 'Official guide: content item metadata'
        Invoke-Control $window 'Id' 'ContextHelpOpen'
        Wait-HelpSection $window 'bulk-selection'
        Save-TaskScreenshot $window 'shared-help'
        Select-Navigation $window 'Id' 'HomeNav'
        Wait-HelpSection $window 'home'
        $transform = $null
        if ($window.TryGetCurrentPattern([Windows.Automation.TransformPattern]::Pattern, [ref]$transform) -and $transform.Current.CanResize) {
            $originalBounds = $window.Current.BoundingRectangle
            try {
                $transform.Resize(1000, 800)
                Start-Sleep -Milliseconds 500
                $stepNav = Wait-EnabledControl $window 'Id' 'StepsNav'
                $scrollItem = $null
                if ($stepNav.Current.IsOffscreen -and
                    $stepNav.TryGetCurrentPattern([Windows.Automation.ScrollItemPattern]::Pattern, [ref]$scrollItem)) {
                    $scrollItem.ScrollIntoView()
                }
                Click-NavigationLabel $window $stepNav.Current.BoundingRectangle
                Wait-Text $window 'PageTitle' 'Step definitions'
                Wait-HelpSection $window 'steps'
            }
            finally { $transform.Resize($originalBounds.Width, $originalBounds.Height) }
        }
        Close-Window $window
        Write-Host 'PASS: shared help stays in place, follows navigation, supports manual scrolling and contextual links'
        return
    }
    if ($OfficeStatusOnly) {
        Test-OfficeStatus $window $root
        return
    }
    if ($NavigationOnly) {
        Add-Type -AssemblyName System.Drawing
        Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class CompanionWindowIcon {
    [DllImport("user32.dll", EntryPoint = "SendMessageW")]
    public static extern IntPtr GetIcon(IntPtr window, uint message, IntPtr kind, IntPtr parameter);
}
'@
        $icons = [Collections.Generic.List[Drawing.Icon]]::new()
        try {
            $icons.Add([Drawing.Icon]::ExtractAssociatedIcon($ExePath))
            foreach ($kind in @(0, 1)) {
                $handle = [CompanionWindowIcon]::GetIcon($window.Current.NativeWindowHandle, 0x7F, $kind, 0)
                if ($handle -eq [IntPtr]::Zero) { throw "The running window has no icon for size kind $kind." }
                $icons.Add([Drawing.Icon]::FromHandle($handle))
            }
            foreach ($icon in $icons) {
                $expected = [Drawing.Icon]::new((Join-Path (Split-Path $ExePath) 'Assets\DeployRCompanion.ico'), $icon.Size)
                $expectedBitmap = $null
                $actualBitmap = $null
                try {
                    $expectedBitmap = $expected.ToBitmap()
                    $actualBitmap = $icon.ToBitmap()
                    for ($y = 0; $y -lt $icon.Height; $y++) {
                        for ($x = 0; $x -lt $icon.Width; $x++) {
                            if ($actualBitmap.GetPixel($x, $y).ToArgb() -ne $expectedBitmap.GetPixel($x, $y).ToArgb()) {
                                throw 'The executable or running window icon does not match the supplied Companion artwork.'
                            }
                        }
                    }
                } finally {
                    if ($null -ne $actualBitmap) { $actualBitmap.Dispose() }
                    if ($null -ne $expectedBitmap) { $expectedBitmap.Dispose() }
                    $expected.Dispose()
                }
            }
        } finally {
            foreach ($icon in $icons) { $icon.Dispose() }
        }
        # The title bar shows the build's informational version without the +commit suffix (a plain dotnet build is 1.0.0.0).
        $versionInfo = (Get-Item -LiteralPath $ExePath).VersionInfo
        $expectedVersion = if ($versionInfo.FileVersion -eq '1.0.0.0') { 'Development build' } else { 'v' + ($versionInfo.ProductVersion -split '\+')[0] }
        Wait-Text $window 'TitleBarVersion' $expectedVersion
        Wait-Text $window 'PageTitle' 'Home'
        Wait-Text $window 'HomeServerName' 'example.test'
        Wait-Text $window 'HomeServerUrl' 'https://example.test:7281'
        Wait-Text $window 'HomeServerLocation' 'Remote connection'
        Wait-Text $window 'HomeUpdatesSummary' '*Remote update checks are not supported.*'
        Wait-Text $window 'HomeAutomationSummary' '*directly on the selected DeployR server*'
        Wait-Text $window 'HomeAttention' '*Connect to your selected server*'
        foreach ($id in @('HomeReviewUpdates', 'HomeAutomationOpen', 'HomeContent')) {
            if ((Find-Control $window 'Id' $id).Current.IsEnabled) { throw "Unavailable Home action '$id' was enabled." }
        }
        Select-Navigation $window 'Id' 'DeploymentLogsNav'
        Wait-Text $window 'PageTitle' 'Deployment analysis'
        Wait-Text $window 'DeploymentLogFolder' '*Logs folder was not found*'
        $null = Wait-EnabledControl $window 'Id' 'DeploymentLogOpen'
        New-DeploymentLogFixture
        Invoke-Control $window 'Id' 'DeploymentLogRefresh'
        Wait-Text $window 'DeploymentLogFolder' "2 deployment logs in $deploymentLogFolder*"
        Set-Field $window 'DeploymentLogSearch' 'mn-z2'
        for ($i = 0; $i -lt 50 -and $null -ne (Find-Control $window 'Name' '20261218_084537_CLIENT'); $i++) { Start-Sleep -Milliseconds 100 }
        if ($null -ne (Find-Control $window 'Name' '20261218_084537_CLIENT')) { throw 'The computer filter did not hide other deployment logs.' }
        Set-Field $window 'DeploymentLogSearch' ''
        $entry = $null
        for ($i = 0; $i -lt 50 -and $null -eq $entry; $i++) { $entry = Find-Control $window 'Name' '20261218_084537_CLIENT'; Start-Sleep -Milliseconds 100 }
        if ($null -eq $entry) { throw 'The newest deployment log was not listed.' }
        $openLogEntry = {
            param([string]$Name)
            $listItem = $null
            for ($i = 0; $i -lt 50 -and $null -eq $listItem; $i++) { $listItem = Find-Control $window 'Name' $Name; Start-Sleep -Milliseconds 100 }
            $invoke = $null
            while ($null -ne $listItem -and -not $listItem.TryGetCurrentPattern([Windows.Automation.InvokePattern]::Pattern, [ref]$invoke)) {
                $listItem = [Windows.Automation.TreeWalker]::ControlViewWalker.GetParent($listItem)
            }
            if ($null -eq $invoke) { throw "The deployment log entry '$Name' cannot be invoked." }
            $invoke.Invoke()
        }
        & $openLogEntry '20261218_084537_CLIENT'
        Wait-Text $window 'PageTitle' 'Deployment analysis - 20261218_084537_CLIENT'
        Wait-Text $window 'DeploymentLogFile' (Join-Path $deploymentLogFolder '20261218_084537_CLIENT.zip')
        Wait-Text $window 'DeploymentLogOverviewSummary' '*Contoso Lab 1000*'
        Wait-Text $window 'DeploymentLogStepsSummary' '2 steps ran | 1 failed*'
        Wait-Text $window 'DeploymentLogFilesSummary' '2 files*'
        $null = Wait-EnabledControl $window 'Id' 'DeploymentLogNav_20261218_084537_CLIENT'
        Wait-HiddenControl $window 'DeploymentLogList'
        Select-Navigation $window 'Id' 'DeploymentLogsNav'
        Wait-Text $window 'PageTitle' 'Deployment analysis'
        Wait-Text $window 'DeploymentLogFolder' '2 deployment logs*'
        & $openLogEntry '20261216_082227_MN-Z2G4-2PL-01'
        Wait-Text $window 'PageTitle' 'Deployment analysis - 20261216_082227_MN-Z2G4-2PL-01'
        $null = Wait-EnabledControl $window 'Id' 'DeploymentLogNav_20261216_082227_MN-Z2G4-2PL-01'
        Select-Navigation $window 'Id' 'DeploymentLogNav_20261218_084537_CLIENT'
        Wait-Text $window 'PageTitle' 'Deployment analysis - 20261218_084537_CLIENT'
        $deploymentLogExpand = (Wait-EnabledControl $window 'Id' 'DeploymentLogsNav').GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern)
        $deploymentLogExpand.Collapse()
        Select-Navigation $window 'Id' 'HomeNav'
        Wait-Text $window 'PageTitle' 'Home'
        Invoke-Control $window 'Id' 'HomeSettings'
        Wait-Text $window 'PageTitle' 'Settings'
        foreach ($theme in @('Light', 'Dark')) {
            Select-ComboValue $window 'ThemeBox' $theme
            $stifleRAsset = "StifleR.$theme.svg"
            for ($i=0; $i -lt 100; $i++) {
                $navigationItem = Find-Control $window 'Id' 'StifleRApplicationNav'
                $scrollItem = $null
                if ($null -ne $navigationItem -and $navigationItem.Current.IsOffscreen -and
                    $navigationItem.TryGetCurrentPattern([Windows.Automation.ScrollItemPattern]::Pattern, [ref]$scrollItem)) {
                    $scrollItem.ScrollIntoView()
                }
                if ($null -ne $navigationItem -and $navigationItem.Current.ItemStatus -like "*/$stifleRAsset") { break }
                Start-Sleep -Milliseconds 100
            }
            if ($navigationItem.Current.ItemStatus -notlike "*/$stifleRAsset") {
                throw "The StifleR navigation icon did not decode its $theme theme asset. Last loaded asset: '$($navigationItem.Current.ItemStatus)'."
            }
            $stifleRSvg = [xml](Get-Content -LiteralPath (Join-Path (Split-Path $ExePath) "Assets\$stifleRAsset") -Raw)
            $expectedStroke = if ($theme -eq 'Dark') { '#FFFFFF' } else { '#000000' }
            if ($stifleRSvg.svg.g.stroke -ne $expectedStroke -or $stifleRSvg.svg.g.fill -ne 'none') {
                throw "The StifleR navigation icon does not have a transparent background and contrasting $theme foreground."
            }
            $assetName = if ($theme -eq 'Dark') { 'DeployRCompanion.Dark.png' } else { 'DeployRCompanion.png' }
            foreach ($id in @('TitleBarLogo','NavigationLogo')) {
                for ($i=0; $i -lt 100; $i++) {
                    $logo = Find-Control $window 'Id' $id
                    if ($null -ne $logo -and $logo.Current.ItemStatus -like "*/$assetName") { break }
                    Start-Sleep -Milliseconds 100
                }
                if ($logo.Current.ItemStatus -notlike "*/$assetName") {
                    throw "$id did not decode the $theme theme logo. Last loaded asset: '$($logo.Current.ItemStatus)'."
                }
            }
            $bitmap = [Drawing.Bitmap]::new((Join-Path (Split-Path $ExePath) "Assets\$assetName"))
            try {
                foreach ($point in @(@(0,0), @(255,0), @(0,255), @(255,255))) {
                    if ($bitmap.GetPixel($point[0],$point[1]).A -ne 0) { throw "The $theme logo background is not transparent." }
                }
                $opaque = 0
                for ($y=0; $y -lt $bitmap.Height; $y++) {
                    for ($x=0; $x -lt $bitmap.Width; $x++) {
                        $pixel = $bitmap.GetPixel($x,$y)
                        if ($pixel.A -gt 200) {
                            $opaque++
                            if (($theme -eq 'Dark' -and ($pixel.R -lt 240 -or $pixel.G -lt 240 -or $pixel.B -lt 240)) -or
                                ($theme -eq 'Light' -and ($pixel.B -le $pixel.R -or $pixel.G -le $pixel.R))) {
                                throw "The $theme logo does not have the required contrasting foreground."
                            }
                        }
                    }
                }
                if ($opaque -lt 1000 -or $opaque -gt 50000) { throw "$theme logo foreground/background extraction is invalid." }
            } finally { $bitmap.Dispose() }
            $brand = Find-Control $window 'Name' 'DeployR'
            $range = $brand.GetCurrentPattern([Windows.Automation.TextPattern]::Pattern).DocumentRange.Clone()
            [void]$range.MoveEndpointByUnit([Windows.Automation.Text.TextPatternRangeEndpoint]::Start,
                [Windows.Automation.Text.TextUnit]::Character, 6)
            if ($range.GetText(-1).Trim() -ne 'R') { throw 'The sidebar brand does not contain its final R.' }
            $bounds = $range.GetBoundingRectangles()
            $fontSize = [double]$range.GetAttributeValue([Windows.Automation.TextPattern]::FontSizeAttribute)
            $paneRight = (Find-Control $window 'Id' 'HomeNav').Current.BoundingRectangle.Right
            if ($bounds.Count -ne 1 -or $bounds[0].Width -lt ($fontSize * 0.5) -or $bounds[0].Right -gt ($paneRight + 1)) {
                throw "The sidebar brand is clipped in $theme mode; final R bounds=[$($bounds -join ', ')], font size=$fontSize, pane right=$paneRight."
            }
            Select-Navigation $window 'Id' 'StifleRApplicationNav'
            Wait-Text $window 'PageTitle' 'StifleR application'
            Wait-Text $window 'StifleRAvailability' '*directly on the selected DeployR server*'
            foreach ($id in @('StifleRRefresh', 'StifleRInspect', 'StifleRPrepare', 'StifleRPublish')) {
                if ((Find-Control $window 'Id' $id).Current.IsEnabled) { throw "Remote StifleR action '$id' was enabled." }
            }
            Set-Field $window 'StifleRSettingsJson' '{}'
            Wait-Text $window 'StifleRSettingsValidation' '*must contain a SettingsOptions object*'
            if ((Find-Control $window 'Id' 'StifleRSaveConfig').Current.IsEnabled) { throw 'Saving an invalid StifleR config was enabled.' }
            $settingsPath = Join-Path $root 'client-settings.2psImport'
            $settingsJson = '{"SettingsOptions":{"StiflerServers":"[\u0022https://stifler.example.test:1414\u0022]","LogEventLevel":"Information"}}'
            [IO.File]::WriteAllText($settingsPath, $settingsJson)
            Set-Field $window 'StifleRSettingsPath' $settingsPath
            Invoke-Control $window 'Id' 'StifleRLoad'
            Wait-Text $window 'StifleRSettingsJson' '*stifler.example.test*'
            Wait-Text $window 'StifleRSettingsValidation' 'Valid settings | 2 setting(s).*'
            $beforeStifleRSave = Get-SettingsText
            Invoke-Control $window 'Id' 'StifleRSaveConfig'
            Wait-Text $window 'StifleRConfigStatus' 'Saved in ProgramData for this server.'
            $savedConfigs = @(Get-ChildItem -LiteralPath (Join-Path $data 'StifleR\ClientSettings') -Filter '*.2psImport')
            if ($savedConfigs.Count -ne 1 -or [IO.File]::ReadAllText($savedConfigs[0].FullName) -ne $settingsJson) {
                throw 'Save config did not retain an independent copy of the loaded StifleR settings.'
            }
            $savedStifleRPath = $savedConfigs[0].FullName
            Wait-Text $window 'StifleRSettingsPath' $savedStifleRPath
            if ((Get-SettingsText) -ne $beforeStifleRSave) {
                throw 'Save config persisted unrelated Settings drafts.'
            }
            Set-Field $window 'StifleRSettingsJson' '{"SettingsOptions":{"LogEventLevel":"Verbose"}}'
            Wait-Text $window 'StifleRSettingsValidation' 'Valid settings | 1 setting(s).*'
            Wait-Text $window 'StifleRPreparedSummary' '*Settings changed*'
            Wait-Text $window 'StifleRConfigStatus' 'Unsaved changes.*'
            Select-Navigation $window 'Name' 'Settings'
            Select-Navigation $window 'Id' 'StifleRApplicationNav'
            Wait-Text $window 'StifleRSettingsJson' '{"SettingsOptions":{"LogEventLevel":"Verbose"}}'
            Wait-Text $window 'StifleRConfigStatus' 'Unsaved changes.*'
            if ([IO.File]::ReadAllText($savedStifleRPath) -ne $settingsJson) { throw 'Editing or navigating silently saved a StifleR draft.' }
            foreach ($id in @('StifleRSettingsJson', 'StifleRSaveConfig', 'StifleRVersionMode', 'StifleRVersionStatus', 'StifleRPrepare', 'StifleRPublish')) {
                # Returning to the pane restores the draft before layout finishes. Do not scroll it into view.
                for ($i = 0; $i -lt 30; $i++) {
                    $control = Find-Control $window 'Id' $id
                    if ($null -ne $control -and -not $control.Current.IsOffscreen) { break }
                    Start-Sleep -Milliseconds 100
                }
                if ($null -eq $control -or $control.Current.IsOffscreen) { throw "Essential StifleR control '$id' is outside the initial viewport." }
            }
            Save-TaskScreenshot $window "stifler-client-$theme"
            Select-Navigation $window 'Name' 'Settings'
        }
        $originalServerName = (Find-Control $window 'Id' 'ServerProfileNameBox').GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).Current.Value
        Invoke-Control $window 'Name' 'Add server'
        Set-Field $window 'ServerProfileNameBox' 'StifleR isolation fixture'
        Set-Field $window 'ServerBox' 'https://other.example.test:7281'
        Select-Navigation $window 'Id' 'StifleRApplicationNav'
        Wait-Text $window 'StifleRSettingsJson' ''
        Wait-Text $window 'StifleRConfigStatus' 'Not saved.*'
        Set-Field $window 'StifleRSettingsJson' '{"SettingsOptions":{"LogEventLevel":"Warning"}}'
        Invoke-Control $window 'Id' 'StifleRSaveConfig'
        Wait-Text $window 'StifleRConfigStatus' 'Saved in ProgramData for this server.'
        Select-Navigation $window 'Name' 'Settings'
        Select-ComboValue $window 'ServerProfilePicker' $originalServerName
        Select-Navigation $window 'Id' 'StifleRApplicationNav'
        Wait-Text $window 'StifleRSettingsJson' '{"SettingsOptions":{"LogEventLevel":"Verbose"}}'
        Wait-Text $window 'StifleRConfigStatus' 'Unsaved changes.*'
        if ([IO.File]::ReadAllText($savedStifleRPath) -ne $settingsJson) { throw 'Switching servers modified the original saved StifleR config.' }
        Select-Navigation $window 'Name' 'Settings'
        Wait-Text $window 'PageTitle' 'Settings'
        $beforeSourceRepoDraft = Get-SettingsText
        Set-Field $window 'SourceRepoBox' 'D:\SourceRepo'
        Select-Navigation $window 'Id' 'HomeNav'
        Wait-Text $window 'HomeStorage' '*Server SourceRepo: D:\SourceRepo*Remote downloads use this computer*'
        Wait-Text $window 'HomeStorage' "*App settings, logs, and download fallback: $data*"
        if ((Get-SettingsText) -ne $beforeSourceRepoDraft) {
            throw 'Showing the SourceRepo draft on Home silently saved Settings.'
        }
        Invoke-Control $window 'Id' 'HomeOffice'
        Wait-Text $window 'PageTitle' 'Office'
        $applicationMenu = Wait-EnabledControl $window 'Id' 'ApplicationsNav'
        $applicationExpand = $applicationMenu.GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern)
        if ($applicationExpand.Current.ExpandCollapseState -ne [Windows.Automation.ExpandCollapseState]::Expanded) {
            throw 'The Home Office shortcut did not expand the Applications menu.'
        }
        if ($null -eq (Find-Control $window 'Id' 'OfficeNav')) { throw 'Office is missing from the expanded Applications menu.' }
        Select-Navigation $window 'Id' 'HomeNav'
        Wait-Text $window 'PageTitle' 'Home'
        if ($applicationExpand.Current.ExpandCollapseState -eq [Windows.Automation.ExpandCollapseState]::Expanded) {
            $applicationExpand.Collapse()
        }
        $scrollItem = $null
        if ($applicationMenu.TryGetCurrentPattern([Windows.Automation.ScrollItemPattern]::Pattern, [ref]$scrollItem)) { $scrollItem.ScrollIntoView() }
        $applicationLabelBounds = $applicationMenu.Current.BoundingRectangle
        foreach ($expected in @('Expanded', 'Collapsed')) {
            Click-NavigationLabel $window $applicationLabelBounds
            for ($i = 0; $i -lt 100 -and $applicationExpand.Current.ExpandCollapseState.ToString() -ne $expected; $i++) {
                Start-Sleep -Milliseconds 100
            }
            if ($applicationExpand.Current.ExpandCollapseState.ToString() -ne $expected) {
                throw "Clicking Applications did not change its menu state to $expected."
            }
            Wait-Text $window 'PageTitle' 'Home'
            Start-Sleep -Milliseconds 700
        }
        Invoke-Control $window 'Id' 'HomeApplications'
        Wait-Text $window 'PageTitle' 'Applications'
        if ($applicationExpand.Current.ExpandCollapseState -ne [Windows.Automation.ExpandCollapseState]::Expanded) {
            throw 'The Home Applications shortcut did not expand the Applications menu.'
        }
        $refresh = Wait-EnabledControl $window 'Id' 'ApplicationsRefresh'
        $applicationExpand.Collapse()
        Select-Navigation $window 'Id' 'OfficeNav'
        Wait-Text $window 'PageTitle' 'Office'
        Select-Navigation $window 'Id' 'HomeNav'
        Invoke-Control $window 'Id' 'HomeSteps'
        Wait-Text $window 'PageTitle' 'Step definitions'
        if ($null -eq (Find-Control $window 'Id' 'CatalogSourceLink')) { throw 'The step catalog GitHub source link is missing.' }
        Select-CatalogStep $window 'browsing WMI' 'WMI Explorer fixture'
        Wait-Text $window 'CatalogDescription' 'Installs a fixture utility for browsing WMI.'
        Select-CatalogStep $window 'Other fixture' 'Other fixture'
        Wait-Text $window 'CatalogDescription' 'No description is available in this catalog.*'
        Set-Field $window 'SearchBox' ''
        $headers = @('CONTENT CREATION', 'YOUR DEPLOYR SERVER', 'DIAGNOSTICS',
            'AUTOMATION', 'SERVER MAINTENANCE', '2PINT SOFTWARE')
        Assert-NavigationOrder $window $headers
        Assert-NavigationOrder $window @('AUTOMATION', 'Scheduled Tasks', 'Scripts', 'SERVER MAINTENANCE')
        $contentHeader = Find-Control $window 'Name' 'CONTENT CREATION'
        if ($contentHeader.Current.BoundingRectangle.Top -ge (Find-Control $window 'Id' 'StepsNav').Current.BoundingRectangle.Top) {
            throw 'Content Creation must appear above Step definitions.'
        }
        foreach ($name in $headers) {
            $expand = $null
            if ((Find-Control $window 'Name' $name).TryGetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern, [ref]$expand)) {
                throw "Category '$name' should be a fixed heading, not a collapsible menu."
            }
        }
        foreach ($page in @(
            @{ Id = 'ScriptsNav'; Title = 'Scripts'; Description = '*reusable scripts*' }
            @{ Id = 'TaskSequencesNav'; Title = 'Task sequences'; Description = '*task sequences*' }
        )) {
            Select-Navigation $window 'Id' $page.Id
            Wait-Text $window 'PageTitle' $page.Title
            Wait-Text $window 'PageSubtitle' $page.Description
            Wait-Text $window 'PlaceholderStatus' 'Coming soon'
            if ($page.Id -eq 'ScriptsNav') {
                Wait-Text $window 'ScriptsSourceNote' '*not fetched by Companion yet*'
                if ($null -eq (Find-Control $window 'Id' 'ScriptsSourceLink')) { throw 'The scripts repository link is missing.' }
            }
            if ($null -ne (Find-Control $window 'Id' 'DatabaseRestoresNav')) { throw 'The database restore navigation was not removed.' }
            if ($null -ne (Find-Control $window 'Id' 'DatabaseBackupsNav')) { throw 'The database-only backup page was not removed.' }
            Select-Navigation $window 'Id' 'FullBackupNav'
            Wait-Text $window 'PageTitle' 'Server backup'
            Wait-Text $window 'FullBackupAvailability' '*only on the selected local DeployR server*'
            if ((Find-Control $window 'Id' 'FullBackupCreate').Current.IsEnabled) { throw 'Remote full backup was enabled.' }
        }
        foreach ($page in @(
                @{ Nav = 'TroubleshootingPrerequisitesNav'; Title = 'Troubleshooting - Prerequisites' }
                @{ Nav = 'TroubleshootingDatabasesNav'; Title = 'Troubleshooting - Databases & certificates' }
                @{ Nav = 'TroubleshootingBootNav'; Title = 'Troubleshooting - Boot images & content' }
                @{ Nav = 'TroubleshootingPlatformRNav'; Title = 'Troubleshooting - PlatformR Status' }
                @{ Nav = 'TroubleshootingEventLogsNav'; Title = 'Troubleshooting - Event logs' })) {
            Select-Navigation $window 'Id' $page.Nav
            Wait-Text $window 'PageTitle' $page.Title
            Wait-Text $window 'TroubleshootingAvailability' '*running directly on the selected DeployR server*'
            if ((Find-Control $window 'Id' 'TroubleshootingRun').Current.IsEnabled) { throw "Troubleshooting was enabled for a remote server on $($page.Title)." }
            if ((Find-Control $window 'Id' 'TroubleshootingExport').Current.IsEnabled) { throw "Troubleshooting export was enabled for a remote server on $($page.Title)." }
            $eventWindow = Find-Control $window 'Id' 'TroubleshootingEventWindow'
            $showsWindow = $null -ne $eventWindow -and -not $eventWindow.Current.IsOffscreen
            if ($showsWindow -ne ($page.Nav -eq 'TroubleshootingEventLogsNav')) { throw "The event log window visibility was wrong on $($page.Title)." }
        }
        Wait-ComboSelection $window 'TroubleshootingEventWindow' 'Last 3 days'
        Select-Navigation $window 'Id' 'ServerTransferNav'
        Wait-Text $window 'PageTitle' 'Server-to-server transfer'
        Wait-Text $window 'TransferSourceName' 'Not connected*'
        Wait-Text $window 'TransferDestinationStatus' 'Choose another server*'
        Wait-Text $window 'TransferSummary' '*select source items*'
        foreach ($id in @('TransferSourceRefresh', 'TransferDestinationConnect', 'TransferDestinationRefresh', 'TransferReview')) {
            if ((Find-Control $window 'Id' $id).Current.IsEnabled) { throw "Disconnected transfer action '$id' was enabled." }
        }
        foreach ($id in @('TransferTasksSection', 'TransferContentSection', 'TransferStepsSection', 'TransferSourceList', 'TransferDestinationList')) {
            if ($null -eq (Find-Control $window 'Id' $id)) { throw "Transfer control '$id' is missing." }
        }
        Save-TaskScreenshot $window 'server-transfer'
        Select-Navigation $window 'Id' 'DriverPacksNav'
        Wait-Text $window 'PageTitle' 'WinPE driver packs'
        Wait-Text $window 'PageSubtitle' '*HP, Dell, Panasonic, or Lenovo*'
        Wait-Text $window 'WinPEAvailability' '*Remote preparation uses temporary files on this computer under*'
        Wait-Text $window 'WinPESummary' 'No driver pack prepared.'
        $elevated = ([Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole(
            [Security.Principal.WindowsBuiltInRole]::Administrator)
        if ((Find-Control $window 'Id' 'WinPEPrepare').Current.IsEnabled -ne $elevated) { throw 'Remote WinPE preparation elevation gate was incorrect.' }
        if ((Find-Control $window 'Id' 'WinPEPublish').Current.IsEnabled) { throw 'WinPE publishing was enabled without a prepared pack or connection.' }
        Wait-Text $window 'WinPEServerDell' 'Connect to check'
        if ((Find-Control $window 'Id' 'WinPEServerRefresh').Current.IsEnabled) { throw 'WinPE server refresh was enabled without a connection.' }
        foreach ($name in @('HP', 'Dell', 'Lenovo', 'Panasonic')) {
            Select-ComboValue $window 'WinPEMake' $name
            Wait-ComboSelection $window 'WinPEMake' $name
        }
        Wait-Text $window 'WinPESummary' '*selected manufacturer*'
        Wait-Text $window 'WinPEContentDescription' '*Driver Pack - Panasonic - WinPE*Manufacturer: Panasonic*Model: WinPE*'
        Save-TaskScreenshot $window 'winpe-driver-packs'
        Select-Navigation $window 'Id' 'ProductUpdatesNav'
        Wait-Text $window 'PageTitle' '2Pint Software updates'
        Wait-Text $window 'ProductAvailability' '*only when Companion is running directly on the selected DeployR server*'
        foreach ($id in @('ProductRefresh', 'ProductPreview', 'ProductUpgrade', 'ProductOpenZipFolder', 'ProductCleanup')) {
            if ((Find-Control $window 'Id' $id).Current.IsEnabled) { throw "Remote product action '$id' was enabled." }
        }
        Wait-Text $window 'ProductZipFolderText' '*ProductZips*Downloads folder*'
        Save-TaskScreenshot $window 'product-updates'
        if ((Find-Control $window 'Id' 'ProductPreview').GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern).Current.ToggleState -ne
            [Windows.Automation.ToggleState]::Off) { throw 'Preview releases must default off.' }
        Invoke-Control $window 'Id' 'ConnectButton'
        Wait-Text $window 'ConnectionText' 'Connected to*'
        Select-Navigation $window 'Id' 'HomeNav'
        Wait-Text $window 'HomeConnectionStatus' 'Connected'
        Invoke-Control $window 'Id' 'HomeContent'
        Wait-Text $window 'PageTitle' 'Your content items'
        Invoke-Control $window 'Name' 'Disconnect'
        Wait-Text $window 'PageTitle' 'Home'
        Wait-Text $window 'HomeConnectionStatus' 'Not connected*'
        if ((Find-Control $window 'Id' 'HomeContent').Current.IsEnabled) { throw 'Home server content stayed enabled after disconnect.' }
        'fixture' | Set-Content (Join-Path $root 'connection-rejected')
        Invoke-Control $window 'Id' 'ConnectButton'
        Wait-Text $window 'HomeConnectionStatus' '*server is remote*service status was not checked*'
        Wait-Text $window 'HomeAttention' '*service status was not checked*'
        $placeholder = Find-Control $window 'Id' 'PlaceholderStatus'
        if ($null -ne $placeholder -and -not $placeholder.Current.IsOffscreen) {
            throw 'The coming-soon placeholder remained visible after returning Home.'
        }
        Close-Window $window
        Remove-Item -LiteralPath $settingsPath
        $window = Start-Window
        Select-Navigation $window 'Id' 'StifleRApplicationNav'
        Wait-Text $window 'StifleRSettingsJson' ([WildcardPattern]::Escape($settingsJson))
        Wait-Text $window 'StifleRSettingsPath' $savedStifleRPath
        Wait-Text $window 'StifleRConfigStatus' 'Saved in ProgramData for this server.'
        Close-Window $window
        Write-Host 'PASS: StifleR config saves independently in ProgramData, isolates servers, preserves unsaved drafts, and restores after restart without the imported file'
        Write-Host 'PASS: Transparent theme-aware branding, executable/window icons, Home FQDN, quick actions, remote update/service gating, and navigation'
        return
    }
    if ($ScheduledTasksOnly) {
        Select-Navigation $window 'Id' 'ScheduledTasksNav'
        $lastServerItem = Find-Control $window 'Id' 'ContentEditNav'
        $automationHeader = Find-Control $window 'Name' 'AUTOMATION'
        $scheduledItem = Find-Control $window 'Id' 'ScheduledTasksNav'
        $diagnosticsHeader = Find-Control $window 'Name' 'DIAGNOSTICS'
        if ($null -eq $diagnosticsHeader -or $null -eq $automationHeader -or
            $diagnosticsHeader.Current.BoundingRectangle.Top -le $lastServerItem.Current.BoundingRectangle.Top -or
            $automationHeader.Current.BoundingRectangle.Top -le $diagnosticsHeader.Current.BoundingRectangle.Top) {
            throw 'Diagnostics must appear between the server navigation and Automation.'
        }
        if ($null -eq $automationHeader -or
            $automationHeader.Current.BoundingRectangle.Top -le $lastServerItem.Current.BoundingRectangle.Top -or
            $scheduledItem.Current.BoundingRectangle.Top -le $automationHeader.Current.BoundingRectangle.Top) {
            throw 'Scheduled Tasks must appear under Automation below the server navigation.'
        }
        Wait-Text $window 'AutomationAvailability' '*'
        $availability = Find-Control $window 'Id' 'AutomationAvailability'
        for ($i = 0; $i -lt 100 -and $availability.Current.Name.Length -eq 0; $i++) { Start-Sleep -Milliseconds 100 }
        if ($availability.Current.Name -notlike '*server*' -and $availability.Current.Name -notlike '*administrator*') {
            throw "Scheduled Tasks did not explain its local server/elevation requirements. Last text: '$($availability.Current.Name)'."
        }
        Wait-Text $window 'AutomationListTitle' 'Your scheduled tasks'
        Wait-HiddenControl $window 'AutomationName'
        Wait-HiddenControl $window 'AutomationVerify'
        Wait-HiddenControl $window 'AutomationDetailsTitle'
        $list = Find-Control $window 'Id' 'AutomationJobs'
        if ($list.Current.BoundingRectangle.Width -lt ($window.Current.BoundingRectangle.Width * 0.55)) {
            throw 'The saved task list does not use the full content width.'
        }
        Save-TaskScreenshot $window 'scheduled-tasks'
        foreach ($id in @('AutomationPrepareData', 'HomePrepareSharedData')) {
            if ($null -ne (Find-Control $window 'Id' $id)) { throw "Removed preparation control '$id' is still present." }
        }
        if ((Find-Control $window 'Id' 'AutomationNew').Current.IsEnabled) {
            $jobsDirectory = Join-Path ([Environment]::GetFolderPath('CommonApplicationData')) 'DeployRCompanion\Automation\Jobs'
            $jobHashes = @{}
            if (Test-Path -LiteralPath $jobsDirectory) {
                foreach ($file in Get-ChildItem -LiteralPath $jobsDirectory -Filter '*.json' -File) {
                    $jobHashes[$file.Name] = (Get-FileHash -LiteralPath $file.FullName).Hash
                }
            }
            $items = $list.FindAll([Windows.Automation.TreeScope]::Children,
                [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ControlTypeProperty,
                    [Windows.Automation.ControlType]::ListItem))
            if ($items.Count -gt 0) {
                $items[0].GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
                Wait-Text $window 'AutomationDetailsTitle' '*'
                $savedName = (Find-Control $window 'Id' 'AutomationDetailsTitle').Current.Name
                Wait-Text $window 'AutomationDetailsState' 'Existing task | *'
                Wait-Text $window 'AutomationSavedConfiguration' '*'
                $savedConfiguration = (Find-Control $window 'Id' 'AutomationSavedConfiguration').Current.Name
                Save-TaskScreenshot $window 'task-details'
                Wait-HiddenControl $window 'AutomationListTitle'
                Wait-HiddenControl $window 'AutomationName'
                Wait-Text $window 'AutomationEdit' '*'
                if ((Find-Control $window 'Id' 'AutomationEdit').Current.IsEnabled) {
                    Invoke-Control $window 'Id' 'AutomationEdit'
                    Wait-Text $window 'AutomationEditorTitle' "Edit: $savedName"
                    Wait-Text $window 'AutomationEditorState' 'Editing saved task | No changes'
                    Wait-Text $window 'AutomationName' $savedName
                    Wait-Text $window 'AutomationSave' 'Save changes (disables task)'
                    Save-TaskScreenshot $window 'edit-task'
                    Set-Field $window 'AutomationName' 'Unsaved existing task test'
                    Wait-Text $window 'AutomationEditorState' 'Editing saved task | Unsaved changes'
                    Invoke-Control $window 'Id' 'AutomationRefresh'
                    Wait-Text $window 'AutomationName' 'Unsaved existing task test'
                    Invoke-Control $window 'Id' 'AutomationCancel'
                    Invoke-DialogAction $window 'Discard unsaved task changes?' 'Keep editing'
                    Wait-Text $window 'AutomationName' 'Unsaved existing task test'
                    Invoke-Control $window 'Id' 'AutomationCancel'
                    Invoke-DialogAction $window 'Discard unsaved task changes?' 'Discard changes'
                    Wait-Text $window 'AutomationDetailsTitle' $savedName
                    Wait-Text $window 'AutomationSavedConfiguration' $savedConfiguration
                    Wait-HiddenControl $window 'AutomationName'
                }
                else { Write-Host 'SKIP: editing the running saved task; no task was stopped.' }
                Invoke-Control $window 'Id' 'AutomationBack'
                Wait-Text $window 'AutomationListTitle' 'Your scheduled tasks'
            }
            else { Write-Host 'SKIP: saved-task details/edit checks require an existing local task; no task fixture was created.' }
            Invoke-Control $window 'Id' 'AutomationNew'
            Wait-Text $window 'AutomationEditorTitle' 'New scheduled task'
            Wait-Text $window 'AutomationEditorState' 'New task | Not saved yet'
            Wait-Text $window 'AutomationSave' 'Create task (disabled)'
            Wait-HiddenControl $window 'AutomationListTitle'
            Wait-HiddenControl $window 'AutomationDetailsTitle'
            Wait-HiddenControl $window 'AutomationRun'
            Wait-ComboSelection $window 'AutomationVersionMode' 'Append'
            Wait-ComboSelection $window 'AutomationVersionStatus' 'In Development'
            Assert-X64Only $window 'AutomationArchitecture_firefox'
            Assert-X64Only $window 'AutomationArchitecture_vscode'
            Save-TaskScreenshot $window 'new-task'
            Set-Field $window 'AutomationName' 'Unsaved native task draft'
            Select-ComboValue $window 'AutomationVersionMode' 'Overwrite'
            Wait-ComboSelection $window 'AutomationVersionMode' 'Overwrite'
            Select-ComboValue $window 'AutomationVersionStatus' 'Active'
            Wait-ComboSelection $window 'AutomationVersionStatus' 'Active'
            Wait-Text $window 'AutomationSelect_jiffshot' '*'
            $application = Find-Control $window 'Id' 'AutomationSelect_jiffshot'
            $scrollItem = $null
            if ($application.TryGetCurrentPattern([Windows.Automation.ScrollItemPattern]::Pattern, [ref]$scrollItem)) { $scrollItem.ScrollIntoView() }
            $application.GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern).Toggle()
            Invoke-Control $window 'Id' 'AutomationSave'
            Invoke-DialogAction $window 'Create disabled task?' 'Cancel'
            Wait-Text $window 'AutomationEditorTitle' 'New scheduled task'
            Invoke-Control $window 'Id' 'AutomationRefresh'
            Wait-Text $window 'AutomationName' 'Unsaved native task draft'
            Wait-ComboSelection $window 'AutomationVersionStatus' 'Active'
            $window.GetCurrentPattern([Windows.Automation.WindowPattern]::Pattern).Close()
            Invoke-DialogAction $window 'Discard unsaved task changes?' 'Keep editing'
            Wait-Text $window 'AutomationName' 'Unsaved native task draft'
            Select-Navigation $window 'Id' 'HomeNav'
            Invoke-DialogAction $window 'Discard unsaved task changes?' 'Keep editing'
            Wait-Text $window 'AutomationName' 'Unsaved native task draft'
            Select-Navigation $window 'Id' 'HomeNav'
            Invoke-DialogAction $window 'Discard unsaved task changes?' 'Discard changes'
            Wait-Text $window 'PageTitle' 'Home'
            Select-Navigation $window 'Id' 'ScheduledTasksNav'
            Wait-Text $window 'AutomationListTitle' 'Your scheduled tasks'
            Invoke-Control $window 'Id' 'AutomationNew'
            Wait-Text $window 'AutomationName' ''
            Wait-ComboSelection $window 'AutomationVersionMode' 'Append'
            Wait-ComboSelection $window 'AutomationVersionStatus' 'In Development'
            Invoke-Control $window 'Id' 'AutomationCancel'
            Wait-Text $window 'AutomationListTitle' 'Your scheduled tasks'
            $afterHashes = @{}
            if (Test-Path -LiteralPath $jobsDirectory) {
                foreach ($file in Get-ChildItem -LiteralPath $jobsDirectory -Filter '*.json' -File) {
                    $afterHashes[$file.Name] = (Get-FileHash -LiteralPath $file.FullName).Hash
                }
            }
            if ($jobHashes.Count -ne $afterHashes.Count) { throw 'Read-only task browsing or discarded drafts changed saved task files.' }
            foreach ($name in $jobHashes.Keys) {
                if ($jobHashes[$name] -ne $afterHashes[$name]) { throw "The discarded editor changed saved task '$name'." }
            }
        }
        Close-Window $window
        Write-Host 'PASS: full-width saved tasks, read-only details, explicit new/edit forms, refresh-safe drafts, discard guards, and unchanged saved configurations'
        return
    }
    if ($ApplicationTagsOnly) {
        Test-ApplicationTags $window $root
        return
    }
    if ($ApplicationLookupOnly) {
        @{
            id = 'd819ff51-72a1-4e3c-bdf3-fcb69cf1bbab'; name = 'Firefox'
            contentItemType = 'Folder'; contentItemPurpose = 'Application'; lastModifiedDate = 'bad-fixture-date'
            tags = @('fixture')
        } | ConvertTo-Json | Set-Content (Join-Path $root 'server-content-item.json')
        Invoke-Control $window 'Id' 'ConnectButton'
        Wait-Text $window 'ConnectionText' 'Connected to https://example.test:7281*'
        Open-Applications $window
        Wait-Text $window 'ApplicationServer_firefox' '*Lookup failed*bad-fixture-date*'
        Wait-Text $window 'ApplicationOnline_vscode' 'Online: Lookup failed -*'
        Wait-Text $window 'ApplicationServer_thunderbird' 'DeployR: Not created'
        Wait-Text $window 'Message' '*App (VS Code) has an error; details are on its card.*'
        $summary = (Find-Control $window 'Id' 'Message').Current.Name
        if ($null -eq (Find-Control $window 'Name' 'Application lookup issues') -or
            $summary -notlike '*App (Firefox) has an error; details are on its card.*' -or
            $summary -like '*bad-fixture-date*' -or $summary -like '*127.0.0.1*') {
            throw 'The warning did not summarize affected applications without technical details.'
        }
        $itemPath = Join-Path $root 'server-content-item.json'
        $item = Get-Content -LiteralPath $itemPath -Raw | ConvertFrom-Json
        $item.lastModifiedDate = 1797210152
        $item | ConvertTo-Json | Set-Content -LiteralPath $itemPath
        Invoke-Control $window 'Id' 'ApplicationsRefresh'
        Wait-Text $window 'ApplicationServer_firefox' 'DeployR: Build unknown*' 90
        Wait-Text $window 'Message' '*App (VS Code) has an error; details are on its card.*' 90
        if ((Find-Control $window 'Id' 'Message').Current.Name -like '*App (Firefox)*') {
            throw 'The warning retained a recovered application.'
        }
        'fail' | Set-Content (Join-Path $root 'application-server-failure')
        Invoke-Control $window 'Id' 'ApplicationsRefresh'
        Wait-Text $window 'Message' '*Fixture server inventory failed.*' 90
        if ($null -eq (Find-Control $window 'Name' 'Operation failed')) {
            throw 'A server-wide inventory error was not reported as an operation failure.'
        }
        Remove-Item -LiteralPath (Join-Path $root 'application-server-failure')
        (Find-Control $window 'Id' 'Application_vscode').GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern).Expand()
        Invoke-Control $window 'Id' 'ApplicationBuild_vscode'
        Wait-Text $window 'ApplicationState_vscode' 'Failed -*127.0.0.1*' 90
        Wait-Text $window 'Message' '*App (VS Code) has an error; details are on its card.*Review stopped; no applications were uploaded.*' 90
        if ($null -eq (Find-Control $window 'Name' 'Application update issue')) {
            throw 'The app-specific preflight error did not show an update warning.'
        }
        $applicationRoot = Join-Path $data 'Applications'
        New-Item -ItemType Directory -Path $applicationRoot -Force | Out-Null
        $blockedFolders = @('firefox', 'thunderbird' | ForEach-Object { Join-Path $applicationRoot $_ })
        foreach ($blockedFolder in $blockedFolders) {
            Set-Content -LiteralPath $blockedFolder -Value 'Prevent installer downloads during this test.'
        }
        Toggle-Checkbox $window 'ApplicationSelect_firefox'
        Toggle-Checkbox $window 'ApplicationSelect_thunderbird'
        Invoke-Control $window 'Id' 'ApplicationsBuild'
        Invoke-DialogAction $window 'Create/update applications?' 'Download and upload'
        Wait-Text $window 'ApplicationState_firefox' 'Failed -*' 90
        Wait-Text $window 'ApplicationState_thunderbird' 'Failed -*' 90
        Wait-Text $window 'Message' '*App (Firefox) has an error; details are on its card.*App (Thunderbird) has an error; details are on its card.*' 90
        if ($null -eq (Find-Control $window 'Name' 'Application update issues')) {
            throw 'The app-specific update error did not show an update warning.'
        }
        Select-Navigation $window 'Id' 'WinGetApplicationsNav'
        Wait-Text $window 'PageTitle' 'Applications - WinGet'
        $customWarning = Find-Control $window 'Name' 'Application update issues'
        if ($null -ne $customWarning -and -not $customWarning.Current.IsOffscreen) {
            throw 'The Custom application warning remained visible on the WinGet page.'
        }
        Invoke-Control $window 'Id' 'WinGetSearch'
        Wait-Text $window 'Message' 'Enter a WinGet search term*'
        Wait-Text $window 'WinGetDetails' 'Search did not complete.*'
        if (-not (Get-Module -ListAvailable -Name Microsoft.WinGet.Client)) {
            Set-Field $window 'WinGetQuery' '7zip'
            Invoke-Control $window 'Id' 'WinGetSearch'
            Wait-Text $window 'Message' '*Microsoft.WinGet.Client PowerShell module is required*'
        }
        foreach ($blockedFolder in $blockedFolders) { Remove-Item -LiteralPath $blockedFolder -Force }
        if (Test-Path (Join-Path $root 'writes.log')) { throw 'Application lookup made a server write.' }
        Close-Window $window
        Write-Host 'PASS: app lookup failures show a concise warning and details on the affected cards'
        return
    }
    if ($ServerProfilesOnly) {
        Test-ConnectionUrlCopy $window
        Test-ServerProfiles $window
        return
    }
    if ($PersistenceOnly) {
        Test-Persistence $window
        $window = Start-Window
        Wait-Text $window 'VersionText' '*Module: 9.8.7*'
        Test-ServerProfiles $window
        return
    }
    Select-Navigation $window 'Name' 'Settings'
    $autoConnect = Find-Control $window 'Id' 'AutoConnectBox'
    if ($null -eq $autoConnect -or
        $autoConnect.GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern).Current.ToggleState -ne [Windows.Automation.ToggleState]::Off) {
        throw 'Automatic connection must be unchecked by default.'
    }
    if (-not $autoConnect.Current.IsEnabled) { throw 'Auto-connect should enable when the server and saved passcode are available.' }
    Toggle-Checkbox $window 'SavePasscodeBox'
    if ((Find-Control $window 'Id' 'AutoConnectBox').Current.IsEnabled) { throw 'Auto-connect remained enabled without passcode saving.' }
    Toggle-Checkbox $window 'SavePasscodeBox'
    if (-not (Find-Control $window 'Id' 'AutoConnectBox').Current.IsEnabled) { throw 'Auto-connect did not enable after passcode saving was restored.' }
    Select-Navigation $window 'Id' 'SupportNav'
    Wait-Text $window 'GitHubHostsText' '*api.github.com*'
    Wait-Text $window 'OfficeHostsText' '*clients.config.office.net*'
    foreach ($id in @('CompanionRepositoryLink', 'StepDefinitionsLink', 'DeployRSourceLink', 'IssuesLink',
            'DeployRRedditLink', 'WinAdminsDiscordLink', 'Microsoft365EndpointsLink', 'DeployRDocumentationLink')) {
        if ($null -eq (Find-Control $window 'Id' $id)) { throw "Support link '$id' is missing." }
    }
    Wait-Text $window 'ApplicationUploadAuthText' '*Application uploads use the authenticated DeployR connection*'
    Select-Navigation $window 'Id' 'OfficeNav'
    Wait-Text $window 'OfficeName' 'Microsoft Office 365'
    Wait-Text $window 'OfficeServerStatus' 'Connect to DeployR*'
    if ((Find-Control $window 'Id' 'OfficeStatusRefresh').Current.IsEnabled) { throw 'Office status refresh was enabled without a connection.' }
    Wait-Text $window 'OfficeAdditionalLanguages' ''
    foreach ($id in @('OfficeVisio', 'OfficeProject', 'OfficeLanguage', 'OfficeAccessRuntime', 'OfficeExcludeAccess')) {
        if ($null -eq (Find-Control $window 'Id' $id)) { throw "Office control '$id' is missing." }
    }
    $accept = (Find-Control $window 'Id' 'OfficeAcceptEula').GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern)
    if ($accept.Current.ToggleState -ne [Windows.Automation.ToggleState]::On) { throw 'Office license acceptance did not default on.' }
    if ($null -ne (Find-Control $window 'Id' 'OfficeExcludedApps')) { throw 'Office exclusions must use checkboxes.' }
    if ((Find-Control $window 'Id' 'OfficeCreateNewVersion').GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern).Current.ToggleState -ne
        [Windows.Automation.ToggleState]::Off) { throw 'Office should overwrite version 1 by default.' }
    Select-Navigation $window 'Id' 'StepsNav'
    foreach ($id in @('ServerStepsNav', 'ServerContentNav', 'ServerBootNav', 'ContentEditNav')) {
        if ((Find-Control $window 'Id' $id).Current.IsEnabled) { throw 'Server navigation was enabled before connecting.' }
    }
    Invoke-Control $window 'Id' 'ConnectButton'
    Wait-Text $window 'ConnectionText' 'Connected to https://example.test:7281*'
    $originalContent = Get-Content (Join-Path $root 'server-content-item.json') -Raw
    $originalVersions = Get-Content (Join-Path $root 'server-content-versions.json') -Raw
    @{
        id = 'd819ff51-72a1-4e3c-bdf3-fcb69cf1bbab'; name = 'Microsoft Office 365'
        contentItemType = 'Folder'; contentItemPurpose = 'Application'; lastModifiedDate = 1797210152
    } | ConvertTo-Json | Set-Content (Join-Path $root 'server-content-item.json')
    @(
        @{ versionNo = 1; contentSize = 1234; description = 'Office build 16.0.20625.20206' }
        @{ versionNo = 2; contentSize = 0; description = 'Office build 16.0.20625.20299' }
    ) | ConvertTo-Json | Set-Content (Join-Path $root 'server-content-versions.json')
    Select-Navigation $window 'Id' 'OfficeNav'
    $localUpdated = ([DateTimeOffset]'2026-12-14T01:02:32Z').ToLocalTime().ToString('g')
    Wait-Text $window 'OfficeServerStatus' "*exists on https://example.test:7281.*Last updated: $localUpdated*Uploaded build: 16.0.20625.20206"
    Wait-Text $window 'OfficeOnlineStatus' 'Available online build (Current): 16.0.*'
    Select-ComboValue $window 'OfficeProfile' 'Variant 1'
    Wait-Text $window 'OfficeName' 'Microsoft Office 365 variant 1'
    Wait-Text $window 'OfficeServerStatus' "*'Microsoft Office 365 variant 1' does not exist*"
    Wait-Text $window 'OfficeOnlineStatus' 'Available online build (Current): 16.0.*'
    Select-ComboValue $window 'OfficeProfile' 'Default'
    Wait-Text $window 'OfficeServerStatus' '*Uploaded build: 16.0.20625.20206'
    Set-Field $window 'OfficeXmlPath' (Join-Path $root 'missing.xml')
    Invoke-Control $window 'Id' 'OfficeStatusRefresh'
    Wait-Text $window 'OfficeOnlineStatus' 'Online build unavailable:*'
    Wait-Text $window 'OfficeServerStatus' '*Uploaded build: 16.0.20625.20206'
    Set-Field $window 'OfficeXmlPath' ''
    $originalContent | Set-Content (Join-Path $root 'server-content-item.json')
    $originalVersions | Set-Content (Join-Path $root 'server-content-versions.json')
    Invoke-Control $window 'Id' 'OfficeBuildButton'
    Invoke-DialogAction $window 'Build and upload Office?' 'Cancel'
    if (Test-Path (Join-Path $root 'writes.log')) { throw 'Cancelling Office review made a server write.' }
    @{
        id = 'd819ff51-72a1-4e3c-bdf3-fcb69cf1bbab'; name = 'Firefox'
        contentItemType = 'Folder'; contentItemPurpose = 'Application'; lastModifiedDate = 1797210152
        tags = @('Existing item', 'Windows')
    } | ConvertTo-Json | Set-Content (Join-Path $root 'server-content-item.json')
    @(@{ versionNo = 1; contentSize = 1234; description = 'Application version: 1.0'
        tags = @('Existing version', 'stable') }) |
        ConvertTo-Json -AsArray | Set-Content (Join-Path $root 'server-content-versions.json')
    Open-Applications $window
    Wait-Text $window 'ApplicationOnline_firefox' 'Online: [0-9]*'
    Wait-Text $window 'ApplicationServer_firefox' "DeployR: 1.0.0.0 | Last updated: $localUpdated"
    Wait-Text $window 'ApplicationState_firefox' 'Update available'
    Wait-Text $window 'ApplicationState_thunderbird' 'Not created'
    Toggle-Checkbox $window 'ApplicationSelect_firefox'
    Toggle-Checkbox $window 'ApplicationSelect_thunderbird'
    (Find-Control $window 'Id' 'Application_firefox').GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern).Expand()
    Wait-Text $window 'ApplicationItemTags_firefox' 'Existing item, Windows'
    Wait-Text $window 'ApplicationVersionTags_firefox' 'Existing version, stable, Windows, x64, en-US'
    Set-Field $window 'ApplicationItemTags_firefox' ''
    Set-Field $window 'ApplicationVersionTags_firefox' ''
    Invoke-Control $window 'Id' 'ApplicationsRefresh'
    $applicationRefresh = Find-Control $window 'Id' 'ApplicationsRefresh'
    $refreshStarted = $false
    for ($i = 0; $i -lt 100; $i++) {
        if (-not $applicationRefresh.Current.IsEnabled) { $refreshStarted = $true; break }
        Start-Sleep -Milliseconds 50
    }
    if (-not $refreshStarted) { throw 'Application tag refresh did not start.' }
    for ($i = 0; $i -lt 300 -and -not $applicationRefresh.Current.IsEnabled; $i++) {
        Start-Sleep -Milliseconds 100
    }
    if (-not $applicationRefresh.Current.IsEnabled) { throw 'Application tag refresh did not finish.' }
    Wait-Text $window 'ApplicationItemTags_firefox' ''
    Wait-Text $window 'ApplicationVersionTags_firefox' 'Windows, x64, en-US'
    Set-Field $window 'ApplicationItemTags_firefox' 'Application item'
    Set-Field $window 'ApplicationVersionTags_firefox' 'Application version'
    Toggle-Checkbox $window 'ApplicationNewVersion_firefox'
    Invoke-Control $window 'Id' 'ApplicationBuild_firefox'
    Invoke-DialogAction $window 'Create/update applications?' 'Cancel'
    Invoke-Control $window 'Id' 'ApplicationsBuild'
    Invoke-DialogAction $window 'Create/update applications?' 'Cancel'
    $applicationRoot = Join-Path $data 'Applications'
    New-Item -ItemType Directory -Path $applicationRoot -Force | Out-Null
    $blockedApplicationFolder = Join-Path $applicationRoot 'firefox'
    Set-Content -LiteralPath $blockedApplicationFolder -Value 'Prevent installer downloads during this test.'
    Invoke-Control $window 'Id' 'ApplicationBuild_firefox'
    Invoke-DialogAction $window 'Create/update applications?' 'Download and upload'
    Wait-Text $window 'ApplicationState_firefox' 'Failed -*'
    Remove-Item -LiteralPath $blockedApplicationFolder -Force
    if ((Get-SettingsText | ConvertFrom-Json).applications) {
        throw 'Application selections or options were persisted.'
    }
    if (Test-Path (Join-Path $root 'writes.log')) { throw 'Cancelled application confirmation wrote to the server.' }
    $originalContent | Set-Content (Join-Path $root 'server-content-item.json')
    $originalVersions | Set-Content (Join-Path $root 'server-content-versions.json')
    Select-Navigation $window 'Id' 'OfficeNav'
    Wait-Text $window 'OfficeOnlineStatus' 'Available online build (Current): 16.0.*'
    Select-ComboValue $window 'OfficeProduct' 'Microsoft 365 Apps for business'
    Select-ComboValue $window 'OfficeVisio' 'Visio Plan 2'
    Select-ComboValue $window 'OfficeProject' 'Project Online Desktop Client'
    Select-ComboValue $window 'OfficeArchitecture' '32-bit'
    Select-ComboValue $window 'OfficeChannel' 'Monthly Enterprise Channel'
    Select-ComboValue $window 'OfficeLanguage' 'French - fr-FR'
    Toggle-Checkbox $window 'OfficeAccessRuntime'
    Toggle-Checkbox $window 'OfficeExcludeAccess'
    Toggle-Checkbox $window 'OfficeRemoveMsi'
    Toggle-Checkbox $window 'OfficeShowUi'
    Toggle-Checkbox $window 'OfficeAcceptEula'
    Toggle-Checkbox $window 'OfficeCreateNewVersion'
    Set-Field $window 'OfficeAdditionalLanguages' 'de-DE, en-US'
    Set-Field $window 'OfficeCompany' 'Example Company'
    Set-Field $window 'OfficeItemTags' 'Office item'
    Set-Field $window 'OfficeVersionTags' 'Office version'
    Set-Field $window 'OfficeXmlPath' 'C:\Office\config.xml'
    for ($i = 0; $i -lt 100; $i++) {
        $saved = Get-SettingsText | ConvertFrom-Json
        if ($saved.office.xmlPath -eq 'C:\Office\config.xml' -and $saved.office.createNewVersion) { break }
        Start-Sleep -Milliseconds 100
    }
    if ($saved.office.name -ne 'Microsoft Office 365' -or $saved.office.xmlPath -ne 'C:\Office\config.xml' -or
        $saved.office.product -ne 'O365BusinessRetail' -or $saved.office.visio -ne 'VisioProRetail' -or
        $saved.office.project -ne 'ProjectProRetail' -or -not $saved.office.accessRuntime -or
        $saved.office.architecture -ne '32' -or $saved.office.channel -ne 'MonthlyEnterprise' -or
        $saved.office.language -ne 'fr-FR' -or $saved.office.additionalLanguages -ne 'de-DE, en-US' -or
        ($saved.office.excludedApps -join ',') -ne 'Access' -or $saved.office.company -ne 'Example Company' -or
        -not $saved.office.removeMsi -or $saved.office.showUi -or $saved.office.acceptEula -or -not $saved.office.createNewVersion -or
        $saved.office.itemTags -ne 'Office item' -or $saved.office.versionTags -ne 'Office version') {
        throw "Office selections were not saved immediately: $($saved.office | ConvertTo-Json -Compress)"
    }
    Select-Navigation $window 'Id' 'ServerStepsNav'
    Wait-Text $window 'ServerCount' '1 of 1 server item(s)'
    Set-Field $window 'ServerSearchBox' 'no matching server step'
    Wait-Text $window 'ServerCount' 'No items match your search.'
    Set-Field $window 'ServerSearchBox' ''
    Wait-Text $window 'ServerCount' '1 of 1 server item(s)'
    Select-Navigation $window 'Id' 'ServerContentNav'
    Wait-Text $window 'ServerCount' '1 of 1 server item(s)'
    $serverList = Find-Control $window 'Id' 'ServerList'
    $itemCondition = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ControlTypeProperty, [Windows.Automation.ControlType]::ListItem)
    # The step page also shows "1 of 1", so the count can match before the content list is populated.
    $serverRow = $null
    for ($i = 0; $i -lt 100 -and $null -eq $serverRow; $i++) {
        $serverRow = $serverList.FindFirst([Windows.Automation.TreeScope]::Descendants, $itemCondition)
        if ($null -eq $serverRow) { Start-Sleep -Milliseconds 100 }
    }
    if ($null -eq $serverRow) { throw 'The server content list did not show its content item.' }
    $serverRow.GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
    Wait-Text $window 'ServerDetailText' '*Content item tags: WinPE, Drivers*'
    Wait-Text $window 'ContentVersion_1' 'Active | Tags: production'
    Wait-Text $window 'ContentVersion_2' 'In_Development | Tags: None'
    Select-Navigation $window 'Id' 'ServerBootNav'
    Wait-Text $window 'ServerDetailText' '*Relative path: Content/Boot/winpe_amd64.wim*'
    if ($null -eq (Find-Control $window 'Name' 'WinPE Driver Pack  |  v1')) { throw 'Native boot reference did not show its name and assigned version.' }
    if ($null -eq (Find-Control $window 'Name' 'Not set')) { throw 'Unassigned native boot references were not displayed.' }
    if ((Find-Control $window 'Name' 'Not set').Current.IsEnabled) { throw 'An unassigned boot reference was clickable.' }
    Invoke-Control $window 'Name' 'WinPE Driver Pack  |  v1'
    Wait-Text $window 'ServerDetailText' '*Content item tags: WinPE, Drivers*'
    Wait-Text $window 'ContentVersion_1' 'Active | Tags: production'
    $contentNav = Find-Control $window 'Id' 'ServerContentNav'
    if (-not $contentNav.GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Current.IsSelected) {
        throw 'Clicking a boot reference did not navigate to content items.'
    }
    (Find-Control $window 'Id' 'ContentVersionExpander_2').GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern).Expand()
    $versionSection = Find-Control $window 'Id' 'ContentVersionExpander_2'
    Invoke-Control $versionSection 'Id' 'ActivateVersionButton'
    Invoke-DialogAction $window 'Apply content metadata changes?' 'Cancel'
    if (Test-Path (Join-Path $root 'metadata-writes.log')) { throw 'Cancelling activation wrote metadata.' }
    Invoke-Control $versionSection 'Id' 'ActivateVersionButton'
    Invoke-DialogAction $window 'Apply content metadata changes?' 'Apply changes'
    Wait-Text $window 'ContentVersion_2' 'Active | Tags: None'
    if ((Get-Content (Join-Path $root 'metadata-writes.log')) -ne 'version:2') { throw 'Activation did not update only the selected version.' }
    $fixtureVersions = @(Get-Content (Join-Path $root 'server-content-versions.json') -Raw | ConvertFrom-Json)
    ($fixtureVersions | Where-Object versionNo -eq 2).status = 'In_Development'
    ConvertTo-Json -InputObject $fixtureVersions -Depth 10 | Set-Content (Join-Path $root 'server-content-versions.json')
    Select-Navigation $window 'Id' 'ContentEditNav'
    Wait-Text $window 'ContentEditCount' '0 selected | 1 content item(s) | 2 version(s)'
    $editId = 'd819ff51-72a1-4e3c-bdf3-fcb69cf1bbab'
    Toggle-Checkbox $window "ContentEditItem_$editId"
    (Find-Control $window 'Id' "ContentEditGroup_$editId").GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern).Expand()
    Toggle-Checkbox $window "ContentEditVersion_${editId}_2"
    Wait-Text $window 'ContentEditCount' '2 selected*'
    Select-ComboValue $window 'ContentEditStatus' 'Active'
    Select-ComboValue $window 'ContentEditTagMode' 'Add tags'
    Set-Field $window 'ContentEditTags' 'bulk-tag'
    Invoke-Control $window 'Id' 'ContentEditApply'
    Invoke-DialogAction $window 'Apply content metadata changes?' 'Cancel'
    if (@(Get-Content (Join-Path $root 'metadata-writes.log')).Count -ne 1) { throw 'Cancelling bulk edit wrote metadata.' }
    Invoke-Control $window 'Id' 'ContentEditApply'
    Invoke-DialogAction $window 'Apply content metadata changes?' 'Apply changes'
    Wait-Text $window 'ActivityBox' '*Updated: 2, unchanged: 0, failed: 0.*'
    $savedContent = Get-Content (Join-Path $root 'server-content-item.json') -Raw | ConvertFrom-Json
    $savedVersions = @(Get-Content (Join-Path $root 'server-content-versions.json') -Raw | ConvertFrom-Json)
    if ('bulk-tag' -notin $savedContent.tags -or
        ($savedVersions | Where-Object versionNo -eq 2).status -ne 'Active' -or
        'bulk-tag' -notin ($savedVersions | Where-Object versionNo -eq 2).tags -or
        (($savedVersions | Where-Object versionNo -eq 1).tags -join ',') -ne 'production') {
        throw 'Bulk edits did not preserve the unselected version or apply tags/status to the selected rows.'
    }
    Select-Navigation $window 'Id' 'StepsNav'
    Invoke-Control $window 'Id' 'ConnectButton'
    Wait-Text $window 'ConnectionText' 'Connected to https://example.test:7281*'
    if (@(Get-Content (Join-Path $root 'connect.log')).Count -ne 1) { throw 'Native Connect did not reuse authentication.' }
    Set-Field $window 'SearchBox' 'WMI'
    Start-Sleep -Milliseconds 400
    $list = Find-Control $window 'Id' 'CatalogList'
    $condition = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ControlTypeProperty, [Windows.Automation.ControlType]::ListItem)
    $rows = $list.FindAll([Windows.Automation.TreeScope]::Descendants, $condition)
    if ($rows.Count -ne 1) { throw "Search did not filter the native catalog to one row: $($rows.Count)." }
    $rows[0].GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
    Start-Import $window
    Invoke-DialogAction $window 'Overwrite matching GUID?' 'Skip'
    Wait-Text $window 'ActivityBox' '*Import complete.*skipped: 1*'
    if (Test-Path (Join-Path $root 'writes.log')) { throw 'Skipping a native overwrite made a server write.' }
    Start-Import $window
    Invoke-DialogAction $window 'Overwrite matching GUID?' 'Cancel import'
    Start-Sleep -Milliseconds 400
    if (Test-Path (Join-Path $root 'writes.log')) { throw 'Cancelling a native overwrite made a server write.' }
    Start-Import $window
    Invoke-DialogAction $window 'Overwrite matching GUID?' 'Overwrite'
    Wait-Text $window 'ActivityBox' '*Import complete.*updated: 1*'
    if ((Get-Content (Join-Path $root 'writes.log') | Select-Object -Last 1) -ne "update:$definitionId") { throw 'Native overwrite did not update directly.' }

    Select-Navigation $window 'Name' 'Settings'
    Set-Field $window 'SourceRepoBox' (Join-Path $root 'server-source-repo')
    Toggle-Checkbox $window 'OverwriteBox'
    Toggle-Checkbox $window 'SavePasscodeBox'
    $theme = Find-Control $window 'Id' 'ThemeBox'
    $theme.GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern).Expand()
    Start-Sleep -Milliseconds 200
    (Find-Control $window 'Name' 'Light').GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
    $theme.GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern).Collapse()
    $scrollParent = [Windows.Automation.TreeWalker]::RawViewWalker.GetParent($theme)
    $scrolled = $false
    while ($null -ne $scrollParent) {
        $scroll = $null
        if ($scrollParent.TryGetCurrentPattern([Windows.Automation.ScrollPattern]::Pattern, [ref]$scroll) -and $scroll.Current.VerticallyScrollable) {
            $scroll.SetScrollPercent(-1, 100)
            $scrolled = $true
            break
        }
        $scrollParent = [Windows.Automation.TreeWalker]::RawViewWalker.GetParent($scrollParent)
    }
    if (-not $scrolled) { throw 'The settings scroll container was not accessible.' }
    Start-Sleep -Milliseconds 200
    Invoke-Control $window 'Id' 'SaveButton'
    for ($i = 0; $i -lt 40; $i++) {
        Start-Sleep -Milliseconds 100
        $saved = Get-SettingsText | ConvertFrom-Json
        if ($saved.theme -eq 'Light' -and $saved.alwaysOverwrite -eq $true -and $saved.savePasscode -eq $false) { break }
    }
    if ($saved.protectedPasscode -or $saved.theme -ne 'Light' -or $saved.alwaysOverwrite -ne $true -or
        $saved.serverProfiles[0].sourceRepo -ne (Join-Path $root 'server-source-repo')) { throw 'Native settings changes were not persisted.' }
    Select-Navigation $window 'Id' 'StepsNav'
    @{ id = 'c0bfca9c-b7ca-440e-ad83-c9959455d94a'; name = $step.name } | ConvertTo-Json | Set-Content (Join-Path $root 'server-steps.json')
    Start-Import $window
    Invoke-DialogAction $window 'Same name, different GUID' 'Skip'
    Wait-Text $window 'ActivityBox' '*Import complete.*skipped: 1*'
    if (@(Get-Content (Join-Path $root 'writes.log')).Count -ne 1) { throw 'Always-overwrite bypassed name-only confirmation.' }
    Start-Import $window
    Invoke-DialogAction $window 'Same name, different GUID' 'Continue'
    Wait-Text $window 'ActivityBox' '*Import complete.*Created: 1*'
    if ((Get-Content (Join-Path $root 'writes.log') | Select-Object -Last 1) -ne "create:$definitionId") { throw 'Native name-only approval remapped the GUID.' }
    $step | ConvertTo-Json | Set-Content (Join-Path $root 'server-steps.json')
    'forbidden' | Set-Content (Join-Path $root 'forbidden')
    Start-Import $window
    Wait-Text $window 'ConnectionText' 'Connected to * | Import forbidden (403)'
    if (@(Get-Content (Join-Path $root 'connect.log')).Count -ne 1) { throw 'A forbidden native import triggered sign-in.' }
    Select-Navigation $window 'Id' 'ServerBootNav'
    Wait-Text $window 'ServerDetailText' '*Relative path: Content/Boot/winpe_amd64.wim*'
    Invoke-Control $window 'Name' 'Disconnect'
    Wait-Text $window 'ConnectionText' 'Disconnected*'
    foreach ($id in @('ServerStepsNav', 'ServerContentNav', 'ServerBootNav', 'ContentEditNav')) {
        if ((Find-Control $window 'Id' $id).Current.IsEnabled) { throw 'Server navigation remained enabled after disconnecting.' }
    }
    if ($null -ne (Find-Control $window 'Name' 'WinPE Driver Pack  |  v1')) { throw 'Server references remained visible after disconnecting.' }
    Select-Navigation $window 'Id' 'OfficeNav'
    Wait-Text $window 'OfficeServerStatus' 'Connect to DeployR*'
    Select-ComboValue $window 'OfficeProfile' 'Variant 1'
    Wait-Text $window 'OfficeName' 'Microsoft Office 365 variant 1'
    Wait-Text $window 'OfficeXmlPath' ''
    Set-Field $window 'OfficeNameSuffix' 'Finance'
    Wait-Text $window 'OfficeName' 'Microsoft Office 365 Finance'
    Select-ComboValue $window 'OfficeArchitecture' '32-bit'
    Select-ComboValue $window 'OfficeLanguage' 'French - fr-FR'
    Select-ComboValue $window 'OfficeProfile' 'Variant 2'
    Wait-Text $window 'OfficeName' 'Microsoft Office 365 variant 2'
    Set-Field $window 'OfficeNameSuffix' 'Finance'
    Invoke-Control $window 'Id' 'OfficeBuildButton'
    Wait-Text $window 'ActivityBox' '*Choose different name suffixes so all four Office applications have unique names.*'
    Set-Field $window 'OfficeNameSuffix' ''
    Wait-Text $window 'OfficeName' 'Microsoft Office 365 variant 2'
    Set-Field $window 'OfficeXmlPath' 'C:\Office\variant2.xml'
    Toggle-Checkbox $window 'OfficeCreateNewVersion'
    Select-ComboValue $window 'OfficeProfile' 'Variant 3'
    Wait-Text $window 'OfficeName' 'Microsoft Office 365 variant 3'
    Wait-Text $window 'OfficeXmlPath' ''
    Set-Field $window 'OfficeCompany' 'Variant Three'
    Select-ComboValue $window 'OfficeProfile' 'Variant 1'
    Wait-Text $window 'OfficeName' 'Microsoft Office 365 Finance'
    $languageControl = Find-Control $window 'Id' 'OfficeLanguage'
    $scroll = $null
    # The profile selector can be briefly unavailable while its dropdown closes.
    $profileControl = $null
    for ($i = 0; $i -lt 50 -and $null -eq $profileControl; $i++) {
        $profileControl = Find-Control $window 'Id' 'OfficeProfile'
        if ($null -eq $profileControl) { Start-Sleep -Milliseconds 100 }
    }
    if ($null -eq $profileControl) { throw 'The Office profile selector was not accessible.' }
    $parent = [Windows.Automation.TreeWalker]::RawViewWalker.GetParent($profileControl)
    while ($null -eq $languageControl -and $null -ne $parent) {
        $scroll = $null
        if ($parent.TryGetCurrentPattern([Windows.Automation.ScrollPattern]::Pattern, [ref]$scroll) -and $scroll.Current.VerticallyScrollable) {
            foreach ($percent in @(25, 50, 75, 100)) {
                $scroll.SetScrollPercent(-1, $percent)
                Start-Sleep -Milliseconds 100
                $languageControl = Find-Control $window 'Id' 'OfficeLanguage'
                if ($null -ne $languageControl) { break }
            }
            break
        }
        $parent = [Windows.Automation.TreeWalker]::RawViewWalker.GetParent($parent)
    }
    if ($null -eq $languageControl) { throw 'Variant 1 language control was not accessible.' }
    $selectedLanguage = $languageControl.GetCurrentPattern([Windows.Automation.SelectionPattern]::Pattern).Current.GetSelection()
    if ($selectedLanguage[0].Current.Name -ne 'French - fr-FR') { throw 'Variant 1 did not keep its own language.' }
    if ($null -ne $scroll) { $scroll.SetScrollPercent(-1, 0) }
    Select-ComboValue $window 'OfficeProfile' 'Variant 2'
    Wait-Text $window 'OfficeXmlPath' 'C:\Office\variant2.xml'
    Select-ComboValue $window 'OfficeProfile' 'Default'
    Wait-Text $window 'OfficeXmlPath' 'C:\Office\config.xml'
    Wait-Text $window 'OfficeCompany' 'Example Company'
    Wait-Text $window 'OfficeItemTags' 'Office item'
    Wait-Text $window 'OfficeVersionTags' 'Office version'
    Select-ComboValue $window 'OfficeProfile' 'Variant 3'
    Wait-Text $window 'OfficeCompany' 'Variant Three'
    Close-Window $window

    $window = Start-Window
    Wait-Text $window 'VersionText' '*Module: 9.8.7*'
    Select-Navigation $window 'Id' 'OfficeNav'
    Wait-Text $window 'OfficeName' 'Microsoft Office 365 variant 3'
    Wait-Text $window 'OfficeCompany' 'Variant Three'
    Select-ComboValue $window 'OfficeProfile' 'Variant 1'
    Wait-Text $window 'OfficeName' 'Microsoft Office 365 Finance'
    Select-ComboValue $window 'OfficeProfile' 'Variant 2'
    Wait-Text $window 'OfficeXmlPath' 'C:\Office\variant2.xml'
    Select-ComboValue $window 'OfficeProfile' 'Default'
    Wait-Text $window 'OfficeName' 'Microsoft Office 365'
    Wait-Text $window 'OfficeXmlPath' 'C:\Office\config.xml'
    Wait-Text $window 'OfficeAdditionalLanguages' 'de-DE, en-US'
    Wait-Text $window 'OfficeCompany' 'Example Company'
    foreach ($pair in @(
        @('OfficeProduct', 'Microsoft 365 Apps for business'), @('OfficeVisio', 'Visio Plan 2'),
        @('OfficeProject', 'Project Online Desktop Client'), @('OfficeArchitecture', '32-bit'),
        @('OfficeChannel', 'Monthly Enterprise Channel'), @('OfficeLanguage', 'French - fr-FR')
    )) {
        $selection = (Find-Control $window 'Id' $pair[0]).GetCurrentPattern([Windows.Automation.SelectionPattern]::Pattern).Current.GetSelection()
        if ($selection.Count -ne 1 -or $selection[0].Current.Name -ne $pair[1]) { throw "Office selection $($pair[0]) was not restored." }
    }
    foreach ($pair in @(
        @('OfficeAccessRuntime', 'On'), @('OfficeExcludeAccess', 'On'), @('OfficeRemoveMsi', 'On'),
        @('OfficeShowUi', 'Off'), @('OfficeAcceptEula', 'Off'), @('OfficeCreateNewVersion', 'On')
    )) {
        $state = (Find-Control $window 'Id' $pair[0]).GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern).Current.ToggleState
        if ($state.ToString() -ne $pair[1]) { throw "Office checkbox $($pair[0]) was not restored." }
    }
    Select-Navigation $window 'Name' 'Settings'
    Wait-Text $window 'SourceRepoBox' (Join-Path $root 'server-source-repo')
    $theme = Find-Control $window 'Id' 'ThemeBox'
    $selected = $theme.GetCurrentPattern([Windows.Automation.SelectionPattern]::Pattern).Current.GetSelection()
    if ($selected.Count -ne 1 -or $selected[0].Current.Name -ne 'Light') { throw 'The native theme did not survive a new process.' }
    $overwrite = (Find-Control $window 'Id' 'OverwriteBox').GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern)
    if ($overwrite.Current.ToggleState -ne [Windows.Automation.ToggleState]::On) { throw 'The native overwrite preference was not restored.' }
    Set-Field $window 'ServerBox' 'https://waiting.test:7281'
    Invoke-Control $window 'Id' 'SaveButton'
    Invoke-Control $window 'Id' 'ConnectButton'
    for ($i = 0; $i -lt 100 -and -not (Test-Path (Join-Path $root 'waiting')); $i++) { Start-Sleep -Milliseconds 100 }
    if (-not (Test-Path (Join-Path $root 'waiting'))) { throw 'The native sign-in wait did not start.' }
    Invoke-Control $window 'Name' 'Cancel operation'
    Invoke-DialogAction $window 'Cancel this operation?' 'Cancel operation'
    Wait-Text $window 'ConnectionText' 'Not connected - operation cancelled'
    Close-Window $window
    Remove-Item -LiteralPath (Join-Path $root 'waiting')
    $window = Start-Window
    Wait-Text $window 'VersionText' '*Module: 9.8.7*'
    Invoke-Control $window 'Id' 'ConnectButton'
    for ($i = 0; $i -lt 100 -and -not (Test-Path (Join-Path $root 'waiting')); $i++) { Start-Sleep -Milliseconds 100 }
    if (-not (Test-Path (Join-Path $root 'waiting'))) { throw 'The second native sign-in wait did not start.' }
    $window.GetCurrentPattern([Windows.Automation.WindowPattern]::Pattern).Close()
    Invoke-DialogAction $window 'Close DeployR Companion?' 'Cancel operation & close'
    if (-not $process.WaitForExit(10000) -or $process.ExitCode -ne 0) { throw 'The native app could not close during sign-in.' }
    $process.Dispose()
    $process = $null
    $savedSettings = Get-SettingsText | ConvertFrom-Json
    $savedSettings.server = 'https://example.test:7281'
    $savedSettings.modulePath = $module
    $savedSettings.savePasscode = $true
    $savedSettings.protectedPasscode = 'fixture-ui-passcode' | ConvertTo-SecureString -AsPlainText -Force | ConvertFrom-SecureString
    $savedSettings.autoConnect = $true
    $startupProfile = $savedSettings.serverProfiles | Where-Object id -eq $savedSettings.defaultServerProfileId
    $startupProfile.server = $savedSettings.server
    $startupProfile.savePasscode = $true
    $startupProfile.protectedPasscode = $savedSettings.protectedPasscode
    $startupProfile.autoConnect = $true
    Set-SettingsText ($savedSettings | ConvertTo-Json -Depth 20)
    $window = Start-Window
    Wait-Text $window 'ConnectionText' 'Connected to https://example.test:7281*'
    Test-ConnectionUrlCopy $window
    Test-ServerProfiles $window
    Write-Host 'PASS: published WinUI app launches with isolated registry settings, encrypted passcodes, client versions, and cached catalogs'
    Write-Host 'PASS: native search/selection, GUID skip/cancel/overwrite, name-only confirmations, and forbidden-write connection status'
    Write-Host 'PASS: native theme and overwrite persistence, saved-passcode opt-out, cancellation and closing during sign-in'
    Write-Host 'PASS: connection-gated server navigation, server search, boot references, and clearing server views on disconnect'
    Write-Host 'PASS: item/version tags, disabled unassigned references, and boot-reference navigation to selected content'
    Write-Host 'PASS: cancelled/confirmed version activation and bulk item/version tag/status edits preserve unselected versions'
    Write-Host 'PASS: Office selections save immediately and restore across app launches'
    Write-Host 'PASS: application cards, passcode-authenticated preflight, multi-selection, scoped tags, and cancellation before uploads'
    Write-Host 'PASS: support page lists network endpoints, GitHub links, and community support channels'
    Write-Host 'PASS: startup auto-connect remains off by default and connects only with the saved passcode opt-in'
}
catch {
    Write-Host "FAIL: $($_.Exception.Message)"
    Write-Host $_.ScriptStackTrace
    if ($BackupOnly -and $null -ne $window) {
        foreach ($id in @('ConnectionText', 'FullBackupAvailability', 'FullBackupDatabase', 'ActivityBox')) {
            $control = Find-Control $window 'Id' $id
            if ($null -ne $control) {
                $pattern = $null
                $text = if ($control.TryGetCurrentPattern([Windows.Automation.ValuePattern]::Pattern, [ref]$pattern)) { $pattern.Current.Value } else { $control.Current.Name }
                Write-Host "${id}: $text"
            }
        }
    }
    if ($null -ne $process -and $process.HasExited) { Write-Host "Native app exit code: $($process.ExitCode)" }
    if ($null -ne $window -and $null -ne $process -and -not $process.HasExited) {
        Write-Host 'Visible application automation controls:'
        $window.FindAll([Windows.Automation.TreeScope]::Descendants, [Windows.Automation.Condition]::TrueCondition) |
            Where-Object { $_.Current.AutomationId -like 'Application*' -or $_.Current.AutomationId -like 'Automation*' -or $_.Current.Name -like '*Firefox*' } |
            ForEach-Object { Write-Host "$($_.Current.AutomationId): $($_.Current.Name) [$($_.Current.ControlType.ProgrammaticName)]" }
    }
    throw
}
finally {
    if ($null -ne $process) {
        if (-not $process.HasExited) {
            $workers = Get-CimInstance Win32_Process -Filter "Name = 'pwsh.exe' AND ParentProcessId = $($process.Id)"
            foreach ($child in $workers) { Stop-Process -Id $child.ProcessId -Force -ErrorAction Continue }
            Stop-Process -Id $process.Id -Force
            $null = $process.WaitForExit(10000)
        }
        $process.Dispose()
    }
    $env:ProgramData = $originalProgramData
    $env:COMPANION_NATIVE_UI_ROOT = $originalFixture
    $env:DEPLOYRCOMPANION_TEST_SETTINGS_KEY = $originalSettingsKey
    $env:DEPLOYRCOMPANION_TEST_DEPLOYMENT_LOGS = $originalDeploymentLogs
    $env:HTTPS_PROXY = $originalHttpsProxy
    $env:NO_PROXY = $originalNoProxy
    if ($proxyGuard) { $proxyGuard.Dispose() }
    [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($settingsKey, $false)
    Remove-EmptySettingsKey 'Software\2Pint Community\DeployRCompanionTests'
    Remove-EmptySettingsKey 'Software\2Pint Community'
    Remove-Item -LiteralPath $root -Recurse -Force
}
