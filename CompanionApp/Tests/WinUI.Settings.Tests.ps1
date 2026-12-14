#Requires -Version 7.0

<#
.SYNOPSIS
    Exercises the published WinUI app with an isolated data folder and mock server.
.DESCRIPTION
    Requires an interactive Windows desktop, PowerShell 7 in STA mode, and a published x64
    WinUI app. Tests actual native controls, conflict dialogs, theme persistence,
    saved-passcode compatibility, cancellation, and connection status. No real
    DeployR server is contacted. Office and application status checks require internet
    access to public release metadata; no Office payload or installer is downloaded.
    Temporary settings and mock server data are removed.
.PARAMETER ExePath
    Path to the published DeployRCompanion.exe.
.PARAMETER ServerProfilesOnly
    Run only the focused server-profile UI checks against isolated mock settings.
.PARAMETER PersistenceOnly
    Verify explicit Settings saves, server profiles, persistent Office profiles, and session-only app/step selections.
.PARAMETER ScheduledTasksOnly
    Verify Scheduled Tasks navigation and its server/elevation gate without creating or changing tasks.
.EXAMPLE
    pwsh -STA -NoProfile -File .\Tests\WinUI.Settings.Tests.ps1
.NOTES
    Author: Copilot
    Created: 2026-12-11
    Change History:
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
#>

