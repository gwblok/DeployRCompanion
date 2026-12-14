#Requires -Version 7.0

<#
.SYNOPSIS
    Tests dashboard-based Office content creation and upload.
.DESCRIPTION
    Exercises the worker with a mock dashboard, including nested upload paths,
    stale checks, and error propagation. No server is contacted.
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
    $global:officeTest.application = $true
    $global:officeTest.item = $null
    $global:officeTest.versions = @{}
    $global:officeTest.writes.Clear()
    $global:officeTest.files.Clear()
    $global:officeTest.stopLargeFile = $false
    $appFolder = Join-Path $root 'application'
    New-Item -ItemType Directory -Path $appFolder | Out-Null
    'fixture' | Set-Content (Join-Path $appFolder 'installer.msi')
    $request = @{ dashboardUrl = 'https://example.test/Dashboard'; name = 'Jiffshot'; existingId = ''; contentFolder = $appFolder
        installerFile = 'installer.msi'; installationCommand = 'msiexec.exe /i "installer.msi" /qn /norestart'
        applicationVersion = '1.2.3'; architecture = 'x64'; itemTags = @('item-only'); versionTags = @('version-only') }
    $request | ConvertTo-Json | Set-Content (Join-Path $run 'request.json')
    & $worker -Action ApplicationCheck -WorkDirectory $run -Session $session -DashboardCredential $credential
    & $worker -Action ApplicationUpload -WorkDirectory $run -Session $session -DashboardCredential $credential
    $result = Get-Content (Join-Path $run 'result.json') -Raw | ConvertFrom-Json
    if ($result.version -ne 1 -or ($global:officeTest.writes -join ',') -ne 'create,version,start,stop' -or
        'content/installer.msi' -notin $global:officeTest.files -or
        $global:officeTest.item.description -ne 'Application version: 1.2.3' -or
        'item-only' -in $global:officeTest.versions[1].tags -or 'version-only' -in $global:officeTest.item.tags) {
        throw 'Application upload protocol, descriptions, or independent tags failed.'
    }
    $request.existingId = $result.id
    foreach ($sameOrOlder in @('1.2.3', '1.2.2')) {
        $request.applicationVersion = $sameOrOlder
        $request | ConvertTo-Json | Set-Content (Join-Path $run 'request.json')
        & $worker -Action ApplicationUpload -WorkDirectory $run -Session $session -DashboardCredential $credential
        $skipped = Get-Content (Join-Path $run 'result.json') -Raw | ConvertFrom-Json
        if (-not $skipped.skipped -or $global:officeTest.writes.Count -ne 4) { throw 'Application same/older version was not skipped.' }
    }
    $request.applicationVersion = '1.2.4'
    $request | ConvertTo-Json | Set-Content (Join-Path $run 'request.json')
    & $worker -Action ApplicationUpload -WorkDirectory $run -Session $session -DashboardCredential $credential
    if ($global:officeTest.versions.Count -ne 1) { throw 'Application default did not overwrite version 1.' }
    $request.applicationVersion = '1.2.5'
    $request.createNewVersion = $true
    $request | ConvertTo-Json | Set-Content (Join-Path $run 'request.json')
    & $worker -Action ApplicationUpload -WorkDirectory $run -Session $session -DashboardCredential $credential
    if ($global:officeTest.versions.Count -ne 2) { throw 'Application optional new version was not created.' }
    $request.applicationVersion = '1.2.6'
    $request.itemTags = @(42)
    $writesBeforeInvalid = $global:officeTest.writes.Count
    $request | ConvertTo-Json | Set-Content (Join-Path $run 'request.json')
    $failed = $false
    try { & $worker -Action ApplicationUpload -WorkDirectory $run -Session $session -DashboardCredential $credential }
    catch { $failed = $_.Exception.Message -like '*tags must be text*' }
    if (-not $failed -or $global:officeTest.writes.Count -ne $writesBeforeInvalid) { throw 'Invalid tags caused server writes.' }
    Write-Host 'PASS: application folder upload, numeric versions, overwrite/new-version policy, and separate validated tags'
}
finally {
    Remove-Item Function:\global:Invoke-RestMethod -ErrorAction SilentlyContinue
    Remove-Variable officeTest -Scope Global -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
}
