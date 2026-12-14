#Requires -Version 7.0

<#
.SYNOPSIS
    Tests StifleR client discovery and settings without network or server changes.
.DESCRIPTION
    Uses temporary client files and mocked MSI metadata, release downloads, signatures,
    and local installation inventory. No MSI is run and no DeployR content is changed.
.EXAMPLE
    pwsh -NoProfile -File .\Tests\StifleRClient.Tests.ps1
.NOTES
    Author: Copilot
    Created: 2026-12-14
    Change History:
    2026-12-14 - Verify cached/downloaded client selection, real client versions, settings, and package integrity.
#>

[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$app = Split-Path $PSScriptRoot
. (Join-Path $app 'CompanionProductUpdates.ps1')
. (Join-Path $app 'CompanionStifleRClient.ps1')
$root = Join-Path ([IO.Path]::GetTempPath()) "CompanionStifleRTests-$([guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory -Path $root | Out-Null
$fixture = @{ Downloads = 0; Releases = 0; BadSignature = $false; Offline = $false; Versions = @{}; Server = 'https://local.example.test:7281' }

function Assert([bool]$Condition, [string]$Message) { if (-not $Condition) { throw $Message } }
function Assert-Throws([scriptblock]$Action, [string]$Pattern) {
    try { & $Action | Out-Null }
    catch {
        if ($_.Exception.Message -like $Pattern) { return }
        throw "Expected '$Pattern'; received '$($_.Exception.Message)'."
    }
    throw "Expected failure '$Pattern'."
}
function Get-TwoPintLocalServerUrl { $fixture.Server }
function Test-TwoPintAdministrator { $true }
function Get-TwoPintInstalledApps { [pscustomobject]@{ Name = '2Pint Software StifleR Server'; Version = '3.1.900.0' } }
function Write-Activity([string]$Message) { Add-Content -LiteralPath (Join-Path $root 'activity.log') -Value $Message }
function Get-TwoPintMsiInfo([string]$Path) {
    [pscustomobject]@{ ProductName = 'StifleR Client'; ProductVersion = $fixture.Versions[$Path]; Manufacturer = '2Pint Software AB' }
}
function Get-AuthenticodeSignature {
    param([string]$LiteralPath)
    [pscustomobject]@{ Status = $(if ($fixture.BadSignature) { 'HashMismatch' } else { 'Valid' }); SignerCertificate = @{ Subject = 'CN=Publisher, O=2Pint Software AB, C=SE' } }
}
function Get-TwoPintRelease {
    param($Definition, [bool]$IncludePreview)
    Assert ($Definition.Id -eq 'StifleRServer' -and -not $IncludePreview) 'Client discovery must use the stable StifleR release.'
    $fixture.Releases++
    if ($fixture.Offline) { throw 'Fixture release feed offline.' }
    [pscustomobject]@{ Version = '3.1.900.0'; FileName = 'StifleR-3.1.900.0.zip' }
}
function New-ClientFile([string]$Folder, [string]$Version) {
    New-Item -ItemType Directory -Path $Folder -Force | Out-Null
    $path = Join-Path $Folder 'StifleR-ClientApp-x64.msi'
    [IO.File]::WriteAllText($path, "fixture client $Version")
    $fixture.Versions[$path] = $Version
    return $path
}
function Save-TwoPintPackage {
    param($Product, [string]$Root)
    Assert ($Product.Id -eq 'StifleRServer' -and $Product.Release.Version -eq '3.1.900.0') 'Wrong bundle selected.'
    $fixture.Downloads++
    $folder = Join-Path $Root 'StifleRServer\3.1.900.0\fixture\Extracted'
    $null = New-ClientFile $folder '3.0.800.0'
    return $folder
}

try {
    $json = '{"SettingsOptions":{"StiflerServers":"[\u0022https://stifler.example.test:1414\u0022]","LogEventLevel":"Information"}}'
    Assert-StifleRClientSettings $json
    foreach ($invalid in @('', '{}', '{"SettingsOptions":{}}', '{"SettingsOptions":{"Port":1414}}', '{"SettingsOptions":[]}')) {
        Assert-Throws { Assert-StifleRClientSettings $invalid } '*settings*'
    }
    Assert-Throws { Assert-StifleRClientSettings '{invalid' } '*Parse*'
    $cache = Join-Path $root 'cache'
    $old = New-ClientFile (Join-Path $cache '3.0.100.0\Extracted') '3.0.100.0'
    $new = New-ClientFile (Join-Path $cache '3.1.900.0\fixture\Extracted') '3.0.800.0'
    $request = @{ server = $fixture.Server; cacheRoots = @($cache); downloadPath = (Join-Path $root 'downloads') }
    $fixture.Offline = $true
    $prepared = Save-StifleRClient $request
    Assert ($prepared.path -eq $new -and $prepared.version -eq '3.0.800.0' -and $fixture.Releases -eq 0 -and $fixture.Downloads -eq 0) 'Cached client was not preferred offline.'
    $fixture.Offline = $false
    $status = Get-StifleRClientStatus $request
    Assert ($status.serverVersion -eq '3.1.900.0' -and $status.bundleVersion -eq '3.1.900.0' -and $status.onlineClientVersion -eq '3.0.800.0') 'Server/bundle/client versions were conflated.'
    $fixture.BadSignature = $true
    Assert-Throws { Save-StifleRClient $request } '*publisher signature*'
    $fixture.BadSignature = $false
    $request.cacheRoots = @()
    $prepared = Save-StifleRClient $request
    Assert ($fixture.Downloads -eq 1 -and $prepared.version -eq '3.0.800.0' -and $prepared.bundleVersion -eq '3.1.900.0') 'Missing client did not use the verified bundle download helper.'
    $request.inspectOnline = $true
    $status = Get-StifleRClientStatus $request
    Assert ($status.onlineClientVersion -eq '3.0.800.0' -and $fixture.Downloads -eq 2) 'Explicit online inspection did not read the MSI version.'
    $request.cacheRoots = @($cache)
    $status = Get-StifleRClientStatus $request
    Assert ($fixture.Downloads -eq 2) 'Online inspection re-downloaded an already cached release.'
    $fixture.Offline = $true
    $status = Get-StifleRClientStatus $request
    Assert ($status.releaseError -like '*offline*' -and $status.cachedClient.Path -eq $new -and -not $status.onlineClientVersion) 'Offline status hid the release error or misrepresented cached content as online.'
    $fixture.Offline = $false
    Assert-Throws { Save-StifleRClient @{ server = 'https://remote.test'; cacheRoots = @($cache) } } '*selected DeployR server*'

    $legacy = [pscustomobject]@{ id = [guid]::NewGuid().ToString(); description = '3.0.100.0'; versions = @(
        [pscustomobject]@{ versionNo = 5; contentSize = 100; description = '\\server\SourceRepo\StifleR' }
    ) }
    $state = Get-StifleRContentState $legacy
    Assert ($state.uploadedBuild -eq '3.0.100.0' -and $state.latestVersion -eq 5) 'Legacy script content version was not recognized.'
    $legacy.versions[0].contentSize = 0
    Assert (-not (Get-StifleRContentState $legacy).uploadedBuild) 'Incomplete content was reported as an uploaded client.'

    $folder = Join-Path $root 'content'
    $installer = New-ClientFile $folder '3.0.800.0'
    $settings = Join-Path $folder 'StifleRClient.2psImport'
    [IO.File]::WriteAllText($settings, $json, [Text.UTF8Encoding]::new($false))
    $upload = @{
        server = $fixture.Server; contentFolder = $folder; installerFile = 'StifleR-ClientApp-x64.msi'
        applicationVersion = '3.0.800.0'; architecture = 'x64'; language = ''
        installationCommand = Get-StifleRClientInstallCommand
        installerSha256 = (Get-FileHash $installer).Hash; settingsSha256 = (Get-FileHash $settings).Hash
    }
    Assert-StifleRPreparedContent $upload
    [IO.File]::AppendAllText($settings, ' ')
    Assert-Throws { Assert-StifleRPreparedContent $upload } '*package changed*'
    [IO.File]::WriteAllText($settings, $json, [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText((Join-Path $folder 'unrelated.txt'), 'must not upload')
    Assert-Throws { Assert-StifleRPreparedContent $upload } '*only the x64 client MSI*'
    Write-Host 'PASS: settings validation, cached-first/offline reuse, download fallback, publisher/hash checks, separate bundle/client/server versions, legacy metadata, and stale-package rejection'
}
finally {
    Remove-Item -LiteralPath $root -Recurse -Force
}