[CmdletBinding()]
param(
    [string]$ExePath = (Join-Path (Split-Path $PSScriptRoot) 'WinUI\artifacts\win-x64\DeployRCompanion.exe'),
    [switch]$ServerProfilesOnly,
    [switch]$PersistenceOnly,
    [switch]$ScheduledTasksOnly
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient
if (-not (Test-Path -LiteralPath $ExePath -PathType Leaf)) { throw 'Publish the WinUI app before running its UI tests.' }
$root = Join-Path ([IO.Path]::GetTempPath()) "DeployRCompanionWinUITests-$([guid]::NewGuid().ToString('N'))"
$data = Join-Path $root 'DeployRCompanion'
$originalProgramData = $env:ProgramData
$originalFixture = $env:COMPANION_NATIVE_UI_ROOT
$process = $null
$env:ProgramData = $root
$env:COMPANION_NATIVE_UI_ROOT = $root
$definitionId = 'f773b057-22c4-4a8e-bbcc-a98919189b9e'

function Find-Control {
    param($Parent, [string]$Property, [string]$Value)
    if ($null -eq $Parent) { return $null }
    $propertyId = if ($Property -eq 'Id') { [Windows.Automation.AutomationElement]::AutomationIdProperty } else { [Windows.Automation.AutomationElement]::NameProperty }
    $condition = [Windows.Automation.PropertyCondition]::new($propertyId, $Value)
    return $Parent.FindFirst([Windows.Automation.TreeScope]::Descendants, $condition)
}

function Invoke-Control {
    param($Window, [string]$Property, [string]$Value)
    $control = $null
    for ($i = 0; $i -lt 100; $i++) {
        $control = Find-Control $Window $Property $Value
        if ($null -ne $control -and $control.Current.IsEnabled) { break }
        Start-Sleep -Milliseconds 100
    }
    if ($null -eq $control -or -not $control.Current.IsEnabled) { throw "Control '$Value' did not become available." }
    $control.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
}

function Wait-Text {
    param($Window, [string]$Id, [string]$Pattern)
    for ($i = 0; $i -lt 100; $i++) {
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
    Wait-Text $Window $Id '*'
    $control = Find-Control $Window 'Id' $Id
    for ($i = 0; $i -lt 100 -and -not $control.Current.IsEnabled; $i++) { Start-Sleep -Milliseconds 100 }
    if (-not $control.Current.IsEnabled) { throw "Field '$Id' did not become available." }
    $scrollItem = $null
    if ($control.TryGetCurrentPattern([Windows.Automation.ScrollItemPattern]::Pattern, [ref]$scrollItem)) { $scrollItem.ScrollIntoView() }
    $control.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).SetValue($Value)
    Wait-Text $Window $Id $Value
}

function Select-Navigation {
    param($Window, [string]$Property, [string]$Value)
    $control = $null
    for ($i = 0; $i -lt 100; $i++) {
        $control = Find-Control $Window $Property $Value
        if ($null -ne $control -and $control.Current.IsEnabled) { break }
        Start-Sleep -Milliseconds 100
    }
    if ($null -eq $control -or -not $control.Current.IsEnabled) { throw "Navigation '$Value' did not become available." }
    $control.GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
    if ($Property -eq 'Name' -and $Value -eq 'Settings') { Wait-Text $Window 'ServerBox' '*' }
}

function Toggle-Checkbox {
    param($Window, [string]$Id)
    $control = Find-Control $Window 'Id' $Id
    for ($i = 0; $i -lt 100 -and $null -eq $control; $i++) {
        Start-Sleep -Milliseconds 100
        $control = Find-Control $Window 'Id' $Id
    }
    if ($null -eq $control -and $Id -like 'Office*') {
        $parent = [Windows.Automation.TreeWalker]::RawViewWalker.GetParent((Find-Control $Window 'Id' 'OfficeLanguage'))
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
    Select-Navigation $Window 'Id' 'ApplicationsNav'
    Wait-Text $Window 'ApplicationSelect_firefox' '*'
    $refresh = Find-Control $Window 'Id' 'ApplicationsRefresh'
    for ($i = 0; $i -lt 300 -and -not $refresh.Current.IsEnabled; $i++) {
        Start-Sleep -Milliseconds 100
    }
    if (-not $refresh.Current.IsEnabled) { throw 'Application version refresh did not finish.' }
}

function Select-ComboValue {
    param($Window, [string]$Id, [string]$Value)
    Wait-Text $Window $Id '*'
    $combo = Find-Control $Window 'Id' $Id
    for ($i = 0; $i -lt 100 -and -not $combo.Current.IsEnabled; $i++) { Start-Sleep -Milliseconds 100 }
    if (-not $combo.Current.IsEnabled) { throw "Combo '$Id' did not become available." }
    $scrollItem = $null
    if ($combo.TryGetCurrentPattern([Windows.Automation.ScrollItemPattern]::Pattern, [ref]$scrollItem)) { $scrollItem.ScrollIntoView() }
    try { $combo.GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern).Expand() }
    catch { throw "Could not expand '$Id': $($_.Exception.Message)" }
    try { (Find-Control $Window 'Name' $Value).GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select() }
    catch { throw "Could not select '$Value' in '$Id': $($_.Exception.Message)" }
    if ($combo.Current.IsEnabled) { $combo.GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern).Collapse() }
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
            if ($null -ne (Find-Control $candidate 'Id' 'ConnectButton')) { return $candidate }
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
    Invoke-Control $Window 'Id' 'SaveButton'
    $savedBeforeAdd = Get-Content -LiteralPath $settingsFile -Raw
    Invoke-Control $Window 'Id' 'AddServerButton'
    Wait-Text $Window 'ServerBox' 'https://'
    Wait-Text $Window 'DashboardBox' 'https://'
    Wait-Text $Window 'ConnectionText' 'Not connected*'
    if ((Get-Content -LiteralPath $settingsFile -Raw) -ne $savedBeforeAdd) {
        throw 'Adding a server profile implicitly saved settings.'
    }
    Set-Field $Window 'ServerProfileNameBox' 'Second server'
    Set-Field $Window 'ServerBox' 'https://second.example.test:7281'
    Wait-Text $Window 'DashboardBox' 'https://second.example.test:9000/Dashboard'
    Set-Field $Window 'ServerBox' 'https://renamed.example.test:7443'
    Wait-Text $Window 'DashboardBox' 'https://renamed.example.test:9000/Dashboard'
    Set-Field $Window 'DashboardBox' 'https://second.example.test:9000'
    Set-Field $Window 'ServerBox' 'https://second.example.test:7281'
    Wait-Text $Window 'DashboardBox' 'https://second.example.test:9000'
    Invoke-Control $Window 'Id' 'DefaultServerButton'
    Wait-Text $Window 'DefaultServerText' 'Startup default: Second server'
    if ((Get-Content -LiteralPath $settingsFile -Raw) -ne $savedBeforeAdd) {
        throw 'Making a server the default implicitly saved settings.'
    }
    Invoke-Control $Window 'Id' 'SaveButton'
    Select-ComboValue $Window 'ServerProfilePicker' 'Original server'
    Wait-Text $Window 'ServerBox' 'https://example.test:7281'
    Wait-Text $Window 'ConnectionText' 'Not connected*'
    Close-Window $Window
    $Window = Start-Window
    Wait-Text $Window 'VersionText' '*Module: 9.8.7*'
    Select-Navigation $Window 'Name' 'Settings'
    Wait-Text $Window 'ServerProfileNameBox' 'Second server'
    Wait-Text $Window 'ServerBox' 'https://second.example.test:7281'
    Wait-Text $Window 'DashboardBox' 'https://second.example.test:9000'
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
    $savedBeforeConnect = Get-Content -LiteralPath $settingsFile -Raw
    Select-Navigation $Window 'Name' 'Settings'
    Set-Field $Window 'ServerProfileNameBox' 'Unsaved name'
    Set-Field $Window 'DownloadBox' (Join-Path $root 'unsaved-downloads')
    Select-ComboValue $Window 'ThemeBox' 'Light'
    Toggle-Checkbox $Window 'SavePasscodeBox'
    Invoke-Control $Window 'Id' 'ConnectButton'
    Wait-Text $Window 'ConnectionText' 'Connected to https://example.test:7281*'
    if ((Get-Content -LiteralPath $settingsFile -Raw) -ne $savedBeforeConnect) {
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
    $savedAfterOffice = Get-Content -LiteralPath $settingsFile -Raw
    $officeSettings = $savedAfterOffice | ConvertFrom-Json
    if ($officeSettings.theme -ne 'Dark' -or -not $officeSettings.savePasscode -or
        $officeSettings.downloadPath -ne (Join-Path $root 'downloads')) {
        throw 'Office auto-save persisted unsaved Settings edits.'
    }
    Open-Applications $Window
    Toggle-Checkbox $Window 'ApplicationSelect_firefox'
    Toggle-Checkbox $Window 'ApplicationSelect_thunderbird'
    (Find-Control $Window 'Id' 'Application_firefox').GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern).Expand()
    Select-ComboValue $Window 'ApplicationArchitecture_firefox' 'x86'
    Set-Field $Window 'ApplicationItemTags_firefox' 'Session-only tags'
    Toggle-Checkbox $Window 'ApplicationNewVersion_firefox'
    Select-Navigation $Window 'Id' 'StepsNav'
    Set-Field $Window 'SearchBox' 'WMI'
    $list = Find-Control $Window 'Id' 'CatalogList'
    $itemCondition = [Windows.Automation.PropertyCondition]::new(
        [Windows.Automation.AutomationElement]::ControlTypeProperty, [Windows.Automation.ControlType]::ListItem)
    $row = $list.FindFirst([Windows.Automation.TreeScope]::Descendants, $itemCondition)
    $row.GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
    Wait-Text $Window 'SelectionText' '1 step(s) selected'
    Close-Window $Window
    if ((Get-Content -LiteralPath $settingsFile -Raw) -ne $savedAfterOffice) {
        throw 'Application/step selection or closing the app saved settings.'
    }

    $Window = Start-Window
    Wait-Text $Window 'VersionText' '*Module: 9.8.7*'
    Wait-Text $Window 'SearchBox' ''
    Wait-Text $Window 'SelectionText' 'No steps selected'
    Select-Navigation $Window 'Name' 'Settings'
    Wait-Text $Window 'ServerProfileNameBox' 'https://example.test:7281'
    Wait-Text $Window 'DownloadBox' (Join-Path $root 'downloads')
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
    Set-Field $Window 'DownloadBox' (Join-Path $root 'saved-downloads')
    Invoke-Control $Window 'Id' 'SaveButton'
    Set-Field $Window 'DownloadBox' 'invalid-unsaved-path'
    Close-Window $Window
    $Window = Start-Window
    Wait-Text $Window 'VersionText' '*Module: 9.8.7*'
    Select-Navigation $Window 'Name' 'Settings'
    Wait-Text $Window 'ServerProfileNameBox' 'Explicitly saved'
    Wait-Text $Window 'DownloadBox' (Join-Path $root 'saved-downloads')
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
    if ($Url -eq 'https://waiting.test:7281') {
        'waiting' | Set-Content (Join-Path $env:COMPANION_NATIVE_UI_ROOT 'waiting')
        Start-Sleep -Seconds 120
    }
    if ($Url -ne 'https://example.test:7281' -or $Passcode -ne 'fixture-ui-passcode') { throw 'Fixture authentication rejected.' }
    Add-Content (Join-Path $env:COMPANION_NATIVE_UI_ROOT 'connect.log') 'connect'
    $script:authenticated = $true
}
function Get-DeployRMetadata {
    [CmdletBinding()] param($Type, $Id, $Version)
    if (-not $script:authenticated) { throw 'Fixture authentication was lost.' }
    if ($Type -eq 'StepDefinition') {
        Get-Content (Join-Path $env:COMPANION_NATIVE_UI_ROOT 'server-steps.json') -Raw | ConvertFrom-Json
    }
    elseif ($Type -eq 'ContentItem') {
        $item = Get-Content (Join-Path $env:COMPANION_NATIVE_UI_ROOT 'server-content-item.json') -Raw | ConvertFrom-Json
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
            architecture = 'x64'; platform = 'Windows'; status = 'Generated'
            relativePath = 'Content/Boot/winpe_amd64.wim'; lastGenerationStatus = 'Generated'
            driversContentItem = 'd819ff51-72a1-4e3c-bdf3-fcb69cf1bbab:1'
        }
    }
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
    @{ stepDefinitions = @(
        @{ id = $definitionId; name = $step.name; jsonFile = 'StepDefJSONs/first.json'; referencedContentItems = @() },
        @{ id = '753771ea-0a3b-4e34-9931-301e0971c3c3'; name = 'Other fixture'; jsonFile = 'StepDefJSONs/second.json'; referencedContentItems = @() }
    ) } | ConvertTo-Json -Depth 10 | Set-Content (Join-Path $data 'StepDefinitions.json')
    $settingsFile = Join-Path $data 'settings.json'
    @{
        server = 'https://example.test:7281'; dashboardUrl = 'https://example.test/Dashboard'; downloadPath = (Join-Path $root 'downloads')
        modulePath = $module; theme = 'Dark'; alwaysOverwrite = $false; savePasscode = $true
        protectedPasscode = ('fixture-ui-passcode' | ConvertTo-SecureString -AsPlainText -Force | ConvertFrom-SecureString)
    } | ConvertTo-Json | Set-Content $settingsFile

    $window = Start-Window
    Wait-Text $window 'VersionText' '*Client:*Module: 9.8.7*'
    if ($ScheduledTasksOnly) {
        Select-Navigation $window 'Id' 'ScheduledTasksNav'
        Wait-Text $window 'AutomationAvailability' '*'
        $availability = Find-Control $window 'Id' 'AutomationAvailability'
        for ($i = 0; $i -lt 100 -and $availability.Current.Name.Length -eq 0; $i++) { Start-Sleep -Milliseconds 100 }
        if ($availability.Current.Name -notlike '*server*' -and $availability.Current.Name -notlike '*administrator*') {
            throw "Scheduled Tasks did not explain its local server/elevation requirements. Last text: '$($availability.Current.Name)'."
        }
        foreach ($id in @('AutomationName', 'AutomationSelect_jiffshot', 'AutomationSave', 'AutomationVerify',
                'AutomationRun', 'AutomationRecent', 'AutomationReport')) {
            Wait-Text $window $id '*'
        }
        Close-Window $window
        Write-Host 'PASS: Scheduled Tasks page exposes job creation, SYSTEM verification, reporting, and server-local management requirements'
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
    Wait-Text $window 'ApplicationUploadAuthText' '*Bypass local authentication applies to requests on the DeployR server*'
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
    Invoke-DialogAction $window 'StifleR Dashboard sign-in' 'Cancel'
    if (Test-Path (Join-Path $root 'writes.log')) { throw 'Cancelling Office sign-in made a server write.' }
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
    Wait-Text $window 'ApplicationVersionTags_firefox' 'Existing version, stable'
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
    Wait-Text $window 'ApplicationVersionTags_firefox' ''
    Set-Field $window 'ApplicationItemTags_firefox' 'Application item'
    Set-Field $window 'ApplicationVersionTags_firefox' 'Application version'
    Toggle-Checkbox $window 'ApplicationNewVersion_firefox'
    Invoke-Control $window 'Id' 'ApplicationBuild_firefox'
    Invoke-DialogAction $window 'Create/update applications?' 'Cancel'
    Invoke-Control $window 'Id' 'ApplicationsBuild'
    Invoke-DialogAction $window 'Create/update applications?' 'Cancel'
    Invoke-Control $window 'Id' 'ApplicationBuild_firefox'
    Invoke-DialogAction $window 'Create/update applications?' 'Download and upload'
    Invoke-DialogAction $window 'StifleR Dashboard sign-in' 'Cancel'
    if ((Get-Content $settingsFile -Raw | ConvertFrom-Json).applications) {
        throw 'Application selections or options were persisted.'
    }
    if (Test-Path (Join-Path $root 'writes.log')) { throw 'Cancelled application sign-in wrote to the server.' }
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
        $saved = Get-Content -LiteralPath $settingsFile -Raw | ConvertFrom-Json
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
    $serverRow = $serverList.FindFirst([Windows.Automation.TreeScope]::Descendants, $itemCondition)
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
    Invoke-Control $window 'Id' 'ActivateVersionButton'
    Invoke-DialogAction $window 'Apply content metadata changes?' 'Cancel'
    if (Test-Path (Join-Path $root 'metadata-writes.log')) { throw 'Cancelling activation wrote metadata.' }
    Invoke-Control $window 'Id' 'ActivateVersionButton'
    Invoke-DialogAction $window 'Apply content metadata changes?' 'Apply changes'
    Wait-Text $window 'ContentVersion_2' 'Active | Tags: None'
    if ((Get-Content (Join-Path $root 'metadata-writes.log')) -ne 'version:2') { throw 'Activation did not update only the selected version.' }
    $fixtureVersions = @(Get-Content (Join-Path $root 'server-content-versions.json') -Raw | ConvertFrom-Json)
    ($fixtureVersions | Where-Object versionNo -eq 2).status = 'In_Development'
    ConvertTo-Json -InputObject $fixtureVersions -Depth 10 | Set-Content (Join-Path $root 'server-content-versions.json')
    Select-Navigation $window 'Id' 'ContentEditNav'
    Wait-Text $window 'ContentEditCount' '0 selected | 3 visible item/version row(s)'
    $editList = Find-Control $window 'Id' 'ContentEditList'
    $editRows = $editList.FindAll([Windows.Automation.TreeScope]::Descendants, $itemCondition)
    foreach ($row in $editRows) {
        if ($null -ne (Find-Control $row 'Name' 'WinPE Driver Pack - item tags') -or
            $null -ne (Find-Control $row 'Name' 'WinPE Driver Pack - v2')) {
            $row.GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).AddToSelection()
        }
    }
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
    Set-Field $window 'OfficePathBox' (Join-Path $root 'office-work')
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
        $saved = Get-Content $settingsFile -Raw | ConvertFrom-Json
        if ($saved.theme -eq 'Light' -and $saved.alwaysOverwrite -eq $true -and $saved.savePasscode -eq $false) { break }
    }
    if ($saved.protectedPasscode -or $saved.theme -ne 'Light' -or $saved.alwaysOverwrite -ne $true -or
        $saved.officePath -ne (Join-Path $root 'office-work')) { throw 'Native settings changes were not persisted.' }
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
    $parent = [Windows.Automation.TreeWalker]::RawViewWalker.GetParent((Find-Control $window 'Id' 'OfficeProfile'))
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
    Wait-Text $window 'OfficePathBox' (Join-Path $root 'office-work')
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
    $savedSettings = Get-Content -LiteralPath $settingsFile -Raw | ConvertFrom-Json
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
    $savedSettings | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $settingsFile
    $window = Start-Window
    Wait-Text $window 'ConnectionText' 'Connected to https://example.test:7281*'
    Test-ConnectionUrlCopy $window
    Test-ServerProfiles $window
    Write-Host 'PASS: published WinUI app launches and reads legacy settings, encrypted passcodes, client versions, and cached catalogs'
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
    Remove-Item -LiteralPath $root -Recurse -Force
}
