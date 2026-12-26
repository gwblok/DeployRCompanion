#Requires -Version 7.0

<#
.SYNOPSIS
    Tests local product discovery and upgrades without contacting a server or running installers.
.DESCRIPTION
    Uses isolated ZIP fixtures and mocked registry inventory, HTTP, signatures, MSI metadata,
    and installer execution. Checks channel policy, local/admin gates, checksums, installed-only
    StifleR-first sequencing, stale checks, failure/reboot handling, and registry verification.
    Also covers upgrades from ZIPs in the ZIP folder (source selection, offline use, stale or
    mismatched ZIPs), the copy of newer ZIPs from Downloads, and the keep-two-versions cleanup.
.EXAMPLE
    pwsh -NoProfile -File .\Tests\ProductUpdates.Tests.ps1
.NOTES
    Author: Copilot
    Created: 2026-12-14
    Change History:
    2026-12-17 - Test post-upgrade service startup, failure handling and reboot behavior.
    2026-12-17 - Cover checksum byte-order marks and reject missing or duplicate checksum entries.
    2026-12-17 - Cover unreadable local ZIPs, failed-run staging removal and keeping the installed version during cleanup.
    2026-12-14 - Add isolated product-release and installer-orchestration coverage.
    2026-12-16 - Add local ZIP upgrade, Downloads import, and installer cleanup coverage.
#>

[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
. (Join-Path (Split-Path $PSScriptRoot) 'CompanionProductUpdates.ps1')
$readMsiInfo = (Get-Command Get-TwoPintMsiInfo).ScriptBlock
$root = Join-Path ([IO.Path]::GetTempPath()) "CompanionProductTests-$([guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory -Path $root | Out-Null
$WorkDirectory = $root
$fixture = @{
    Server = 'https://local.example.test:7281'; Admin = $true; ReleaseVersion = '1.0.2.0'
    Calls = [Collections.Generic.List[string]]::new(); Http = 0; BadHash = $false
    BadSignature = $false; ExitCode = 0; VerifyInstall = $true; Packages = @{}
    ZipFolder = ''; OnlineFails = $false; Downloads = 0; MsiVersions = @{}; ThreePartRegistry = $false
    ChecksumBom = $false; ChecksumString = $false; ChecksumDuplicate = $false; ChecksumWrongFile = $false
    Services = @{}; ServiceStarts = [Collections.Generic.List[string]]::new()
    ServiceSettings = [Collections.Generic.List[string]]::new(); FailService = ''; StopEarlierService = $false; FailProduct = ''
}

function Assert([bool]$Condition, [string]$Message) { if (-not $Condition) { throw $Message } }
function Assert-Throws([scriptblock]$Action, [string]$Pattern) {
    try { & $Action | Out-Null }
    catch {
        if ($_.Exception.Message -like $Pattern) { return }
        throw "Expected '$Pattern'; received '$($_.Exception.Message)'."
    }
    throw "Expected failure '$Pattern'."
}
function Reset-Installed {
    $fixture.Installed = @(
        [pscustomobject]@{ Name = '2Pint Software StifleR Server'; Version = '1.0.1.0' }
        [pscustomobject]@{ Name = '2Pint Software StifleR Dashboards'; Version = '1.0.1.0' }
        [pscustomobject]@{ Name = '2Pint Software DeployR'; Version = '1.0.1.0' }
    )
    $fixture.Calls.Clear()
    $fixture.BadSignature = $false
    $fixture.BadHash = $false
    $fixture.ExitCode = 0
    $fixture.VerifyInstall = $true
    $fixture.OnlineFails = $false
    $fixture.ThreePartRegistry = $false
    $fixture.ChecksumBom = $false
    $fixture.ChecksumString = $false
    $fixture.ChecksumDuplicate = $false
    $fixture.ChecksumWrongFile = $false
    $fixture.Services = @{}
    foreach ($name in @('StifleRServer', 'StifleRWmiAgent', 'StifleRActionHub', 'StifleRBeacon', 'DeployRService')) {
        $service = [pscustomobject]@{ Name = $name; Status = 'Stopped'; StartType = 'Manual' }
        $service | Add-Member -MemberType ScriptMethod -Name WaitForStatus -Value {
            param($Status, $Timeout)
            if ($this.Status -ne $Status) { throw "$($this.Name) did not reach $Status." }
        }
        $fixture.Services[$name] = $service
    }
    $fixture.ServiceStarts.Clear()
    $fixture.ServiceSettings.Clear()
    $fixture.FailService = ''
    $fixture.StopEarlierService = $false
    $fixture.FailProduct = ''
    $fixture.MsiVersions = @{}
    $fixture.ZipFolder = ''
}
function Get-TwoPintLocalServerUrl { $fixture.Server }
function Test-TwoPintAdministrator { $fixture.Admin }
function Get-TwoPintInstalledApps { $fixture.Installed }
function Write-Activity([string]$Message) { Add-Content -LiteralPath (Join-Path $script:root 'activity.log') -Value $Message }
function Get-Service {
    param([string]$Name)
    if (-not $fixture.Services.ContainsKey($Name)) { throw "Service $Name is missing." }
    return $fixture.Services[$Name]
}
function Set-Service {
    param([string]$Name, [string]$StartupType)
    $fixture.ServiceSettings.Add($Name)
    $fixture.Services[$Name].StartType = $StartupType
}
function Start-Service {
    param([string]$Name)
    $fixture.ServiceStarts.Add($Name)
    if ($fixture.FailService -eq $Name) { throw "Service $Name failed to start." }
    $fixture.Services[$Name].Status = 'Running'
}
function Invoke-RestMethod {
    param([string]$Uri, $TimeoutSec, $MaximumRedirection)
    Assert ($Uri.StartsWith('https://releases.2pintsoftware.com/') -and $MaximumRedirection -eq 0) 'Unsafe metadata request.'
    $fixture.Http++
    if ($fixture.OnlineFails) { throw 'The release server is unreachable.' }
    $feed = if ($Uri -like '*/stifler/*') { 'stifler' } else { 'deployr' }
    $prefix = if ($feed -eq 'stifler') { 'StifleR' } else { 'DeployR' }
    $channels = [ordered]@{}
    foreach ($entry in @(@('1.0', '1.0.2.0'), @('1.1-preview', '1.1.0.0'))) {
        $name = "$prefix-$($entry[1]).zip"
        $channels[$entry[0]] = @{ version = $entry[1]; artifacts = @{ $name = "$feed/$($entry[0])/$name" }; checksums = "$feed/$($entry[0])/SHA256SUMS" }
    }
    return (@{ product = $feed; channels = $channels } | ConvertTo-Json -Depth 10 | ConvertFrom-Json)
}
function Invoke-WebRequest {
    param([string]$Uri, [string]$OutFile, $TimeoutSec, $MaximumRedirection)
    Assert ($MaximumRedirection -eq 0) 'Release downloads must reject redirects.'
    $fixture.Http++
    $fixture.Downloads++
    $id = if ($Uri -like '*/stifler/*') { 'StifleRServer' } else { 'DeployR' }
    $path = $fixture.Packages[$id]
    if ($OutFile) { Copy-Item -LiteralPath $path -Destination $OutFile; return }
    $hash = if ($fixture.BadHash) { '0' * 64 } else { (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash }
    $prefix = if ($id -eq 'DeployR') { 'DeployR' } else { 'StifleR' }
    $name = if ($fixture.ChecksumWrongFile) { 'other.zip' } else { "$prefix-1.0.2.0.zip" }
    $checksum = "$hash  $name"
    if ($fixture.ChecksumDuplicate) { $checksum = "$checksum`n$checksum" }
    if ($fixture.ChecksumBom) { $checksum = [char]0xFEFF + $checksum }
    $content = $checksum
    if (-not $fixture.ChecksumString) { $content = [Text.Encoding]::UTF8.GetBytes($checksum) }
    return @{ Content = $content }
}
function Get-TwoPintMsiInfo {
    param([string]$Path)
    $name = switch ([IO.Path]::GetFileName($Path)) {
        'server.msi' { 'StifleR Server' }
        'dashboard.msi' { 'StifleR Dashboards' }
        'actionhub.msi' { 'StifleR ActionHub' }
        'wmi.msi' { 'StifleR WmiAgent' }
        'beacon.msi' { 'StifleR Beacon' }
        'deployr.msi' { 'DeployR' }
        default { throw "Unexpected fixture MSI: $Path" }
    }
    # A per-product override lets one run mix an online release with a local ZIP that carries a different version.
    $version = if ($fixture.MsiVersions.ContainsKey($name)) { $fixture.MsiVersions[$name] } else { $fixture.ReleaseVersion }
    return [pscustomobject]@{ ProductName = $name; ProductVersion = $version; Manufacturer = '2Pint Software AB' }
}
function Get-AuthenticodeSignature {
    param([string]$LiteralPath)
    $publisher = if ($fixture.BadSignature) { 'Someone Else' } else { '2Pint Software AB' }
    [pscustomobject]@{ Status = 'Valid'; SignerCertificate = @{ Subject = "CN=Publisher, O=$publisher, C=SE" } }
}
function Invoke-TwoPintMsi {
    param([string]$Path, [string]$LogPath)
    $metadata = Get-TwoPintMsiInfo $Path
    $fixture.Calls.Add($metadata.ProductName)
    if ($fixture.StopEarlierService -and $metadata.ProductName -eq 'DeployR') {
        $fixture.Services['StifleRServer'].Status = 'Stopped'
    }
    if ($fixture.FailProduct -eq $metadata.ProductName) { return 1603 }
    if ($fixture.ExitCode -eq 0 -and $fixture.VerifyInstall) {
        foreach ($app in $fixture.Installed | Where-Object { $_.Name -like "*$($metadata.ProductName)" }) {
            # Windows Installer registrations often drop a trailing .0 from the four-part MSI version.
            $app.Version = if ($fixture.ThreePartRegistry) { $metadata.ProductVersion -replace '\.0$', '' } else { $metadata.ProductVersion }
        }
    }
    return $fixture.ExitCode
}
function New-UpgradeRequest {
    $status = @(Get-TwoPintProductStatus $fixture.Server $false $fixture.ZipFolder)
    @{
        server = $fixture.Server; includePreview = $false; downloadPath = (Join-Path $root 'downloads')
        lockPath = (Join-Path $root 'upgrade.lock'); zipFolder = $fixture.ZipFolder
        expected = @($status | Where-Object CanUpgrade | Sort-Object Id | ForEach-Object {
            @{
                id = $_.Id; version = $_.AvailableVersion; channel = $_.Channel; installedState = $_.InstalledState
                source = $_.Source; zipFingerprint = if ($_.LocalZip) { $_.LocalZip.Fingerprint } else { '' }
            }
        })
    }
}
function New-LocalZip {
    param([string]$Folder, [string]$Name, [string]$ProductId, [datetime]$Written = [datetime]::new(2026, 12, 1, 10, 0, 0, [DateTimeKind]::Utc))
    New-Item -ItemType Directory -Path $Folder -Force | Out-Null
    $path = Join-Path $Folder $Name
    Copy-Item -LiteralPath $fixture.Packages[$ProductId] -Destination $path -Force
    [IO.File]::SetLastWriteTimeUtc($path, $Written)
    return $path
}
function New-StagedVersion {
    param([string]$Root, [string]$ProductId, [string]$Version, [switch]$Failed)
    # Mirrors the upgrade staging layout: <root>\<product>\<version>\<run>\Extracted; a failed run only leaves a partial download.
    $run = Join-Path $Root "$ProductId\$Version\$([guid]::NewGuid().ToString('N'))"
    if ($Failed) {
        New-Item -ItemType Directory -Path $run -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $run 'package.zip.partial'), 'partial download')
    }
    else {
        New-Item -ItemType Directory -Path (Join-Path $run 'Extracted') -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $run 'Extracted\payload.msi'), ('x' * 1000))
    }
    return (Join-Path $Root "$ProductId\$Version")
}

