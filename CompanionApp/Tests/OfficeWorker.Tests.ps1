#Requires -Version 7.0

<#
.SYNOPSIS
    Tests Office and application content creation and upload.
.DESCRIPTION
    Exercises Office uploads with a mock dashboard and application uploads with
    a mock authenticated DeployR module, including stale checks and new versions.
    No server is contacted.
.EXAMPLE
    pwsh -NoProfile -File .\Tests\OfficeWorker.Tests.ps1
.NOTES
    Author: Not specified
    Created: 2026-12-12
    Change History:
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
    [IO.File]::WriteAllText($ImagePath, 'fixture WIM')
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
        if ($global:officeTest.stopLargeFile -and $filename -eq 'content/Office/Data/oversized.dat') {
            throw 'Reached the first oversized-file chunk.'
        }
        return
    }
    if ($Uri -match '/versions/(\d+)$' -and $Method -eq 'GET') { return $global:officeTest.versions[[int]$Matches[1]] }
    if ($Uri -eq 'https://example.test/api/content-items/a0b0c0d0-0000-0000-0000-000000000001' -and $Method -eq 'GET') { return $global:officeTest.item }
    throw "Unexpected dashboard request: $Method $Uri"
}

try {
    $content = Join-Path $root 'content'
    New-Item -ItemType Directory -Path (Join-Path $content 'Office\Data\16.0.20625.20206') -Force | Out-Null
    'fixture' | Set-Content (Join-Path $content 'setup.exe')
    '<Configuration><Add OfficeClientEdition="64"><Product ID="O365ProPlusRetail"><Language ID="en-US"/><Language ID="fr-FR"/></Product></Add></Configuration>' |
        Set-Content (Join-Path $content 'configuration.xml')
    'nested' | Set-Content (Join-Path $content 'Office\Data\nested.dat')
    'build' | Set-Content (Join-Path $content 'Office\Data\16.0.20625.20206\build.dat')
    $large = [IO.File]::Create((Join-Path $content 'Office\Data\large.dat'))
    try { $large.SetLength(32MB + 3) } finally { $large.Dispose() }
    $credential = [pscredential]::new('domain\fixture', (ConvertTo-SecureString 'fixture' -AsPlainText -Force))
    $session = @{}
    $request = @{ dashboardUrl = 'https://example.test/Dashboard'; name = 'Office'; existingId = ''; contentFolder = $content
        itemTags = @('item-only'); versionTags = @('version-only') }
    $run = Join-Path $root 'run'
    New-Item -ItemType Directory -Path $run | Out-Null
    $request | ConvertTo-Json | Set-Content (Join-Path $run 'request.json')
    & $worker -Action OfficeCheck -WorkDirectory $run -Session $session -DashboardCredential $credential
    & $worker -Action OfficeUpload -WorkDirectory $run -Session $session -DashboardCredential $credential
    $result = Get-Content (Join-Path $run 'result.json') -Raw | ConvertFrom-Json
    if ($result.version -ne 1 -or ($global:officeTest.writes -join ',') -ne 'create,version,start,stop') { throw 'Unexpected creation order.' }
    if ($global:officeTest.item.description -ne 'Offline Office installation - build 16.0.20625.20206' -or
        $global:officeTest.versions[1].description -ne $global:officeTest.item.description) { throw 'Build descriptions were not saved.' }
    foreach ($tag in @('Windows', 'x64', 'en-US', 'fr-FR')) {
        if ($tag -notin $global:officeTest.item.tags -or $tag -notin $global:officeTest.versions[1].tags) { throw "Missing tag: $tag" }
    }
    if ('item-only' -notin $global:officeTest.item.tags -or 'item-only' -in $global:officeTest.versions[1].tags -or
        'version-only' -notin $global:officeTest.versions[1].tags -or 'version-only' -in $global:officeTest.item.tags) {
        throw 'Office user tags were not kept separate between item and version.'
    }
    foreach ($path in @('content/setup.exe', 'content/configuration.xml', 'content/Office/Data/nested.dat')) {
        if ($path -notin $global:officeTest.files) { throw "Missing upload path: $path" }
    }
    if ('content/Office/Data/large.dat|0|2|33554432' -notin $global:officeTest.chunks -or
        'content/Office/Data/large.dat|1|2|3' -notin $global:officeTest.chunks) {
        throw 'A large file was not split into the expected chunks.'
    }
    $failed = $false
    try { & $worker -Action OfficeUpload -WorkDirectory $run -Session $session -DashboardCredential $credential }
    catch { $failed = $_.Exception.Message -like '*changed since confirmation*' }
    if (-not $failed -or $global:officeTest.writes.Count -ne 4) { throw 'Stale preflight was not rejected.' }
    $request.existingId = $result.id
    $request | ConvertTo-Json | Set-Content (Join-Path $run 'request.json')
    & $worker -Action OfficeUpload -WorkDirectory $run -Session $session -DashboardCredential $credential
    $skipped = Get-Content (Join-Path $run 'result.json') -Raw | ConvertFrom-Json
    if (-not $skipped.skipped -or $global:officeTest.writes.Count -ne 4) { throw 'Identical build was not skipped before writing.' }
    Rename-Item -LiteralPath (Join-Path $content 'Office\Data\16.0.20625.20206') -NewName '16.0.20625.20205'
    & $worker -Action OfficeUpload -WorkDirectory $run -Session $session -DashboardCredential $credential
    $skipped = Get-Content (Join-Path $run 'result.json') -Raw | ConvertFrom-Json
    if (-not $skipped.skipped -or $global:officeTest.writes.Count -ne 4) { throw 'Older build was not skipped before writing.' }
    Rename-Item -LiteralPath (Join-Path $content 'Office\Data\16.0.20625.20205') -NewName '16.0.20625.20207'
    & $worker -Action OfficeUpload -WorkDirectory $run -Session $session -DashboardCredential $credential
    if ($global:officeTest.versions.Count -ne 1 -or ($global:officeTest.writes -join ',') -ne 'create,version,start,stop,start,stop') {
        throw 'Default upload did not replace version 1.'
    }
    $request.createNewVersion = $true
    Rename-Item -LiteralPath (Join-Path $content 'Office\Data\16.0.20625.20207') -NewName '16.0.20625.20208'
    $request | ConvertTo-Json | Set-Content (Join-Path $run 'request.json')
    & $worker -Action OfficeUpload -WorkDirectory $run -Session $session -DashboardCredential $credential
    $newResult = Get-Content (Join-Path $run 'result.json') -Raw | ConvertFrom-Json
    if ($newResult.version -ne 2 -or $global:officeTest.versions.Count -ne 2) { throw 'Optional new version was not created.' }
    $version2Before = $global:officeTest.versions[2] | ConvertTo-Json -Compress
    $request.createNewVersion = $false
    Rename-Item -LiteralPath (Join-Path $content 'Office\Data\16.0.20625.20208') -NewName '16.0.20625.20209'
    $request | ConvertTo-Json | Set-Content (Join-Path $run 'request.json')
    & $worker -Action OfficeUpload -WorkDirectory $run -Session $session -DashboardCredential $credential
    if (($global:officeTest.versions[2] | ConvertTo-Json -Compress) -ne $version2Before) { throw 'Replacing version 1 changed version 2.' }
    $request | ConvertTo-Json | Set-Content (Join-Path $run 'request.json')
    $global:officeTest.failUpload = $true
    Rename-Item -LiteralPath (Join-Path $content 'Office\Data\16.0.20625.20209') -NewName '16.0.20625.20210'
    $failed = $false
    try { & $worker -Action OfficeUpload -WorkDirectory $run -Session $session -DashboardCredential $credential }
    catch { $failed = $_.Exception.Message -like '*Simulated upload failure*' }
    if (-not $failed -or $global:officeTest.writes[-1] -ne 'start') { throw 'Upload failure was not propagated.' }
    $global:officeTest.failUpload = $false
    $global:officeTest.stopLargeFile = $true
    $oversizedPath = Join-Path $content 'Office\Data\oversized.dat'
    [IO.File]::WriteAllBytes($oversizedPath, [byte[]]::new(0))
    # A sparse file exercises the actual 2.9 GB length without allocating 2.9 GB.
    $sparseResult = & fsutil sparse setflag $oversizedPath 2>&1
    if ($LASTEXITCODE -ne 0) { throw "Unable to create a sparse test file: $sparseResult" }
    $oversized = [IO.File]::OpenWrite($oversizedPath)
    try { $oversized.SetLength(2939026850) } finally { $oversized.Dispose() }
    $failed = $false
    try { & $worker -Action OfficeUpload -WorkDirectory $run -Session $session -DashboardCredential $credential }
    catch { $failed = $_.Exception.Message -like '*Reached the first oversized-file chunk*' }
    if (-not $failed -or 'content/Office/Data/oversized.dat|0|88|33554432' -notin $global:officeTest.chunks) {
        throw 'A file larger than 2 GB did not reach its first correctly sized upload chunk.'
    }
    Write-Host 'PASS: dashboard Office creation, nested paths, large-file chunks, stale preflight, and upload failures'
    $applicationId = 'a0b0c0d0-0000-0000-0000-000000000001'
    $global:officeTest.application = $true
    $global:officeTest.item = [pscustomobject]@{
        id = $applicationId; name = '7-Zip'; contentItemType = 1; contentItemPurpose = 1
        description = 'Application version: 1.2.2'; tags = @('keep')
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
    $dashboardApplicationRun = Join-Path $root 'dashboard-application-run'
    New-Item -ItemType Directory -Path $dashboardApplicationRun | Out-Null
    $dashboardApplicationRequest = @{
        dashboardUrl = 'https://example.test/Dashboard'; name = '7-Zip'; existingId = $applicationId
        contentFolder = $applicationFolder; installerFile = 'installer.msi'
        installationCommand = 'msiexec.exe /i "installer.msi" /qn /norestart'; applicationVersion = '1.2.3'
        architecture = 'x64'; itemTags = @('item-only'); versionTags = @('version-only'); createNewVersion = $true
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
        $global:officeTest.item.description -ne 'Application version: 1.2.3' -or
        'item-only' -notin $global:officeTest.item.tags -or
        'version-only' -notin $uploadedApplicationVersion.tags -or
        $uploadedApplicationVersion.installationCommandLine -ne $dashboardApplicationRequest.installationCommand) {
        throw 'Remote Dashboard-authenticated application upload did not create and verify the requested version.'
    }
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
        @($Form.files).Count -ne 1 -or $Form.files[0].Name -ne 'application-content.wim') {
        throw 'Invalid authenticated precompressed upload.'
    }
    $versionNumber = [int]$Matches[1]
    $version = $global:deployRAppTest.item.versions | Where-Object { [int]$_.versionNo -eq $versionNumber }
    $version.contentSize = 128
    $global:deployRAppTest.calls.Add("upload:$versionNumber")
}
'@ | Set-Content -LiteralPath $module -Encoding utf8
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
        $global:deployRAppTest.item.description -ne 'Application version: 1.2.3' -or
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
        $global:deployRAppTest.item.versions[0].description -ne 'Application version: 1.2.4' -or
        $global:deployRAppTest.item.versions[1].description -ne 'Application version: 1.2.3' -or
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
        ($global:deployRAppTest.item.versions[0] | ConvertTo-Json -Compress) -ne $beforeActive -or
        'retain-item' -notin $global:deployRAppTest.item.tags -or 'retain-version' -notin $scheduledVersion.tags -or
        $global:deployRAppTest.item.name -ne 'Renamed existing application') {
        throw 'Scheduled upload lost GUID binding, changed the active version, or replaced existing tags.'
    }
    $request.applicationVersion = '1.2.8'
    $request.createNewVersion = $false
    $writesBeforeScheduledFailure = $global:deployRAppTest.calls.Count
    $request | ConvertTo-Json | Set-Content (Join-Path $appRun 'request.json')
    $failed = $false
    try { & $worker -Action ApplicationUpload -WorkDirectory $appRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode' }
    catch { $failed = $_.Exception.Message -like '*must create a new version*' }
    if (-not $failed -or $global:deployRAppTest.calls.Count -ne $writesBeforeScheduledFailure) {
        throw 'Scheduled mode allowed version 1 replacement.'
    }
    $request.createNewVersion = $true
    $request.language = 'fr'
    $request | ConvertTo-Json | Set-Content (Join-Path $appRun 'request.json')
    $failed = $false
    try { & $worker -Action ApplicationCheck -WorkDirectory $appRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode' }
    catch { $failed = $_.Exception.Message -like '*No completed version matches*' }
    if (-not $failed) { throw 'Scheduled mode treated another language as an installed matching version.' }
    $scheduledVersion.tags += 'Language:fr'
    & $worker -Action ApplicationCheck -WorkDirectory $appRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode'
    $check = Get-Content (Join-Path $appRun 'result.json') -Raw | ConvertFrom-Json
    if ($check.uploadedBuild -ne '1.2.7.0') { throw 'Language-scoped completed version was not detected.' }
    $global:deployRAppTest.item = $null
    $request | ConvertTo-Json | Set-Content (Join-Path $appRun 'request.json')
    $failed = $false
    try { & $worker -Action ApplicationUpload -WorkDirectory $appRun -Session $applicationSession -ConnectionPasscode 'fixture-passcode' }
    catch { $failed = $_.Exception.Message -like '*No replacement will be created*' }
    if (-not $failed -or $global:deployRAppTest.calls.Count -ne $writesBeforeScheduledFailure) {
        throw 'A missing scheduled content item was recreated or changed.'
    }
    Write-Host 'PASS: scheduled updates bind by GUID, match completed architecture/language versions, preserve tags, and never replace active content or recreate missing items'
}
finally {
    Remove-Item Function:\global:Invoke-RestMethod -ErrorAction SilentlyContinue
    Remove-Item Function:\global:New-WindowsImage -ErrorAction SilentlyContinue
    Remove-Module MockDeployR -ErrorAction SilentlyContinue
    Remove-Variable deployRAppTest -Scope Global -ErrorAction SilentlyContinue
    Remove-Variable officeTest -Scope Global -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
}
