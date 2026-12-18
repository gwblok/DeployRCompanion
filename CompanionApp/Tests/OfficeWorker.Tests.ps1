#Requires -Version 7.0

<#
.SYNOPSIS
    Tests Office, application, and WinGet content checks and uploads.
.DESCRIPTION
    Exercises Office, application, and WinGet uploads with a mock authenticated
    DeployR module, including identity collisions, stale checks, and new versions.
    No server is contacted.
.EXAMPLE
    pwsh -NoProfile -File .\Tests\OfficeWorker.Tests.ps1
.NOTES
    Author: Not specified
    Created: 2026-12-12
    Change History:
    2026-12-18 - Verify WinGet name control-character and generated-length validation, identity collisions, stale checks, and architecture-scoped uploads.
    2026-12-18 - Verify Office publishing through DeployR without Dashboard credentials.
    2026-12-17 - Verify interactive application checks and uploads compare the selected architecture/language and still count untagged older uploads.
    2026-12-14 - Verify plain language-code uploads and backward-compatible scheduled matching of legacy tags.
    2026-12-12 - Test Office preflight, upload, and stale-match safeguards.
    2026-12-13 - Test authenticated dashboard uploads and relative paths.
    2026-12-13 - Cover file sizes larger than the 32-bit integer limit.
    2026-12-13 - Verify build descriptions, version 1 replacement, and optional new versions.
    2026-12-13 - Verify platform/language tags and skip same or older Office builds.
    2026-12-13 - Verify separate user tags and application installer uploads using the shared folder protocol.
    2026-12-13 - Run upload regressions against the renamed Companion worker.
    2026-12-13 - Verify passcode-only DeployR API application uploads and new versions.
    2026-12-13 - Verify current tags are replaced exactly and can be removed or cleared.
    2026-12-13 - Verify remote Dashboard-authenticated application uploads.
    2026-12-14 - Verify GUID-bound scheduled updates, completed variant matching, and existing-tag preservation.
    2026-12-14 - Verify generic application item descriptions and numeric-only version descriptions across upload routes.
    2026-12-14 - Verify status JSON preserves empty, single, and multiple item/version tags as arrays without server writes.
    2026-12-14 - Verify read-only service status reports stopped/running states and preserves inspection errors.
    2026-12-14 - Verify scheduled Append/Overwrite, single non-v1 replacement, and multi-version append fallback.
    2026-12-14 - Verify both scheduled statuses for append/overwrite, reject invalid values, and require confirmed content/status.
    2026-12-14 - Verify StifleR client creation, same-version settings updates, latest-version replacement, append, and stale-package/version guards.
#>