try {
    $metadataPath = Join-Path $root 'metadata-only.msi'
    $com = $database = $view = $null
    try {
        $com = New-Object -ComObject WindowsInstaller.Installer
        $database = $com.OpenDatabase($metadataPath, 3)
        $view = $database.OpenView('CREATE TABLE `Property` (`Property` CHAR(72) NOT NULL, `Value` CHAR(0) LOCALIZABLE PRIMARY KEY `Property`)')
        $view.Execute()
        $view.Close()
        [Runtime.InteropServices.Marshal]::FinalReleaseComObject($view) | Out-Null
        $view = $null
        foreach ($pair in @(@('ProductName', 'DeployR'), @('ProductVersion', '1.0.2.0'), @('Manufacturer', '2Pint Software AB'))) {
            $view = $database.OpenView("INSERT INTO ``Property`` (``Property``, ``Value``) VALUES ('$($pair[0])', '$($pair[1])')")
            $view.Execute()
            $view.Close()
            [Runtime.InteropServices.Marshal]::FinalReleaseComObject($view) | Out-Null
            $view = $null
        }
        $database.Commit()
    }
    finally {
        foreach ($item in @($view, $database, $com)) {
            if ($null -ne $item) { [Runtime.InteropServices.Marshal]::FinalReleaseComObject($item) | Out-Null }
        }
    }
    $metadata = & $readMsiInfo $metadataPath
    Assert ($metadata.ProductName -eq 'DeployR' -and $metadata.ProductVersion -eq '1.0.2.0') 'Read-only MSI metadata extraction failed.'
    foreach ($id in @('StifleRServer', 'DeployR')) {
        $payload = Join-Path $root "$id-payload"
        New-Item -ItemType Directory -Path $payload | Out-Null
        $files = if ($id -eq 'DeployR') { @('deployr.msi') } else { @('server.msi', 'dashboard.msi', 'actionhub.msi', 'wmi.msi', 'beacon.msi') }
        foreach ($file in $files) { [IO.File]::WriteAllText((Join-Path $payload $file), 'fixture only - not an MSI') }
        $zip = Join-Path $root "$id.zip"
        if ($id -eq 'StifleRServer') {
            $outer = Join-Path $root 'outer'
            New-Item -ItemType Directory -Path $outer | Out-Null
            [IO.Compression.ZipFile]::CreateFromDirectory($payload, (Join-Path $outer 'components.zip'))
            [IO.Compression.ZipFile]::CreateFromDirectory($outer, $zip)
        }
        else { [IO.Compression.ZipFile]::CreateFromDirectory($payload, $zip) }
        $fixture.Packages[$id] = $zip
    }
    Reset-Installed
    $before = $fixture.Http
    Assert-Throws { Get-TwoPintProductStatus 'https://remote.example.test:7281' $false } '*only on the selected DeployR server*'
    Assert ($fixture.Http -eq $before) 'Remote checks contacted the release feed.'
    $fixture.Admin = $false
    Assert-Throws { Invoke-TwoPintUpgrade @{ server = $fixture.Server } } '*administrator*'
    $fixture.Admin = $true
    $status = @(Get-TwoPintProductStatus $fixture.Server $false)
    Assert ($status.Count -eq 2 -and $status[0].AvailableVersion -eq '1.0.2.0' -and $status[0].CanUpgrade) 'Stable release inventory is incorrect.'
    Assert ((Get-TwoPintProductStatus $fixture.Server $true)[0].AvailableVersion -eq '1.1.0.0') 'Preview opt-in did not select the newer preview.'
    $fixture.Installed[0].Version = '1.0.2.0'
    Assert (-not (Get-TwoPintProductStatus $fixture.Server $false)[0].CanUpgrade) 'Auxiliary component versions were incorrectly compared with the StifleR bundle version.'
    Reset-Installed
    Assert-Throws { Get-TwoPintReleaseUri 'https://elsewhere.test/stifler/update.zip' 'stifler' } '*Untrusted*'
    $request = New-UpgradeRequest
    $request.expected[0].version = '9.9.9.9'
    Assert-Throws { Invoke-TwoPintUpgrade $request } '*changed*'
    Assert ($fixture.Calls.Count -eq 0) 'A stale plan ran an installer.'
    $product = @(Get-TwoPintProductStatus $fixture.Server $false)[0]
    $checksumRoot = Join-Path $root 'checksum-tests'
    $fixture.ChecksumBom = $true
    foreach ($asString in @($false, $true)) {
        $fixture.ChecksumString = $asString
        $extracted = Save-TwoPintPackage $product $checksumRoot
        Assert (Test-Path -LiteralPath $extracted -PathType Container) 'A valid checksum with a UTF-8 BOM was rejected.'
    }
    $fixture.ChecksumString = $false
    $fixture.ChecksumDuplicate = $true
    Assert-Throws { Save-TwoPintPackage $product $checksumRoot } '*No unique SHA256 checksum*'
    $fixture.ChecksumDuplicate = $false
    $fixture.ChecksumWrongFile = $true
    Assert-Throws { Save-TwoPintPackage $product $checksumRoot } '*No unique SHA256 checksum*'
    $fixture.ChecksumWrongFile = $false
    $fixture.ChecksumBom = $false
    $request = New-UpgradeRequest
    $fixture.BadHash = $true
    Assert-Throws { Invoke-TwoPintUpgrade $request } '*SHA256 validation*'
    Assert ($fixture.Calls.Count -eq 0) 'A corrupt ZIP ran an installer.'
    $fixture.BadHash = $false
    $fixture.BadSignature = $true
    Assert-Throws { Invoke-TwoPintUpgrade $request } '*publisher signature*'
    Assert ($fixture.Calls.Count -eq 0) 'An untrusted MSI ran.'
    $fixture.BadSignature = $false
    $fixture.StopEarlierService = $true
    $result = Invoke-TwoPintUpgrade $request
    Assert (-not $result.rebootRequired -and ($fixture.Calls -join ',') -eq 'StifleR Server,StifleR Dashboards,DeployR') 'Installed-only StifleR-first sequence was not preserved.'
    Assert (($fixture.ServiceSettings -join ',') -eq 'StifleRServer,DeployRService' -and
        ($fixture.ServiceStarts -join ',') -eq 'StifleRServer,DeployRService,StifleRServer' -and
        $fixture.Services['StifleRServer'].Status -eq 'Running') 'Upgraded services were not set to automatic, started, and rechecked after later installers.'
    Assert (@(Get-TwoPintProductStatus $fixture.Server $false | Where-Object CanUpgrade).Count -eq 0) 'Successful installs were not verified.'
    Reset-Installed
    $fixture.Installed += @(
        [pscustomobject]@{ Name = '2Pint Software StifleR WmiAgent'; Version = '1.0.1.0' }
        [pscustomobject]@{ Name = '2Pint Software StifleR ActionHub'; Version = '1.0.1.0' }
        [pscustomobject]@{ Name = '2Pint Software StifleR Beacon'; Version = '1.0.1.0' }
    )
    $fixture.Services['StifleRActionHub'].StartType = 'Automatic'
    $fixture.Services['StifleRActionHub'].Status = 'Running'
    $result = Invoke-TwoPintUpgrade (New-UpgradeRequest)
    Assert (($fixture.ServiceStarts -join ',') -eq 'StifleRServer,StifleRWmiAgent,StifleRBeacon,DeployRService' -and
        'StifleRActionHub' -notin $fixture.ServiceSettings) 'Optional components or an already-running automatic service were handled incorrectly.'
    Reset-Installed
    $request = New-UpgradeRequest
    $fixture.FailService = 'StifleRServer'
    Assert-Throws { Invoke-TwoPintUpgrade $request } '*service StifleRServer could not be configured or started*'
    Assert ($fixture.Calls.Count -eq 1) 'A service startup failure did not stop subsequent installs.'
    Reset-Installed
    $request = New-UpgradeRequest
    $fixture.Services.Remove('StifleRServer')
    Assert-Throws { Invoke-TwoPintUpgrade $request } '*service StifleRServer could not be configured or started*'
    Assert ($fixture.Calls.Count -eq 1) 'A missing service did not stop subsequent installs.'
    Reset-Installed
    $request = New-UpgradeRequest
    $fixture.ExitCode = 1603
    $kind = ''
    try { Invoke-TwoPintUpgrade $request } catch { $kind = [string]$_.Exception.Data['CompanionErrorKind']; $installerError = $_.Exception.Message }
    Assert ($kind -eq 'InstallerFailed' -and $installerError -like '*exit code 1603*') 'A failed installer was not reported as one that can be retried.'
    $inUseLog = Join-Path $root 'in-use.msi.log'
    @("MSI (s) (A0:1C) [10:00:00:000]: RESTART MANAGER: Detected that application with id 4242, friendly name 'Windows PowerShell', of type RmConsole and status 1 holds file[s] in use."
        'Info 1603. The file C:\x.dll is being held in use by the following process: Name: mmc, Id: 7, Window Title: x.'
        "MSI (s) (A0:1C) [10:00:00:000]: RESTART MANAGER: Detected that application with id 4243, friendly name 'Windows PowerShell', of type RmConsole and status 1 holds file[s] in use.") |
        Set-Content -LiteralPath $inUseLog -Encoding unicode
    Assert ((@(Get-TwoPintFilesInUse $inUseLog) -join ',') -eq 'mmc,Windows PowerShell' -and @(Get-TwoPintFilesInUse "$inUseLog.missing").Count -eq 0) 'Programs that hold installer files were not identified.'
    Assert ($fixture.Calls.Count -eq 1) 'A failed StifleR install did not stop subsequent installs.'
    Reset-Installed
    $request = New-UpgradeRequest
    $fixture.ExitCode = 3010
    $result = Invoke-TwoPintUpgrade $request
    Assert ($result.rebootRequired -and $fixture.Calls.Count -eq 1 -and $fixture.ServiceStarts.Count -eq 0 -and
        $fixture.ServiceSettings.Count -eq 0) 'Reboot-required result did not stop remaining installers and defer service startup.'
    Reset-Installed
    $request = New-UpgradeRequest
    $fixture.VerifyInstall = $false
    Assert-Throws { Invoke-TwoPintUpgrade $request } '*could not be verified*'
    Assert ($fixture.Calls.Count -eq 1) 'Unverified install was treated as successful.'
    Reset-Installed
    $request = New-UpgradeRequest
    $fixture.ThreePartRegistry = $true
    $result = Invoke-TwoPintUpgrade $request
    Assert (-not $result.rebootRequired -and $fixture.Calls.Count -eq 3) 'An install whose registry version drops the trailing .0 was not verified.'
    Reset-Installed
    $fixture.Installed = @()
    Assert (@(Get-TwoPintProductStatus $fixture.Server $false | Where-Object CanUpgrade).Count -eq 0) 'Missing products were offered for installation.'
    $fixture.Installed = @([pscustomobject]@{ Name = 'StifleR Dashboards'; Version = '1.0.1.0' })
    $standalone = @(Get-TwoPintProductStatus $fixture.Server $false)[0]
    Assert (-not $standalone.CanUpgrade -and $standalone.Components.Count -eq 1) 'Standalone components were not reported safely without inferring their version from the server bundle.'
    Write-Host 'PASS: MSI metadata, local/admin gates, stable/preview feeds, binary checksums/signatures, stale selections, installed-only sequencing, failures, reboots, and registry verification'

    # A ZIP newer than the online release is preferred, installs through the same engine, and downloads nothing.
    Reset-Installed
    $fixture.ZipFolder = Join-Path $root 'zips-newer'
    $null = New-LocalZip $fixture.ZipFolder 'StifleR-1.0.3.0.zip' 'StifleRServer'
    $null = New-LocalZip $fixture.ZipFolder 'DeployR-1.0.3.0.zip' 'DeployR'
    $rows = @(Get-TwoPintProductStatus $fixture.Server $false $fixture.ZipFolder)
    foreach ($row in $rows) {
        Assert ($row.Source -eq 'Local ZIP' -and $row.Channel -eq 'Local ZIP' -and $row.AvailableVersion -eq '1.0.3.0' -and $row.CanUpgrade -and
            $row.OnlineVersion -eq '1.0.2.0' -and $row.Status -eq 'Update available from local ZIP') "A newer local ZIP was not preferred for $($row.Name)."
    }
    $row = $rows | Where-Object Id -EQ 'DeployR'
    Assert ($row.LocalZip.FileName -eq 'DeployR-1.0.3.0.zip' -and $row.LocalZip.Fingerprint -and $row.LocalZip.Version -eq '1.0.3.0') 'The local ZIP was not described for review.'
    $fixture.ReleaseVersion = '1.0.3.0'
    $fixture.Downloads = 0
    $request = New-UpgradeRequest
    $result = Invoke-TwoPintUpgrade $request
    $fixture.ReleaseVersion = '1.0.2.0'
    Assert (-not $result.rebootRequired -and ($fixture.Calls -join ',') -eq 'StifleR Server,StifleR Dashboards,DeployR') 'A local ZIP upgrade did not run the installed-only StifleR-first sequence.'
    Assert ($fixture.Downloads -eq 0) 'A local ZIP upgrade downloaded package content.'
    Assert (@(Get-ChildItem -LiteralPath (Join-Path $root 'downloads\DeployR\1.0.3.0') -Filter 'deployr.msi' -Recurse).Count -eq 1 -and
        @(Get-ChildItem -LiteralPath (Join-Path $root 'downloads\StifleRServer\1.0.3.0') -Filter 'server.msi' -Recurse).Count -eq 1) 'Local ZIPs, including nested bundles, were not extracted into the shared staging layout.'
    $activity = Get-Content -LiteralPath (Join-Path $root 'activity.log') -Raw
    Assert ($activity -like '*Local ZIP SHA-256: *') 'The local ZIP hash was not recorded.'
    Assert (@(Get-TwoPintProductStatus $fixture.Server $false $fixture.ZipFolder | Where-Object CanUpgrade).Count -eq 0) 'A ZIP that is already installed was offered again.'

    # Without a reachable release feed the ZIP is still offered; a product with no ZIP reports the failed check.
    Reset-Installed
    $fixture.OnlineFails = $true
    $fixture.ZipFolder = Join-Path $root 'zips-offline'
    $null = New-LocalZip $fixture.ZipFolder 'DeployR-1.0.3.0.zip' 'DeployR'
    $rows = @(Get-TwoPintProductStatus $fixture.Server $false $fixture.ZipFolder)
    $row = $rows | Where-Object Id -EQ 'DeployR'
    Assert ($row.Source -eq 'Local ZIP' -and $row.CanUpgrade -and $row.OnlineError -like '*unreachable*' -and -not $row.Error -and
        $row.Status -eq 'Update available from local ZIP (online check failed)') 'An unreachable release feed hid a usable local ZIP.'
    $row = $rows | Where-Object Id -EQ 'StifleRServer'
    Assert (-not $row.CanUpgrade -and $row.Status -eq 'Check failed' -and $row.Error -like '*unreachable*') 'A product without a ZIP did not report the failed release check.'

    # The highest version wins and a tie prefers the ZIP; a ZIP is ignored unless it is newer than what is installed.
    Reset-Installed
    $fixture.ZipFolder = Join-Path $root 'zips-rules'
    $null = New-LocalZip $fixture.ZipFolder 'DeployR-1.0.2.zip' 'DeployR'
    $row = @(Get-TwoPintProductStatus $fixture.Server $false $fixture.ZipFolder) | Where-Object Id -EQ 'DeployR'
    Assert ($row.Source -eq 'Local ZIP' -and $row.AvailableVersion -eq '1.0.2.0') 'A ZIP matching the online release was not preferred, or its three-part version was not normalised.'
    Remove-Item -LiteralPath $fixture.ZipFolder -Recurse -Force
    $null = New-LocalZip $fixture.ZipFolder 'DeployR-1.0.1.5.zip' 'DeployR'
    $row = @(Get-TwoPintProductStatus $fixture.Server $false $fixture.ZipFolder) | Where-Object Id -EQ 'DeployR'
    Assert ($row.Source -eq 'Online release' -and $row.AvailableVersion -eq '1.0.2.0' -and $null -eq $row.LocalZip) 'An older ZIP replaced a newer online release.'
    Remove-Item -LiteralPath $fixture.ZipFolder -Recurse -Force
    foreach ($name in 'DeployR-1.0.1.0.zip', 'DeployR-1.0.0.9.zip', 'DeployR-latest.zip', 'DeployR-1.0.9.0-copy.zip', 'Other-1.0.9.0.zip', 'DeployR-1.0.9.0.zip.bak') {
        $null = New-LocalZip $fixture.ZipFolder $name 'DeployR'
    }
    $fixture.OnlineFails = $true
    $row = @(Get-TwoPintProductStatus $fixture.Server $false $fixture.ZipFolder) | Where-Object Id -EQ 'DeployR'
    Assert (-not $row.CanUpgrade -and $row.Status -eq 'Check failed' -and $null -eq $row.LocalZip) 'A ZIP that is not newer than the installed version, or that has an unofficial name, was offered.'
    $fixture.OnlineFails = $false
    $fixture.ZipFolder = Join-Path $root 'zips-newer'
    $fixture.Installed = @()
    Assert (@(Get-TwoPintProductStatus $fixture.Server $false $fixture.ZipFolder | Where-Object { $_.CanUpgrade -or $_.LocalZip }).Count -eq 0) 'A ZIP was offered for a product that is not installed.'
    Assert-Throws { Get-TwoPintProductStatus $fixture.Server $false 'relative\zips' } '*absolute paths*'
    Assert-Throws { Get-TwoPintProductStatus $fixture.Server $false $fixture.ZipFolder 'relative' } '*absolute paths*'

    # A newer ZIP in Downloads is copied (never moved), under its official name, and offered by the same check.
    Reset-Installed
    $fixture.ZipFolder = Join-Path $root 'zips-import'
    $downloads = Join-Path $root 'user-downloads'
    $stamp = [datetime]::new(2026, 12, 2, 9, 30, 0, [DateTimeKind]::Utc)
    $source = New-LocalZip $downloads 'DeployR-1.0.3.0 (1).zip' 'DeployR' $stamp
    $null = New-LocalZip $downloads 'notes.zip' 'DeployR'
    $null = New-LocalZip $downloads 'Other-1.0.9.0.zip' 'DeployR'
    $sourceHash = (Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash
    $copy = Join-Path $fixture.ZipFolder 'DeployR-1.0.3.0.zip'
    $row = @(Get-TwoPintProductStatus $fixture.Server $false $fixture.ZipFolder $downloads) | Where-Object Id -EQ 'DeployR'
    Assert ($row.Source -eq 'Local ZIP' -and $row.AvailableVersion -eq '1.0.3.0' -and $row.ZipNote -like 'Copied*' -and (Test-Path -LiteralPath $copy)) 'A newer ZIP in Downloads was not copied and offered in the same check.'
    Assert ((Get-FileHash -LiteralPath $copy -Algorithm SHA256).Hash -eq $sourceHash -and [IO.File]::GetLastWriteTimeUtc($copy) -eq $stamp) 'The imported copy differs from the Downloads ZIP.'
    Assert ((Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash -eq $sourceHash -and (Test-Path -LiteralPath (Join-Path $downloads 'notes.zip'))) 'Importing changed the Downloads folder.'
    Assert ((@(Get-ChildItem -LiteralPath $fixture.ZipFolder -Force).Name -join ',') -eq 'DeployR-1.0.3.0.zip') 'Unrecognised or temporary files ended up in the ZIP folder.'
    $row = @(Get-TwoPintProductStatus $fixture.Server $false $fixture.ZipFolder $downloads) | Where-Object Id -EQ 'DeployR'
    Assert ($row.Source -eq 'Local ZIP' -and -not $row.ZipNote) 'A ZIP that was already imported was copied again.'
    Remove-Item -LiteralPath $copy -Force
    Copy-Item -LiteralPath $fixture.Packages['StifleRServer'] -Destination $copy
    $conflictHash = (Get-FileHash -LiteralPath $copy -Algorithm SHA256).Hash
    $row = @(Get-TwoPintProductStatus $fixture.Server $false $fixture.ZipFolder $downloads) | Where-Object Id -EQ 'DeployR'
    Assert ($row.ZipNote -like '*differs in size*' -and (Get-FileHash -LiteralPath $copy -Algorithm SHA256).Hash -eq $conflictHash) 'A different ZIP already in the ZIP folder was overwritten or not reported.'
    $same = Join-Path $root 'zips-newer'
    $row = @(Get-TwoPintProductStatus $fixture.Server $false $same $same) | Where-Object Id -EQ 'DeployR'
    Assert ($row.Source -eq 'Local ZIP' -and -not $row.ZipNote) 'Using one folder as both locations attempted a copy.'

    # A file that is not a readable ZIP, or that is still being written, is not imported until it is complete.
    Reset-Installed
    $fixture.ZipFolder = Join-Path $root 'zips-import-bad'
    $downloads = Join-Path $root 'user-downloads-bad'
    New-Item -ItemType Directory -Path $downloads | Out-Null
    [IO.File]::WriteAllText((Join-Path $downloads 'StifleR-1.0.3.0.zip'), 'this is not a ZIP archive')
    $busy = New-LocalZip $downloads 'DeployR-1.0.3.0.zip' 'DeployR'
    $writer = [IO.FileStream]::new($busy, 'Open', 'ReadWrite', 'None')
    try { $rows = @(Get-TwoPintProductStatus $fixture.Server $false $fixture.ZipFolder $downloads) }
    finally { $writer.Dispose() }
    foreach ($id in 'StifleRServer', 'DeployR') {
        $row = $rows | Where-Object Id -EQ $id
        Assert ($row.ZipNote -like 'Could not copy*' -and $row.Source -eq 'Online release' -and $null -eq $row.LocalZip) "An unreadable or in-use ZIP was imported for $id."
    }
    Assert (@(Get-ChildItem -LiteralPath $fixture.ZipFolder -Force).Count -eq 0) 'A failed import left files in the ZIP folder.'
    $row = @(Get-TwoPintProductStatus $fixture.Server $false $fixture.ZipFolder $downloads) | Where-Object Id -EQ 'DeployR'
    Assert ($row.Source -eq 'Local ZIP' -and $row.ZipNote -like 'Copied*') 'A ZIP was not imported by the next check once it was no longer in use.'

    # A well-formed archive with no entries can never hold an installer, so it is not imported either.
    Reset-Installed
    $fixture.ZipFolder = Join-Path $root 'zips-import-empty'
    $downloads = Join-Path $root 'user-downloads-empty'
    New-Item -ItemType Directory -Path $downloads | Out-Null
    [IO.Compression.ZipFile]::Open((Join-Path $downloads 'DeployR-1.0.3.0.zip'), 'Create').Dispose()
    $row = @(Get-TwoPintProductStatus $fixture.Server $false $fixture.ZipFolder $downloads) | Where-Object Id -EQ 'DeployR'
    Assert ($row.ZipNote -like '*contains no files*' -and $row.Source -eq 'Online release' -and -not (Test-Path -LiteralPath (Join-Path $fixture.ZipFolder 'DeployR-1.0.3.0.zip'))) 'An empty ZIP was imported.'

    # A ZIP that changes after review, or whose MSI disagrees with its name or signature, never reaches an installer.
    Reset-Installed
    $fixture.ZipFolder = Join-Path $root 'zips-safety'
    $zipPath = New-LocalZip $fixture.ZipFolder 'DeployR-1.0.3.0.zip' 'DeployR'
    $fixture.MsiVersions['DeployR'] = '1.0.3.0'
    $request = New-UpgradeRequest
    $request.expected = @($request.expected | Where-Object { $_.id -eq 'DeployR' })
    [IO.File]::SetLastWriteTimeUtc($zipPath, [datetime]::new(2026, 12, 3, 0, 0, 0, [DateTimeKind]::Utc))
    Assert-Throws { Invoke-TwoPintUpgrade $request } '*changed*'
    Assert ($fixture.Calls.Count -eq 0) 'A ZIP that changed after review ran an installer.'
    $request = New-UpgradeRequest
    $request.expected = @($request.expected | Where-Object { $_.id -eq 'DeployR' })
    $newer = New-LocalZip $fixture.ZipFolder 'DeployR-1.0.4.0.zip' 'DeployR'
    Assert-Throws { Invoke-TwoPintUpgrade $request } '*changed*'
    Assert ($fixture.Calls.Count -eq 0) 'A newer ZIP that appeared after review ran an installer.'
    Remove-Item -LiteralPath $newer -Force
    $product = @(Get-TwoPintProductStatus $fixture.Server $false $fixture.ZipFolder) | Where-Object Id -EQ 'DeployR'
    [IO.File]::SetLastWriteTimeUtc($zipPath, [datetime]::new(2026, 12, 4, 0, 0, 0, [DateTimeKind]::Utc))
    $stale = Join-Path $root 'staging-stale'
    Assert-Throws { Save-TwoPintLocalPackage $product $stale } '*changed after it was reviewed*'
    Assert (-not (Test-Path -LiteralPath (Join-Path $stale 'DeployR\1.0.3.0'))) 'A rejected local ZIP left a staging folder behind.'
    Reset-Installed
    $fixture.ZipFolder = Join-Path $root 'zips-mismatch'
    $null = New-LocalZip $fixture.ZipFolder 'DeployR-1.0.3.0.zip' 'DeployR'
    $fixture.MsiVersions['DeployR'] = '1.0.2.5'
    $request = New-UpgradeRequest
    $request.expected = @($request.expected | Where-Object { $_.id -eq 'DeployR' })
    Assert-Throws { Invoke-TwoPintUpgrade $request } '*does not match the confirmed version*'
    Assert ($fixture.Calls.Count -eq 0) 'An MSI that disagrees with its ZIP name ran.'
    $fixture.MsiVersions['DeployR'] = '1.0.3.0'
    $fixture.BadSignature = $true
    Assert-Throws { Invoke-TwoPintUpgrade $request } '*publisher signature*'
    Assert ($fixture.Calls.Count -eq 0) 'An installer from a local ZIP ran without a 2Pint signature.'

    # One run can upgrade an online StifleR release and a local DeployR ZIP; only the online product downloads.
    Reset-Installed
    $fixture.ZipFolder = Join-Path $root 'zips-mixed'
    $null = New-LocalZip $fixture.ZipFolder 'DeployR-1.0.3.0.zip' 'DeployR'
    $fixture.MsiVersions['DeployR'] = '1.0.3.0'
    $fixture.Downloads = 0
    $request = New-UpgradeRequest
    Assert ((($request.expected | ForEach-Object { "$($_.id):$($_.source)" }) -join ',') -eq 'DeployR:Local ZIP,StifleRServer:Online release') 'A mixed selection did not record the source of each product.'
    $result = Invoke-TwoPintUpgrade $request
    Assert (-not $result.rebootRequired -and ($fixture.Calls -join ',') -eq 'StifleR Server,StifleR Dashboards,DeployR' -and $fixture.Downloads -eq 2) 'A mixed online/local upgrade did not download only the online product.'
    Assert (@(Get-TwoPintProductStatus $fixture.Server $false $fixture.ZipFolder | Where-Object CanUpgrade).Count -eq 0) 'A mixed upgrade was not verified.'

    # A retry finishes a bundle whose base product is already current, and rechecks services from earlier attempts.
    $progressPath = Join-Path $root 'upgrade-progress.json'
    foreach ($source in 'Online release', 'Local ZIP') {
        Reset-Installed
        if ($source -eq 'Local ZIP') {
            $fixture.ZipFolder = Join-Path $root 'zips-retry'
            $null = New-LocalZip $fixture.ZipFolder 'StifleR-1.0.2.0.zip' 'StifleRServer'
        }
        Remove-Item -LiteralPath $progressPath -ErrorAction SilentlyContinue
        $request = New-UpgradeRequest
        $fixture.FailProduct = 'StifleR Dashboards'
        Assert-Throws { Invoke-TwoPintUpgrade $request } 'StifleR Dashboards failed*'
        $progress = Get-Content -LiteralPath $progressPath -Raw | ConvertFrom-Json
        Assert (@($progress.products).Count -eq 0 -and ($progress.services -join ',') -eq 'StifleRServer') 'A partly installed bundle was recorded as finished.'
        $row = @(Get-TwoPintProductStatus $fixture.Server $false $fixture.ZipFolder)[0]
        Assert (-not $row.CanUpgrade) 'A normal check offered a bundle whose base product is current.'
        $row = @(Get-TwoPintProductStatus $fixture.Server $false $fixture.ZipFolder -ResumeIds 'StifleRServer')[0]
        Assert ($row.CanUpgrade -and $row.AvailableVersion -eq '1.0.2.0' -and $row.Source -eq $source) "A retry does not offer the unfinished bundle from the $source."
        $fixture.FailProduct = ''
        $fixture.StopEarlierService = $true
        $fixture.Calls.Clear()
        ($request.expected | Where-Object id -EQ 'StifleRServer').installedState = $row.InstalledState
        $request.resume = $true
        $request.upgradedServices = @($progress.services)
        $null = Invoke-TwoPintUpgrade $request
        Assert (($fixture.Calls -join ',') -eq 'StifleR Dashboards,DeployR') "The retry ran the wrong installers: $($fixture.Calls -join ',')"
        Assert ($fixture.Services['StifleRServer'].Status -eq 'Running' -and $fixture.Services['DeployRService'].Status -eq 'Running') 'The retry left a service from an earlier attempt stopped.'
        Assert (@($fixture.Installed | Where-Object Version -NE '1.0.2.0').Count -eq 0) 'The retry left a component behind.'
    }
    Reset-Installed
    $request = New-UpgradeRequest
    $fixture.FailProduct = 'DeployR'
    Assert-Throws { Invoke-TwoPintUpgrade $request } 'DeployR failed*'
    $progress = Get-Content -LiteralPath $progressPath -Raw | ConvertFrom-Json
    Assert (($progress.products -join ',') -eq 'StifleRServer') 'A finished product was not recorded.'
    # Installed by hand between the attempts: nothing is left to run, and that is not an error.
    foreach ($app in $fixture.Installed) { $app.Version = '1.0.2.0' }
    $fixture.Calls.Clear()
    $fixture.FailProduct = ''
    $row = @(Get-TwoPintProductStatus $fixture.Server $false -ResumeIds 'DeployR') | Where-Object Id -EQ 'DeployR'
    $request.expected = @($request.expected | Where-Object id -EQ 'DeployR')
    $request.expected[0].installedState = $row.InstalledState
    $request.resume = $true
    $null = Invoke-TwoPintUpgrade $request
    Assert ($fixture.Calls.Count -eq 0) 'A retry reinstalled a current product.'
    $request.upgradedServices = @('Spooler')
    Assert-Throws { Invoke-TwoPintUpgrade $request } '*Invalid service*'
    Write-Host 'PASS: retries finish partly installed bundles and recheck services from earlier attempts'

    # A failed install plan or first installer removes its staging run; a reboot or a completed install keeps it.
    $failedStaging = Join-Path $root 'downloads-failed'
    foreach ($case in @(
        @{ Setup = { $fixture.ExitCode = 1603 }; Pattern = '*exit code 1603*'; Kept = $false }
        @{ Setup = { $fixture.BadSignature = $true }; Pattern = '*publisher signature*'; Kept = $false }
        @{ Setup = { $fixture.VerifyInstall = $false }; Pattern = '*could not be verified*'; Kept = $true }
        @{ Setup = { $fixture.ExitCode = 3010 }; Pattern = ''; Kept = $true }
    )) {
        Reset-Installed
        if (Test-Path -LiteralPath $failedStaging) { Remove-Item -LiteralPath $failedStaging -Recurse -Force }
        $request = New-UpgradeRequest
        $request.downloadPath = $failedStaging
        & $case.Setup
        if ($case.Pattern) { Assert-Throws { Invoke-TwoPintUpgrade $request } $case.Pattern } else { $null = Invoke-TwoPintUpgrade $request }
        $staged = Test-Path -LiteralPath (Join-Path $failedStaging 'StifleRServer\1.0.2.0')
        Assert ($staged -eq $case.Kept) "Staging run kept=$staged after '$($case.Pattern)'; expected kept=$($case.Kept)."
    }
    Write-Host 'PASS: a failed install plan or installer removes its staging run; reboot-required and installed runs are kept'

    # An unreadable ZIP in the ZIP folder is never offered, even when it is newer than or ties with the online release.
    Reset-Installed
    $fixture.ZipFolder = Join-Path $root 'zips-corrupt'
    New-Item -ItemType Directory -Path $fixture.ZipFolder | Out-Null
    [IO.File]::WriteAllText((Join-Path $fixture.ZipFolder 'DeployR-1.0.2.0.zip'), 'truncated download')
    [IO.File]::WriteAllText((Join-Path $fixture.ZipFolder 'StifleR-1.0.4.0.zip'), 'truncated download')
    $null = New-LocalZip $fixture.ZipFolder 'StifleR-1.0.3.0.zip' 'StifleRServer'
    $rows = @(Get-TwoPintProductStatus $fixture.Server $false $fixture.ZipFolder)
    $row = $rows | Where-Object Id -EQ 'DeployR'
    Assert ($row.Source -eq 'Online release' -and $null -eq $row.LocalZip) 'A corrupt ZIP won the tie with the online release.'
    $row = $rows | Where-Object Id -EQ 'StifleRServer'
    Assert ($row.Source -eq 'Local ZIP' -and $row.LocalZip.FileName -eq 'StifleR-1.0.3.0.zip') 'A corrupt newer ZIP was offered instead of the newest readable ZIP.'
    Write-Host 'PASS: unreadable local ZIPs are not offered'

    # Cleanup keeps the two newest versions of each product across ZIPs and staging and never touches anything else.
    Reset-Installed
    # An installed version outside the cleanup range keeps this scenario about the two-newest rule only.
    $fixture.Installed[2].Version = '1.0.4.0'
    $cleanZips = Join-Path $root 'cleanup-zips'
    $cleanStaging = Join-Path $root 'cleanup-staging'
    foreach ($version in '1.0.1.0', '1.0.2.0', '1.0.3.0', '1.0.4.0') { $null = New-LocalZip $cleanZips "DeployR-$version.zip" 'DeployR' }
    foreach ($version in '1.0.2.0', '1.0.3.0') { $null = New-LocalZip $cleanZips "StifleR-$version.zip" 'StifleRServer' }
    foreach ($name in 'notes.zip', 'DeployR-latest.zip') { $null = New-LocalZip $cleanZips $name 'DeployR' }
    [IO.File]::WriteAllText((Join-Path $cleanZips 'readme.txt'), 'not an installer')
    foreach ($version in '1.0.0.5', '1.0.1.0', '1.0.2.0', '1.0.4.0') { $null = New-StagedVersion $cleanStaging 'DeployR' $version }
    $null = New-StagedVersion $cleanStaging 'DeployR' '1.0.0.1' -Failed
    $null = New-StagedVersion $cleanStaging 'DeployR' '1.0.9.0' -Failed
    $null = New-StagedVersion $cleanStaging 'StifleRServer' '1.0.3.0'
    New-Item -ItemType Directory -Path (Join-Path $cleanStaging 'DeployR\1.0.7.0'), (Join-Path $cleanStaging 'DeployR\latest') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $cleanStaging 'DeployR\latest\keep.txt'), 'not a version folder')
    $outside = Join-Path $root 'outside.zip'
    [IO.File]::WriteAllText($outside, 'outside the managed folders')
    $cleanup = { param($Mode, $Paths = @()) @{ server = $fixture.Server; mode = $Mode; zipFolder = $cleanZips; downloadPath = $cleanStaging; lockPath = (Join-Path $root 'cleanup.lock'); confirmedPaths = @($Paths) } }
    function Join-Sorted([string[]]$Values) { (@($Values) | Sort-Object) -join ',' }
    $fixture.Admin = $false
    $preview = Invoke-TwoPintCleanup (& $cleanup 'Preview')
    $fixture.Admin = $true
    $zipItems = @($preview.items | Where-Object Kind -EQ 'ZIP' | ForEach-Object { Split-Path -Leaf $_.Path })
    $stagedItems = @($preview.items | Where-Object Kind -EQ 'Extracted' | ForEach-Object { Split-Path -Leaf $_.Path })
    Assert ((Join-Sorted $zipItems) -eq (Join-Sorted 'DeployR-1.0.1.0.zip', 'DeployR-1.0.2.0.zip') -and
        (Join-Sorted $stagedItems) -eq (Join-Sorted '1.0.0.1', '1.0.0.5', '1.0.1.0', '1.0.2.0')) 'Cleanup did not select exactly the versions older than the two newest.'
    Assert ((($preview.kept | ForEach-Object { "$($_.ProductId)=$($_.Versions -join '/')" }) -join ',') -eq 'StifleRServer=1.0.3.0/1.0.2.0,DeployR=1.0.4.0/1.0.3.0') 'Cleanup did not report the versions it keeps.'
    Assert ($preview.totalBytes -gt 0 -and $preview.totalBytes -eq ($preview.items | Measure-Object Bytes -Sum).Sum) 'Cleanup sizes were not totalled.'
    Assert (@(Get-ChildItem -LiteralPath $cleanZips -Filter '*.zip').Count -eq 8 -and (Test-Path -LiteralPath (Join-Path $cleanStaging 'DeployR\1.0.0.1'))) 'A cleanup preview deleted files.'
    Assert-Throws { Invoke-TwoPintCleanup (& $cleanup 'Apply') } '*No cleanup items were confirmed*'
    Assert-Throws { Invoke-TwoPintCleanup (& $cleanup 'Remove') } '*Preview or Apply*'
    Assert-Throws { Invoke-TwoPintCleanup @{ server = 'https://remote.example.test:7281'; mode = 'Preview'; zipFolder = $cleanZips; downloadPath = $cleanStaging } } '*only on the selected DeployR server*'
    Assert-Throws { Invoke-TwoPintCleanup @{ server = $fixture.Server; mode = 'Preview'; zipFolder = 'C:\'; downloadPath = $cleanStaging } } '*absolute ZIP and staging folders*'
    Assert-Throws { Invoke-TwoPintCleanup @{ server = $fixture.Server; mode = 'Preview'; zipFolder = 'zips'; downloadPath = $cleanStaging } } '*absolute ZIP and staging folders*'
    $keptZip = Join-Path $cleanZips 'DeployR-1.0.4.0.zip'
    $notesZip = Join-Path $cleanZips 'notes.zip'
    $guard = Invoke-TwoPintCleanup (& $cleanup 'Apply' @($keptZip, $notesZip, $outside))
    Assert ($guard.deleted.Count -eq 0 -and $guard.skipped.Count -eq 3 -and (Test-Path -LiteralPath $keptZip) -and (Test-Path -LiteralPath $notesZip) -and (Test-Path -LiteralPath $outside)) 'Cleanup deleted a path that was not in the reviewed plan.'
    $allPaths = @($preview.items | ForEach-Object { $_.Path })
    $lockedZip = Join-Path $cleanZips 'DeployR-1.0.1.0.zip'
    $handle = [IO.FileStream]::new($lockedZip, 'Open', 'Read', 'None')
    try { $apply = Invoke-TwoPintCleanup (& $cleanup 'Apply' ($allPaths + $outside)) }
    finally { $handle.Dispose() }
    Assert ($apply.deleted.Count -eq 5 -and $apply.failed.Count -eq 1 -and $apply.failed[0].path -eq $lockedZip -and (Test-Path -LiteralPath $lockedZip) -and (Test-Path -LiteralPath $outside)) 'A locked installer stopped cleanup, was reported as removed, or an unplanned path was touched.'
    Assert ($apply.skipped.Count -eq 1 -and $apply.bytesFreed -eq ($preview.items | Where-Object { $_.Path -in $apply.deleted } | Measure-Object Bytes -Sum).Sum) 'Cleanup did not report skipped items and freed space.'
    $busy = [IO.FileStream]::new((Join-Path $root 'cleanup.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
    try { Assert-Throws { Invoke-TwoPintCleanup (& $cleanup 'Apply' @($lockedZip)) } '*another process*' }
    finally { $busy.Dispose() }
    Assert (Test-Path -LiteralPath $lockedZip) 'Cleanup ran while an upgrade held the lock.'
    $apply = Invoke-TwoPintCleanup (& $cleanup 'Apply' $allPaths)
    Assert ($apply.deleted.Count -eq 1 -and $apply.failed.Count -eq 0 -and $apply.skipped.Count -eq 5 -and -not (Test-Path -LiteralPath $lockedZip)) 'A repeated cleanup did not remove only the item that was still eligible.'
    $remaining = @(Get-ChildItem -LiteralPath $cleanZips -File | ForEach-Object Name)
    Assert ((Join-Sorted $remaining) -eq (Join-Sorted 'DeployR-1.0.3.0.zip', 'DeployR-1.0.4.0.zip', 'DeployR-latest.zip', 'notes.zip', 'readme.txt', 'StifleR-1.0.2.0.zip', 'StifleR-1.0.3.0.zip')) 'Cleanup removed or kept the wrong ZIP files.'
    $remainingStaged = @(Get-ChildItem -LiteralPath (Join-Path $cleanStaging 'DeployR') -Directory | ForEach-Object Name)
    Assert ((Join-Sorted $remainingStaged) -eq (Join-Sorted '1.0.4.0', '1.0.7.0', '1.0.9.0', 'latest') -and (Test-Path -LiteralPath (Join-Path $cleanStaging 'StifleRServer\1.0.3.0'))) 'Cleanup removed or kept the wrong staging folders.'
    Assert (@((Invoke-TwoPintCleanup (& $cleanup 'Preview')).items).Count -eq 0) 'A second preview still found items to remove.'

    # The installed version is kept even when it is older than the two newest versions.
    Reset-Installed
    $cleanZips = Join-Path $root 'cleanup-installed-zips'
    $cleanStaging = Join-Path $root 'cleanup-installed-staging'
    foreach ($version in '1.0.0.9', '1.0.1.0', '1.0.2.0', '1.0.3.0') { $null = New-LocalZip $cleanZips "DeployR-$version.zip" 'DeployR' }
    $null = New-StagedVersion $cleanStaging 'DeployR' '1.0.1.0'
    $preview = Invoke-TwoPintCleanup (& $cleanup 'Preview')
    Assert ((Join-Sorted @($preview.items | ForEach-Object { Split-Path -Leaf $_.Path })) -eq 'DeployR-1.0.0.9.zip') 'Cleanup offered to remove the installed version.'
    Assert ((($preview.kept | ForEach-Object { "$($_.ProductId)=$($_.Versions -join '/')" }) -join ',') -eq 'DeployR=1.0.3.0/1.0.2.0/1.0.1.0') 'Cleanup did not report the installed version as kept.'
    $fixture.Installed = @()
    Assert (@((Invoke-TwoPintCleanup (& $cleanup 'Preview')).items).Count -eq 3) 'Without an installed product, versions older than the two newest were not removable.'
    Write-Host 'PASS: cleanup keeps the installed version'

    # The real worker dispatcher passes the ZIP and Downloads folders through and runs both cleanup modes.
    $workerSource = Split-Path $PSScriptRoot
    $workerText = Get-Content -LiteralPath (Join-Path $workerSource 'CompanionWorker.ps1') -Raw
    Assert (([regex]::Matches($workerText, "'ProductCleanup'")).Count -ge 3) 'ProductCleanup must be registered in the ValidateSet, the session allow-list, and the dispatcher.'
    $workerRoot = Join-Path $root 'worker-copy'
    New-Item -ItemType Directory -Path $workerRoot | Out-Null
    foreach ($name in @('CompanionWorker.ps1', 'CompanionClient.ps1', 'CompanionCommandTrace.ps1', 'CompanionProductUpdates.ps1')) {
        Copy-Item -LiteralPath (Join-Path $workerSource $name) -Destination (Join-Path $workerRoot $name)
    }
    # Overrides are appended to the copy so the real dispatcher runs without a registry, server, or network.
    @'
function Get-TwoPintLocalServerUrl { 'https://local.example.test:7281' }
function Test-TwoPintAdministrator { $true }
function Get-TwoPintInstalledApps { @([pscustomobject]@{ Name = '2Pint Software DeployR'; Version = '1.0.1.0' }) }
function Get-TwoPintRelease { throw 'The release feed is not reachable in this fixture.' }
'@ | Add-Content -LiteralPath (Join-Path $workerRoot 'CompanionProductUpdates.ps1')
    $workerScript = Join-Path $workerRoot 'CompanionWorker.ps1'
    $workerRun = Join-Path $root 'worker-run'
    New-Item -ItemType Directory -Path $workerRun | Out-Null
    $e2eZips = Join-Path $root 'e2e-zips'
    $e2eDownloads = Join-Path $root 'e2e-downloads'
    $e2eStaging = Join-Path $root 'e2e-staging'
    New-Item -ItemType Directory -Path $e2eStaging | Out-Null
    $null = New-LocalZip $e2eDownloads 'DeployR-1.0.3.0 (1).zip' 'DeployR'
    @{ server = 'https://local.example.test:7281'; includePreview = $false; zipFolder = $e2eZips; downloadsFolder = $e2eDownloads } |
        ConvertTo-Json | Set-Content -LiteralPath (Join-Path $workerRun 'request.json')
    & $workerScript -Action ProductStatus -WorkDirectory $workerRun -ConnectionPasscode ''
    $e2e = Get-Content -LiteralPath (Join-Path $workerRun 'result.json') -Raw | ConvertFrom-Json
    $row = $e2e.products | Where-Object Id -EQ 'DeployR'
    Assert ($row.Source -eq 'Local ZIP' -and $row.AvailableVersion -eq '1.0.3.0' -and $row.CanUpgrade -and $row.ZipNote -like 'Copied*' -and
        (Test-Path -LiteralPath (Join-Path $e2eZips 'DeployR-1.0.3.0.zip'))) 'The worker did not pass the ZIP and Downloads folders to the status check.'
    foreach ($version in '1.0.2.0', '1.0.1.9') { $null = New-LocalZip $e2eZips "DeployR-$version.zip" 'DeployR' }
    $cleanRequest = @{ server = 'https://local.example.test:7281'; mode = 'Preview'; zipFolder = $e2eZips; downloadPath = $e2eStaging; lockPath = (Join-Path $root 'e2e.lock'); confirmedPaths = @() }
    $cleanRequest | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $workerRun 'request.json')
    & $workerScript -Action ProductCleanup -WorkDirectory $workerRun -ConnectionPasscode ''
    $e2e = Get-Content -LiteralPath (Join-Path $workerRun 'result.json') -Raw | ConvertFrom-Json
    Assert ($e2e.mode -eq 'Preview' -and @($e2e.items).Count -eq 1 -and (Split-Path -Leaf $e2e.items[0].Path) -eq 'DeployR-1.0.1.9.zip') 'The worker cleanup preview did not select the oldest ZIP.'
    $cleanRequest.mode = 'Apply'
    $cleanRequest.confirmedPaths = @($e2e.items | ForEach-Object { $_.Path })
    $cleanRequest | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $workerRun 'request.json')
    & $workerScript -Action ProductCleanup -WorkDirectory $workerRun -ConnectionPasscode ''
    $e2e = Get-Content -LiteralPath (Join-Path $workerRun 'result.json') -Raw | ConvertFrom-Json
    Assert ($e2e.mode -eq 'Apply' -and @($e2e.deleted).Count -eq 1 -and -not (Test-Path -LiteralPath (Join-Path $e2eZips 'DeployR-1.0.1.9.zip')) -and
        (Test-Path -LiteralPath (Join-Path $e2eZips 'DeployR-1.0.3.0.zip'))) 'The worker cleanup did not remove only the confirmed old ZIP.'
    Write-Host 'PASS: local ZIP source selection and offline use, Downloads import, ZIP upgrade safety checks, mixed sources, keep-two-versions cleanup, and worker dispatch'
}
finally { Remove-Item -LiteralPath $root -Recurse -Force }
