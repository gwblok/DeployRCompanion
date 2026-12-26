#Requires -Version 7.0

<#
.SYNOPSIS
    Tests WinPE vendor parsing and guarded DeployR publishing without network access.
.DESCRIPTION
    Exercises official-source parsers, redirect allowlists, safe archive paths, and
    create/append/overwrite/stale publication flows against mocked DeployR commands.
    No real server, vendor download, HP executable, or installer is used.
.EXAMPLE
    pwsh -NoProfile -File .\Tests\WinPEDriver.Tests.ps1
.NOTES
    Author: Copilot
    Created: 2026-12-15
    Change History:
    2026-12-17 - Cover HP dates without leading zeros and Panasonic versions taken from the selected ZIP link.
    2026-12-17 - Cover the read-only HP, Dell and Panasonic server status scan.
    2026-12-16 - Cover HP extraction exit codes and driver-tree validation.
    2026-12-16 - Exercise elevated remote worker preparation gating and publishing with local scratch files.
    2026-12-15 - Cover WinPE vendor discovery parsers and guarded publish decisions.
#>

[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$scriptRoot = Split-Path $PSScriptRoot
. (Join-Path $scriptRoot 'CompanionWinPEDrivers.ps1')
$fixtureRoot = Join-Path $PSScriptRoot ".WinPEDriverTests-$([guid]::NewGuid().ToString('N'))"
$driverFolder = Join-Path $fixtureRoot 'drivers'
$imagePath = Join-Path $fixtureRoot 'capture.wim'
$global:WinPEDriverTestState = $null

function Assert-Test {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

function Assert-Throws {
    param([scriptblock]$ScriptBlock, [string]$ExpectedText)
    try { & $ScriptBlock }
    catch {
        if ($_.Exception.Message -like "*$ExpectedText*") { return }
        throw "Expected error containing '$ExpectedText', got: $($_.Exception.Message)"
    }
    throw "Expected an error containing '$ExpectedText'."
}

function Copy-TestObject {
    param([AllowNull()][object]$Value)
    if ($null -eq $Value) { return $null }
    return ($Value | ConvertTo-Json -Depth 30 | ConvertFrom-Json)
}

function New-TestZip {
    param([string]$Path, [string[]]$Entries)
    Add-Type -AssemblyName System.IO.Compression -ErrorAction Stop
    Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop
    $archive = [IO.Compression.ZipFile]::Open($Path, [IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($name in $Entries) {
            $entry = $archive.CreateEntry($name)
            if (-not $name.EndsWith('/')) {
                $stream = $entry.Open()
                try {
                    $bytes = [Text.Encoding]::UTF8.GetBytes('fixture')
                    $stream.Write($bytes, 0, $bytes.Length)
                }
                finally { $stream.Dispose() }
            }
        }
    }
    finally { $archive.Dispose() }
}

function global:New-WindowsImage {
    param([string]$CapturePath, [string]$ImagePath, [string]$Name, [string]$ErrorAction)
    $global:WinPEDriverTestState.captures++
    [IO.File]::WriteAllText($ImagePath, 'mock precompressed WIM')
    if ($global:WinPEDriverTestState.mutateDuringCapture) {
        $global:WinPEDriverTestState.item.versions[0].hash = 'changed-after-check'
        $global:WinPEDriverTestState.item.versions[0].lastModifiedDate = 'changed-after-check'
        $global:WinPEDriverTestState.mutateDuringCapture = $false
    }
}

function global:Get-AuthenticodeSignature {
    param([string]$LiteralPath, [string]$ErrorAction)
    $certificate = [pscustomobject]@{ Publisher = $global:WinPEPublisher }
    $certificate | Add-Member -MemberType ScriptMethod -Name GetNameInfo -Value { param($nameType, $forIssuer) $this.Publisher }
    return [pscustomobject]@{ Status = $global:WinPESignatureStatus; SignerCertificate = $certificate }
}

function global:Get-DeployRMetadata {
    param([string]$Type, [string]$Id, [int]$Version, [string]$ErrorAction)
    $state = $global:WinPEDriverTestState
    if ($Type -eq 'StepDefinition') { return }
    if ($Type -eq 'ContentItem') {
        if ($Id) {
            $byId = @($state.items | Where-Object { [string]$_.id -eq $Id } | Select-Object -First 1)
            if ($byId.Count) { return Copy-TestObject $byId[0] }
            if ($null -eq $state.item -or [string]$state.item.id -ne $Id) { return }
            return Copy-TestObject $state.item
        }
        $state.lists++
        if ($state.items.Count) { return @($state.items | ForEach-Object { Copy-TestObject $_ }) }
        if ($null -eq $state.item) { return }
        return Copy-TestObject $state.item
    }
    if ($Type -eq 'ContentItemVersion') {
        if ($null -eq $state.item) { return }
        $match = @($state.item.versions | Where-Object { [int]$_.versionNo -eq $Version } | Select-Object -First 1)
        if ($match.Count) { return Copy-TestObject $match[0] }
        return
    }
    throw "Unexpected metadata type '$Type'."
}

function global:New-DeployRContentItem {
    param([string]$Name, [string]$Description, [string]$Type, [string]$Purpose, [string]$ErrorAction)
    $state = $global:WinPEDriverTestState
    $state.writes.Add('create-item')
    $state.item = [pscustomobject]@{
        id = [guid]::NewGuid().ToString()
        name = $Name
        description = $Description
        contentItemType = 'Folder'
        contentItemPurpose = 'Drivers'
        tags = @()
        lastModifiedDate = '2026-12-15T00:00:00Z'
        versions = @()
    }
    return Copy-TestObject $state.item
}

function global:New-DeployRContentItemVersion {
    param([string]$ContentItemId, [string]$Description, [string]$DriverManufacturer, [string]$DriverModel, [string]$ErrorAction)
    $state = $global:WinPEDriverTestState
    $state.writes.Add('create-version')
    $next = 1
    if ($state.item.versions.Count) { $next = 1 + [int](($state.item.versions | Measure-Object versionNo -Maximum).Maximum) }
    $version = [pscustomobject]@{
        id = [guid]::NewGuid().ToString()
        contentItemId = $ContentItemId
        versionNo = $next
        hash = ''
        contentSize = 0
        status = 'In_Development'
        description = $Description
        driverManufacturer = $DriverManufacturer
        driverModel = $DriverModel
        lastModifiedDate = '2026-12-15T00:00:00Z'
        tags = @()
        installationCommandLine = ''
    }
    $state.item.versions = @($state.item.versions) + $version
    return Copy-TestObject $version
}

function global:Invoke-DeployRRestMethod {
    param([string]$RelativeUri, [string]$Method, [hashtable]$Form, [string]$ErrorAction)
    $state = $global:WinPEDriverTestState
    if ($Method -ne 'POST' -or $RelativeUri -notmatch '/Upload\?precompressed=true$' -or
        $Form.files.Count -ne 1 -or $Form.files[0].Length -le 0) {
        throw 'Invalid mocked precompressed upload.'
    }
    $state.writes.Add('upload')
    $number = [int]([regex]::Match($RelativeUri, '/Versions/(?<number>\d+)/Upload').Groups['number'].Value)
    $version = $state.item.versions | Where-Object { [int]$_.versionNo -eq $number } | Select-Object -First 1
    $version.contentSize = 1024
    $version.hash = 'uploaded-hash'
}

function global:Set-DeployRMetadata {
    param([string]$Type, [object]$Object, [string]$ErrorAction)
    if ($Type -eq 'ContentItem') {
        $global:WinPEDriverTestState.writes.Add('set-item')
        $global:WinPEDriverTestState.item.description = $Object.description
        $global:WinPEDriverTestState.item.tags = @($Object.tags)
        return
    }
    if ($Type -ne 'ContentItemVersion') { throw "Unexpected metadata update type '$Type'." }
    $global:WinPEDriverTestState.writes.Add('set-version')
    for ($index = 0; $index -lt $global:WinPEDriverTestState.item.versions.Count; $index++) {
        if ([int]$global:WinPEDriverTestState.item.versions[$index].versionNo -eq [int]$Object.versionNo) {
            $global:WinPEDriverTestState.item.versions[$index] = Copy-TestObject $Object
            return
        }
    }
    throw 'The mocked version to update was not found.'
}

function New-TestVersion {
    param([int]$Number, [string[]]$Tags, [string]$Status = 'Active')
    return [pscustomobject]@{
        id = [guid]::NewGuid().ToString()
        contentItemId = 'c03fe1a0-0143-4f15-9d4c-9e015581fc04'
        versionNo = $Number
        hash = "hash-$Number"
        contentSize = 1000
        status = $Status
        description = "Previous version $Number"
        driverManufacturer = 'HP'
        driverModel = 'WinPE'
        lastModifiedDate = "2026-12-1$Number"
        tags = @($Tags)
        installationCommandLine = ''
    }
}

function Set-TestState {
    param([AllowNull()][object]$Item)
    $global:WinPEDriverTestState = @{
        item = $Item
        items = @()
        writes = [Collections.Generic.List[string]]::new()
        captures = 0
        lists = 0
        mutateDuringCapture = $false
    }
}

function Invoke-TestPublish {
    param([bool]$CreateNewVersion, [string]$ExistingId, [int]$ExpectedVersion, [string]$ExpectedStateToken)
    return Invoke-WinPEDriverPublish -Make HP -Folder $driverFolder -Fingerprint $script:fingerprint `
        -Version '3.40' -SourceUrl 'https://ftp.ext.hp.com/pub/softpaq/sp173001-173500/sp173204.exe' `
        -ExistingId $ExistingId -ExpectedVersion $ExpectedVersion -ExpectedStateToken $ExpectedStateToken `
        -CreateNewVersion $CreateNewVersion -ImagePath $imagePath
}

try {
    $null = New-Item -ItemType Directory -Path $fixtureRoot -ErrorAction Stop
    $hpHtml = @'
<table>
<tr><td>WinPE 10/11</td><td>3.40</td><td>sp173204</td><td>06/22/2026</td><td><a href="https://ftp.ext.hp.com/pub/softpaq/sp173001-173500/sp173204.exe">sp173204</a></td></tr>
<tr><td>WinPE 10/11</td><td>3.30</td><td>sp172442</td><td>04/30/2026</td><td><a href="https://ftp.ext.hp.com/pub/softpaq/sp172001-172500/sp172442.exe">sp172442</a></td></tr>
<tr><td>WinPE 5</td><td>1.03</td><td>sp71912</td><td>09/14/2015</td><td><a href="https://ftp.hp.com/pub/softpaq/sp71501-72000/sp71912.exe">sp71912</a></td></tr>
</table>
'@
    $hp = Get-WinPEDriverHpSourceFromHtml -Html $hpHtml
    Assert-Test ($hp.version -eq '3.40' -and $hp.fileName -eq 'sp173204.exe') 'HP latest WinPE row parsing failed.'
    $hpShortDateHtml = @'
<table>
<tr><td>WinPE 10/11</td><td>3.50</td><td>sp173999</td><td>6/2/2026</td><td><a href="https://ftp.ext.hp.com/pub/softpaq/sp173501-174000/sp173999.exe">sp173999</a></td></tr>
<tr><td>WinPE 10/11</td><td>3.60</td><td>sp173100</td><td>05/30/2026</td><td><a href="https://ftp.ext.hp.com/pub/softpaq/sp173001-173500/sp173100.exe">sp173100</a></td></tr>
</table>
'@
    $hp = Get-WinPEDriverHpSourceFromHtml -Html $hpShortDateHtml
    Assert-Test ($hp.version -eq '3.50' -and $hp.fileName -eq 'sp173999.exe') 'HP date without leading zeros was not parsed as the newest release.'
    Assert-Throws { Get-WinPEDriverHpSourceFromHtml -Html ($hpShortDateHtml -replace '6/2/2026', '13/45/2026') } 'unrecognized release date'
    Write-Host 'PASS: HP release dates without leading zeros are parsed and invalid dates are rejected'

    $dellXml = @'
<DriverPackCatalog>
  <DriverPackage type="winpe" releaseID="A10" dateTime="2025-01-01T00:00:00" path="FOLDER100/DRVRPKG/A10/CAB/WinPE.cab">
    <SupportedOperatingSystems><OperatingSystem osCode="winpe11x" osArch="x64" /></SupportedOperatingSystems>
  </DriverPackage>
  <DriverPackage type="winpe" releaseID="A11" dateTime="2026-02-01T00:00:00" path="FOLDER101/DRVRPKG/A11/CAB/WinPE.cab">
    <SupportedOperatingSystems><OperatingSystem osCode="winpe11x" osArch="x64" /></SupportedOperatingSystems>
  </DriverPackage>
  <DriverPackage type="winpe" releaseID="A99" dateTime="2026-12-01T00:00:00" path="bad/WinPE.cab">
    <SupportedOperatingSystems><OperatingSystem osCode="winpe11x" osArch="x86" /></SupportedOperatingSystems>
  </DriverPackage>
</DriverPackCatalog>
'@
    $dell = Get-WinPEDriverDellSourceFromXml -CatalogXml $dellXml
    Assert-Test ($dell.version -eq 'A11' -and $dell.sourceUrl -eq 'https://downloads.dell.com/FOLDER101/DRVRPKG/A11/CAB/WinPE.cab') 'Dell latest WinPE x64 package selection failed.'

    $panasonicHtml = @'
<table><tr><td>Windows PE Driver Pack</td><td>V6.00</td></tr></table>
<a href="https://pc-dl.panasonic.co.jp/public/soft_first/driver_packages/winpe/WinPE_DriverPack_V6.zip">Download</a>
'@
    $panasonic = Get-WinPEDriverPanasonicSourceFromHtml -Html $panasonicHtml
    Assert-Test ($panasonic.version -eq 'V6.00' -and $panasonic.fileName -eq 'WinPE_DriverPack_V6.zip') 'Panasonic live version and archive parsing failed.'
    $panasonicHtml = @'
<p>Requires BIOS V1.00 or later.</p>
<table><tr><td>Windows PE Driver Pack</td><td>V2.05</td></tr></table>
<a href="https://pc-dl.panasonic.co.jp/public/soft_first/driver_packages/winpe/WinPE_DriverPack_V2.05.zip">Download</a>
'@
    $panasonic = Get-WinPEDriverPanasonicSourceFromHtml -Html $panasonicHtml
    Assert-Test ($panasonic.version -eq 'V2.05') 'Panasonic version was taken from unrelated page text instead of the selected ZIP.'
    $panasonic = Get-WinPEDriverPanasonicSourceFromHtml -Html ($panasonicHtml -replace 'WinPE_DriverPack_V2\.05\.zip', 'WinPE_DriverPack_Latest.zip')
    Assert-Test ($panasonic.version -eq 'V1.00') 'Panasonic page-text fallback changed for a ZIP name without a version.'
    Write-Host 'PASS: Panasonic version comes from the selected ZIP link'
    $null = Assert-WinPEDriverVendorUri -Uri 'https://dl-pc-support.connect.panasonic.com/package.zip' -Make Panasonic
    Assert-Throws { Assert-WinPEDriverVendorUri -Uri 'https://evil.example/package.zip' -Make Panasonic } 'unapproved host'
    Assert-Throws { Assert-WinPEDriverVendorUri -Uri 'http://ftp.ext.hp.com/package.exe' -Make HP } 'HTTPS'
    $global:WinPEPublisher = 'HP Inc.'
    $global:WinPESignatureStatus = [Management.Automation.SignatureStatus]::Valid
    Test-WinPEDriverHpSignature -SoftPaqPath 'fixture.exe'
    $global:WinPEPublisher = 'Not HP Inc. Software'
    Assert-Throws { Test-WinPEDriverHpSignature -SoftPaqPath 'fixture.exe' } 'signature is not valid and signed by HP'
    $global:WinPEPublisher = 'HP Inc.'
    $global:WinPESignatureStatus = [Management.Automation.SignatureStatus]::NotSigned
    Assert-Throws { Test-WinPEDriverHpSignature -SoftPaqPath 'fixture.exe' } 'signature is not valid and signed by HP'
    Assert-Throws { Test-WinPEDriverArchivePath -Path '../escape.inf' } 'Unsafe archive'
    Assert-Throws { Get-WinPEDriverCabEntries -Listing "winpe/safe.inf`nwinpe/../../escape.inf" } 'Unsafe archive'
    Assert-Test (@(Get-WinPEDriverCabEntries -Listing "winpe/x64/driver.inf").Count -eq 1) 'Valid nested CAB paths were rejected.'
    Assert-Test ((Test-WinPEDriverArchivePath -Path 'drivers/' -Directory) -eq 'drivers') 'Normal ZIP directory entries were rejected.'
    $safeZip = Join-Path $fixtureRoot 'safe-pack.zip'
    New-TestZip -Path $safeZip -Entries @('drivers/', 'drivers/net.inf', 'drivers/net.sys')
    $safeExtracted = Join-Path $fixtureRoot 'safe-extracted'
    Expand-WinPEDriverZip -ZipPath $safeZip -DestinationPath $safeExtracted
    Assert-Test (Test-Path -LiteralPath (Join-Path $safeExtracted 'drivers\net.inf') -PathType Leaf) 'Safe ZIP extraction did not preserve the driver layout.'
    $unsafeZip = Join-Path $fixtureRoot 'unsafe-pack.zip'
    New-TestZip -Path $unsafeZip -Entries @('../escaped.inf')
    $unsafeExtracted = Join-Path $fixtureRoot 'unsafe-extracted'
    Assert-Throws { Expand-WinPEDriverZip -ZipPath $unsafeZip -DestinationPath $unsafeExtracted } 'Unsafe archive'
    Assert-Test (-not (Test-Path -LiteralPath $unsafeExtracted)) 'Unsafe ZIP extraction created a destination.'
    Write-Host 'PASS: vendor discovery parsing, HTTPS vendor allowlists, and archive path validation'

    $null = New-Item -ItemType Directory -Path $driverFolder -Force
    [IO.File]::WriteAllText((Join-Path $driverFolder 'net.inf'), 'fixture INF')
    [IO.File]::WriteAllText((Join-Path $driverFolder 'net.sys'), 'fixture driver')
    $script:fingerprint = Get-WinPEDriverFingerprint -Folder $driverFolder
    $contentName = Get-WinPEDriverContentName -Make HP
    $driverStorageRoot = Join-Path $fixtureRoot 'SourceRepo\DriverPacks'
    $durableTestFolder = Join-Path $driverStorageRoot "X64\WinPE\HP\WinPE-fixture-$script:fingerprint"
    $null = New-Item -ItemType Directory -Path $durableTestFolder -Force
    $publishTemp = New-WinPEDriverPublishTemporaryDirectory -Folder $durableTestFolder
    Assert-Test ((Split-Path -Parent $publishTemp) -eq (Join-Path $fixtureRoot 'SourceRepo\Temp') -and
        [IO.Path]::GetFileName($publishTemp) -match '^[a-f0-9]{32}$') 'Publish temporary files were not staged in the sibling Temp directory.'
    Assert-Throws { Assert-WinPEDriverStorageRoot -StorageRoot (Join-Path $fixtureRoot 'wrong-root') } 'resolved local DriverPacks directory'
    $junctionTarget = Join-Path $fixtureRoot 'junction-target'
    $null = New-Item -ItemType Directory -Path (Join-Path $junctionTarget 'pack') -Force
    $junction = Join-Path $driverStorageRoot 'X64\WinPE\Panasonic'
    $null = New-Item -ItemType Junction -Path $junction -Target $junctionTarget
    Assert-Throws { New-WinPEDriverPublishTemporaryDirectory -Folder (Join-Path $junction 'pack') } 'symbolic link, or junction'

    $principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
    if ($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        $worker = Join-Path $scriptRoot 'CompanionWorker.ps1'
        $workerRun = Join-Path $fixtureRoot 'remote-worker'
        $null = New-Item -ItemType Directory -Path $workerRun
        $remoteServer = 'https://remote.example.test:7281'
        @{ server = $remoteServer; make = 'HP'; storageRoot = (Join-Path $fixtureRoot 'wrong-root') } |
            ConvertTo-Json | Set-Content (Join-Path $workerRun 'request.json')
        Assert-Throws { & $worker -Action WinPEDriverPrepare -WorkDirectory $workerRun -Session @{} } 'resolved local DriverPacks directory'
        $mockModule = Join-Path $fixtureRoot 'MockDeployR.psm1'
        '# Fixture session is already connected.' | Set-Content -LiteralPath $mockModule
        $remoteSession = @{ server = $remoteServer; modulePath = $mockModule }
        $remoteRoot = Join-Path $fixtureRoot "ProgramData\DeployRCompanion\Temp\WinPE-$([guid]::NewGuid().ToString('N'))"
        $remoteFolder = Join-Path $remoteRoot "DriverPacks\X64\WinPE\HP\WinPE-fixture-$script:fingerprint"
        $null = New-Item -ItemType Directory -Path $remoteFolder -Force
        Copy-Item -LiteralPath (Join-Path $driverFolder 'net.inf'), (Join-Path $driverFolder 'net.sys') -Destination $remoteFolder
        Set-TestState -Item $null
        $remoteRequest = @{ server = $remoteServer; modulePath = $mockModule; make = 'HP'; folder = $remoteFolder
            fingerprint = $script:fingerprint; version = '3.40'; sourceUrl = 'https://ftp.ext.hp.com/pub/softpaq/sp173001-173500/sp173204.exe'
            existingId = ''; expectedVersion = 0; createNewVersion = $true }
        $remoteRequest | ConvertTo-Json | Set-Content (Join-Path $workerRun 'request.json')
        & $worker -Action WinPEDriverCheck -WorkDirectory $workerRun -Session $remoteSession -ConnectionPasscode 'fixture'
        $remoteCheck = Get-Content (Join-Path $workerRun 'result.json') -Raw | ConvertFrom-Json
        $remoteRequest.expectedStateToken = $remoteCheck.stateToken
        $remoteRequest | ConvertTo-Json | Set-Content (Join-Path $workerRun 'request.json')
        & $worker -Action WinPEDriverPublish -WorkDirectory $workerRun -Session $remoteSession -ConnectionPasscode 'fixture'
        $remoteResult = Get-Content (Join-Path $workerRun 'result.json') -Raw | ConvertFrom-Json
        Assert-Test ($remoteResult.status -eq 'Active' -and $remoteResult.version -eq 1 -and
            $global:WinPEDriverTestState.writes -contains 'upload' -and
            @(Get-ChildItem -LiteralPath (Join-Path $remoteRoot 'Temp') -Force).Count -eq 0) `
            'Remote worker did not publish the locally staged WIM or clean its temporary capture.'
        Write-Host 'PASS: remote worker uses local scratch and the authenticated DeployR publishing flow'
    }
    else { Write-Host 'SKIP: remote worker publishing requires an elevated test session' }

    Set-TestState -Item $null
    $check = Get-WinPEDriverPublishCheck -Make HP
    Assert-Test (-not $check.id -and $check.latestVersion -eq 0 -and $check.stateToken.Length -eq 64) 'Missing item state check did not return a stable state token.'
    $created = Invoke-TestPublish -CreateNewVersion $false -ExistingId '' -ExpectedVersion 0 -ExpectedStateToken $check.stateToken
    Assert-Test ($created.version -eq 1 -and $created.status -eq 'Active' -and
        $global:WinPEDriverTestState.item.name -eq $contentName -and
        $global:WinPEDriverTestState.item.contentItemPurpose -eq 'Drivers') 'Create did not make a DriverPack item and Active initial version.'
    Assert-Test ($global:WinPEDriverTestState.item.versions[0].driverManufacturer -eq 'HP' -and
        $global:WinPEDriverTestState.item.versions[0].driverModel -eq 'WinPE') 'Created version manufacturer/model metadata is incorrect.'
    Assert-Test (($global:WinPEDriverTestState.item.tags -join ',') -eq 'HP,WinPE,x64' -and
        ($global:WinPEDriverTestState.item.versions[0].tags -join ',') -eq 'HP,WinPE,x64' -and
        $global:WinPEDriverTestState.item.description -eq 'Windows PE x64 drivers for HP computers. Generated by DeployR Companion.') 'A new driver pack was not described and tagged by manufacturer.'
    foreach ($make in 'HP', 'Dell', 'Panasonic', 'Lenovo') {
        $metadata = Get-WinPEDriverItemMetadata -Make $make
        Assert-Test (($metadata.tags -join ',') -ceq "$make,WinPE,x64" -and $metadata.description -clike "*$make*" -and $metadata.description.Length -le 250) "The $make description or tags are wrong."
    }
    Write-Host 'PASS: create and verify Active WinPE driver pack'

    $item = Copy-TestObject $global:WinPEDriverTestState.item
    $item.tags = @('existing-item-tag', 'winpe')
    $item.description = 'Written by hand'
    $item.versions = @(
        (New-TestVersion -Number 1 -Tags @('old-v1'))
        (New-TestVersion -Number 2 -Tags @('keep-v2', 'production') -Status 'In_Development')
    )
    $item.versions[1].contentItemId = $item.id
    $item.versions[0].contentItemId = $item.id
    Set-TestState -Item $item
    $check = Get-WinPEDriverPublishCheck -Make HP
    Assert-Test ($check.latestVersion -eq 2) 'Check did not report the highest version.'
    $appended = Invoke-TestPublish -CreateNewVersion $true -ExistingId $check.id -ExpectedVersion $check.latestVersion -ExpectedStateToken $check.stateToken
    Assert-Test ($appended.version -eq 3 -and $global:WinPEDriverTestState.item.versions[1].tags -contains 'production' -and
        $global:WinPEDriverTestState.item.tags -contains 'existing-item-tag') 'Append did not preserve existing item/version tags.'
    Assert-Test ($global:WinPEDriverTestState.item.description -eq 'Written by hand' -and $global:WinPEDriverTestState.item.tags.Count -eq 4 -and
        $global:WinPEDriverTestState.item.tags -contains 'HP' -and ($global:WinPEDriverTestState.item.versions[2].tags -join ',') -eq 'HP,WinPE,x64' -and
        ($global:WinPEDriverTestState.item.versions[0].tags -join ',') -eq 'old-v1') 'Append replaced a hand-written description, repeated a tag, or changed another version.'
    Write-Host 'PASS: append version and preserve tags'

    $item = Copy-TestObject $global:WinPEDriverTestState.item
    $item.description = 'Generated by DeployR Companion from the official HP WinPE x64 driver pack.'
    $item.versions[0].tags = @('old-v1')
    $item.versions[1].tags = @('latest-tag')
    $item.versions[2].tags = @('newest-tag')
    Set-TestState -Item $item
    $check = Get-WinPEDriverPublishCheck -Make HP
    $overwritten = Invoke-TestPublish -CreateNewVersion $false -ExistingId $check.id -ExpectedVersion $check.latestVersion -ExpectedStateToken $check.stateToken
    Assert-Test ($overwritten.version -eq 3 -and $global:WinPEDriverTestState.item.versions[2].tags -contains 'newest-tag' -and
        [string]$global:WinPEDriverTestState.item.versions[2].status -in @('0', 'Active') -and
        $global:WinPEDriverTestState.item.versions[1].status -eq 'In_Development') 'Overwrite did not target only the latest version or preserve its tags.'
    Assert-Test ($global:WinPEDriverTestState.item.description -like 'Windows PE x64 drivers for HP*' -and
        @($global:WinPEDriverTestState.writes | Where-Object { $_ -eq 'set-item' }).Count -eq 1) 'The earlier Companion description was not replaced.'
    Write-Host 'PASS: overwrite latest version and preserve tags'

    $check = Get-WinPEDriverPublishCheck -Make HP
    $global:WinPEDriverTestState.mutateDuringCapture = $true
    $writesBefore = $global:WinPEDriverTestState.writes.Count
    Assert-Throws {
        Invoke-TestPublish -CreateNewVersion $false -ExistingId $check.id -ExpectedVersion $check.latestVersion -ExpectedStateToken $check.stateToken
    } 'state changed after preparation'
    Assert-Test ($global:WinPEDriverTestState.writes.Count -eq $writesBefore) 'A stale overwrite made a DeployR write.'
    Write-Host 'PASS: stale state-token rejection before server writes'

    $numericPurpose = Copy-TestObject $global:WinPEDriverTestState.item
    $numericPurpose.contentItemPurpose = 2
    Set-TestState -Item $numericPurpose
    Assert-Test ((Get-WinPEDriverPublishCheck -Make HP).id -eq $numericPurpose.id) 'The DeployR.Utility DriverPack enum value was rejected.'

    $wrongType = Copy-TestObject $global:WinPEDriverTestState.item
    $wrongType.contentItemPurpose = 'Application'
    Set-TestState -Item $wrongType
    Assert-Throws { Get-WinPEDriverPublishCheck -Make HP } 'not the expected folder-type DriverPack'

    $duplicate = Copy-TestObject $wrongType
    $duplicate.id = [guid]::NewGuid().ToString()
    $global:WinPEDriverTestState.items = @($wrongType, $duplicate)
    Assert-Throws { Get-WinPEDriverPublishCheck -Make HP } 'Duplicate DeployR content items'
    Write-Host 'PASS: reject wrong item type and duplicate named items'

    function New-StatusItem {
        param([string]$Make, [object[]]$Versions, [string]$Purpose = 'DriverPack')
        return [pscustomobject]@{
            id = [guid]::NewGuid().ToString(); name = "Driver Pack - $Make - WinPE"
            contentItemType = 'Folder'; contentItemPurpose = $Purpose; tags = @(); versions = @($Versions)
        }
    }
    function New-StatusVersion {
        param([string]$Make, [int]$Number, [object]$Status, [string]$Description, [object]$Modified, [long]$Size = 1000)
        return [pscustomobject]@{
            id = [guid]::NewGuid().ToString(); versionNo = $Number; status = $Status; description = $Description
            driverManufacturer = $Make; driverModel = 'WinPE'; lastModifiedDate = $Modified; contentSize = $Size; tags = @()
        }
    }
    $hpSource = 'https://ftp.ext.hp.com/pub/softpaq/sp173001-173500/sp173204.exe'
    $hpItem = New-StatusItem -Make HP -Versions @(
        (New-StatusVersion -Make HP -Number 1 -Status 'Deprecated' -Description "WinPE HP driver pack 3.30; source: $hpSource" -Modified '1797400000')
        (New-StatusVersion -Make HP -Number 2 -Status 0 -Description "WinPE HP driver pack 3.40; source: $hpSource" -Modified '2026-12-16T15:04:00Z')
    )
    $dellItem = New-StatusItem -Make Dell -Purpose '2' -Versions @(
        (New-StatusVersion -Make Dell -Number 1 -Status 2 -Description 'Dell WinPE drivers imported by hand' -Modified '' -Size 0)
    )
    Set-TestState -Item $null
    $global:WinPEDriverTestState.items = @($hpItem, $dellItem, [pscustomobject]@{ id = [guid]::NewGuid().ToString(); name = 'Unrelated item' })
    $status = Get-WinPEDriverServerStatus
    $hp, $dell, $panasonic, $lenovo = $status.packs
    Assert-Test (($status.packs.make -join ',') -eq 'HP,Dell,Panasonic,Lenovo' -and $global:WinPEDriverTestState.lists -eq 1 -and
        $global:WinPEDriverTestState.writes.Count -eq 0) 'The status scan did not list content once, in make order, without writes.'
    Assert-Test ($hp.exists -and $hp.id -eq $hpItem.id -and $hp.latestVersion -eq 2 -and $hp.error -eq '' -and
        ($hp.versions.versionNo -join ',') -eq '2,1' -and $hp.versions[0].packVersion -eq '3.40' -and $hp.versions[0].status -eq 'Active' -and
        $hp.versions[1].packVersion -eq '3.30' -and $hp.versions[1].status -eq 'Deprecated' -and
        $hp.versions[1].lastModifiedDate -eq [DateTimeOffset]::FromUnixTimeSeconds(1797400000).ToString('o')) 'HP versions, pack versions, statuses or dates were reported incorrectly.'
    Assert-Test ($dell.exists -and $dell.versions.Count -eq 1 -and $dell.versions[0].packVersion -eq '' -and
        $dell.versions[0].status -eq 'In_Development' -and $dell.versions[0].contentSize -eq 0 -and
        $dell.versions[0].description -eq 'Dell WinPE drivers imported by hand') 'A manually described Dell version was reported incorrectly.'
    Assert-Test (-not $panasonic.exists -and $panasonic.id -eq '' -and $panasonic.versions.Count -eq 0 -and $panasonic.error -eq '') 'A missing Panasonic item was not reported as absent.'
    Assert-Test (-not $lenovo.exists -and $lenovo.name -eq 'Driver Pack - Lenovo - WinPE' -and $lenovo.error -eq '') 'A missing Lenovo item was not reported as absent.'
    $json = [Text.Json.JsonDocument]::Parse(($status | ConvertTo-Json -Depth 10))
    try {
        $packsJson = $json.RootElement.GetProperty('packs')
        Assert-Test ($packsJson[1].GetProperty('versions').ValueKind -eq 'Array' -and $packsJson[1].GetProperty('versions').GetArrayLength() -eq 1 -and
            $packsJson[2].GetProperty('versions').ValueKind -eq 'Array') 'Single and empty version lists were not serialized as JSON arrays.'
    }
    finally { $json.Dispose() }
    Write-Host 'PASS: status scan reports existing, manually described and missing packs from one content list'

    $wrongPurpose = New-StatusItem -Make HP -Purpose 'Application' -Versions @()
    $dellCopy = Copy-TestObject $dellItem
    $dellCopy.id = [guid]::NewGuid().ToString()
    $panasonicItem = New-StatusItem -Make Panasonic -Versions @(
        (New-StatusVersion -Make Panasonic -Number 1 -Status 'Active' -Description 'WinPE Panasonic driver pack V6.00; source: https://pc-dl.panasonic.co.jp/x.zip' -Modified '2026-12-16')
    )
    Set-TestState -Item $null
    $global:WinPEDriverTestState.items = @($wrongPurpose, $dellItem, $dellCopy, $panasonicItem)
    $hp, $dell, $panasonic, $lenovo = (Get-WinPEDriverServerStatus).packs
    Assert-Test ($hp.error -like '*not the expected folder-type DriverPack*' -and -not $hp.exists -and
        $dell.error -like '*Duplicate DeployR content items*' -and
        $panasonic.error -eq '' -and $panasonic.versions[0].packVersion -eq 'V6.00') 'A problem with one make hid or changed the status of the others.'
    Write-Host 'PASS: status scan reports wrong-type and duplicate items per make'

    # Lenovo packages are never run here: only the process that extracts them is replaced.
    $packages = @(Get-WinPEDriverLenovoPackages)
    Assert-Test ($packages.Count -gt 0 -and @($packages.path | Sort-Object -Unique).Count -eq $packages.Count -and
        @($packages | Where-Object { $_.sha256 -cnotmatch '^[a-f0-9]{64}$' -or $_.path -cnotmatch '^(mobiles|thinkcentre_drivers)/[a-z0-9_-]+\.exe$' -or -not $_.models }).Count -eq 0) 'The Lenovo package list is invalid.'
    $null = Assert-WinPEDriverVendorUri -Uri "https://download.lenovo.com/pccbbs/$($packages[0].path)" -Make Lenovo
    Assert-Throws { Assert-WinPEDriverVendorUri -Uri 'https://support.lenovo.com/package.exe' -Make Lenovo } 'unapproved host'
    & {
        $lenovoFile = Join-Path $fixtureRoot 'lenovo.exe'
        [IO.File]::WriteAllText($lenovoFile, 'not a program')
        $lenovoHash = (Get-FileHash -LiteralPath $lenovoFile).Hash.ToLowerInvariant()
        $run = @{ Calls = [Collections.Generic.List[string]]::new(); ExitCode = 0; Uris = [Collections.Generic.List[string]]::new() }
        function Write-Activity { param([string]$Message) }
        function Invoke-WinPEDriverExtractionProcess {
            param([string]$Path, [string[]]$Arguments, [int]$TimeoutSeconds)
            $run.Calls.Add($Arguments -join ' ')
            if ($TimeoutSeconds -le 0 -or '/EXTRACT=YES' -notin $Arguments -or '/VERYSILENT' -notin $Arguments) { throw 'A Lenovo package was not run in extraction-only mode with a time limit.' }
            $folder = @($Arguments | Where-Object { $_ -like '/DIR=*' })[0].Substring(5)
            $null = New-Item -ItemType Directory -Path $folder
            [IO.File]::WriteAllText((Join-Path $folder 'net.inf'), 'fixture INF')
            return $run.ExitCode
        }
        function Invoke-WinPEDriverHttpGet {
            param([string]$Uri, [string]$Make, [string]$DestinationPath)
            $run.Uris.Add($Uri)
            Copy-Item -LiteralPath $lenovoFile -Destination $DestinationPath
        }
        $global:WinPESignatureStatus = [Management.Automation.SignatureStatus]::Valid
        $global:WinPEPublisher = 'Lenovo'
        Assert-Throws { Expand-WinPEDriverLenovoPackage -Path $lenovoFile -Sha256 ('0' * 64) -DestinationPath (Join-Path $fixtureRoot 'lenovo-hash') } 'not the file that was reviewed'
        $global:WinPEPublisher = 'Not Lenovo'
        Assert-Throws { Expand-WinPEDriverLenovoPackage -Path $lenovoFile -Sha256 $lenovoHash -DestinationPath (Join-Path $fixtureRoot 'lenovo-publisher') } 'not validly signed by Lenovo'
        $global:WinPEPublisher = 'Lenovo'
        $global:WinPESignatureStatus = [Management.Automation.SignatureStatus]::HashMismatch
        Assert-Throws { Expand-WinPEDriverLenovoPackage -Path $lenovoFile -Sha256 $lenovoHash -DestinationPath (Join-Path $fixtureRoot 'lenovo-status') } 'not validly signed by Lenovo'
        Assert-Test ($run.Calls.Count -eq 0) 'An unverified Lenovo package was run.'
        $global:WinPESignatureStatus = [Management.Automation.SignatureStatus]::Valid
        function Get-WinPEDriverLenovoPackages {
            [pscustomobject]@{ models = 'One'; path = 'mobiles/one.exe'; sha256 = $lenovoHash }
            [pscustomobject]@{ models = 'Two'; path = 'mobiles/two.exe'; sha256 = $lenovoHash }
        }
        $lenovoRoot = Join-Path $fixtureRoot 'Lenovo\DriverPacks'
        $null = New-Item -ItemType Directory -Path (Split-Path -Parent $lenovoRoot)
        $prepared = Save-WinPEDriverPack -Make Lenovo -StorageRoot $lenovoRoot
        Assert-Test (($run.Uris -join ',') -eq 'https://download.lenovo.com/pccbbs/mobiles/one.exe,https://download.lenovo.com/pccbbs/mobiles/two.exe' -and
            $prepared.make -eq 'Lenovo' -and $prepared.version -eq $script:WinPEDriverLenovoListVersion -and
            (Test-Path -LiteralPath (Join-Path $prepared.folder 'pack01\net.inf')) -and (Test-Path -LiteralPath (Join-Path $prepared.folder 'pack02\net.inf')) -and
            @(Get-ChildItem -LiteralPath $prepared.folder -Recurse -Filter '*.exe').Count -eq 0) 'The Lenovo packages were not combined into one driver pack.'
        $null = Assert-WinPEDriverVendorUri -Uri $prepared.sourceUrl -Make Lenovo
        $run.ExitCode = 2
        Assert-Throws { Save-WinPEDriverPack -Make Lenovo -StorageRoot $lenovoRoot } 'could not be extracted (exit code 2)'
    }
    Write-Host 'PASS: Lenovo packages are verified before they run, extracted with a time limit, and combined into one driver pack'

    function Get-WinPEDriverVendorSource {
        param([string]$Make, [string]$TemporaryDirectory)
        return @{ make = $Make; version = 'V6.00'; sourceUrl = 'https://pc-dl.panasonic.co.jp/fixture.zip'
            fileName = 'fixture.zip'; format = 'ZIP' }
    }
    function Invoke-WinPEDriverHttpGet {
        param([string]$Uri, [string]$Make, [string]$DestinationPath)
        Copy-Item -LiteralPath $safeZip -Destination $DestinationPath
        return $Uri
    }
    function Write-Activity { param([string]$Message) }
    $scratchRoot = Join-Path $fixtureRoot "ProgramData\DeployRCompanion\Temp\WinPE-$([guid]::NewGuid().ToString('N'))"
    $storageRoot = Join-Path $scratchRoot 'DriverPacks'
    $prepared = Save-WinPEDriverPack -Make Panasonic -StorageRoot $storageRoot
    Assert-Test ($prepared.folder.StartsWith($storageRoot + '\', [StringComparison]::OrdinalIgnoreCase) -and
        (Test-Path -LiteralPath (Join-Path $prepared.folder 'drivers\net.inf')) -and
        @(Get-ChildItem -LiteralPath (Join-Path $scratchRoot 'Temp') -Force).Count -eq 0) `
        'WinPE preparation did not keep its package and clean its staging files within the local scratch root.'
    Write-Host 'PASS: remote preparation stages and extracts entirely inside its local scratch folder'

    Complete-WinPEDriverHpExtraction -ExitCode 0 -DestinationPath $driverFolder
    Complete-WinPEDriverHpExtraction -ExitCode 1168 -DestinationPath $driverFolder
    Assert-Throws { Complete-WinPEDriverHpExtraction -ExitCode 5 -DestinationPath $driverFolder } 'exit code 5'
    $emptyHpFolder = Join-Path $fixtureRoot 'empty-hp'
    $null = New-Item -ItemType Directory -Path $emptyHpFolder
    Assert-Throws { Complete-WinPEDriverHpExtraction -ExitCode 1168 -DestinationPath $emptyHpFolder } 'at least one INF'
    Write-Host 'PASS: HP accepts 0 and 1168 only with a valid driver tree'
}
finally {
    foreach ($name in @('New-WindowsImage', 'Get-AuthenticodeSignature', 'Get-DeployRMetadata', 'New-DeployRContentItem', 'New-DeployRContentItemVersion', 'Invoke-DeployRRestMethod', 'Set-DeployRMetadata')) {
        Remove-Item -LiteralPath "Function:\global:$name" -ErrorAction SilentlyContinue
    }
    Remove-Item -LiteralPath $fixtureRoot -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Variable WinPEDriverTestState -Scope Global -ErrorAction SilentlyContinue
    Remove-Variable WinPEPublisher, WinPESignatureStatus -Scope Global -ErrorAction SilentlyContinue
}