[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$worker = Join-Path (Split-Path $PSScriptRoot) 'CompanionWorker.ps1'
$root = Join-Path ([IO.Path]::GetTempPath()) "OfficeWorkerTests-$([guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory -Path $root | Out-Null
$global:officeTest = @{ item = $null; writes = [System.Collections.Generic.List[string]]::new()
    files = [System.Collections.Generic.List[string]]::new(); chunks = [System.Collections.Generic.List[string]]::new()
    failUpload = $false; stopLargeFile = $false; versions = @{} }
$global:deployRAppTest = @{ authenticated = $false; item = $null; calls = [System.Collections.Generic.List[string]]::new() }

function global:New-WindowsImage {
    [CmdletBinding()]
    param([string]$CapturePath, [string]$ImagePath, [string]$Name)
    if (-not (Test-Path -LiteralPath $CapturePath -PathType Container) -or $Name -ne 'Folder') {
        throw 'Invalid application image capture request.'
    }
    if ($global:deployRAppTest.verifyWinGetLease) {
        $blocked = $false
        try {
            $write = [IO.File]::Open((Join-Path $CapturePath 'fixture.exe'), [IO.FileMode]::Open,
                [IO.FileAccess]::Write, [IO.FileShare]::None)
            $write.Dispose()
        }
        catch [IO.IOException] { $blocked = $true }
        if (-not $blocked) { throw 'WinGet installer was not locked during WIM capture.' }
        $global:deployRAppTest.leaseBlocked = $true
    }
    [IO.File]::WriteAllText($ImagePath, 'fixture WIM')
    if ($global:deployRAppTest.addVersionDuringCapture) {
        $changed = $global:deployRAppTest.item | ConvertTo-Json -Depth 10 | ConvertFrom-Json
        $changed.versions = @($changed.versions) + [pscustomobject]@{
            versionNo = 8; status = 'In_Development'; description = '1.0.0'; contentSize = 0
            installationCommandLine = 'concurrent-command'; tags = @('Windows', 'x86')
        }
        $global:deployRAppTest.item = $changed
        $global:deployRAppTest.addVersionDuringCapture = $false
    }
}

function global:Invoke-RestMethod {
    [CmdletBinding()]
    param($Uri, $Method = 'GET', $Credential, $MaximumRedirection, $TimeoutSec, $Body, $ContentType)
    if ($Credential.UserName -ne 'domain\fixture' -or $MaximumRedirection -ne 0) { throw 'Dashboard authentication was not supplied safely.' }
    if ($Uri -like '*content-items?pageSize=*') {
        return @{ values = @($global:officeTest.item | Where-Object { $_ }); totalRecords = [int]($null -ne $global:officeTest.item); nextPageToken = '' }
    }
    if ($Uri -like '*/versions?pageSize=*') {
        return @{ values = @($global:officeTest.versions.Values); nextPageToken = '' }
    }
    if ($Uri -eq 'https://example.test/api/content-items' -and $Method -eq 'POST') {
        $definition = $Body | ConvertFrom-Json
        if ($definition.contentItemType -ne 1 -or $definition.contentItemPurpose -ne 1) { throw 'Invalid item type.' }
        $global:officeTest.item = [pscustomobject]@{ id = 'a0b0c0d0-0000-0000-0000-000000000001'; name = $definition.name; description = ''; contentItemType = 1; contentItemPurpose = 1; tags = @('keep') }
        $global:officeTest.writes.Add('create')
        return $global:officeTest.item
    }
    if ($Uri -eq 'https://example.test/api/content-items/versions' -and $Method -eq 'POST') {
        $definition = $Body | ConvertFrom-Json
        $expectedCommand = if ($global:officeTest.application) { 'msiexec.exe /i "installer.msi" /qn /norestart' } else { 'setup.exe /configure configuration.xml' }
        if ($definition.installationCommandLine -ne $expectedCommand -or $definition.status -ne 2) { throw 'Invalid version.' }
        $global:officeTest.writes.Add('version')
        $number = $global:officeTest.versions.Count + 1
        $version = [pscustomobject]@{ versionNo = $number; description = $definition.description; status = 2; contentSize = 42; installationCommandLine = $definition.installationCommandLine; tags = @('version-keep') }
        $global:officeTest.versions[$number] = $version
        return $version
    }
    if ($Method -eq 'PUT') {
        $definition = $Body | ConvertFrom-Json
        if ($Uri -eq 'https://example.test/api/content-items/versions') {
            if ('version-keep' -notin $definition.tags) { throw 'Version tags were lost.' }
            $global:officeTest.versions[[int]$definition.versionNo] = $definition
            return $definition
        }
        if ($Uri -eq 'https://example.test/api/content-items') {
            if ('keep' -notin $definition.tags) { throw 'Item tags were lost.' }
            $global:officeTest.item = $definition
            return $definition
        }
    }
    if ($Uri -like '*/UploadChunkStart') { $global:officeTest.writes.Add('start'); return }
    if ($Uri -like '*/UploadChunkStop') { $global:officeTest.writes.Add('stop'); return }
    if ($Uri -like '*/UploadChunk') {
        if ($global:officeTest.failUpload) { throw 'Simulated upload failure.' }
        $parts = @($Body)
        if ($parts.Count -ne 3 -or $parts[0].Headers.ContentDisposition.Name.Trim('"') -ne 'files' -or
            $parts[1].Headers.ContentDisposition.Name.Trim('"') -ne 'chunk-index' -or
            $parts[2].Headers.ContentDisposition.Name.Trim('"') -ne 'total-chunk') { throw 'Invalid multipart upload.' }
        $filename = $parts[0].Headers.ContentDisposition.FileName.Trim('"')
        $global:officeTest.files.Add($filename)
        $index = $parts[1].ReadAsStringAsync().GetAwaiter().GetResult()
        $total = $parts[2].ReadAsStringAsync().GetAwaiter().GetResult()
        $size = $parts[0].Headers.ContentLength
        $global:officeTest.chunks.Add("$filename|$index|$total|$size")
        if ($global:officeTest.stopLargeFile -and $filename -eq 'content/oversized.dat') {
            throw 'Reached the first oversized-file chunk.'
        }
        return
    }
    if ($Uri -match '/versions/(\d+)$' -and $Method -eq 'GET') { return $global:officeTest.versions[[int]$Matches[1]] }
    if ($Uri -eq 'https://example.test/api/content-items/a0b0c0d0-0000-0000-0000-000000000001' -and $Method -eq 'GET') { return $global:officeTest.item }
    throw "Unexpected dashboard request: $Method $Uri"
}

try {
    $global:companionTestService = 'Stopped'
    function global:Get-Service {
        [CmdletBinding()] param([string]$Name)
        if ($Name -ne 'DeployRService') { throw 'Unexpected service requested.' }
        if ($global:companionTestService -eq 'Denied') { throw 'Fixture service inspection denied.' }
        [pscustomobject]@{ Name = $Name; Status = $global:companionTestService }
    }
    $serviceRun = Join-Path $root 'service-status'
    $serviceSession = @{}
    New-Item -ItemType Directory -Path $serviceRun | Out-Null
    '{}' | Set-Content (Join-Path $serviceRun 'request.json')
    foreach ($state in @('Stopped', 'Running', 'Paused', 'StartPending')) {
        $global:companionTestService = $state
        & $worker -Action ServiceStatus -WorkDirectory $serviceRun -Session $serviceSession
        $serviceResult = Get-Content (Join-Path $serviceRun 'result.json') -Raw | ConvertFrom-Json
        if ($serviceResult.name -ne 'DeployRService' -or $serviceResult.status -ne $state) {
            throw 'Service status was not reported accurately.'
        }
    }
    $global:companionTestService = 'Denied'
    $serviceDenied = $false
    try { & $worker -Action ServiceStatus -WorkDirectory $serviceRun -Session $serviceSession }
    catch { $serviceDenied = $_.Exception.Message -like '*Fixture service inspection denied*' }
    if (-not $serviceDenied) { throw 'A failed service inspection was hidden.' }
    Write-Host 'PASS: read-only service status preserves stopped/running/pending states and inspection errors'
    $content = Join-Path $root 'content'
    New-Item -ItemType Directory -Path (Join-Path $content 'Office\Data\16.0.20625.20206') -Force | Out-Null
    'fixture' | Set-Content (Join-Path $content 'setup.exe')
    '<Configuration><Add OfficeClientEdition="64"><Product ID="O365ProPlusRetail"><Language ID="en-US"/><Language ID="fr-FR"/></Product></Add></Configuration>' |
        Set-Content (Join-Path $content 'configuration.xml')
    'nested' | Set-Content (Join-Path $content 'Office\Data\nested.dat')
    'build' | Set-Content (Join-Path $content 'Office\Data\16.0.20625.20206\build.dat')
    $credential = [pscredential]::new('domain\fixture', (ConvertTo-SecureString 'fixture' -AsPlainText -Force))
    $applicationId = 'a0b0c0d0-0000-0000-0000-000000000001'
    $global:officeTest.application = $true
    $global:officeTest.item = [pscustomobject]@{
        id = $applicationId; name = 'Firefox'; contentItemType = 1; contentItemPurpose = 1
        description = 'Application version: 1.2.2'; tags = @('keep', 'Language:en-US')
    }
    $global:officeTest.versions = @{
        1 = [pscustomobject]@{
            versionNo = 1; contentSize = 100; description = 'Application version: 1.2.2'
            status = 2; installationCommandLine = 'old-command'; tags = @('version-keep')
        }
    }
    $global:officeTest.writes.Clear()
    $global:officeTest.files.Clear()
    $applicationFolder = Join-Path $root 'dashboard-application'
    New-Item -ItemType Directory -Path $applicationFolder | Out-Null
    'fixture' | Set-Content (Join-Path $applicationFolder 'installer.msi')
    New-Item -ItemType Directory -Path (Join-Path $applicationFolder 'nested') | Out-Null
    $large = [IO.File]::Create((Join-Path $applicationFolder 'nested\large.dat'))
    try { $large.SetLength(32MB + 3) } finally { $large.Dispose() }
    $dashboardApplicationRun = Join-Path $root 'dashboard-application-run'
    New-Item -ItemType Directory -Path $dashboardApplicationRun | Out-Null
    $dashboardApplicationRequest = @{
        dashboardUrl = 'https://example.test/Dashboard'; name = 'Firefox'; existingId = $applicationId
        contentFolder = $applicationFolder; installerFile = 'installer.msi'
        installationCommand = 'msiexec.exe /i "installer.msi" /qn /norestart'; applicationVersion = '1.2.3'
        architecture = 'x64'; language = 'en-US'; itemTags = @('item-only')
        versionTags = @('version-only', 'Language:en-US'); createNewVersion = $true
    }
    $dashboardApplicationRequest | ConvertTo-Json | Set-Content (Join-Path $dashboardApplicationRun 'request.json')
    $failed = $false
    try { & $worker -Action DashboardApplicationUpload -WorkDirectory $dashboardApplicationRun -Session @{} }
    catch { $failed = $_.Exception.Message -like '*Enter StifleR Dashboard credentials*' }
    if (-not $failed -or $global:officeTest.writes.Count -ne 0) {
        throw 'Remote application upload did not require Dashboard credentials before writing.'
    }
    & $worker -Action DashboardApplicationUpload -WorkDirectory $dashboardApplicationRun -Session @{} -DashboardCredential $credential
    $dashboardApplicationResult = Get-Content (Join-Path $dashboardApplicationRun 'result.json') -Raw | ConvertFrom-Json
    $uploadedApplicationVersion = $global:officeTest.versions[2]
    if ($dashboardApplicationResult.version -ne 2 -or
        'content/installer.msi' -notin $global:officeTest.files -or
        $global:officeTest.item.description -ne 'Generated by DeployR Companion' -or
        $uploadedApplicationVersion.description -ne '1.2.3' -or
        $global:officeTest.versions[1].description -ne 'Application version: 1.2.2' -or
        'item-only' -notin $global:officeTest.item.tags -or
        'version-only' -notin $uploadedApplicationVersion.tags -or
        $uploadedApplicationVersion.installationCommandLine -ne $dashboardApplicationRequest.installationCommand) {
        throw 'Remote Dashboard-authenticated application upload did not create and verify the requested version.'
    }
    foreach ($tags in @($global:officeTest.item.tags, $uploadedApplicationVersion.tags)) {
        if ('en-US' -notin $tags -or @($tags | Where-Object { $_ -like 'Language:*' }).Count -gt 0) {
            throw 'Remote application uploads did not normalize legacy tags to plain language codes.'
        }
    }
    if ('content/nested/large.dat|0|2|33554432' -notin $global:officeTest.chunks -or
        'content/nested/large.dat|1|2|3' -notin $global:officeTest.chunks) {
        throw 'Dashboard nested content was not split into the expected chunks.'
    }
    $dashboardApplicationRequest.applicationVersion = '1.2.4'
    $dashboardApplicationRequest | ConvertTo-Json | Set-Content (Join-Path $dashboardApplicationRun 'request.json')
    $oversizedPath = Join-Path $applicationFolder 'oversized.dat'
    [IO.File]::WriteAllBytes($oversizedPath, [byte[]]::new(0))
    $sparseResult = & fsutil sparse setflag $oversizedPath 2>&1
    if ($LASTEXITCODE -ne 0) { throw "Unable to create a sparse test file: $sparseResult" }
    $oversized = [IO.File]::OpenWrite($oversizedPath)
    try { $oversized.SetLength(2939026850) } finally { $oversized.Dispose() }
    $global:officeTest.stopLargeFile = $true
    $failed = $false
    try { & $worker -Action DashboardApplicationUpload -WorkDirectory $dashboardApplicationRun -Session @{} -DashboardCredential $credential }
    catch { $failureMessage = $_.Exception.Message; $failed = $failureMessage.Contains('oversized-file chunk') }
    if (-not $failed -or 'content/oversized.dat|0|88|33554432' -notin $global:officeTest.chunks) {
        throw "A file larger than 2 GB did not reach its first correctly sized Dashboard upload chunk. Error: $failureMessage"
    }
    $global:officeTest.stopLargeFile = $false
    Write-Host 'PASS: remote application upload requires Dashboard credentials and uploads through the authenticated Dashboard API'
    $module = Join-Path $root 'MockDeployR.psm1'
    @'
function Connect-DeployR {
    [CmdletBinding()] param([string]$Url, [string]$Passcode)
    if ($Url -ne 'https://example.test:7443' -or $Passcode -ne 'fixture-passcode') { throw 'Incorrect DeployR authentication parameters.' }
    $global:deployRAppTest.authenticated = $true
    $global:deployRAppTest.calls.Add('connect')
}
function Get-DeployRMetadata {
    [CmdletBinding()] param([string]$Type, [string]$Id, [int]$Version)
    if (-not $global:deployRAppTest.authenticated) { throw 'DeployR authentication was not established.' }
    if ($Type -eq 'StepDefinition') { return }
    if ($Type -eq 'ContentItem') {
        if ($null -eq $global:deployRAppTest.item) { return }
        if ($Id -and $Id -ne $global:deployRAppTest.item.id) { throw 'Incorrect content item lookup.' }
        return $global:deployRAppTest.item
    }
    if ($Type -eq 'ContentItemVersion') {
        return $global:deployRAppTest.item.versions | Where-Object { [int]$_.versionNo -eq $Version } | Select-Object -First 1
    }
    throw "Unexpected metadata type: $Type"
}
function New-DeployRContentItem {
    [CmdletBinding()] param([string]$Name, [string]$Description, [string]$Type, [string]$Purpose, [string[]]$Tags)
    if ($global:deployRAppTest.item) { throw 'The test content item already exists.' }
    $global:deployRAppTest.item = [pscustomobject]@{
        id = 'a0b0c0d0-0000-0000-0000-000000000001'; name = $Name; contentItemType = $Type
        contentItemPurpose = $Purpose; description = $Description; tags = @($Tags); versions = @()
    }
    $global:deployRAppTest.calls.Add('create-item')
    return $global:deployRAppTest.item
}
function New-DeployRContentItemVersion {
    [CmdletBinding()] param([string]$ContentItemId, [string]$Description, [string]$InstallationCommandLine, [string[]]$Tags)
    if ($ContentItemId -ne $global:deployRAppTest.item.id) { throw 'Incorrect version parent.' }
    $highest = @($global:deployRAppTest.item.versions | ForEach-Object { [int]$_.versionNo } | Measure-Object -Maximum).Maximum
    $version = [pscustomobject]@{
        versionNo = $(if ($highest) { $highest + 1 } else { 1 }); status = 'In_Development'
        description = $Description; contentSize = 0; installationCommandLine = $InstallationCommandLine; tags = @($Tags)
    }
    $global:deployRAppTest.item.versions = @($global:deployRAppTest.item.versions) + $version
    $global:deployRAppTest.calls.Add("create-version:$($version.versionNo)")
    return $version
}
function Set-DeployRMetadata {
    [CmdletBinding()] param([string]$Type, [object]$Object)
    if ($Type -eq 'ContentItem') {
        $global:deployRAppTest.item = $Object
        $global:deployRAppTest.calls.Add('save-item')
        return
    }
    if ($Type -eq 'ContentItemVersion') {
        if ($global:deployRAppTest.refuseActive -and $Object.status -eq 0) { $Object.status = 2 }
        $versions = @($global:deployRAppTest.item.versions)
        for ($index = 0; $index -lt $versions.Count; $index++) {
            if ([int]$versions[$index].versionNo -eq [int]$Object.versionNo) { $versions[$index] = $Object }
        }
        $global:deployRAppTest.item.versions = $versions
        $global:deployRAppTest.calls.Add("save-version:$($Object.versionNo)")
        return
    }
    throw "Unexpected metadata update type: $Type"
}
function Invoke-DeployRRestMethod {
    [CmdletBinding()] param([string]$RelativeUri, [string]$Method, [hashtable]$Form)
    if (-not $global:deployRAppTest.authenticated -or $Method -ne 'POST' -or
        $RelativeUri -notmatch '^/v1/ContentItem/[0-9a-f-]+/Versions/(\d+)/Upload\?precompressed=true$' -or
        @($Form.files).Count -ne 1 -or $Form.files[0].Name -notin @('application-content.wim', 'winget-content.wim')) {
        throw 'Invalid authenticated precompressed upload.'
    }
    $versionNumber = [int]$Matches[1]
    $version = $global:deployRAppTest.item.versions | Where-Object { [int]$_.versionNo -eq $versionNumber }
    $version.contentSize = if ($global:deployRAppTest.emptyUpload) { 0 } else { 128 }
    $global:deployRAppTest.calls.Add("upload:$versionNumber")
}
'@ | Set-Content -LiteralPath $module -Encoding utf8
    $officeRun = Join-Path $root 'office-api-run'
    New-Item -ItemType Directory -Path $officeRun | Out-Null
    $officeSession = @{}
    $officeRequest = @{ server = 'https://example.test:7443'; modulePath = $module; name = 'Office'
        existingId = ''; contentFolder = $content; itemTags = @('item-only'); versionTags = @('version-only')
        createNewVersion = $false }
    $officeRequest | ConvertTo-Json | Set-Content (Join-Path $officeRun 'request.json')
    $global:deployRAppTest.item = $null
    $global:deployRAppTest.calls.Clear()
    & $worker -Action OfficeCheck -WorkDirectory $officeRun -Session $officeSession -ConnectionPasscode 'fixture-passcode'
    $check = Get-Content (Join-Path $officeRun 'result.json') -Raw | ConvertFrom-Json
    if ($check.id -or $check.uploadedBuild) { throw 'New Office item preflight returned an existing item.' }
    & $worker -Action OfficeUpload -WorkDirectory $officeRun -Session $officeSession -ConnectionPasscode 'fixture-passcode'
    $result = Get-Content (Join-Path $officeRun 'result.json') -Raw | ConvertFrom-Json
    $officeItem = $global:deployRAppTest.item
    $officeVersion = $officeItem.versions[0]
    if ($result.version -ne 1 -or $officeItem.description -ne 'Offline Office installation - build 16.0.20625.20206' -or
        $officeVersion.description -ne $officeItem.description -or $officeVersion.installationCommandLine -ne 'setup.exe /configure configuration.xml' -or
        $global:deployRAppTest.calls -notcontains 'upload:1') {
        throw 'DeployR Office creation did not upload and describe the prepared package.'
    }
    foreach ($tag in @('Windows', 'x64', 'en-US', 'fr-FR')) {
        if ($tag -notin $officeItem.tags -or $tag -notin $officeVersion.tags) { throw "Missing Office tag: $tag" }
    }
    if ('item-only' -notin $officeItem.tags -or 'item-only' -in $officeVersion.tags -or
        'version-only' -notin $officeVersion.tags -or 'version-only' -in $officeItem.tags) {
        throw 'Office item and version tags were not kept separate.'
    }
    $failed = $false
    try { & $worker -Action OfficeUpload -WorkDirectory $officeRun -Session $officeSession -ConnectionPasscode 'fixture-passcode' }
    catch { $failed = $_.Exception.Message -like '*changed since confirmation*' }
    if (-not $failed) { throw 'A stale Office preflight was not rejected.' }
    $officeRequest.existingId = $result.id
    $officeRequest | ConvertTo-Json | Set-Content (Join-Path $officeRun 'request.json')
    $global:deployRAppTest.calls.Clear()
    & $worker -Action OfficeUpload -WorkDirectory $officeRun -Session $officeSession -ConnectionPasscode 'fixture-passcode'
    $skipped = Get-Content (Join-Path $officeRun 'result.json') -Raw | ConvertFrom-Json
    if (-not $skipped.skipped -or $global:deployRAppTest.calls.Count) { throw 'An equal Office build was not skipped without writes.' }
    $officeItem.tags += 'existing-item'
    $officeVersion.tags += 'existing-version'
    Rename-Item -LiteralPath (Join-Path $content 'Office\Data\16.0.20625.20206') -NewName '16.0.20625.20207'
    & $worker -Action OfficeUpload -WorkDirectory $officeRun -Session $officeSession -ConnectionPasscode 'fixture-passcode'
    if ($global:deployRAppTest.calls -notcontains 'upload:1' -or
        'existing-item' -notin $global:deployRAppTest.item.tags -or
        'existing-version' -notin $global:deployRAppTest.item.versions[0].tags) {
        throw 'Office overwrite did not preserve existing tags.'
    }
    $officeRequest.createNewVersion = $true
    $officeRequest | ConvertTo-Json | Set-Content (Join-Path $officeRun 'request.json')
    Rename-Item -LiteralPath (Join-Path $content 'Office\Data\16.0.20625.20207') -NewName '16.0.20625.20208'
    $previous = $global:deployRAppTest.item.versions[0] | ConvertTo-Json -Compress
    & $worker -Action OfficeUpload -WorkDirectory $officeRun -Session $officeSession -ConnectionPasscode 'fixture-passcode'
    $result = Get-Content (Join-Path $officeRun 'result.json') -Raw | ConvertFrom-Json
    if ($result.version -ne 2 -or ($global:deployRAppTest.item.versions[0] | ConvertTo-Json -Compress) -ne $previous) {
        throw 'Office append did not preserve the previous version.'
    }
    Rename-Item -LiteralPath (Join-Path $content 'Office\Data\16.0.20625.20208') -NewName '16.0.20625.20209'
    $versionOne = $global:deployRAppTest.item.versions[0]
    $global:deployRAppTest.item.versions = @($global:deployRAppTest.item.versions | Where-Object versionNo -ne 1)
    $officeRequest.createNewVersion = $false
    $officeRequest | ConvertTo-Json | Set-Content (Join-Path $officeRun 'request.json')
    $global:deployRAppTest.calls.Clear()
    $failed = $false
    try { & $worker -Action OfficeUpload -WorkDirectory $officeRun -Session $officeSession -ConnectionPasscode 'fixture-passcode' }
    catch { $failed = $_.Exception.Message -like '*Version 1 is missing*' }
    if (-not $failed -or $global:deployRAppTest.calls.Count) { throw 'Office overwrite did not reject a missing version 1.' }
    $global:deployRAppTest.item.versions = @($versionOne) + @($global:deployRAppTest.item.versions)
    $officeRequest.createNewVersion = $true
    $officeRequest | ConvertTo-Json | Set-Content (Join-Path $officeRun 'request.json')
    $global:deployRAppTest.calls.Clear()
    $global:deployRAppTest.addVersionDuringCapture = $true
    $failed = $false
    try { & $worker -Action OfficeUpload -WorkDirectory $officeRun -Session $officeSession -ConnectionPasscode 'fixture-passcode' }
    catch { $failed = $_.Exception.Message -like '*changed during preparation*' }
    if (-not $failed -or $global:deployRAppTest.calls.Count) { throw 'Office upload ignored a change during WIM capture.' }
    Write-Host 'PASS: Office API creation, preflight, build checks, tags, overwrite, append, and concurrent-change guard'
    $global:deployRAppTest.item = [pscustomobject]@{
        id = 'a0b0c0d0-0000-0000-0000-000000000001'; name = '7-Zip'; contentItemType = 'Folder'
        contentItemPurpose = 'Application'; description = 'Application version: 1.2.2'; tags = @('existing-item')
        versions = @([pscustomobject]@{
            versionNo = 1; status = 'Active'; description = 'Application version: 1.2.2'
            contentSize = 100; installationCommandLine = 'old-command'; tags = @('existing-version')
        })
    }
    $global:deployRAppTest.authenticated = $false
    $global:deployRAppTest.calls.Clear()
    $appFolder = Join-Path $root 'application'
    New-Item -ItemType Directory -Path $appFolder | Out-Null
    'fixture' | Set-Content (Join-Path $appFolder 'installer.msi')
    $appRun = Join-Path $root 'application-run'
    New-Item -ItemType Directory -Path $appRun | Out-Null
    $statusSession = @{}
    @{ server = 'https://example.test:7443'; modulePath = $module; names = @('7-Zip', 'Not installed') } |
        ConvertTo-Json | Set-Content (Join-Path $appRun 'request.json')
    foreach ($count in @(0, 1, 2)) {
        $tags = @(for ($index = 0; $index -lt $count; $index++) { "tag-$index" })
        $global:deployRAppTest.item.tags = $tags
        $global:deployRAppTest.item.versions[0].tags = $tags
        & $worker -Action ApplicationStatus -WorkDirectory $appRun -Session $statusSession -ConnectionPasscode 'fixture-passcode'
        $document = [System.Text.Json.JsonDocument]::Parse((Get-Content (Join-Path $appRun 'result.json') -Raw))
        try {
            $items = $document.RootElement.GetProperty('items')
            foreach ($field in @('itemTags', 'versionTags')) {
                $value = $items[0].GetProperty($field)
                $missing = $items[1].GetProperty($field)
                if ($value.ValueKind -ne [System.Text.Json.JsonValueKind]::Array -or $value.GetArrayLength() -ne $count -or
                    $missing.ValueKind -ne [System.Text.Json.JsonValueKind]::Array -or $missing.GetArrayLength() -ne 0) {
                    throw "Application status did not preserve $count $field as an array, including the missing-item case."
                }
                for ($index = 0; $index -lt $count; $index++) {
                    if ($value[$index].GetString() -ne $tags[$index]) { throw "Application status changed a $field value." }
                }
            }
        } finally { $document.Dispose() }
    }
    if (@($global:deployRAppTest.calls | Where-Object { $_ -ne 'connect' }).Count -ne 0) {
        throw 'Application status changed server content.'
    }
    $global:deployRAppTest.item.tags = @('existing-item')
    $global:deployRAppTest.item.versions[0].tags = @('existing-version')
    $global:deployRAppTest.authenticated = $false
    $global:deployRAppTest.calls.Clear()
    Write-Host 'PASS: application status keeps zero, one, and multiple item/version tags as JSON arrays without server writes'
    $applicationSession = @{}
    $request = @{ server = 'https://example.test:7443'; modulePath = $module; name = '7-Zip'
        existingId = $global:deployRAppTest.item.id; contentFolder = $appFolder; installerFile = 'installer.msi'
        installationCommand = 'msiexec.exe /i "installer.msi" /qn /norestart'; applicationVersion = '1.2.3'
        architecture = 'x64'; itemTags = @('existing-item', 'item-only')
        versionTags = @('existing-version', 'version-only'); createNewVersion = $true }
    $request | ConvertTo-Json | Set-Content (Join-Path $appRun 'request.json')
    $dashboardWritesBefore = $global:officeTest.writes.Count
    & $worker -Action ApplicationCheck -WorkDirectory $appRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode'
    $check = Get-Content (Join-Path $appRun 'result.json') -Raw | ConvertFrom-Json
    if ($check.id -ne $request.existingId -or $check.uploadedBuild -ne '1.2.2.0' -or
        $global:deployRAppTest.calls[0] -ne 'connect') {
        throw 'Application preflight did not use the DeployR passcode session.'
    }
    $versionOneBefore = $global:deployRAppTest.item.versions[0] | ConvertTo-Json -Compress
    & $worker -Action ApplicationUpload -WorkDirectory $appRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode'
    $result = Get-Content (Join-Path $appRun 'result.json') -Raw | ConvertFrom-Json
    $versionTwo = $global:deployRAppTest.item.versions | Where-Object { $_.versionNo -eq 2 }
    if ($result.version -ne 2 -or $global:deployRAppTest.calls -notcontains 'upload:2' -or
        ($global:deployRAppTest.item.versions[0] | ConvertTo-Json -Compress) -ne $versionOneBefore -or
        $global:deployRAppTest.item.description -ne 'Generated by DeployR Companion' -or
        $versionTwo.description -ne '1.2.3' -or
        'existing-item' -notin $global:deployRAppTest.item.tags -or 'item-only' -notin $global:deployRAppTest.item.tags -or
        'Windows' -notin $global:deployRAppTest.item.tags -or 'x64' -notin $global:deployRAppTest.item.tags -or
        'existing-version' -notin $global:deployRAppTest.item.versions[0].tags -or
        'existing-version' -notin $versionTwo.tags -or 'version-only' -notin $versionTwo.tags -or 'Windows' -notin $versionTwo.tags -or
        'x64' -notin $versionTwo.tags -or $versionTwo.contentSize -le 0 -or
        $versionTwo.status -ne '2' -or
        $versionTwo.installationCommandLine -ne 'msiexec.exe /i "installer.msi" /qn /norestart' -or
        $global:officeTest.writes.Count -ne $dashboardWritesBefore) {
        throw 'Passcode-only application upload did not create an isolated, verified in-development version.'
    }
    $appTrace = Get-Content -LiteralPath (Join-Path $appRun 'commands.log') -Raw
    if ($appTrace -match 'fixture-passcode' -or $appTrace -notmatch 'Connect-DeployR -Url .* -Passcode \(Read-Host' -or
        $appTrace -notmatch 'New-DeployRContentItemVersion -ContentItemId' -or $appTrace -notmatch 'Invoke-DeployRRestMethod -RelativeUri' -or
        $appTrace -notmatch 'Set-DeployRMetadata -Type ContentItemVersion') {
        throw 'Application upload did not record its DeployR commands without exposing the passcode.'
    }
    foreach ($sameOrOlder in @('1.2.3', '1.2.2')) {
        $request.applicationVersion = $sameOrOlder
        $request | ConvertTo-Json | Set-Content (Join-Path $appRun 'request.json')
        $callsBeforeSkip = $global:deployRAppTest.calls.Count
        & $worker -Action ApplicationUpload -WorkDirectory $appRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode'
        $skipped = Get-Content (Join-Path $appRun 'result.json') -Raw | ConvertFrom-Json
        if (-not $skipped.skipped -or $global:deployRAppTest.calls.Count -ne $callsBeforeSkip) {
            throw 'Application same/older version was not skipped before writing.'
        }
    }
    $request.applicationVersion = '1.2.4'
    $request.createNewVersion = $false
    $request.itemTags = @('item-only')
    $request.versionTags = @('existing-version', 'version-only')
    $request | ConvertTo-Json | Set-Content (Join-Path $appRun 'request.json')
    & $worker -Action ApplicationUpload -WorkDirectory $appRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode'
    if ($global:deployRAppTest.item.versions.Count -ne 2 -or
        $global:deployRAppTest.item.description -ne 'Generated by DeployR Companion' -or
        $global:deployRAppTest.item.versions[0].description -ne '1.2.4' -or
        $global:deployRAppTest.item.versions[1].description -ne '1.2.3' -or
        'existing-item' -in $global:deployRAppTest.item.tags -or 'item-only' -notin $global:deployRAppTest.item.tags -or
        'existing-version' -notin $global:deployRAppTest.item.versions[0].tags -or
        'version-only' -notin $global:deployRAppTest.item.versions[0].tags) {
        throw 'Application version 1 overwrite changed the wrong version.'
    }
    $request.applicationVersion = '1.2.5'
    $request.versionTags = @()
    $request | ConvertTo-Json | Set-Content (Join-Path $appRun 'request.json')
    & $worker -Action ApplicationUpload -WorkDirectory $appRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode'
    if ('item-only' -notin $global:deployRAppTest.item.tags -or
        @($global:deployRAppTest.item.versions[0].tags | Where-Object { $_ -notin @('Windows', 'x64') }).Count -gt 0 -or
        @($global:deployRAppTest.item.versions[0].tags).Count -ne 2) {
        throw 'Clearing version tags changed item tags or retained removed version tags.'
    }
    $request.applicationVersion = '1.2.6'
    $request.itemTags = @()
    $request.versionTags = @()
    $request | ConvertTo-Json | Set-Content (Join-Path $appRun 'request.json')
    & $worker -Action ApplicationUpload -WorkDirectory $appRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode'
    if (@($global:deployRAppTest.item.tags | Where-Object { $_ -notin @('Windows', 'x64') }).Count -gt 0 -or
        @($global:deployRAppTest.item.tags).Count -ne 2 -or
        @($global:deployRAppTest.item.versions[0].tags | Where-Object { $_ -notin @('Windows', 'x64') }).Count -gt 0 -or
        @($global:deployRAppTest.item.versions[0].tags).Count -ne 2) {
        throw 'Empty item and version tag fields did not clear user tags.'
    }
    $request.applicationVersion = '1.2.7'
    $request.createNewVersion = $true
    $request.itemTags = @(42)
    $writesBeforeInvalid = $global:deployRAppTest.calls.Count
    $request | ConvertTo-Json | Set-Content (Join-Path $appRun 'request.json')
    $failed = $false
    try { & $worker -Action ApplicationUpload -WorkDirectory $appRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode' }
    catch { $failed = $_.Exception.Message -like '*tags must be text*' }
    if (-not $failed -or $global:deployRAppTest.calls.Count -ne $writesBeforeInvalid) { throw 'Invalid tags caused server writes.' }
    Write-Host 'PASS: passcode-only application preflight/upload, new-version isolation, overwrite policy, and validation'
    # Interactive checks compare builds of the selected architecture/language; untagged older uploads still count.
    $global:deployRAppTest.item.versions = @(
        [pscustomobject]@{ versionNo = 1; status = 'Active'; description = 'Application version: 2.0'
            contentSize = 100; installationCommandLine = 'x64-command'; tags = @('Windows', 'x64', 'en-US') },
        [pscustomobject]@{ versionNo = 2; status = 'Active'; description = 'Application version: 1.5'
            contentSize = 100; installationCommandLine = 'legacy-command'; tags = @('Windows') }
    )
    foreach ($case in @(
        @{ Architecture = 'x64'; Language = 'en-US'; Expected = '2.0.0.0' }, @{ Architecture = 'arm64'; Language = ''; Expected = '1.5.0.0' },
        @{ Architecture = 'x64'; Language = 'de'; Expected = '1.5.0.0' }, @{ Architecture = ''; Language = ''; Expected = '2.0.0.0' }
    )) {
        @{ server = $request.server; modulePath = $module; name = '7-Zip'; architecture = $case.Architecture; language = $case.Language } |
            ConvertTo-Json | Set-Content (Join-Path $appRun 'request.json')
        & $worker -Action ApplicationCheck -WorkDirectory $appRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode'
        $check = Get-Content (Join-Path $appRun 'result.json') -Raw | ConvertFrom-Json
        if ($check.uploadedBuild -ne $case.Expected) {
            throw "Interactive check for '$($case.Architecture)'/'$($case.Language)' reported $($check.uploadedBuild), expected $($case.Expected)."
        }
    }
    $request.architecture = 'arm64'
    $request.applicationVersion = '1.6'
    $request.itemTags = @()
    $request | ConvertTo-Json | Set-Content (Join-Path $appRun 'request.json')
    & $worker -Action ApplicationUpload -WorkDirectory $appRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode'
    $result = Get-Content (Join-Path $appRun 'result.json') -Raw | ConvertFrom-Json
    $armVersion = $global:deployRAppTest.item.versions | Where-Object versionNo -eq 3
    if ($result.skipped -or $result.version -ne 3 -or 'arm64' -notin $armVersion.tags -or $armVersion.description -ne '1.6') {
        throw 'An older build for a newly selected architecture was skipped because another architecture had a newer build.'
    }
    $request.architecture = 'ia64'
    $request | ConvertTo-Json | Set-Content (Join-Path $appRun 'request.json')
    $writesBeforeInvalid = $global:deployRAppTest.calls.Count
    $failed = $false
    try { & $worker -Action ApplicationCheck -WorkDirectory $appRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode' }
    catch { $failed = $_.Exception.Message -like '*Invalid application architecture or language*' }
    if (-not $failed -or $global:deployRAppTest.calls.Count -ne $writesBeforeInvalid) { throw 'An unsupported architecture was accepted by the application check.' }
    $request.architecture = 'x64'
    Write-Host 'PASS: interactive application checks compare the selected architecture/language and still count untagged older uploads'
    $global:deployRAppTest.item.name = 'Renamed existing application'
    $global:deployRAppTest.item.tags = @('Windows', 'x64', 'retain-item')
    $global:deployRAppTest.item.versions = @(
        [pscustomobject]@{ versionNo = 1; status = 'Active'; description = 'Application version: 1.2.6'
            contentSize = 100; installationCommandLine = 'old-command'; tags = @('Windows', 'x64', 'retain-version') },
        [pscustomobject]@{ versionNo = 2; status = 'In_Development'; description = 'Application version: 999.0'
            contentSize = 0; installationCommandLine = 'failed-command'; tags = @('Windows', 'x64') },
        [pscustomobject]@{ versionNo = 3; status = 'Active'; description = 'Application version: 888.0'
            contentSize = 100; installationCommandLine = 'x86-command'; tags = @('Windows', 'x86') }
    )
    $request.scheduled = $true
    $request.applicationVersion = '1.2.7'
    $request.itemTags = @()
    $request.versionTags = @()
    $request | ConvertTo-Json | Set-Content (Join-Path $appRun 'request.json')
    & $worker -Action ApplicationCheck -WorkDirectory $appRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode'
    $check = Get-Content (Join-Path $appRun 'result.json') -Raw | ConvertFrom-Json
    if ($check.uploadedBuild -ne '1.2.6.0') { throw 'Scheduled checks counted an incomplete upload or another architecture.' }
    $beforeActive = $global:deployRAppTest.item.versions[0] | ConvertTo-Json -Compress
    & $worker -Action ApplicationUpload -WorkDirectory $appRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode'
    $scheduledResult = Get-Content (Join-Path $appRun 'result.json') -Raw | ConvertFrom-Json
    $scheduledVersion = $global:deployRAppTest.item.versions | Where-Object versionNo -eq 4
    if ($scheduledResult.version -ne 4 -or $scheduledVersion.status -ne '2' -or
        $global:deployRAppTest.item.description -ne 'Generated by DeployR Companion' -or
        $scheduledVersion.description -ne '1.2.7' -or
        ($global:deployRAppTest.item.versions[0] | ConvertTo-Json -Compress) -ne $beforeActive -or
        'retain-item' -notin $global:deployRAppTest.item.tags -or 'retain-version' -notin $scheduledVersion.tags -or
        $global:deployRAppTest.item.name -ne 'Renamed existing application') {
        throw 'Scheduled upload lost GUID binding, changed the active version, or replaced existing tags.'
    }
    $request.applicationVersion = '1.2.8'
    $request.createNewVersion = $false
    $beforeVersions = $global:deployRAppTest.item.versions | ConvertTo-Json -Depth 10 -Compress
    $request | ConvertTo-Json | Set-Content (Join-Path $appRun 'request.json')
    & $worker -Action ApplicationUpload -WorkDirectory $appRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode'
    $fallbackResult = Get-Content (Join-Path $appRun 'result.json') -Raw | ConvertFrom-Json
    $afterVersions = @($global:deployRAppTest.item.versions | Where-Object versionNo -lt 5) | ConvertTo-Json -Depth 10 -Compress
    if ($fallbackResult.version -ne 5 -or $global:deployRAppTest.item.versions.Count -ne 5 -or $beforeVersions -ne $afterVersions) {
        throw 'Scheduled overwrite did not append and preserve all versions when multiple versions existed.'
    }
    $writesBeforeScheduledFailure = $global:deployRAppTest.calls.Count
    $request.createNewVersion = $true
    $request.language = 'fr'
    $request | ConvertTo-Json | Set-Content (Join-Path $appRun 'request.json')
    $failed = $false
    try { & $worker -Action ApplicationCheck -WorkDirectory $appRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode' }
    catch { $failed = $_.Exception.Message -like '*No completed version matches*' }
    if (-not $failed -or $global:deployRAppTest.calls.Count -ne $writesBeforeScheduledFailure) {
        throw 'Scheduled mode accepted another language or changed server content during a failed check.'
    }
    $originalScheduledTags = @($scheduledVersion.tags)
    foreach ($languageTag in @('Language:fr', 'FR')) {
        $scheduledVersion.tags = $originalScheduledTags + $languageTag
        & $worker -Action ApplicationCheck -WorkDirectory $appRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode'
        $check = Get-Content (Join-Path $appRun 'result.json') -Raw | ConvertFrom-Json
        if ($check.uploadedBuild -ne '1.2.7.0') { throw "Completed version with language tag '$languageTag' was not detected." }
    }
    $scheduledVersion.tags = $originalScheduledTags + 'Language:fr'
    $global:deployRAppTest.item.tags += 'Language:fr'
    $legacyVersionBefore = $scheduledVersion | ConvertTo-Json -Compress
    & $worker -Action ApplicationUpload -WorkDirectory $appRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode'
    $localizedResult = Get-Content (Join-Path $appRun 'result.json') -Raw | ConvertFrom-Json
    $localizedVersion = $global:deployRAppTest.item.versions | Where-Object versionNo -eq $localizedResult.version
    if ($localizedResult.version -ne 6 -or 'retain-version' -notin $localizedVersion.tags -or
        ($scheduledVersion | ConvertTo-Json -Compress) -ne $legacyVersionBefore) {
        throw 'Scheduled language-tag normalization lost previous version tags or changed the legacy version.'
    }
    foreach ($tags in @($global:deployRAppTest.item.tags, $localizedVersion.tags)) {
        if ('fr' -notin $tags -or @($tags | Where-Object { $_ -like 'Language:*' }).Count -gt 0) {
            throw 'Scheduled updates did not write plain language codes to item and version tags.'
        }
    }
    $writesBeforeScheduledFailure = $global:deployRAppTest.calls.Count
    $global:deployRAppTest.item = $null
    $request | ConvertTo-Json | Set-Content (Join-Path $appRun 'request.json')
    $failed = $false
    try { & $worker -Action ApplicationUpload -WorkDirectory $appRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode' }
    catch { $failed = $_.Exception.Message -like '*No replacement will be created*' }
    if (-not $failed -or $global:deployRAppTest.calls.Count -ne $writesBeforeScheduledFailure) {
        throw 'A missing scheduled content item was recreated or changed.'
    }
    Write-Host 'PASS: scheduled updates bind by GUID, match completed architecture/language versions, preserve tags, and append rather than overwrite multiple versions'
    foreach ($case in @(
        @{ Append = $true; Status = 'Active' }, @{ Append = $false; Status = 'Active' },
        @{ Append = $true; Status = 'In Development' }, @{ Append = $false; Status = 'In Development' }
    )) {
        $append = $case.Append
        $status = $case.Status
        $original = [pscustomobject]@{
            versionNo = 7; status = 'Active'; description = '1.2.6'; contentSize = 100
            installationCommandLine = 'old-command'; tags = @('Windows', 'x64', 'retain-version')
        }
        $global:deployRAppTest.item = [pscustomobject]@{
            id = $request.existingId; name = 'Renamed existing application'; contentItemType = 'Folder'
            contentItemPurpose = 'Application'; description = 'Generated by DeployR Companion'
            tags = @('Windows', 'x64', 'retain-item'); versions = @($original)
        }
        $before = $original | ConvertTo-Json -Compress
        $request.createNewVersion = $append
        $request.versionStatus = $status
        $request.language = ''
        $request | ConvertTo-Json | Set-Content (Join-Path $appRun 'request.json')
        $global:deployRAppTest.calls.Clear()
        & $worker -Action ApplicationUpload -WorkDirectory $appRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode'
        $result = Get-Content (Join-Path $appRun 'result.json') -Raw | ConvertFrom-Json
        $expectedNumber = if ($append) { 8 } else { 7 }
        $expectedCount = if ($append) { 2 } else { 1 }
        $expectedStatus = if ($status -eq 'Active') { 0 } else { 2 }
        $updated = $global:deployRAppTest.item.versions | Where-Object versionNo -eq $expectedNumber
        if ($result.version -ne $expectedNumber -or $global:deployRAppTest.item.versions.Count -ne $expectedCount -or
            $global:deployRAppTest.calls -notcontains "upload:$expectedNumber" -or $updated.description -ne '1.2.8' -or
            $updated.status -ne $expectedStatus -or $result.status -ne $status -or 'retain-version' -notin $updated.tags -or
            'retain-item' -notin $global:deployRAppTest.item.tags) {
            throw "Scheduled single-version handling failed (Append=$append; status=$status)."
        }
        if ($append -and ($original | ConvertTo-Json -Compress) -ne $before) {
            throw 'Append modified the existing single version.'
        }
        if (-not $append -and @($global:deployRAppTest.calls | Where-Object { $_ -like 'create-*' }).Count -ne 0) {
            throw 'Overwrite created a new content item or version.'
      }
    }
    Write-Host 'PASS: scheduled Append and Overwrite apply and confirm Active/In Development, preserving existing versions or replacing the sole version as requested'
    $global:deployRAppTest.item.versions[0].description = '1.2.6'
    $before = $global:deployRAppTest.item.versions[0] | ConvertTo-Json -Compress
    $global:deployRAppTest.addVersionDuringCapture = $true
    $request.versionStatus = 'Active'
    $request | ConvertTo-Json | Set-Content (Join-Path $appRun 'request.json')
    $global:deployRAppTest.calls.Clear()
    & $worker -Action ApplicationUpload -WorkDirectory $appRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode'
    $result = Get-Content (Join-Path $appRun 'result.json') -Raw | ConvertFrom-Json
    if ($result.version -ne 9 -or $result.status -ne 'Active' -or $global:deployRAppTest.calls -notcontains 'upload:9' -or
        ($global:deployRAppTest.item.versions | Where-Object versionNo -eq 9).status -ne 0 -or
        $global:deployRAppTest.item.versions.Count -ne 3 -or
        ($global:deployRAppTest.item.versions[0] | ConvertTo-Json -Compress) -ne $before) {
        throw 'Overwrite failed to recheck the version count after local image capture.'
    }
    Write-Host 'PASS: overwrite rechecks after capture and appends when another version was added during preparation'
    $request.versionStatus = 'Deprecated'
    $request | ConvertTo-Json | Set-Content (Join-Path $appRun 'request.json')
    $beforeInvalid = $global:deployRAppTest.calls.Count
    $failed = $false
    try { & $worker -Action ApplicationUpload -WorkDirectory $appRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode' }
    catch { $failed = $_.Exception.Message -like '*status must be Active or In Development*' }
    if (-not $failed -or $global:deployRAppTest.calls.Count -ne $beforeInvalid) {
        throw 'An invalid status was ignored or caused server writes.'
    }
    $request.versionStatus = 'Active'
    $request.applicationVersion = '1.2.9'
    $request | ConvertTo-Json | Set-Content (Join-Path $appRun 'request.json')
    $global:deployRAppTest.refuseActive = $true
    $failed = $false
    try { & $worker -Action ApplicationUpload -WorkDirectory $appRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode' }
    catch { $failed = $_.Exception.Message -like "*requested status 'Active' could not be verified*" }
    finally { $global:deployRAppTest.refuseActive = $false }
    if (-not $failed) { throw 'The worker reported success when the requested status was not applied.' }
    $request.applicationVersion = '1.2.10'
    $request | ConvertTo-Json | Set-Content (Join-Path $appRun 'request.json')
    $global:deployRAppTest.emptyUpload = $true
    $global:deployRAppTest.calls.Clear()
    $failed = $false
    try { & $worker -Action ApplicationUpload -WorkDirectory $appRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode' }
    catch { $failed = $_.Exception.Message -like '*does not have confirmed content*' }
    finally { $global:deployRAppTest.emptyUpload = $false }
    if (-not $failed -or @($global:deployRAppTest.calls | Where-Object { $_ -like 'save-version:*' }).Count -ne 0) {
        throw 'An empty upload received its requested Active status.'
    }
    Write-Host 'PASS: scheduled status validation rejects unsupported values, detects unapplied status, and never activates an unconfirmed upload'
    $global:deployRAppTest.item = $null
    $request.scheduled = $false
    $request.applicationVersion = '1.2.8'
    $request.Remove('versionStatus')
    $request.createNewVersion = $true
    $request.existingId = ''
    $request.language = ''
    $request | ConvertTo-Json | Set-Content (Join-Path $appRun 'request.json')
    & $worker -Action ApplicationUpload -WorkDirectory $appRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode'
    if ($global:deployRAppTest.item.description -ne 'Generated by DeployR Companion' -or
        $global:deployRAppTest.item.versions.Count -ne 1 -or
        $global:deployRAppTest.item.versions[0].description -ne '1.2.8') {
        throw 'Creating an application did not separate its item description from its version number.'
    }
    Write-Host 'PASS: application creation, manual updates, and scheduled uploads keep the item description generic and the version description numeric'

    $stifleRWorkerRoot = Join-Path $root 'stifler-worker'
    New-Item -ItemType Directory -Path $stifleRWorkerRoot | Out-Null
    foreach ($name in @('CompanionWorker.ps1', 'CompanionClient.ps1', 'CompanionCommandTrace.ps1', 'CompanionProductUpdates.ps1', 'CompanionStifleRClient.ps1')) {
        Copy-Item -LiteralPath (Join-Path (Split-Path $worker) $name) -Destination (Join-Path $stifleRWorkerRoot $name)
    }
    @'
function Get-TwoPintLocalServerUrl { 'https://example.test:7443' }
function Test-TwoPintAdministrator { $true }
function Get-TwoPintMsiInfo {
    param([string]$Path)
    [pscustomobject]@{ ProductName = 'StifleR Client'; ProductVersion = '1.2.8'; Manufacturer = '2Pint Software AB' }
}
function Assert-TwoPintInstaller { param([string]$Path) }
'@ | Add-Content -LiteralPath (Join-Path $stifleRWorkerRoot 'CompanionProductUpdates.ps1')
    $stifleRWorker = Join-Path $stifleRWorkerRoot 'CompanionWorker.ps1'
    $stifleRFolder = Join-Path $root 'stifler-content'
    New-Item -ItemType Directory -Path $stifleRFolder | Out-Null
    $client = Join-Path $stifleRFolder 'StifleR-ClientApp-x64.msi'
    $clientSettings = Join-Path $stifleRFolder 'StifleRClient.2psImport'
    [IO.File]::WriteAllText($client, 'fixture client')
    [IO.File]::WriteAllText($clientSettings, '{"SettingsOptions":{"LogEventLevel":"Information"}}')
    $request = @{
        server = 'https://example.test:7443'; modulePath = $module; name = '2Pint StifleR Client'
        existingId = ''; expectedVersion = 0; contentFolder = $stifleRFolder
        installerFile = 'StifleR-ClientApp-x64.msi'; applicationVersion = '1.2.8'
        architecture = 'x64'; language = ''; createNewVersion = $false; versionStatus = 'Active'
        installationCommand = 'msiexec.exe /i "StifleR-ClientApp-x64.msi" AUTOSTART=1 REBOOT=ReallySuppress OPTIONS="%WorkingDir%\StifleRClient.2psImport" /qn /l*v "C:\Windows\Temp\StifleRClientInstall.log"'
        installerSha256 = (Get-FileHash $client).Hash; settingsSha256 = (Get-FileHash $clientSettings).Hash
    }
    $global:deployRAppTest.item = $null
    $request | ConvertTo-Json | Set-Content (Join-Path $appRun 'request.json')
    & $stifleRWorker -Action StifleRClientUpload -WorkDirectory $appRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode'
    $result = Get-Content (Join-Path $appRun 'result.json') -Raw | ConvertFrom-Json
    if ($result.version -ne 1 -or $result.status -ne 'Active' -or $global:deployRAppTest.item.versions[0].status -ne 0) {
        throw 'StifleR creation did not create an Active version 1.'
    }
    $request.existingId = $global:deployRAppTest.item.id
    $request.expectedVersion = 7
    $global:deployRAppTest.item.versions[0].versionNo = 7
    $global:deployRAppTest.item.versions[0].tags = @('retain-legacy-tag')
    $global:deployRAppTest.item.versions = @([pscustomobject]@{
        versionNo = 1; status = 'Active'; description = '1.2.7'; contentSize = 100
        installationCommandLine = 'older-command'; tags = @('older-tag')
    }) + $global:deployRAppTest.item.versions
    $older = $global:deployRAppTest.item.versions[0] | ConvertTo-Json -Compress
    foreach ($append in @($false, $true)) {
        $request.createNewVersion = $append
        $request.versionStatus = if ($append) { 'In Development' } else { 'Active' }
        $request | ConvertTo-Json | Set-Content (Join-Path $appRun 'request.json')
        $global:deployRAppTest.calls.Clear()
        & $stifleRWorker -Action StifleRClientUpload -WorkDirectory $appRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode'
        $result = Get-Content (Join-Path $appRun 'result.json') -Raw | ConvertFrom-Json
        $expected = if ($append) { 8 } else { 7 }
        $updated = $global:deployRAppTest.item.versions | Where-Object versionNo -eq $expected
        if ($result.version -ne $expected -or $result.status -ne $request.versionStatus -or
            $global:deployRAppTest.calls -notcontains "upload:$expected" -or 'retain-legacy-tag' -notin $updated.tags -or
            ($global:deployRAppTest.item.versions[0] | ConvertTo-Json -Compress) -ne $older) {
            throw 'Same-client-version StifleR settings publish did not safely overwrite latest/append and preserve older content/tags.'
        }
    }
    $request.expectedVersion = 8
    $request.createNewVersion = $false
    [IO.File]::AppendAllText($clientSettings, ' ')
    $request | ConvertTo-Json | Set-Content (Join-Path $appRun 'request.json')
    $global:deployRAppTest.calls.Clear()
    $failed = $false
    try { & $stifleRWorker -Action StifleRClientUpload -WorkDirectory $appRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode' }
    catch { $failed = $_.Exception.Message -like '*package changed*' }
    if (-not $failed -or $global:deployRAppTest.calls.Count -ne 0) { throw 'Modified settings were uploaded after preparation.' }
    $request.settingsSha256 = (Get-FileHash $clientSettings).Hash
    $request.expectedVersion = 7
    $request | ConvertTo-Json | Set-Content (Join-Path $appRun 'request.json')
    $failed = $false
    try { & $stifleRWorker -Action StifleRClientUpload -WorkDirectory $appRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode' }
    catch { $failed = $_.Exception.Message -like '*content version changed*' }
    if (-not $failed -or $global:deployRAppTest.calls.Count -ne 0) { throw 'A stale StifleR version was overwritten.' }
    $global:deployRAppTest.item.versions = @($global:deployRAppTest.item.versions | Where-Object versionNo -ne 8)
    $global:deployRAppTest.addVersionDuringCapture = $true
    $failed = $false
    try { & $stifleRWorker -Action StifleRClientUpload -WorkDirectory $appRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode' }
    catch { $failed = $_.Exception.Message -like '*content version changed during preparation*' }
    if (-not $failed -or $global:deployRAppTest.calls.Count -ne 0) { throw 'StifleR publishing ignored a version added during capture.' }
    $request.expectedVersion = 8
    ($global:deployRAppTest.item.versions | Where-Object versionNo -eq 8).description = '1.2.9'
    ($global:deployRAppTest.item.versions | Where-Object versionNo -eq 8).contentSize = 100
    $request | ConvertTo-Json | Set-Content (Join-Path $appRun 'request.json')
    $failed = $false
    try { & $stifleRWorker -Action StifleRClientUpload -WorkDirectory $appRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode' }
    catch { $failed = $_.Exception.Message -like '*older than the uploaded client*' }
    if (-not $failed -or $global:deployRAppTest.calls.Count -ne 0) { throw 'A known newer StifleR client was downgraded.' }
    Write-Host 'PASS: StifleR creation, same-version settings updates, latest (non-v1) overwrite/append, statuses, older-version/tag preservation, and stale-content guards'

    $global:deployRAppTest.item = $null
    $global:deployRAppTest.calls.Clear()
    $wingetFolder = Join-Path $root 'winget-content'
    New-Item -ItemType Directory -Path $wingetFolder | Out-Null
    'fixture installer' | Set-Content -LiteralPath (Join-Path $wingetFolder 'fixture.exe')
    $wingetRun = Join-Path $root 'winget-run'
    New-Item -ItemType Directory -Path $wingetRun | Out-Null
    $wingetRequest = @{
        server = 'https://example.test:7443'; modulePath = $module; name = 'Example WinGet App'
        wingetPackageId = 'Contoso.FixtureApp'; applicationVersion = '4.2.0-beta.1'
        architecture = 'arm64'; existingId = ''; expectedUploadedBuild = ''
        contentFolder = $wingetFolder; installerFile = 'fixture.exe'
        installationCommand = '"fixture.exe" /S'; sha256 = (Get-FileHash -LiteralPath (Join-Path $wingetFolder 'fixture.exe')).Hash
        createNewVersion = $true; itemTags = @(); versionTags = @()
    }
    $wingetRequest | ConvertTo-Json | Set-Content (Join-Path $wingetRun 'request.json')
    & $worker -Action WinGetCheck -WorkDirectory $wingetRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode'
    $wingetCheck = Get-Content -LiteralPath (Join-Path $wingetRun 'result.json') -Raw | ConvertFrom-Json
    if ($wingetCheck.id -ne '' -or $wingetCheck.uploadedBuild -ne '' -or
        $wingetCheck.duplicate -or $wingetCheck.identityConflict) {
        throw 'WinGet preflight did not report a new package with no existing versions.'
    }
    $validWingetName = $wingetRequest.name
    foreach ($invalidName in @("Bad`nApp [Contoso.FixtureApp]", ('N' * 257))) {
        $wingetRequest.name = $invalidName
        $wingetRequest | ConvertTo-Json | Set-Content (Join-Path $wingetRun 'request.json')
        $global:deployRAppTest.calls.Clear()
        $failed = $false
        try { & $worker -Action WinGetCheck -WorkDirectory $wingetRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode' }
        catch {
            $failed = if ($invalidName -match '[\p{Cc}]') {
                $_.Exception.Message -like '*control characters*'
            } else {
                $_.Exception.Message -like '*256 characters*'
            }
        }
        if (-not $failed -or @($global:deployRAppTest.calls | Where-Object { $_ -ne 'connect' }).Count -gt 0) {
            throw 'WinGet accepted an unsafe/overlong name or read metadata before rejecting it.'
        }
    }
    $wingetRequest.name = $validWingetName
    $wingetRequest | ConvertTo-Json | Set-Content (Join-Path $wingetRun 'request.json')
    $validWingetHash = $wingetRequest.sha256
    $wingetRequest.sha256 = 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
    $wingetRequest | ConvertTo-Json | Set-Content (Join-Path $wingetRun 'request.json')
    $failed = $false
    try { & $worker -Action WinGetUpload -WorkDirectory $wingetRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode' }
    catch { $failed = $_.Exception.Message -like '*changed after manifest verification*' }
    if (-not $failed -or $global:deployRAppTest.calls -contains 'create-item') {
        throw 'WinGet upload did not reject a changed installer hash before creating server metadata.'
    }
    $wingetRequest.sha256 = $validWingetHash
    $wingetRequest | ConvertTo-Json | Set-Content (Join-Path $wingetRun 'request.json')
    $global:deployRAppTest.calls.Clear()
    $global:deployRAppTest.verifyWinGetLease = $true
    $global:deployRAppTest.leaseBlocked = $false
    & $worker -Action WinGetUpload -WorkDirectory $wingetRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode'
    $wingetResult = Get-Content -LiteralPath (Join-Path $wingetRun 'result.json') -Raw | ConvertFrom-Json
    $wingetVersion = $global:deployRAppTest.item.versions | Select-Object -First 1
    if ($wingetResult.version -ne 1 -or $wingetResult.status -ne 'In Development' -or
        $global:deployRAppTest.item.description -notmatch 'WinGet package ID: Contoso\.FixtureApp' -or
        @($global:deployRAppTest.item.tags).Count -ne 0 -or
        $wingetVersion.description -ne 'WinGet version: 4.2.0-beta.1' -or
        $wingetVersion.status -notin @('2', 'In_Development') -or
        @($wingetVersion.tags).Count -ne 2 -or 'Windows' -notin $wingetVersion.tags -or
        'arm64' -notin $wingetVersion.tags -or
        $wingetVersion.installationCommandLine -ne '"fixture.exe" /S' -or
        -not $global:deployRAppTest.leaseBlocked -or
        $global:deployRAppTest.calls -notcontains 'upload:1') {
        throw 'WinGet upload did not create an In Development version with Windows/architecture tags and the opaque version text.'
    }
    $global:deployRAppTest.verifyWinGetLease = $false
    Write-Host 'PASS: WinGet preflight and append-only opaque-version upload keep packages In Development'

    $wingetVersion.tags = @($wingetVersion.tags) + 'CustomTag'
    $wingetRequest.existingId = $global:deployRAppTest.item.id
    $wingetRequest.architecture = 'x64'
    $wingetRequest.applicationVersion = '4.2.0-beta.1'
    $wingetRequest.expectedUploadedBuild = ''
    $wingetRequest | ConvertTo-Json | Set-Content (Join-Path $wingetRun 'request.json')
    & $worker -Action WinGetCheck -WorkDirectory $wingetRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode'
    $x64Check = Get-Content -LiteralPath (Join-Path $wingetRun 'result.json') -Raw | ConvertFrom-Json
    if ($x64Check.duplicate -or $x64Check.identityConflict -or $x64Check.uploadedBuild -ne '') {
        throw 'WinGet treated an arm64 upload as a duplicate or uploaded build for x64.'
    }
    & $worker -Action WinGetUpload -WorkDirectory $wingetRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode'
    $x64Version = $global:deployRAppTest.item.versions | Where-Object { [int]$_.versionNo -eq 2 }
    if ($null -eq $x64Version -or 'Windows' -notin $x64Version.tags -or 'x64' -notin $x64Version.tags) {
        throw 'WinGet did not append the same version for a different architecture with architecture tags.'
    }
    $wingetRequest.architecture = 'arm64'
    $wingetRequest.expectedUploadedBuild = '4.2.0-beta.1'
    $wingetRequest.applicationVersion = 'v5.0-rc'
    $wingetRequest | ConvertTo-Json | Set-Content (Join-Path $wingetRun 'request.json')
    & $worker -Action WinGetUpload -WorkDirectory $wingetRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode'
    $appendedWinGetVersion = $global:deployRAppTest.item.versions | Where-Object { [int]$_.versionNo -eq 3 }
    if ($global:deployRAppTest.item.versions.Count -ne 3 -or
        $appendedWinGetVersion.description -ne 'WinGet version: v5.0-rc') {
        throw 'WinGet upload replaced existing content or rejected a nonnumeric package version.'
    }
    $global:deployRAppTest.calls.Clear()
    $wingetRequest.applicationVersion = '6.0'
    $wingetRequest.expectedUploadedBuild = '4.2.0-beta.1'
    $wingetRequest | ConvertTo-Json | Set-Content (Join-Path $wingetRun 'request.json')
    $failed = $false
    try { & $worker -Action WinGetUpload -WorkDirectory $wingetRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode' }
    catch { $failed = $_.Exception.Message -like '*changed after preflight*' }
    if (-not $failed -or $global:deployRAppTest.calls -contains 'create-version:4' -or
        $global:deployRAppTest.calls -contains 'upload:4') {
        throw 'WinGet upload did not reject a stale uploadedBuild snapshot before writing.'
    }
    $wingetRequest.applicationVersion = 'v5.0-rc'
    $wingetRequest.expectedUploadedBuild = 'v5.0-rc'
    $wingetRequest | ConvertTo-Json | Set-Content (Join-Path $wingetRun 'request.json')
    $global:deployRAppTest.calls.Clear()
    & $worker -Action WinGetCheck -WorkDirectory $wingetRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode'
    $duplicateCheck = Get-Content -LiteralPath (Join-Path $wingetRun 'result.json') -Raw | ConvertFrom-Json
    if (-not $duplicateCheck.duplicate -or $duplicateCheck.identityConflict -or
        $duplicateCheck.uploadedBuild -ne 'v5.0-rc') {
        throw 'WinGet preflight did not flag an already uploaded opaque version.'
    }
    $failed = $false
    try { & $worker -Action WinGetUpload -WorkDirectory $wingetRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode' }
    catch { $failed = $_.Exception.Message -like '*already uploaded*' }
    if (-not $failed -or $global:deployRAppTest.calls -contains 'create-version:4') {
        throw 'WinGet duplicate upload was not stopped before writes.'
    }

    $wingetRequest.applicationVersion = '6.0'
    $wingetRequest.expectedUploadedBuild = 'v5.0-rc'
    $wingetRequest.installationCommand = '"fixture.exe" /S & whoami'
    $wingetRequest | ConvertTo-Json | Set-Content (Join-Path $wingetRun 'request.json')
    $global:deployRAppTest.calls.Clear()
    $failed = $false
    try { & $worker -Action WinGetUpload -WorkDirectory $wingetRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode' }
    catch { $failed = $_.Exception.Message -like '*unsafe or unsupported*' }
    if (-not $failed -or $global:deployRAppTest.calls -contains 'create-version:4') {
        throw 'WinGet upload accepted unsafe installer switches or wrote server metadata.'
    }

    $global:deployRAppTest.item.description = 'Generated by DeployR Companion'
    $wingetRequest | ConvertTo-Json | Set-Content (Join-Path $wingetRun 'request.json')
    & $worker -Action WinGetCheck -WorkDirectory $wingetRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode'
    $collision = Get-Content -LiteralPath (Join-Path $wingetRun 'result.json') -Raw | ConvertFrom-Json
    if ($collision.duplicate -or -not $collision.identityConflict -or $collision.id -ne '' -or
        $global:deployRAppTest.calls -contains 'create-version:4') {
        throw 'WinGet preflight did not distinguish a name-only identity collision from an uploaded duplicate.'
    }
    Write-Host 'PASS: WinGet duplicate and stale checks, platform/architecture tags, safe switches, and identity-conflict reporting'
}
finally {
    Remove-Item Function:\global:Get-Service -ErrorAction SilentlyContinue
    Remove-Variable companionTestService -Scope Global -ErrorAction SilentlyContinue
    Remove-Item Function:\global:Invoke-RestMethod -ErrorAction SilentlyContinue
    Remove-Item Function:\global:New-WindowsImage -ErrorAction SilentlyContinue
    Remove-Module MockDeployR -ErrorAction SilentlyContinue
    Remove-Variable deployRAppTest -Scope Global -ErrorAction SilentlyContinue
    Remove-Variable officeTest -Scope Global -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
}
