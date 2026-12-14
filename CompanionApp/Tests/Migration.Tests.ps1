#Requires -Version 7.0

<#
.SYNOPSIS
    Verifies Companion data migration without changing real app data.
.DESCRIPTION
    Uses isolated temporary directories to verify directory moves, stored path
    updates, preservation of encrypted passcodes and Office/application settings,
    dry runs, and rejection of invalid settings or existing destinations.
.EXAMPLE
    .\Tests\Migration.Tests.ps1
.NOTES
    Author: Copilot
    Created: 2026-12-13
    Change History:
    2026-12-13 - Verify existing data survives the Companion rebrand.
#>

[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$root = Join-Path ([IO.Path]::GetTempPath()) "CompanionMigrationTests-$([guid]::NewGuid().ToString('N'))"
$legacy = Join-Path $root 'DeployRMarket'
$current = Join-Path $root 'DeployRCompanion'
$migrate = Join-Path (Split-Path $PSScriptRoot) 'Migrate-CompanionData.ps1'
try {
    New-Item -ItemType Directory -Path (Join-Path $legacy 'Office'), (Join-Path $legacy 'Clients') -Force | Out-Null
    'retained content' | Set-Content (Join-Path $legacy 'Office\fixture.dat')
    $settings = @{
        downloadPath = "$legacy\Downloads"; officePath = "$legacy\Office"; modulePath = "$legacy\Clients\fixture.psd1"
        protectedPasscode = 'encrypted-fixture'; savePasscode = $true; selectedOfficeProfile = 2
        office = @{ xmlPath = "$legacy\Office\config.xml"; itemTags = 'Finance'; versionTags = 'Pilot' }
        officeVariants = @(@{ xmlPath = 'D:\CustomOffice\variant.xml' }, @{ xmlPath = "$legacy\Office\variant2.xml" }, @{ xmlPath = '' })
        applications = @{ firefox = @{ itemTags = 'App item'; versionTags = 'App version'; selected = $true } }
    }
    $settings | ConvertTo-Json -Depth 10 | Set-Content (Join-Path $legacy 'settings.json')
    & $migrate -LegacyDataRoot $legacy -DataRoot $current -WhatIf
    if (-not (Test-Path $legacy) -or (Test-Path $current)) { throw 'Dry run changed application data.' }
    & $migrate -LegacyDataRoot $legacy -DataRoot $current
    $saved = Get-Content (Join-Path $current 'settings.json') -Raw | ConvertFrom-Json
    if ((Test-Path $legacy) -or -not (Test-Path (Join-Path $current 'Office\fixture.dat')) -or
        $saved.downloadPath -ne "$current\Downloads" -or $saved.officePath -ne "$current\Office" -or
        $saved.modulePath -ne "$current\Clients\fixture.psd1" -or $saved.office.xmlPath -ne "$current\Office\config.xml" -or
        $saved.officeVariants[0].xmlPath -ne 'D:\CustomOffice\variant.xml' -or
        $saved.officeVariants[1].xmlPath -ne "$current\Office\variant2.xml" -or
        $saved.protectedPasscode -ne 'encrypted-fixture' -or -not $saved.savePasscode -or
        $saved.selectedOfficeProfile -ne 2 -or $saved.office.itemTags -ne 'Finance' -or
        $saved.applications.firefox.versionTags -ne 'App version' -or -not $saved.applications.firefox.selected) {
        throw 'Migration did not preserve data/settings or update only paths under the old root.'
    }
    New-Item -ItemType Directory -Path $legacy | Out-Null
    $before = Get-Content (Join-Path $current 'settings.json') -Raw
    $failed = $false
    try { & $migrate -LegacyDataRoot $legacy -DataRoot $current }
    catch { $failed = $_.Exception.Message -like '*already exists*' }
    if (-not $failed -or (Get-Content (Join-Path $current 'settings.json') -Raw) -ne $before) { throw 'Existing destination was overwritten.' }
    $invalidRoot = Join-Path $root 'invalid'
    $invalidLegacy = Join-Path $invalidRoot 'DeployRMarket'
    $invalidCurrent = Join-Path $invalidRoot 'DeployRCompanion'
    New-Item -ItemType Directory -Path $invalidLegacy -Force | Out-Null
    'invalid json' | Set-Content (Join-Path $invalidLegacy 'settings.json')
    $failed = $false
    try { & $migrate -LegacyDataRoot $invalidLegacy -DataRoot $invalidCurrent }
    catch { $failed = $true }
    if (-not $failed -or -not (Test-Path $invalidLegacy) -or (Test-Path $invalidCurrent)) { throw 'Invalid settings caused a directory move.' }
    $rollbackLegacy = Join-Path (Join-Path $root 'rollback') 'DeployRMarket'
    $rollbackCurrent = Join-Path (Join-Path $root 'rollback') 'DeployRCompanion'
    New-Item -ItemType Directory -Path $rollbackLegacy -Force | Out-Null
    $rollbackSettings = Join-Path $rollbackLegacy 'settings.json'
    '{"downloadPath":"D:\\CustomDownloads","protectedPasscode":"unchanged"}' | Set-Content $rollbackSettings
    [IO.File]::SetAttributes($rollbackSettings, [IO.FileAttributes]::ReadOnly)
    $failed = $false
    try { & $migrate -LegacyDataRoot $rollbackLegacy -DataRoot $rollbackCurrent }
    catch { $failed = $true }
    if (-not $failed -or -not (Test-Path $rollbackLegacy) -or (Test-Path $rollbackCurrent) -or
        (Get-Content $rollbackSettings -Raw | ConvertFrom-Json).protectedPasscode -ne 'unchanged') {
        throw 'Failed settings replacement did not roll back the directory move.'
    }
    [IO.File]::SetAttributes($rollbackSettings, [IO.FileAttributes]::Normal)
    Write-Host 'PASS: migration preserves data, custom paths, encrypted passcodes, profiles, tags, and selections; dry runs and conflicts make no changes'
}
finally {
    if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
}
