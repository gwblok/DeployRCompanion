#Requires -Version 7.0

<#
.SYNOPSIS
    Tests local product discovery and upgrades without contacting a server or running installers.
.DESCRIPTION
    Uses isolated ZIP fixtures and mocked registry inventory, HTTP, signatures, MSI metadata,
    and installer execution. Checks channel policy, local/admin gates, checksums, installed-only
    StifleR-first sequencing, stale checks, failure/reboot handling, and registry verification.
.EXAMPLE
    pwsh -NoProfile -File .\Tests\ProductUpdates.Tests.ps1
.NOTES
    Author: Copilot
    Created: 2026-12-14
    Change History:
    2026-12-14 - Add isolated product-release and installer-orchestration coverage.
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
}
function Get-TwoPintLocalServerUrl { $fixture.Server }
function Test-TwoPintAdministrator { $fixture.Admin }
function Get-TwoPintInstalledApps { $fixture.Installed }
function Write-Activity([string]$Message) { Add-Content -LiteralPath (Join-Path $root 'activity.log') -Value $Message }
function Invoke-RestMethod {
    param([string]$Uri, $TimeoutSec, $MaximumRedirection)
    Assert ($Uri.StartsWith('https://releases.2pintsoftware.com/') -and $MaximumRedirection -eq 0) 'Unsafe metadata request.'
    $fixture.Http++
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
    $id = if ($Uri -like '*/stifler/*') { 'StifleRServer' } else { 'DeployR' }
    $path = $fixture.Packages[$id]
    if ($OutFile) { Copy-Item -LiteralPath $path -Destination $OutFile; return }
    $hash = if ($fixture.BadHash) { '0' * 64 } else { (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash }
    $prefix = if ($id -eq 'DeployR') { 'DeployR' } else { 'StifleR' }
    return @{ Content = [Text.Encoding]::UTF8.GetBytes("$hash  $prefix-1.0.2.0.zip") }
}
function Get-TwoPintMsiInfo {
    param([string]$Path)
    $name = switch ([IO.Path]::GetFileName($Path)) {
        'server.msi' { 'StifleR Server' }
        'dashboard.msi' { 'StifleR Dashboards' }
        'actionhub.msi' { 'StifleR ActionHub' }
        'deployr.msi' { 'DeployR' }
        default { throw "Unexpected fixture MSI: $Path" }
    }
    return [pscustomobject]@{ ProductName = $name; ProductVersion = $fixture.ReleaseVersion; Manufacturer = '2Pint Software AB' }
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
    if ($fixture.ExitCode -eq 0 -and $fixture.VerifyInstall) {
        foreach ($app in $fixture.Installed | Where-Object { $_.Name -like "*$($metadata.ProductName)" }) {
            $app.Version = $metadata.ProductVersion
        }
    }
    return $fixture.ExitCode
}
function New-UpgradeRequest {
    $status = @(Get-TwoPintProductStatus $fixture.Server $false)
    @{
        server = $fixture.Server; includePreview = $false; downloadPath = (Join-Path $root 'downloads')
        lockPath = (Join-Path $root 'upgrade.lock')
        expected = @($status | Sort-Object Id | ForEach-Object {
            @{ id = $_.Id; version = $_.AvailableVersion; channel = $_.Channel; installedState = $_.InstalledState }
        })
    }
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
        $files = if ($id -eq 'DeployR') { @('deployr.msi') } else { @('server.msi', 'dashboard.msi', 'actionhub.msi') }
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
    $request = New-UpgradeRequest
    $fixture.BadHash = $true
    Assert-Throws { Invoke-TwoPintUpgrade $request } '*SHA256 validation*'
    Assert ($fixture.Calls.Count -eq 0) 'A corrupt ZIP ran an installer.'
    $fixture.BadHash = $false
    $fixture.BadSignature = $true
    Assert-Throws { Invoke-TwoPintUpgrade $request } '*publisher signature*'
    Assert ($fixture.Calls.Count -eq 0) 'An untrusted MSI ran.'
    $fixture.BadSignature = $false
    $result = Invoke-TwoPintUpgrade $request
    Assert (-not $result.rebootRequired -and ($fixture.Calls -join ',') -eq 'StifleR Server,StifleR Dashboards,DeployR') 'Installed-only StifleR-first sequence was not preserved.'
    Assert (@(Get-TwoPintProductStatus $fixture.Server $false | Where-Object CanUpgrade).Count -eq 0) 'Successful installs were not verified.'
    Reset-Installed
    $request = New-UpgradeRequest
    $fixture.ExitCode = 1603
    Assert-Throws { Invoke-TwoPintUpgrade $request } '*exit code 1603*'
    Assert ($fixture.Calls.Count -eq 1) 'A failed StifleR install did not stop subsequent installs.'
    Reset-Installed
    $request = New-UpgradeRequest
    $fixture.ExitCode = 3010
    $result = Invoke-TwoPintUpgrade $request
    Assert ($result.rebootRequired -and $fixture.Calls.Count -eq 1) 'Reboot-required result did not stop remaining installers.'
    Reset-Installed
    $request = New-UpgradeRequest
    $fixture.VerifyInstall = $false
    Assert-Throws { Invoke-TwoPintUpgrade $request } '*could not be verified*'
    Assert ($fixture.Calls.Count -eq 1) 'Unverified install was treated as successful.'
    $fixture.Installed = @()
    Assert (@(Get-TwoPintProductStatus $fixture.Server $false | Where-Object CanUpgrade).Count -eq 0) 'Missing products were offered for installation.'
    $fixture.Installed = @([pscustomobject]@{ Name = 'StifleR Dashboards'; Version = '1.0.1.0' })
    $standalone = @(Get-TwoPintProductStatus $fixture.Server $false)[0]
    Assert (-not $standalone.CanUpgrade -and $standalone.Components.Count -eq 1) 'Standalone components were not reported safely without inferring their version from the server bundle.'
    Write-Host 'PASS: MSI metadata, local/admin gates, stable/preview feeds, binary checksums/signatures, stale selections, installed-only sequencing, failures, reboots, and registry verification'
}
finally { Remove-Item -LiteralPath $root -Recurse -Force }
