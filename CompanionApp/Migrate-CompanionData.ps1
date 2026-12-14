#Requires -Version 7.0

<#
.SYNOPSIS
    Moves existing application data into the DeployR Companion data folder.
.DESCRIPTION
    Requires both app editions to be closed and write access to the source and
    destination parent. Moves the data directory without copying large downloads.
    Updates saved download, Office, XML, and client paths under the old root while
    preserving custom paths, encrypted passcodes, profiles, tags, and other settings.
    Refuses to merge with an existing destination. If moving or saving fails, the
    directory move is rolled back and the original settings file is retained.
.PARAMETER LegacyDataRoot
    Absolute existing data directory from the previous application name.
.PARAMETER DataRoot
    Absolute destination directory for DeployR Companion.
.EXAMPLE
    .\Migrate-CompanionData.ps1 -WhatIf
.EXAMPLE
    .\Migrate-CompanionData.ps1
.NOTES
    Author: Copilot
    Created: 2026-12-13
    Change History:
    2026-12-13 - Preserve existing app data and settings during the Companion rebrand.
#>

[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$LegacyDataRoot = (Join-Path $env:ProgramData 'DeployRMarket'),
    [string]$DataRoot = (Join-Path $env:ProgramData 'DeployRCompanion')
)

$ErrorActionPreference = 'Stop'
if (-not [IO.Path]::IsPathFullyQualified($LegacyDataRoot) -or -not [IO.Path]::IsPathFullyQualified($DataRoot)) {
    throw 'Both data directories must be absolute paths.'
}
$LegacyDataRoot = [IO.Path]::GetFullPath($LegacyDataRoot).TrimEnd('\')
$DataRoot = [IO.Path]::GetFullPath($DataRoot).TrimEnd('\')
if ((Split-Path $LegacyDataRoot -Leaf) -ne 'DeployRMarket' -or (Split-Path $DataRoot -Leaf) -ne 'DeployRCompanion') {
    throw 'Source and destination must be the previous app data directory and DeployRCompanion respectively.'
}
if (Get-Process -Name DeployRMarket, DeployRCompanion -ErrorAction SilentlyContinue) {
    throw 'Close both app editions before migrating their data.'
}
if (-not (Test-Path -LiteralPath $LegacyDataRoot -PathType Container)) {
    Write-Host 'No previous application data directory was found. No changes made.'
    return
}
if (Test-Path -LiteralPath $DataRoot) { throw 'The Companion data directory already exists. Refusing to merge or overwrite it.' }

function Update-StoredPath {
    param([object]$Owner, [string]$Property)
    if ($null -eq $Owner) { return }
    $path = $Owner.$Property
    if ($path -is [string] -and ($path.Equals($LegacyDataRoot, [StringComparison]::OrdinalIgnoreCase) -or
        $path.StartsWith("$LegacyDataRoot\", [StringComparison]::OrdinalIgnoreCase))) {
        $Owner.$Property = $DataRoot + $path.Substring($LegacyDataRoot.Length)
    }
}

# Validate and prepare the new settings before changing the directory location.
$settingsPath = Join-Path $LegacyDataRoot 'settings.json'
$updatedSettings = $null
if (Test-Path -LiteralPath $settingsPath -PathType Leaf) {
    $settings = Get-Content -LiteralPath $settingsPath -Raw | ConvertFrom-Json -ErrorAction Stop
    if ($null -eq $settings -or $settings -isnot [pscustomobject]) { throw 'The settings file contains no valid settings object.' }
    foreach ($property in @('downloadPath', 'officePath', 'modulePath')) { Update-StoredPath $settings $property }
    Update-StoredPath $settings.office 'xmlPath'
    foreach ($office in @($settings.officeVariants)) { Update-StoredPath $office 'xmlPath' }
    $updatedSettings = $settings | ConvertTo-Json -Depth 64 -WarningAction Stop
}
if (-not $PSCmdlet.ShouldProcess("$LegacyDataRoot -> $DataRoot", 'Move app data and update saved paths')) { return }

$temporaryName = ".$([guid]::NewGuid().ToString('N')).migration.json"
$temporary = Join-Path $LegacyDataRoot $temporaryName
$moved = $false
try {
    if ($null -ne $updatedSettings) { [IO.File]::WriteAllText($temporary, $updatedSettings, [Text.UTF8Encoding]::new($false)) }
    [IO.Directory]::Move($LegacyDataRoot, $DataRoot)
    $moved = $true
    if ($null -ne $updatedSettings) {
        [IO.File]::Move((Join-Path $DataRoot $temporaryName), (Join-Path $DataRoot 'settings.json'), $true)
    }
}
catch {
    if ($moved) { [IO.Directory]::Move($DataRoot, $LegacyDataRoot) }
    throw
}
finally {
    if (Test-Path -LiteralPath $temporary -PathType Leaf) { Remove-Item -LiteralPath $temporary -Force }
}
Write-Host "Application data migrated to $DataRoot. Existing settings and downloaded content were preserved."
