#Requires -Version 7.0

<#
.SYNOPSIS
    Tests companion downloads and import ordering without a DeployR server.
.DESCRIPTION
    Uses temporary fixture files, mocked GitHub responses, and a mock DeployR
    module. Also checks that a path traversal is rejected before downloading.
.EXAMPLE
    pwsh -NoProfile -File .\Tests\CompanionWorker.Tests.ps1
.NOTES
    Author: Copilot
    Created: 2026-12-10
    Change History:
    2026-12-24 - Verify step builder review, import, update, stale reviews, and script syntax errors.
    2026-12-22 - Verify contribution ZIPs contain source folders with separate scripts and no content items.
    2026-12-20 - Verify contribution ZIP layout, catalog generation, shared dependencies, publication checks, and payload conflicts.
    2026-12-19 - Verify the StifleR endpoint offers an authenticated retry only for HTTPS authorization failures.
    2026-12-19 - Verify troubleshooting page scopes run only their check groups and reject unknown scopes.
    2026-12-19 - Verify exact iPXE SQL database selection and no fallback from invalid advanced settings.
    2026-12-19 - Verify local-only troubleshooting and diagnostic boot assignment results.
    2026-12-19 - Verify editable inventory carries content purposes.
    2026-12-17 - Verify selected content details preserve all item and version metadata.
    2026-12-17 - Test confirmed boot-image regeneration, stale selections and server failures.
    2026-12-17 - Check a timestamp-like tag in an edit request is saved exactly as typed.
    2026-12-17 - Return GitHub folder listings as one array like Invoke-RestMethod, with two files per version; check precompressed updates send only the WIM and case-only tag adds are not duplicated.
    2026-12-16 - Verify inventory reads, editable-content reads, and step-definition downloads appear in commands.log.
    2026-12-16 - Test confirmed content deletion, stale versions, and rejected deletion.
    2026-12-16 - Verify boot-image generation status uses DeployR's lastGeneratedStatus field.
    2026-12-10 - Initial worker integration tests.
    2026-12-10 - Test connection verification and version-named client setup.
    2026-12-11 - Verify authenticated state survives between worker requests.
    2026-12-11 - Verify forbidden writes retain the connection and report permission guidance.
    2026-12-11 - Test reuse of unchanged referenced content and updates of changed dependencies.
    2026-12-11 - Test conflict approvals, direct updates, dependency skips, and stale scans.
    2026-12-11 - Verify read-only server inventory and x64 boot-image reference resolution.
    2026-12-11 - Verify full content-item details include item tags and separate version tags.
    2026-12-11 - Test guarded metadata edits, tag modes, activation, stale selections, and partial permission failures.
    2026-12-13 - Verify connected Office status, complete builds, missing metadata, duplicates, and read failures.
    2026-12-13 - Verify Unix-second Office update timestamps and reject out-of-range values.
    2026-12-13 - Verify multi-application status with two-part versions and missing items.
    2026-12-13 - Verify application status returns current item and version tags.
    2026-12-13 - Verify Companion worker names, protocol identifiers, and GitHub sources.
#>

[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$worker = Join-Path (Split-Path $PSScriptRoot) 'CompanionWorker.ps1'
$root = Join-Path ([IO.Path]::GetTempPath()) "DeployRCompanionTests-$([guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory -Path $root -ErrorAction Stop | Out-Null
$originalInput = [Console]::In
$originalLog = $env:COMPANION_TEST_LOG
$originalDenyRead = $env:COMPANION_TEST_DENY_READ
$global:CompanionTestFixtures = Join-Path $root 'fixtures'
$env:COMPANION_TEST_LOG = Join-Path $root 'calls.log'
$contentId = 'd819ff51-72a1-4e3c-bdf3-fcb69cf1bbab'
$stepIds = @('753771ea-0a3b-4e34-9931-301e0971c3c3', 'f773b057-22c4-4a8e-bbcc-a98919189b9e')
$sessionProcess = $null

function global:Invoke-WebRequest {
    param($Uri, $Headers, $OutFile, $TimeoutSec)
    if ([string]$Uri -eq 'https://example.test:7281/Content/00000000-0000-0000-0001-000000000001/1/00000000-0000-0000-0001-000000000001.wim') {
        'fixture WIM' | Set-Content -LiteralPath $OutFile
        return
    }
    $match = [regex]::Match([string]$Uri, '^https://raw\.githubusercontent\.com/gwblok/DeployRCompanion/(?<ref>main|[0-9a-f]{40})/StepDefinitions/(?<path>.+)$')
    if (-not $match.Success) { throw "Unexpected URL: $Uri" }
    Add-Content -LiteralPath "$env:COMPANION_TEST_LOG.refs" -Value $match.Groups['ref'].Value
    $relative = [uri]::UnescapeDataString($match.Groups['path'].Value).Replace('/', '\')
    Copy-Item -LiteralPath (Join-Path $global:CompanionTestFixtures $relative) -Destination $OutFile
}

function global:Expand-WindowsImage {
    param($ImagePath, $Index, $ApplyPath, $ErrorAction)
    Copy-Item -Path (Join-Path $global:CompanionTestFixtures 'client\*') -Destination $ApplyPath -Recurse
}

function global:Invoke-RestMethod {
    param($Uri, $Headers, $TimeoutSec)
    $path = [uri]::UnescapeDataString(([uri]$Uri).AbsolutePath)
    if ($path -eq '/repos/gwblok/DeployRCompanion/commits/main') {
        if (-not (Test-Path -LiteralPath "$env:COMPANION_TEST_LOG.commit")) { throw 'Fixture commit lookup unavailable.' }
        return (Get-Content -LiteralPath "$env:COMPANION_TEST_LOG.commit" -Raw).Trim()
    }
    if ($path -match '^/gwblok/DeployRCompanion/(main|[0-9a-f]{40})/StepDefinitions/StepDefinitions\.json$') {
        Add-Content -LiteralPath "$env:COMPANION_TEST_LOG.refs" -Value $Matches[1]
        return (Get-Content -LiteralPath (Join-Path $global:CompanionTestFixtures 'contribution-catalog.json') -Raw | ConvertFrom-Json)
    }
    $prefix = '/repos/gwblok/DeployRCompanion/contents/StepDefinitions/StepDefRefContent/'
    if ($path.StartsWith($prefix, [StringComparison]::Ordinal)) {
        Add-Content -LiteralPath "$env:COMPANION_TEST_LOG.refs" -Value ([uri]$Uri).Query.TrimStart('?')
        $relative = $path.Substring('/repos/gwblok/DeployRCompanion/contents/StepDefinitions/'.Length)
        $folder = Join-Path $global:CompanionTestFixtures $relative.Replace('/', '\')
        # The real cmdlet emits a JSON array as one object; the unary comma reproduces that.
        return , @(Get-ChildItem -LiteralPath $folder | ForEach-Object {
            [pscustomobject]@{ type = if ($_.PSIsContainer) { 'dir' } else { 'file' }; path = "StepDefinitions/$relative/$($_.Name)" }
        })
    }
    throw "Unexpected API path: $path"
}

try {
    # Create an isolated catalog with two steps sharing a single content item.
    $contentFolder = "StepDefRefContent/Shared/$contentId"
    $metadataFile = "StepDefRefContent/Shared/$contentId.json"
    $reference = @{ id = $contentId; name = 'Shared'; contentFolder = $contentFolder; metadataFile = $metadataFile }
    $definitions = @(
        @{ id = $stepIds[0]; name = 'First'; jsonFile = 'StepDefJSONs/first.json'; referencedContentItems = @($reference) }
        @{ id = $stepIds[1]; name = 'Second'; jsonFile = 'StepDefJSONs/second.json'; referencedContentItems = @($reference) }
    )
    $manifestPath = Join-Path $root 'manifest.json'
    @{ stepDefinitions = $definitions } | ConvertTo-Json -Depth 10 | Set-Content $manifestPath
    foreach ($directory in @('StepDefJSONs', 'StepDefRefContent\Shared', "StepDefRefContent\Shared\$contentId\1")) {
        New-Item -ItemType Directory -Path (Join-Path $global:CompanionTestFixtures $directory) -Force | Out-Null
    }
    @{ id = $stepIds[0]; name = 'First' } | ConvertTo-Json | Set-Content (Join-Path $global:CompanionTestFixtures 'StepDefJSONs\first.json')
    @{ id = $stepIds[1]; name = 'Second' } | ConvertTo-Json | Set-Content (Join-Path $global:CompanionTestFixtures 'StepDefJSONs\second.json')
    $contentMetadata = @{
        id = $contentId; name = 'Shared'; description = 'Companion source'; tags = @('companion')
        contentItemType = 'Folder'; contentItemPurpose = 'Other'
        versions = @(@{
            id = 'e754f30d-cf06-4b19-b487-e704bd5edb0b'; versionNo = 1; hash = 'fixture-content-hash'
            contentSize = 15; status = 'Active'; description = 'Companion version notes'
            installationCommandLine = $null; createdDate = 1; lastModifiedDate = 2
        })
    }
    $contentMetadata | ConvertTo-Json -Depth 10 | Set-Content (Join-Path $global:CompanionTestFixtures "StepDefRefContent\Shared\$contentId.json")
    'fixture content' | Set-Content (Join-Path $global:CompanionTestFixtures "StepDefRefContent\Shared\$contentId\1\$contentId.wim")
    'fixture notes' | Set-Content (Join-Path $global:CompanionTestFixtures "StepDefRefContent\Shared\$contentId\1\notes.txt")
    $module = Join-Path $root 'MockDeployR.psm1'
    @'
$script:authenticated = $false
function Connect-DeployR {
    [CmdletBinding()] param([string]$Url, [string]$Passcode)
    if ($Url -ne 'https://example.test:7281' -or $Passcode -ne 'test-passcode') { throw 'Incorrect connection parameters.' }
    Add-Content $env:COMPANION_TEST_LOG 'connect'
    $script:authenticated = $true
}
function Get-DeployRMetadata {
    [CmdletBinding()] param([string]$Type, [string]$Id, [int]$Version, [switch]$Export)
    if (-not $script:authenticated) { throw 'Authentication state was lost.' }
    if ($Export) {
        return (Get-Content -LiteralPath "$env:COMPANION_TEST_LOG.export-$Id.json" -Raw)
    }
    if ((Test-Path -LiteralPath "$env:COMPANION_TEST_LOG.editor-item") -and $Type -in @('ContentItem', 'ContentItemVersion')) {
        if ($Type -eq 'ContentItemVersion') {
            return (Get-Content -LiteralPath "$env:COMPANION_TEST_LOG.editor-v$Version" -Raw | ConvertFrom-Json)
        }
        $item = Get-Content -LiteralPath "$env:COMPANION_TEST_LOG.editor-item" -Raw | ConvertFrom-Json
        $item | Add-Member -NotePropertyName versions -NotePropertyValue @(
            Get-Content -LiteralPath "$env:COMPANION_TEST_LOG.editor-v1" -Raw | ConvertFrom-Json
            Get-Content -LiteralPath "$env:COMPANION_TEST_LOG.editor-v2" -Raw | ConvertFrom-Json
        ) -Force
        return $item
    }
    if ($Type -eq 'BootImage') {
        return (Get-Content -LiteralPath "$env:COMPANION_TEST_LOG.boot" -Raw | ConvertFrom-Json)
    }
    if ($Type -eq 'ContentItem') {
        if (Test-Path -LiteralPath "$env:COMPANION_TEST_LOG.deleted") {
            if ($Id) { throw [Net.Http.HttpRequestException]::new('Fixture content not found.', $null, [Net.HttpStatusCode]::NotFound) }
            return
        }
        if (Test-Path -LiteralPath "$env:COMPANION_TEST_LOG.scan-error") { throw 'Fixture inventory read failed.' }
        if ($Id -and $Id -ne 'd819ff51-72a1-4e3c-bdf3-fcb69cf1bbab') { throw 'Incorrect content lookup.' }
        if (Test-Path -LiteralPath "$env:COMPANION_TEST_LOG.existing") {
            if (-not $Id -and (Test-Path -LiteralPath "$env:COMPANION_TEST_LOG.summary")) {
                return (Get-Content -LiteralPath "$env:COMPANION_TEST_LOG.existing" -Raw | ConvertFrom-Json |
                    Select-Object id, name, contentItemType, contentItemPurpose)
            }
            return (Get-Content -LiteralPath "$env:COMPANION_TEST_LOG.existing" -Raw | ConvertFrom-Json)
        }
        if (-not $Id) { return }
        throw [Net.Http.HttpRequestException]::new('Fixture content not found.', $null, [Net.HttpStatusCode]::NotFound)
    }
    if ($Type -eq 'TaskSequence') {
        $sequence = [pscustomobject]@{ id = '7a4fd5d5-37b7-4aa7-9a32-0d7e34a1b0f1'; name = 'Fixture sequence' }
        if ($Id) { $sequence | Add-Member versions @([pscustomobject]@{ versionNo = 1; status = 'Active' }, [pscustomobject]@{ versionNo = 2; status = 'In_Development' }) }
        return $sequence
    }
    if ($Type -ne 'StepDefinition') { throw 'Incorrect metadata type.' }
    if ($env:COMPANION_TEST_DENY_READ -eq 'true' -or (Test-Path -LiteralPath "$env:COMPANION_TEST_LOG.expired")) { throw 'Read access denied by fixture.' }
    # Only the check after an import reads one definition by ID.
    Add-Content $env:COMPANION_TEST_LOG $(if ($Id) { 'confirm' } else { 'read' })
    if (Test-Path -LiteralPath "$env:COMPANION_TEST_LOG.steps") {
        return (Get-Content -LiteralPath "$env:COMPANION_TEST_LOG.steps" -Raw | ConvertFrom-Json)
    }
}
function Export-DeployRStepDefinition {
    [CmdletBinding()] param([string]$Id, [string]$DestinationFolder)
    Get-DeployRMetadata -Type StepDefinition -Id $Id -Export | Set-Content -LiteralPath (Join-Path $DestinationFolder "$Id.json")
}
function Export-DeployRContentItem {
    [CmdletBinding()] param([string]$Id, [string]$DestinationFolder, [switch]$Compressed)
    if (-not $Compressed) { throw 'Contribution content must remain compressed.' }
    Add-Content -LiteralPath $env:COMPANION_TEST_LOG -Value "export:$Id"
    $json = Get-DeployRMetadata -Type ContentItem -Id $Id -Export
    $json | Set-Content -LiteralPath (Join-Path $DestinationFolder "$Id.json")
    foreach ($version in ($json | ConvertFrom-Json).versions) {
        $folder = Join-Path $DestinationFolder $Id ([string]$version.versionNo)
        New-Item -Path $folder -ItemType Directory -Force | Out-Null
        "fixture content $($version.versionNo)" | Set-Content -LiteralPath (Join-Path $folder "$Id.wim")
    }
}
function Remove-DeployRMetadata {
    [CmdletBinding()] param([string]$Type, [object]$Object)
    if (-not $script:authenticated -or $Type -ne 'ContentItem' -or
        $Object.id -ne 'd819ff51-72a1-4e3c-bdf3-fcb69cf1bbab') { throw 'Unexpected content deletion.' }
    Add-Content $env:COMPANION_TEST_LOG "delete:$($Object.id)"
    if (Test-Path -LiteralPath "$env:COMPANION_TEST_LOG.delete-denied") { throw 'Fixture deletion forbidden.' }
    'deleted' | Set-Content -LiteralPath "$env:COMPANION_TEST_LOG.deleted"
}
function Import-DeployRContentItem {
    [CmdletBinding()] param([string]$SourceFile, [switch]$Force)
    if ($Force -or -not (Test-Path -LiteralPath $SourceFile)) { throw 'New content must be created without forced fallback.' }
    if (-not $script:authenticated) { throw 'Content import lost authentication.' }
    if (Test-Path -LiteralPath "$env:COMPANION_TEST_LOG.forbidden") {
        throw 'Request failed after 1 attempt(s): Response status code does not indicate success: 403 (Forbidden).'
    }
    Add-Content $env:COMPANION_TEST_LOG 'content'
}
function Import-DeployRStepDefinition {
    [CmdletBinding()] param([string]$SourceFile, [switch]$Force)
    if ($Force -or -not (Test-Path -LiteralPath $SourceFile)) { throw 'New steps must be created without forced fallback.' }
    if (-not $script:authenticated) { throw 'Step import lost authentication.' }
    Add-Content $env:COMPANION_TEST_LOG 'step'
    if (Test-Path -LiteralPath "$env:COMPANION_TEST_LOG.save-steps") { Copy-Item -LiteralPath $SourceFile -Destination "$env:COMPANION_TEST_LOG.steps" }
}
function Set-DeployRMetadata {
    [CmdletBinding()] param([string]$Type, [object]$Object)
    if (-not $script:authenticated -or -not $Object.id) { throw 'Invalid metadata update.' }
    if (Test-Path -LiteralPath "$env:COMPANION_TEST_LOG.editor-item") {
        if ($Type -eq 'ContentItemVersion' -and $Object.versionNo -eq 2 -and (Test-Path -LiteralPath "$env:COMPANION_TEST_LOG.editor-deny")) {
            throw [Net.Http.HttpRequestException]::new('Fixture metadata write forbidden.', $null, [Net.HttpStatusCode]::Forbidden)
        }
        $suffix = if ($Type -eq 'ContentItemVersion') { "v$($Object.versionNo)" } else { 'item' }
        $Object | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath "$env:COMPANION_TEST_LOG.editor-$suffix"
        Add-Content $env:COMPANION_TEST_LOG "edit:$suffix"
        return
    }
    $call = if ($Type -eq 'StepDefinition') { 'step-update' } else { 'content-update' }
    Add-Content $env:COMPANION_TEST_LOG $call
    if ($Type -eq 'StepDefinition' -and (Test-Path -LiteralPath "$env:COMPANION_TEST_LOG.save-steps")) {
        $Object | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath "$env:COMPANION_TEST_LOG.steps"
    }
}
function Invoke-DeployRRestMethod {
    [CmdletBinding()] param([string]$RelativeUri, [string]$Method, [hashtable]$Form)
    if ($script:authenticated -and $Method -eq 'POST' -and
        $RelativeUri -eq '/v1/BootImage/00000003-0000-0000-0000-000000000001/Generate?regenerate=true') {
        if (Test-Path -LiteralPath "$env:COMPANION_TEST_LOG.boot-denied") { throw 'Fixture regeneration forbidden.' }
        Add-Content $env:COMPANION_TEST_LOG "regenerate:$RelativeUri"
        return
    }
    if (-not $script:authenticated -or $Method -ne 'POST' -or
        $RelativeUri -ne '/v1/ContentItem/d819ff51-72a1-4e3c-bdf3-fcb69cf1bbab/Versions/1/Upload?precompressed=true' -or
        $Form.files.Count -ne 1 -or $Form.files[0].Name -ne 'd819ff51-72a1-4e3c-bdf3-fcb69cf1bbab.wim') {
        throw 'Invalid precompressed content upload.'
    }
    Add-Content $env:COMPANION_TEST_LOG 'upload'
}
'@ | Set-Content $module
    $run = Join-Path $root 'run'
    New-Item -ItemType Directory -Path $run | Out-Null
    $request = @{
        server = 'https://example.test:7281'; modulePath = $module
        downloadPath = (Join-Path $root 'downloads'); manifestPath = $manifestPath; ids = $stepIds
    }
    $request | ConvertTo-Json -Depth 10 | Set-Content (Join-Path $run 'request.json')
    [Console]::SetIn([IO.StringReader]::new("test-passcode`n"))
    & $worker -Action Import -WorkDirectory $run
    if ((@(Get-Content $env:COMPANION_TEST_LOG) -join ',') -ne 'connect,read,content,step,step,confirm,confirm') {
        throw 'Content should be imported once, before both step definitions.'
    }
    $result = Get-Content (Join-Path $run 'result.json') -Raw | ConvertFrom-Json
    if (-not (Test-Path -LiteralPath (Join-Path $result.downloadRoot "$contentFolder\1\$contentId.wim")) -or
        -not (Test-Path -LiteralPath (Join-Path $result.downloadRoot "$contentFolder\1\notes.txt"))) {
        throw 'Every file in a multi-file content folder must be downloaded.'
    }
    if (@($result.confirmed).Count -ne 0 -or @($result.unconfirmed).Count -ne 3 -or $result.unconfirmed[1] -notlike 'First: *did not return it*') {
        throw 'Imported items that the server does not return were not reported.'
    }
    Write-Host 'PASS: shared content download (multi-entry GitHub folders) and import ordering'

    foreach ($scenario in @('Matching', 'ChangedHash')) {
        $existing = $contentMetadata | ConvertTo-Json -Depth 10 | ConvertFrom-Json
        $existing.name = 'Local friendly name'
        if ($scenario -eq 'ChangedHash') { $existing.versions[0].hash = 'different-hash' }
        $existing | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath "$env:COMPANION_TEST_LOG.existing"
        $comparisonRun = Join-Path $root "content-$scenario"
        New-Item -ItemType Directory -Path $comparisonRun | Out-Null
        $comparisonRequest = $request.Clone()
        $comparisonRequest.alwaysOverwrite = $true
        $comparisonRequest | ConvertTo-Json -Depth 10 | Set-Content (Join-Path $comparisonRun 'request.json')
        $callsBeforeComparison = @(Get-Content -LiteralPath $env:COMPANION_TEST_LOG).Count
        & $worker -Action Import -WorkDirectory $comparisonRun -Session @{} -ConnectionPasscode 'test-passcode'
        $calls = @(Get-Content -LiteralPath $env:COMPANION_TEST_LOG | Select-Object -Skip $callsBeforeComparison)
        if (($calls -join ',') -ne 'connect,read,step,step,confirm,confirm') { throw "Existing content was changed for $scenario`: $($calls -join ',')" }
        if ((Get-Content (Join-Path $comparisonRun 'activity.log') -Raw) -notlike '*Keeping existing content item*never overwritten*') {
            throw 'Keeping existing content was not reported.'
        }
        Remove-Item -LiteralPath "$env:COMPANION_TEST_LOG.existing"
    }
    Write-Host 'PASS: content items already on the server are kept unchanged, even when the catalog copy differs, even with always-overwrite'

    function Invoke-FixtureOperation {
        param([string]$Name, [string]$Action, [hashtable]$Request, [hashtable]$Session)
        $directory = Join-Path $root $Name
        New-Item -ItemType Directory -Path $directory -ErrorAction Stop | Out-Null
        $Request | ConvertTo-Json -Depth 20 | Set-Content (Join-Path $directory 'request.json')
        & $worker -Action $Action -WorkDirectory $directory -Session $Session -ConnectionPasscode 'test-passcode'
        return (Get-Content (Join-Path $directory 'result.json') -Raw | ConvertFrom-Json)
    }

    function Assert-NoFixtureWrites {
        param([int]$Since)
        if (@(Get-Content $env:COMPANION_TEST_LOG | Select-Object -Skip $Since |
            Where-Object { $_ -in @('content', 'step', 'content-update', 'step-update', 'upload') -or $_ -like 'edit:*' -or $_ -like 'delete:*' -or $_ -like 'regenerate:*' }).Count -gt 0) {
            throw 'The worker wrote to the server before all approvals and checks were complete.'
        }
    }

    # The PowerShell window shows each run's commands.log; reads and downloads must appear there too.
    function Assert-TracedCommand {
        param([string]$Name, [string]$Pattern)
        $commands = @(Get-Content -LiteralPath (Join-Path $root $Name 'commands.log') -ErrorAction SilentlyContinue |
            ForEach-Object { $_ | ConvertFrom-Json } | Where-Object kind -eq 'Command' | ForEach-Object text)
        if (-not ($commands | Where-Object { $_ -like $Pattern })) { throw "The $Name run did not trace '$Pattern'. Traced: $($commands -join ' | ')" }
    }

    $catalogFixture = Join-Path $global:CompanionTestFixtures 'contribution-catalog.json'
    $publishedId = 'c06a1e4a-c352-4570-8c15-3cbd759373c9'
    $contributionCatalog = @{
        stepDefinitions = @(@{ id = $publishedId; name = 'Fixture publication' })
        referencedContentItems = @()
    }
    $contributionCatalog | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $catalogFixture
    function Get-ContributionScript([string]$Id, [int]$Version) {
        # The first step uses identical code in both versions, so it must produce one script file.
        if ($Id -eq $stepIds[0]) { "Write-Host 'shared'`nexit 0" } else { "Write-Host 'v$Version'`nexit 0" }
    }
    function Save-ContributionExport([string]$Id, [scriptblock]$Script) {
        @{
            id = $Id; name = "Fixture step $Id"; description = 'Fixture server description'
            versions = @(1, 2 | ForEach-Object {
                @{ id = [guid]::NewGuid().ToString(); stepDefinitionId = $Id; versionNo = $_
                    options = @(
                        @{ name = 'StepDefsCI'; type = 'Content'; hidden = $true; defaultValue = "${contentId}:$_" }
                        @{ name = 'UserContent'; type = 'Content'; hidden = $false; defaultValue = "${contentId}:1" }
                        @{ name = 'Script'; type = 'Script'; hidden = $true; defaultValue = (& $Script $Id $_) }
                    ) }
            })
        } | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath "$env:COMPANION_TEST_LOG.export-$Id.json"
    }
    foreach ($id in $stepIds) { Save-ContributionExport $id ${function:Get-ContributionScript} }
    $contributionSession = @{}
    $share = @{ server = $request.server; modulePath = $module; ids = $stepIds }
    $share.contributor = 'Fixture contributor'
    $share.testedWithDeployR = 'Fixture DeployR version'
    $share.definitions = @($stepIds | ForEach-Object { @{ id = $_; description = "Contribution description $_" } })
    $beforeContribution = @(Get-Content $env:COMPANION_TEST_LOG).Count
    $review = Invoke-FixtureOperation -Name 'contribution-review' -Action ContributionReview -Request $share -Session $contributionSession
    if ($review.definitions.Count -ne 2 -or $review.definitions[0].notes[0] -ne "Script file(s): Fixture step $($stepIds[0]).ps1" -or
        -not ($review.definitions[0].notes -like '*hidden content option*StepDefsCI*removed*') -or
        -not ($review.definitions[0].notes -like '*UserContent*cleared*')) {
        throw "Contribution review did not describe the script files and content changes: $($review.definitions[0].notes -join ' | ')"
    }
    $share.fingerprint = $review.fingerprint
    $result = Invoke-FixtureOperation -Name 'contribution-zip' -Action ContributionExport -Request $share -Session $contributionSession
    if ($result.scripts -ne 3) { throw "Expected three scripts (one shared, two versioned); got $($result.scripts)." }
    $archive = [IO.Compression.ZipFile]::OpenRead($result.zipPath)
    try {
        $entries = @($archive.Entries.FullName)
        foreach ($id in $stepIds) {
            if ("StepDefinitions/StepDefSources/Fixture step $id-$id/StepDefinition.json" -cnotin $entries -or
                "StepDefinitions/DefinitionMetadata/$id.json" -cnotin $entries) { throw "The ZIP is missing the source folder or metadata for $id." }
        }
        if (@($entries | Where-Object { $_ -like '*StepDefRefContent*' -or $_ -like '*StepDefinitions.json' -or $_ -like '*StepDefJSONs*' }).Count -ne 0) {
            throw 'The contribution ZIP must contain only source folders and metadata.'
        }
        $entry = $archive.GetEntry("StepDefinitions/DefinitionMetadata/$($stepIds[0]).json")
        $reader = [IO.StreamReader]::new($entry.Open())
        try {
            $sidecar = $reader.ReadToEnd() | ConvertFrom-Json
            if ($sidecar.description -ne $share.definitions[0].description -or $sidecar.contributor -ne $share.contributor -or
                $sidecar.testedWithDeployR -ne $share.testedWithDeployR) { throw 'The ZIP did not preserve the reviewed metadata.' }
        } finally { $reader.Dispose() }
    } finally { $archive.Dispose() }

    $catalogRoot = Join-Path $root 'contribution-catalog'
    [IO.Compression.ZipFile]::ExtractToDirectory($result.zipPath, $catalogRoot)
    $builder = Join-Path (Split-Path (Split-Path $PSScriptRoot)) '.github\scripts\Build-StepDefinitionCatalog.ps1'
    & $builder -RepositoryRoot $catalogRoot -Mode Generate
    $generated = Get-Content (Join-Path $catalogRoot 'StepDefinitions\StepDefinitions.json') -Raw | ConvertFrom-Json
    if ($generated.stepDefinitions.Count -ne $stepIds.Count) { throw 'The generated catalog did not include both contributed steps.' }
    foreach ($entry in $generated.stepDefinitions) {
        $expected = $share.definitions | Where-Object id -eq $entry.id
        if (-not $expected -or $entry.description -cne $expected.description -or $null -ne $entry.addedAt) {
            throw "The generated catalog did not preserve the contributed description for '$($entry.id)'."
        }
        $built = Get-Content (Join-Path $catalogRoot "StepDefinitions\$($entry.jsonFile)") -Raw | ConvertFrom-Json
        foreach ($version in $built.versions) {
            $script = $version.options | Where-Object name -eq 'Script'
            $content = $version.options | Where-Object name -eq 'UserContent'
            if (($version.options | Where-Object name -eq 'StepDefsCI') -or $content.defaultValue -ne '' -or
                $script.defaultValue -cne ((Get-ContributionScript $entry.id $version.versionNo) -replace '\n', "`r`n")) {
                throw "The built definition for '$($entry.id)' version $($version.versionNo) did not embed its script or clear content."
            }
        }
    }

    Save-ContributionExport $stepIds[0] { 'Install-Something.ps1' }
    $failure = try {
        $null = Invoke-FixtureOperation -Name 'file-name-script' -Action ContributionReview -Request $share -Session $contributionSession
        'No failure'
    } catch { $_.Exception.Message }
    if ($failure -notlike '*names the script file*') { throw "A script stored in a content item was not blocked: $failure" }
    Save-ContributionExport $stepIds[0] ${function:Get-ContributionScript}
    $contributionCatalog.stepDefinitions[0].id = $stepIds[0]
    $contributionCatalog | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $catalogFixture
    $failure = try {
        $null = Invoke-FixtureOperation -Name 'already-published' -Action ContributionExport -Request $share -Session $contributionSession
        'No failure'
    } catch { $_.Exception.Message }
    if ($failure -notlike '*is already in the GitHub catalog*') { throw "Newly published GUID was not blocked: $failure" }
    Assert-NoFixtureWrites -Since $beforeContribution
    Write-Host 'PASS: contribution ZIP writes source folders with separate scripts, builds the catalog, clears content, and blocks file-name scripts'

    # Inventory must reuse authentication, exclude built-ins, and never write metadata.
    $inventorySession = @{}
    @(
        @{ id = $stepIds[0]; name = 'Custom step'; readOnly = $false; typeName = 'Script' }
        @{ id = $stepIds[1]; name = 'Built-in step'; readOnly = $true }
    ) | ConvertTo-Json | Set-Content "$env:COMPANION_TEST_LOG.steps"
    $contentMetadata | ConvertTo-Json -Depth 10 | Set-Content "$env:COMPANION_TEST_LOG.existing"
    @(
        @{
            id = '00000003-0000-0000-0000-000000000001'; name = 'Windows PE x64'
            architecture = 'X64'; platform = 'Windows'; status = 'Pending'
            relativePath = 'Content/Boot/winpe_amd64.wim'; lastGeneratedStatus = 'Generating...'
            driversContentItem = "${contentId}:1"
            extraFilesContentItem = '11111111-2222-3333-4444-555555555555:2'
        }
        @{ id = 'other-image'; name = 'ARM image'; architecture = 'arm64'; platform = 'Windows' }
    ) | ConvertTo-Json -Depth 10 | Set-Content "$env:COMPANION_TEST_LOG.boot"
    $beforeInventory = @(Get-Content $env:COMPANION_TEST_LOG).Count
    $inventoryRequest = @{ server = $request.server; modulePath = $module; section = 'steps' }
    $inventory = Invoke-FixtureOperation -Name 'inventory-steps' -Action Inventory -Request $inventoryRequest -Session $inventorySession
    if ($inventory.items.Count -ne 1 -or $inventory.items[0].name -ne 'Custom step') { throw 'Inventory did not exclude built-in steps.' }
    $inventoryRequest.section = 'content'
    $inventory = Invoke-FixtureOperation -Name 'inventory-content' -Action Inventory -Request $inventoryRequest -Session $inventorySession
    if ($inventory.items.Count -ne 1 -or $inventory.items[0].id -ne $contentId) { throw 'Content inventory was not returned.' }
    if (@($inventory.items[0].metadata.PSObject.Properties).Count -ne 0 -or
        @($inventory.items[0].versions | Where-Object { @($_.metadata.PSObject.Properties).Count -ne 0 }).Count -ne 0) {
        throw 'List-only content inventory included full metadata.'
    }
    Assert-TracedCommand 'inventory-content' '$contentItems = Get-DeployRMetadata -Type ContentItem'
    $taggedContent = $contentMetadata | ConvertTo-Json -Depth 10 | ConvertFrom-Json
    $taggedContent.tags = @('item-tag', 'shared')
    $taggedContent | Add-Member -NotePropertyName createdDate -NotePropertyValue 1720555744 -Force
    $taggedContent | Add-Member -NotePropertyName futureProperty -NotePropertyValue @{ nested = @('one', 'two') } -Force
    $taggedContent.versions[0] | Add-Member -NotePropertyName tags -NotePropertyValue @('version-tag', 'stable')
    $taggedContent.versions[0] | Add-Member -NotePropertyName installationCommandLine -NotePropertyValue 'install /quiet' -Force
    $taggedContent.versions[0] | Add-Member -NotePropertyName futureVersionField -NotePropertyValue @{ enabled = $true } -Force
    $taggedContent.versions += [pscustomobject]@{ versionNo = 2; status = 'Draft'; tags = @() }
    $taggedContent | ConvertTo-Json -Depth 10 | Set-Content "$env:COMPANION_TEST_LOG.existing"
    'summary only' | Set-Content "$env:COMPANION_TEST_LOG.summary"
    $inventoryRequest.contentId = $contentId
    $inventory = Invoke-FixtureOperation -Name 'inventory-content-tags' -Action Inventory -Request $inventoryRequest -Session $inventorySession
    $detail = $inventory.items[0].details
    $firstVersion = $inventory.items[0].versions | Where-Object versionNo -eq 1
    $secondVersion = $inventory.items[0].versions | Where-Object versionNo -eq 2
    if ($detail -notlike '*Content item tags: item-tag, shared*' -or
        $firstVersion.status -ne 'Active' -or ($firstVersion.tags -join ',') -ne 'version-tag,stable' -or
        $secondVersion.status -ne 'Draft' -or $secondVersion.tags.Count -ne 0) { throw 'Full content-item tags and individual version tags were not shown.' }
    if ($inventory.items[0].metadata.createdDate -ne 1720555744 -or
        ($inventory.items[0].metadata.futureProperty.nested -join ',') -ne 'one,two' -or
        $inventory.items[0].metadata.PSObject.Properties['versions'] -or
        $firstVersion.metadata.installationCommandLine -ne 'install /quiet' -or
        $firstVersion.metadata.futureVersionField.enabled -ne $true) {
        throw 'Selected content metadata did not preserve all item and version fields.'
    }
    Assert-TracedCommand 'inventory-content-tags' "`$item = Get-DeployRMetadata -Type ContentItem -Id '$contentId'"
    $taggedContent.tags = $null
    $taggedContent | ConvertTo-Json -Depth 10 | Set-Content "$env:COMPANION_TEST_LOG.existing"
    $inventory = Invoke-FixtureOperation -Name 'inventory-content-no-tags' -Action Inventory -Request $inventoryRequest -Session $inventorySession
    if ($inventory.items[0].details -notlike '*Content item tags: None*') { throw 'Untagged content items were not identified.' }
    $inventoryRequest.Remove('contentId')
    Remove-Item -LiteralPath "$env:COMPANION_TEST_LOG.summary"
    $officeRequest = @{ server = $request.server; modulePath = $module; name = 'Shared' }
    $officeFixture = $taggedContent | ConvertTo-Json -Depth 10 | ConvertFrom-Json
    $officeFixture | Add-Member -NotePropertyName lastModifiedDate -NotePropertyValue '2026-12-13T17:10:00Z'
    $officeFixture.versions[0].description = 'Office build 16.0.20625.20206'
    $officeFixture.versions += [pscustomobject]@{ versionNo = 3; contentSize = 0; description = 'Office build 16.0.20625.20299' }
    $officeFixture | ConvertTo-Json -Depth 10 | Set-Content "$env:COMPANION_TEST_LOG.existing"
    'summary only' | Set-Content "$env:COMPANION_TEST_LOG.summary"
    $status = Invoke-FixtureOperation -Name 'office-status' -Action OfficeStatus -Request $officeRequest -Session $inventorySession
    if ($status.id -ne $contentId -or $status.uploadedBuild -ne '16.0.20625.20206' -or
        [DateTimeOffset]$status.lastModifiedDate -ne [DateTimeOffset]'2026-12-13T17:10:00Z') {
        throw "Office status did not read full metadata and ignore incomplete uploads: $($status | ConvertTo-Json -Compress)"
    }
    $officeFixture.lastModifiedDate = 1797210152
    $officeFixture | ConvertTo-Json -Depth 10 | Set-Content "$env:COMPANION_TEST_LOG.existing"
    $status = Invoke-FixtureOperation -Name 'office-status-unix-date' -Action OfficeStatus -Request $officeRequest -Session $inventorySession
    if ([DateTimeOffset]$status.lastModifiedDate -ne [DateTimeOffset]'2026-12-14T01:02:32Z' -or
        $status.uploadedBuild -ne '16.0.20625.20206') { throw 'DeployR Unix-second update date was not converted correctly.' }
    $officeFixture.versions[0].description = '26.06'
    $officeFixture.tags = @('item-tag', 'shared')
    $officeFixture | ConvertTo-Json -Depth 10 | Set-Content "$env:COMPANION_TEST_LOG.existing"
    $appStatus = Invoke-FixtureOperation -Name 'applications-status' -Action ApplicationStatus -Request @{
        server = $request.server; modulePath = $module; names = @('Shared', 'Missing')
    } -Session $inventorySession
    if ($appStatus.items.Count -ne 2 -or $appStatus.items[0].uploadedBuild -ne '26.6.0.0' -or
        $appStatus.items[1].id -or [DateTimeOffset]$appStatus.items[0].lastModifiedDate -ne [DateTimeOffset]'2026-12-14T01:02:32Z' -or
        ($appStatus.items[0].itemTags -join ',') -ne 'item-tag,shared' -or
        ($appStatus.items[0].versionTags -join ',') -ne 'version-tag,stable' -or
        $appStatus.items[1].itemTags.Count -ne 0 -or $appStatus.items[1].versionTags.Count -ne 0) {
        throw 'Application status did not return numeric versions, timestamps, missing items, and current tags.'
    }
    $officeFixture.lastModifiedDate = [long]::MaxValue
    $officeFixture | ConvertTo-Json -Depth 10 | Set-Content "$env:COMPANION_TEST_LOG.existing"
    $failed = $false
    try { $null = Invoke-FixtureOperation -Name 'office-status-invalid-unix-date' -Action OfficeStatus -Request $officeRequest -Session $inventorySession }
    catch {
        if ($_.Exception.Message -notlike '*Valid values are between*') { throw }
        $failed = $true
    }
    if (-not $failed) { throw 'An out-of-range Unix timestamp was accepted.' }
    $officeRequest.name = 'Missing Office'
    $status = Invoke-FixtureOperation -Name 'office-status-missing' -Action OfficeStatus -Request $officeRequest -Session $inventorySession
    if ($status.id -or $status.uploadedBuild -or $status.lastModifiedDate) { throw 'Missing Office content returned stale metadata.' }
    $officeRequest.name = 'Shared'
    $officeFixture.versions = @()
    $officeFixture.lastModifiedDate = ''
    $officeFixture | ConvertTo-Json -Depth 10 | Set-Content "$env:COMPANION_TEST_LOG.existing"
    $status = Invoke-FixtureOperation -Name 'office-status-unknown' -Action OfficeStatus -Request $officeRequest -Session $inventorySession
    if ($status.id -ne $contentId -or $status.uploadedBuild -or $status.lastModifiedDate) { throw 'Missing Office build/date metadata was not preserved.' }
    Remove-Item -LiteralPath "$env:COMPANION_TEST_LOG.summary"
    ConvertTo-Json -InputObject @($officeFixture, $officeFixture) -Depth 10 | Set-Content "$env:COMPANION_TEST_LOG.existing"
    $failed = $false
    try { $null = Invoke-FixtureOperation -Name 'office-status-duplicate' -Action OfficeStatus -Request $officeRequest -Session $inventorySession }
    catch {
        if ($_.Exception.Message -notlike '*More than one content item*') { throw }
        $failed = $true
    }
    if (-not $failed) { throw 'Duplicate Office names were reported as a single match.' }
    'read failure' | Set-Content "$env:COMPANION_TEST_LOG.scan-error"
    $failed = $false
    try { $null = Invoke-FixtureOperation -Name 'office-status-failed' -Action OfficeStatus -Request $officeRequest -Session $inventorySession }
    catch {
        if ($_.Exception.Message -notlike '*Fixture inventory read failed*') { throw }
        $failed = $true
    }
    if (-not $failed) { throw 'Failed Office lookup was reported as a missing item.' }
    Remove-Item -LiteralPath "$env:COMPANION_TEST_LOG.scan-error"
    $taggedContent | ConvertTo-Json -Depth 10 | Set-Content "$env:COMPANION_TEST_LOG.existing"
    Assert-NoFixtureWrites -Since $beforeInventory
    Write-Host 'PASS: connected Office status, full metadata, completed builds, missing items, duplicates, and explicit failures'
    $inventoryRequest.section = 'boot'
    $inventory = Invoke-FixtureOperation -Name 'inventory-boot' -Action Inventory -Request $inventoryRequest -Session $inventorySession
    if ($inventory.items.Count -ne 1 -or $inventory.items[0].references.Count -ne 5) { throw 'Boot inventory did not return one Windows x64 image and its five reference slots.' }
    Assert-TracedCommand 'inventory-boot' '$bootImages = Get-DeployRMetadata -Type BootImage | Where-Object *'
    Assert-TracedCommand 'inventory-boot' '$contentItems = Get-DeployRMetadata -Type ContentItem'
    if ($inventory.items[0].details -notlike '*Status: Pending*' -or
        $inventory.items[0].details -notlike '*Last generation status: Generating...*') {
        throw 'Boot inventory did not report both the image state and the current generation status.'
    }
    $driverReference = $inventory.items[0].references | Where-Object label -eq 'Drivers'
    $certificateReference = $inventory.items[0].references | Where-Object label -eq 'Certificate'
    $extraReference = $inventory.items[0].references | Where-Object label -eq 'Extra files'
    if ($driverReference.name -ne 'Shared' -or $driverReference.version -ne '1' -or
        $certificateReference.name -ne 'Not set' -or $extraReference.name -notlike 'Unavailable content item*') {
        throw 'Boot references did not distinguish assigned, unassigned, and unavailable content.'
    }
    $inventoryCalls = @(Get-Content $env:COMPANION_TEST_LOG | Select-Object -Skip $beforeInventory)
    if (@($inventoryCalls | Where-Object { $_ -eq 'connect' }).Count -ne 1) { throw 'Inventory did not reuse the authenticated session.' }
    Assert-NoFixtureWrites -Since $beforeInventory
    $remoteRejected = $false
    try {
        $null = Invoke-FixtureOperation -Name 'diagnostics-remote' -Action Troubleshooting -Request @{ server = 'https://diagnostics-remote.invalid:7281' } -Session @{}
    }
    catch {
        if ($_.Exception.Message -notlike '*available only on the selected DeployR server itself*') { throw }
        $remoteRejected = $true
    }
    if (-not $remoteRejected) { throw 'Troubleshooting did not reject a remote profile.' }
    $scopeRejected = $false
    try {
        $null = Invoke-FixtureOperation -Name 'diagnostics-scope' -Action Troubleshooting -Request @{ server = 'https://diagnostics-remote.invalid:7281'; scope = 'Everything' } -Session @{}
    }
    catch {
        if ($_.Exception.Message -notlike '*Invalid troubleshooting scope*') { throw }
        $scopeRejected = $true
    }
    if (-not $scopeRejected) { throw 'Troubleshooting accepted an unknown scope.' }
    & {
        . (Join-Path (Split-Path $PSScriptRoot) 'CompanionTroubleshooting.ps1')
        function Invoke-WebRequest { @{ StatusCode = $code } }
        foreach ($code in 401, 403) {
            $check = Invoke-DiagnosticCheck Network 'StifleR API endpoint' {
                Test-DiagnosticEndpoint 'https://stifler.invalid:9000' $true -OfferStifleRAuth
            }
            if ($check.status -ne 'Warning' -or $check.authTestUri -cne 'https://stifler.invalid:9000/api/license/') {
                throw "HTTPS StifleR HTTP $code did not offer the expected API retry."
            }
        }
        $http = Test-DiagnosticEndpoint 'http://stifler.invalid:9000' $true -OfferStifleRAuth
        if ($http.authTestUri -or $http.detail -notlike '*Configure an HTTPS*') { throw 'Plain HTTP offered a credential retry or omitted HTTPS guidance.' }
        if ((Test-DiagnosticEndpoint 'https://deployr.invalid').authTestUri) { throw 'An unrelated endpoint offered a StifleR credential retry.' }
        $code = 200
        if ((Test-DiagnosticEndpoint 'https://stifler.invalid:9000' $true -OfferStifleRAuth).authTestUri) { throw 'A successful reachability check offered a credential retry.' }
    }
    & {
        . (Join-Path (Split-Path $PSScriptRoot) 'CompanionTroubleshooting.ps1')
        function Get-ItemProperty { [pscustomobject]@{} }
        function Test-Path { $false }
        function Get-Service { @() }
        function Get-DiagnosticPrerequisiteHealth { 'Prerequisites' }
        function Get-DiagnosticDatabaseHealth { 'Databases' }
        function Get-DiagnosticContentHealth { 'Boot' }
        function Get-DiagnosticPlatformRHealth { 'PlatformR' }
        function Get-DiagnosticEventHealth { param($Services, $Days) "Events$Days" }
        foreach ($scope in 'Prerequisites', 'Databases', 'Boot', 'PlatformR') {
            $groups = @(Get-DiagnosticHealth -Scope $scope)
            if ($groups.Count -ne 1 -or $groups[0] -ne $scope) { throw "Diagnostics scope $scope ran groups: $($groups -join ', ')." }
        }
        if ((@(Get-DiagnosticHealth -Scope Events -EventDays 7) -join ',') -ne 'Events7') { throw 'The Events scope did not pass its time window.' }
        if ((@(Get-DiagnosticHealth) -join ',') -ne 'Prerequisites,Databases,Boot,PlatformR,Events3') { throw 'The full diagnostics report did not run every group.' }
    }
    $windowRejected = $false
    try {
        $null = Invoke-FixtureOperation -Name 'diagnostics-window' -Action Troubleshooting -Request @{ server = 'https://diagnostics-remote.invalid:7281'; scope = 'Events'; eventDays = 2 } -Session @{}
    }
    catch {
        if ($_.Exception.Message -notlike '*Invalid event log window*') { throw }
        $windowRejected = $true
    }
    if (-not $windowRejected) { throw 'Troubleshooting accepted an unsupported event log window.' }
    & {
        . (Join-Path (Split-Path $PSScriptRoot) 'CompanionTroubleshooting.ps1')
        $now = [datetime]'2026-12-19T12:00:00'
        $display = '2Pint Software DeployR Service'
        function New-FixtureEvent($Id, $Level, $Hours, $Message, $Provider = 'DeployR', $Value) {
            [pscustomobject]@{ Id = $Id; Level = $Level; TimeCreated = $now.AddHours(-$Hours); ProviderName = $Provider; Message = $Message
                Properties = @([pscustomobject]@{ Value = $Value }) }
        }
        function Get-DiagnosticEventLogList {
            [pscustomobject]@{ LogName = 'TwoPintSoftware-DeployR-Main/Operational'; IsEnabled = $true }
            [pscustomobject]@{ LogName = 'TwoPintSoftware-DeployR-Logger/Operational'; IsEnabled = $false }
            [pscustomobject]@{ LogName = 'TwoPintSoftware-StifleR.Service-WebApi/Operational'; IsEnabled = $true }
        }
        function Get-DiagnosticWinEvent {
            param([hashtable]$Filter, $MaxEvents)
            switch ($Filter.LogName) {
                'TwoPintSoftware-DeployR-Main/Operational' {
                    New-FixtureEvent 100 2 5 'SqlException: Execution Timeout Expired.'
                    New-FixtureEvent 100 2 1 'SqlException: Execution Timeout Expired.'
                    New-FixtureEvent 200 3 2 'System.Threading.Tasks.TaskCanceledException: A task was canceled.'
                    New-FixtureEvent 300 2 10 'Unexpected startup error.'
                }
                'Application' {
                    New-FixtureEvent 1026 2 3 'Application: Other.exe Description: The process was terminated.' '.NET Runtime'
                    New-FixtureEvent 1000 2 4 'Faulting application name: TwoPint.DeployR.WebServer.exe, version: 1.0' 'Application Error'
                }
                'System' {
                    if ($Filter.Id -contains 7036) { New-FixtureEvent 7036 4 10.02 'Stopped' 'Service Control Manager' $display }
                }
            }
        }
        $services = @([pscustomobject]@{ Name = 'DeployRService'; DisplayName = $display })
        $checks = @{}
        Get-DiagnosticEventHealth $services 3 -Now $now | ForEach-Object { $checks["$($_.category)|$($_.name)"] = $_ }
        $expected = [ordered]@{
            'DeployR events|Main event 100' = 'Fail'; 'DeployR events|Main event 200' = 'Info'; 'DeployR events|Main event 300' = 'Info'
            'DeployR events|Logger log' = 'Warning'; 'DeployR events|Service state changes' = 'Info'
            'iPXE Web Service events|Event logs' = 'Skipped'; '2PXE events|Event logs' = 'Skipped'; 'StifleR events|Recent warnings and errors' = 'Pass'
            'Windows events|.NET Runtime 1026 - Other.exe' = 'Warning'; 'Windows events|Application Error 1000 - TwoPint.DeployR.WebServer.exe' = 'Fail'
        }
        foreach ($key in $expected.Keys) {
            if ($checks[$key].status -ne $expected[$key]) { throw "Event check '$key' was '$($checks[$key].status)', expected '$($expected[$key])'." }
        }
        if ($checks.Count -ne $expected.Count) { throw "Event checks returned unexpected rows: $($checks.Keys -join ', ')." }
        $sql = $checks['DeployR events|Main event 100'].detail
        if ($sql -notlike '2 times between *' -or $sql -notlike '*SQL Server connection*') { throw "The SQL event group detail was unexpected: $sql" }
        if ($checks['DeployR events|Main event 300'].detail -notlike '*within 2 minutes of a service stop*') { throw 'The restart-correlated event was not explained.' }
    }
    & {
        . (Join-Path (Split-Path $PSScriptRoot) 'CompanionTroubleshooting.ps1')
        $now = [DateTimeOffset]'2026-12-19T12:00:00Z'
        $ipProperties = [Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties()
        $hostName = "$($ipProperties.HostName).$($ipProperties.DomainName)".TrimEnd('.')
        function Invoke-DiagnosticPlatformRApi {
            param($Api, $Path)
            switch ($Path) {
                '/license/' {
                    @{ name = 'Product'; licenseType = 1; type = 'Purchased'; nodes = 100; expirationDate = '2026-12-31T00:00:00Z' }
                    @{ name = 'Web'; licenseType = 2; expirationDate = '2026-12-01T00:00:00Z' }
                }
                '/serverstats/connected-clients' { @{ numberOfClients = 120 } }
                '/online-service/last-heartbeat' { @{ date = $null; error = $null } }
                '/infrastructureService' {
                    @{ type = 8; hostname = 'other'; status = 10; online = $true; heartbeatDate = '2026-12-19T11:59:00Z' }
                    @{ type = 9; hostname = 'pxe'; status = 50; online = $false; heartbeatDate = '2026-12-19T11:59:00Z' }
                    @{ type = 11; hostname = $hostName; status = 50; online = $true; heartbeatDate = '2026-12-19T10:00:00Z' }
                }
            }
        }
        $settings = @{ StifleRServerApiUrl = 'https://stifler.invalid:9000' }
        $services = @([pscustomobject]@{ Name = 'DeployRService' }, [pscustomobject]@{ Name = 'iPXEWS' })
        $checks = @{}
        Get-DiagnosticPlatformRHealth $settings $services -Now $now | ForEach-Object { $checks[$_.name] = $_.status }
        $expected = [ordered]@{
            'Product license: Product' = 'Warning'; 'License Web Service certificate' = 'Fail'; 'Licensed nodes' = 'Fail'
            'Online services heartbeat' = 'Warning'; 'DeployR registration for this server' = 'Pass'
            'iPXE Anywhere Server registration for this server' = 'Fail'; 'iPXE Anywhere Server (other)' = 'Fail'
            'iPXE 2PXE (pxe)' = 'Fail'; 'DeployR (this server)' = 'Warning'
        }
        foreach ($name in $expected.Keys) {
            if ($checks[$name] -ne $expected[$name]) { throw "PlatformR check '$name' was '$($checks[$name])', expected '$($expected[$name])'." }
        }
        if ($checks.Count -ne $expected.Count) { throw "PlatformR returned unexpected checks: $($checks.Keys -join ', ')." }
        function Test-Path { $false }
        if ((@(Get-DiagnosticPlatformRHealth @{} @() -Now $now)).status -ne 'Skipped') { throw 'PlatformR checks ran without an API URL.' }
    }
    & {
        . (Join-Path (Split-Path $PSScriptRoot) 'CompanionTroubleshooting.ps1')
        function Get-BackupContentLocation { Join-Path $root 'diagnostic-content' }
        function Write-CommandTrace {}
        function Get-CompanionBootReferenceFields {
            [ordered]@{ certificateContentItem = 'Certificate'; driversContentItem = 'Drivers'; winREContentItem = 'Recovery'; extraFilesContentItem = 'Extra files' }
        }
        function Get-DeployRMetadata {
            param($Type, $Id, $ErrorAction)
            if ($Type -eq 'BootImage') {
                @{ name = 'Fixture'; platform = 'Windows'; architecture = 'x64'; status = 'Pending'; lastGeneratedStatus = 'Generating...'
                    relativePath = '..\outside.wim'; driversContentItem = "${contentId}:1"; extraFilesContentItem = "${contentId}:3" }
                @{ name = 'ARM'; platform = 'Windows'; architecture = 'arm64' }
            }
            elseif ($Type -eq 'ContentItem' -and $Id -eq $contentId) {
                [pscustomobject]@{ id = $Id; name = 'Fixture drivers'; versions = @(@{ versionNo = 1 }) }
            }
            else { throw 'Unexpected metadata request.' }
        }
        $rows = @(Get-DiagnosticBootHealth)
        $expected = @{ generation = 'Warning'; 'local image file' = 'Warning'; Certificate = 'Warning'; Drivers = 'Pass'; Recovery = 'Skipped'; 'Extra files' = 'Fail' }
        if ($rows.Count -ne $expected.Count) { throw 'Diagnostics returned the wrong number of x64 boot-image checks.' }
        foreach ($entry in $expected.GetEnumerator()) {
            $check = $rows | Where-Object { $_.name -eq "Fixture: $($entry.Key)" }
            if ($check.status -ne $entry.Value -or $check.category -ne 'x64 boot images' -or -not $check.detail) {
                throw "Unexpected boot diagnostic for $($entry.Key): $($check | ConvertTo-Json -Compress)."
            }
        }
        $check = Invoke-DiagnosticCheck Database 'Error fixture' { throw 'sensitive probe data' }
        if ($check.status -ne 'Warning' -or $check.detail -like '*sensitive probe data*') {
            throw 'A failed probe was not classified safely.'
        }
        $sql = New-DiagnosticIntegratedSqlBuilder '.\Fixture' 'DeployR'
        if ($sql['Data Source'] -ne '.\Fixture' -or $sql['Initial Catalog'] -ne 'DeployR' -or -not $sql['Integrated Security']) {
            throw 'The instance-based database probe produced an invalid integrated connection.'
        }
        $invalidSql = Test-DiagnosticSql 'Server=ignored;UnsupportedSetting=fixture-secret'
        if ($invalidSql.status -ne 'Warning' -or $invalidSql.detail -like '*fixture-secret*') {
            throw 'The SQL probe exposed an invalid connection string.'
        }
        & {
            function Test-DiagnosticSql {
                param([string]$ConnectionString, [switch]$ShowDatabase)
                if (-not $ShowDatabase) { throw 'iPXE SQL diagnostics did not request the database name.' }
                $builder = [System.Data.SqlClient.SqlConnectionStringBuilder]::new($ConnectionString)
                "$($builder['Data Source'])/$($builder['Initial Catalog'])"
            }
            $legacy = @{ ConnectionString = 'Server=Legacy;Database=OldDB' }
            if ((Test-DiagnosticIpxeDatabase @{ ConnectionInstance = '.\Fixture' } $legacy) -ne '.\Fixture/iPXEAnywhere' -or
                (Test-DiagnosticIpxeDatabase @{ SqlConnectionBy = 0; ConnectionInstance = '.\Fixture'; ConnectionDB = 'CustomDB' } $legacy) -ne '.\Fixture/CustomDB' -or
                (Test-DiagnosticIpxeDatabase @{ SqlConnectionBy = 1; AdvancedConnectionString = 'Server=Advanced;Database=ExactDB' } $legacy) -ne 'Advanced/ExactDB' -or
                (Test-DiagnosticIpxeDatabase @{ SqlConnectionBy = 'Advanced'; ConnectionInstance = '.\Fixture' } $legacy).status -ne 'Warning') {
                throw 'iPXE SQL diagnostics did not honor the configured database or product default.'
            }
        }
    }
    Write-Host 'PASS: local-only diagnostics, x64 filtering, path boundaries, assigned versions and safe probe errors'
    & {
        . (Join-Path (Split-Path $PSScriptRoot) 'CompanionContentUsage.ps1')
        function Write-CommandTrace {}
        function Write-Activity {}
        function New-UsageItem([int]$Number, [string]$Name, [string]$Purpose = 'Other', [hashtable]$Extra = @{}, [object[]]$Versions = @(@{ versionNo = 1; contentSize = 100 })) {
            @{ id = '{0:d8}-aaaa-4000-8000-000000000000' -f $Number; name = $Name; contentItemPurpose = $Purpose; versions = $Versions } + $Extra
        }
        function Get-UsageId([int]$Number) { '{0:d8}-aaaa-4000-8000-000000000000' -f $Number }
        $server = @{
            ContentItem = @(
                New-UsageItem 1 'Unused app' Application @{ tags = @() } @(@{ versionNo = 1; contentSize = 100 }, @{ versionNo = 2; contentSize = 50 })
                New-UsageItem 2 'Step content'; New-UsageItem 3 'App in list'; New-UsageItem 4 'In script'; New-UsageItem 5 'Step default'
                New-UsageItem 6 'ARM boot drivers' DriverPack; New-UsageItem 7 'Tagged' Other @{ tags = @('Media') }
                New-UsageItem 8 'Version tagged' Other @{} @(@{ versionNo = 1; tags = @('Cache') })
                New-UsageItem 14 'Auto drivers alias' Drivers @{} @(@{ versionNo = 1; driverManufacturer = 'HP'; driverModel = '8AB3' })
                New-UsageItem 9 'Auto drivers' DriverPack @{} @(@{ versionNo = 1; driverManufacturer = 'HP'; driverModel = '8AB3' })
                New-UsageItem 10 'Unmatched drivers' DriverPack; New-UsageItem 11 'Built-in' Other @{ readOnly = $true }
                New-UsageItem 12 'Parent' Other @{ description = "Needs $(Get-UsageId 13)" }; New-UsageItem 13 'Child'
            )
            TaskSequence = @(@{ id = 'bbbbbbbb-0000-4000-8000-000000000001'; name = 'Win11'; versions = @(
                @{ versionNo = 1; status = 'Deprecated'; steps = @(@{ isGroup = $true; groupMembers = @(@{ contentItems = @{ Files = "$((Get-UsageId 2).ToUpperInvariant()):1" } }) }) }
                @{ versionNo = 2; steps = @(@{ settings = @{ Applications = @("$(Get-UsageId 3):1"); Script = "`$tsenvlist:Apps = @(`"$(Get-UsageId 4)`")" } }) }) })
            StepDefinition = @(@{ id = 'cccccccc-0000-4000-8000-000000000001'; name = 'Custom step'; versions = @(@{ options = @(@{ type = 'Content'; defaultValue = "$(Get-UsageId 5):1" }) }) })
            BootImage = @(@{ id = 'dddddddd-0000-4000-8000-000000000001'; name = 'ARM'; platform = 'Windows'; architecture = 'arm64'; driversContentItem = "$(Get-UsageId 6):1" })
        }
        $script:failType = ''
        function Get-DeployRMetadata {
            param($Type, $Id, [switch]$Export, $ErrorAction)
            if ($Id -and $Type -eq $script:failType) { throw 'Fixture read failed.' }
            if (-not $Id) { return @($server[$Type] | ForEach-Object { if ($Type -eq 'BootImage') { [pscustomobject]$_ } else { [pscustomobject]@{ id = $_.id; name = $_.name } } }) }
            if (-not $Export) { throw 'The usage scan must read complete exports.' }
            return ($server[$Type] | Where-Object { $_.id -eq $Id } | ConvertTo-Json -Depth 20)
        }
        $usage = @((Get-CompanionContentUsage).items)
        $actual = @($usage | Sort-Object { $_.id } | ForEach-Object { $_.state }) -join ','
        if ($actual -ne 'Unused,Used,Used,Used,Used,Used,Check,Check,Check,Unused,BuiltIn,Unused,Used,Check') { throw "Content usage states are wrong: $actual" }
        $byId = @{}; foreach ($item in $usage) { $byId[$item.id] = $item }
        if ($byId[(Get-UsageId 1)].size -ne 150 -or ($byId[(Get-UsageId 2)].usedBy -join ';') -ne 'Task sequence: Win11' -or
            ($byId[(Get-UsageId 5)].usedBy -join ';') -ne 'Step definition: Custom step' -or ($byId[(Get-UsageId 6)].usedBy -join ';') -ne 'Boot image: ARM' -or
            ($byId[(Get-UsageId 13)].usedBy -join ';') -ne 'Content item: Parent' -or ($byId[(Get-UsageId 9)].reasons -join ';') -notlike '*HP 8AB3*') {
            throw 'Content usage sizes, references, or reasons are wrong.'
        }
        foreach ($type in 'TaskSequence', 'StepDefinition', 'ContentItem') {
            $script:failType = $type
            $partial = $null
            try { $partial = Get-CompanionContentUsage } catch { if ($_.Exception.Message -ne 'Fixture read failed.') { throw } }
            if ($partial) { throw "A failed $type read returned a partial usage scan." }
        }
    }
    Write-Host 'PASS: content usage across versions, scripts, boot images, tags and driver models; failed reads return nothing'
    & {
        . (Join-Path (Split-Path $PSScriptRoot) 'CompanionTaskSequenceRefresh.ps1')
        function Write-CommandTrace {}
        function New-CommandTraceRaw {}
        function Write-Activity {}
        $stepId = 'a1b2c3d4-0000-4000-8000-000000000001'
        $definitionText = @{
            id = $stepId; name = 'Fixture step'
            versions = @(@{ versionNo = 1; options = @(
                @{ name = 'Script'; type = 'Script'; hidden = $true; defaultValue = 'Write-Host new' }
                @{ name = 'Mode'; type = 'String'; hidden = $false; defaultValue = 'Fast' }
                @{ name = 'Label'; type = 'String'; hidden = $false; defaultValue = 'Default label' }
                @{ name = 'Files'; type = 'Content'; hidden = $false; defaultValue = '' }
            ) })
        } | ConvertTo-Json -Depth 10
        $taskSequences = @{
            'ts-1' = @{ id = 'ts-1'; name = 'Win11'; readOnly = $false; versions = @(@{ versionNo = 2; lastModifiedDate = 1; steps = @(
                @{ name = 'Group'; isGroup = $true; groupMembers = @(
                    @{ name = 'Nested'; typeId = $stepId.ToUpperInvariant(); stepDefinitionVersionNo = 1
                        settings = @{ Script = 'Write-Host old'; Label = 'User label' } }
                ) }
                @{ name = 'Other'; typeId = 'ffffffff-0000-4000-8000-000000000001'; stepDefinitionVersionNo = 1; settings = @{ Script = 'x' } }
            ) }) }
            'ts-2' = @{ id = 'ts-2'; name = 'Locked'; readOnly = $true; versions = @(@{ versionNo = 1; steps = @(
                @{ name = 'Locked step'; typeId = $stepId; stepDefinitionVersionNo = 1; settings = @{ Script = 'Write-Host old' } }
            ) }) }
            'ts-3' = @{ id = 'ts-3'; name = 'Current'; versions = @(@{ versionNo = 1; steps = @(
                @{ name = 'Current step'; typeId = $stepId; stepDefinitionVersionNo = 1; settings = @{ Script = 'Write-Host new'; Mode = 'Slow' } }
            ) }) }
        }
        $script:puts = [Collections.Generic.List[string]]::new()
        $script:corrupt = $false
        function Get-DeployRMetadata {
            param($Type, $Id, [switch]$Export, $ErrorAction)
            if ($Type -eq 'StepDefinition' -and -not $Id) { return @([pscustomobject]@{ id = $stepId.ToUpperInvariant() }, [pscustomobject]@{ id = 'not-in-catalog' }) }
            if ($Type -eq 'StepDefinition') { return $definitionText }
            if (-not $Id) { return @($taskSequences.Keys | Sort-Object | ForEach-Object { [pscustomobject]@{ id = $_ } }) }
            return ($taskSequences[$Id] | ConvertTo-Json -Depth 20)
        }
        function Invoke-DeployRRestMethod {
            param($RelativeUri, $Method, $Body, $ErrorAction)
            $script:puts.Add("$Method $RelativeUri")
            $saved = $Body | ConvertFrom-Json -AsHashtable
            if ($script:corrupt) { $saved.steps[0].groupMembers[0].settings.Script = 'truncated'; $script:corrupt = $false }
            $saved.lastModifiedDate = 99
            $id = ($RelativeUri -split '/')[3]
            $taskSequences[$id].versions = @($saved)
        }
        $plan = Get-TaskSequenceRefreshPlan @($stepId)
        $summary = ConvertTo-TaskSequenceRefreshResult $plan
        if ($summary.definitions -ne 1 -or @($summary.taskSequences).Count -ne 3 -or $script:puts.Count -ne 0) { throw 'The refresh scan found the wrong task sequences or wrote to the server.' }
        $changes = ($summary.taskSequences | Where-Object id -eq 'ts-1').versions[0].changes -join ';'
        if ($changes -notlike "*'Nested'*script 'Script' updated*'Mode' added*" -or $changes -like '*Label*' -or $changes -like '*Files*') {
            throw "The refresh scan proposed the wrong changes: $changes"
        }
        if ((($summary.taskSequences | Where-Object id -eq 'ts-3').versions[0].changes -join ';') -notlike '*Label*' -or
            (($summary.taskSequences | Where-Object id -eq 'ts-3').versions[0].changes -join ';') -like '*Script*') {
            throw 'An up-to-date script or a user value was changed.'
        }
        $backups = Join-Path $root 'ts-refresh-backups'
        try { Invoke-TaskSequenceRefresh $plan 'stale' $backups | Out-Null; throw 'unreachable' }
        catch { if ($_.Exception.Message -notlike '*changed since the scan*') { throw } }
        $result = Invoke-TaskSequenceRefresh $plan $plan.fingerprint $backups
        $saved = $taskSequences['ts-1'].versions[0].steps[0].groupMembers[0].settings
        if ($result.updated -ne 2 -or $result.skipped -ne 1 -or $result.failed -ne 0 -or $saved.Script -ne 'Write-Host new' -or
            $saved.Label -ne 'User label' -or $saved.Mode -ne 'Fast' -or $script:puts -contains 'PUT /v1/TaskSequence/ts-2/Versions/1') {
            throw "The refresh did not save the expected task sequences: $($result | ConvertTo-Json -Depth 5 -Compress)"
        }
        if (@(Get-ChildItem -LiteralPath $result.backupFolder -Filter '*.json').Count -ne 2) { throw 'Each changed task sequence needs a backup.' }
        $taskSequences['ts-1'].versions[0].steps[0].groupMembers[0].settings = @{ Script = 'Write-Host old' }
        $script:corrupt = $true
        Start-Sleep -Seconds 1
        $plan = Get-TaskSequenceRefreshPlan @($stepId)
        $result = Invoke-TaskSequenceRefresh $plan $plan.fingerprint $backups
        $restored = $taskSequences['ts-1'].versions[0].steps[0].groupMembers[0].settings.Script
        if ($result.failed -ne 1 -or ($result.results | Where-Object id -eq 'ts-1').message -notlike '*original version was restored*' -or $restored -ne 'Write-Host old') {
            throw 'A version that did not save as sent was not restored.'
        }
    }
    Write-Host 'PASS: task-sequence refresh scan is read-only, keeps user values, skips read-only sequences, backs up, verifies and restores'
    $regenerateRequest = @{
        server = $request.server; modulePath = $module; imageId = $inventory.items[0].id
        name = $inventory.items[0].name; references = @($inventory.items[0].references); confirmed = $false
    }
    foreach ($case in @('unconfirmed', 'invalid-id', 'changed-name', 'changed-assignment', 'missing-assignment')) {
        $candidate = $regenerateRequest.Clone()
        $candidate.confirmed = $true
        switch ($case) {
            'unconfirmed' { $candidate.confirmed = $false }
            'invalid-id' { $candidate.imageId = '../invalid' }
            'changed-name' { $candidate.name = 'Changed name' }
            'changed-assignment' {
                $candidate.references = @($regenerateRequest.references | ForEach-Object { $_ | Select-Object * })
                ($candidate.references | Where-Object label -eq 'Drivers').version = '9'
            }
            'missing-assignment' { $candidate.references = @($candidate.references | Select-Object -Skip 1) }
        }
        $failed = $false
        try { $null = Invoke-FixtureOperation -Name "regenerate-$case" -Action RegenerateBootImage -Request $candidate -Session $inventorySession }
        catch {
            if ($_.Exception.Message -notlike '*Confirm boot-image regeneration*' -and
                $_.Exception.Message -notlike '*valid boot-image ID*' -and
                $_.Exception.Message -notlike '*selected boot image changed*' -and
                $_.Exception.Message -notlike '*assignments changed*' -and
                $_.Exception.Message -notlike '*reviewed boot-image assignments*') { throw }
            $failed = $true
        }
        if (-not $failed) { throw "Regeneration should reject $case requests." }
    }
    Assert-NoFixtureWrites -Since $beforeInventory
    $regenerateRequest.confirmed = $true
    'denied' | Set-Content "$env:COMPANION_TEST_LOG.boot-denied"
    $failed = $false
    try { $null = Invoke-FixtureOperation -Name 'regenerate-denied' -Action RegenerateBootImage -Request $regenerateRequest -Session $inventorySession }
    catch { if ($_.Exception.Message -notlike '*Fixture regeneration forbidden*') { throw }; $failed = $true }
    if (-not $failed) { throw 'A rejected regeneration was reported as successful.' }
    Remove-Item -LiteralPath "$env:COMPANION_TEST_LOG.boot-denied"
    Assert-NoFixtureWrites -Since $beforeInventory
    $regenerated = Invoke-FixtureOperation -Name 'regenerate-confirmed' -Action RegenerateBootImage -Request $regenerateRequest -Session $inventorySession
    if ($regenerated.id -ne $regenerateRequest.imageId -or
        @(Get-Content $env:COMPANION_TEST_LOG | Where-Object { $_ -like 'regenerate:*' }).Count -ne 1) {
        throw 'Confirmed regeneration did not target exactly the selected boot image.'
    }
    Assert-TracedCommand 'regenerate-confirmed' "Invoke-DeployRRestMethod -RelativeUri '/v1/BootImage/$($regenerateRequest.imageId)/Generate?regenerate=true' -Method POST"
    $beforeInventory = @(Get-Content $env:COMPANION_TEST_LOG).Count
    Write-Host 'PASS: confirmed boot-image regeneration, stale and invalid requests, and server failures'
    '[]' | Set-Content "$env:COMPANION_TEST_LOG.boot"
    $inventory = Invoke-FixtureOperation -Name 'inventory-no-boot' -Action Inventory -Request $inventoryRequest -Session $inventorySession
    if ($inventory.items.Count -ne 0) { throw 'Missing x64 images did not return an empty list.' }
    $inventoryRequest.section = 'content'
    'fixture read failure' | Set-Content "$env:COMPANION_TEST_LOG.scan-error"
    $failedRead = $false
    try { $null = Invoke-FixtureOperation -Name 'inventory-failed' -Action Inventory -Request $inventoryRequest -Session $inventorySession }
    catch {
        if ($_.Exception.Message -notlike '*Fixture inventory read failed*') { throw }
        $failedRead = $true
    }
    if (-not $failedRead) { throw 'A failed inventory read was reported as success.' }
    Remove-Item -LiteralPath "$env:COMPANION_TEST_LOG.scan-error"
    Assert-NoFixtureWrites -Since $beforeInventory
    $deleteRequest = @{
        server = $request.server; modulePath = $module; contentId = $contentId; name = 'Shared'
        versions = @(@{ versionNo = 1; status = 'Active' }, @{ versionNo = 2; status = 'Draft' }); confirmed = $false
    }
    foreach ($case in @('unconfirmed', 'stale')) {
        if ($case -eq 'stale') { $deleteRequest.confirmed = $true; $deleteRequest.versions[1].status = 'Active' }
        $failed = $false
        try { $null = Invoke-FixtureOperation -Name "delete-$case" -Action DeleteContent -Request $deleteRequest -Session $inventorySession }
        catch {
            if ($_.Exception.Message -notlike '*Confirm the content-item deletion*' -and
                $_.Exception.Message -notlike '*versions changed*') { throw }
            $failed = $true
        }
        if (-not $failed) { throw "Deletion should reject $case requests." }
    }
    Assert-NoFixtureWrites -Since $beforeInventory
    $deleteRequest.versions[1].status = 'Draft'
    'denied' | Set-Content "$env:COMPANION_TEST_LOG.delete-denied"
    $failed = $false
    try { $null = Invoke-FixtureOperation -Name 'delete-denied' -Action DeleteContent -Request $deleteRequest -Session $inventorySession }
    catch { if ($_.Exception.Message -notlike '*Fixture deletion forbidden*') { throw }; $failed = $true }
    if (-not $failed -or (Test-Path "$env:COMPANION_TEST_LOG.deleted")) { throw 'Denied deletion was not reported.' }
    Remove-Item -LiteralPath "$env:COMPANION_TEST_LOG.delete-denied"
    $deleted = Invoke-FixtureOperation -Name 'delete-confirmed' -Action DeleteContent -Request $deleteRequest -Session $inventorySession
    if ($deleted.id -ne $contentId -or -not (Test-Path "$env:COMPANION_TEST_LOG.deleted")) { throw 'Confirmed content deletion was not verified.' }
    Remove-Item -LiteralPath "$env:COMPANION_TEST_LOG.deleted"
    Write-Host 'PASS: content deletion requires confirmation, detects stale versions, and reports server failures'
    Remove-Item -LiteralPath "$env:COMPANION_TEST_LOG.existing", "$env:COMPANION_TEST_LOG.boot"
    Write-Host 'PASS: read-only custom steps/content/boot inventory, named versioned references, empty images, and session reuse'

    $editorItem = @{ id = $contentId; name = 'Shared'; contentItemPurpose = 2; tags = @('keep'); description = 'Preserve item notes' }
    $editorItem | ConvertTo-Json | Set-Content "$env:COMPANION_TEST_LOG.editor-item"
    foreach ($number in 1, 2) {
        @{
            id = [guid]::NewGuid().ToString(); contentItemId = $contentId; versionNo = $number
            status = 'In_Development'; tags = @('keep'); hash = 'preserve-hash'; installationCommandLine = 'preserve.exe'
        } | ConvertTo-Json | Set-Content "$env:COMPANION_TEST_LOG.editor-v$number"
    }
    $editSession = @{}
    $editBase = @{ server = $request.server; modulePath = $module }
    $beforeEdits = @(Get-Content $env:COMPANION_TEST_LOG).Count
    $editable = Invoke-FixtureOperation -Name 'editable-inventory' -Action EditInventory -Request $editBase -Session $editSession
    if ($editable.targets.Count -ne 3) { throw 'The editor must expose item tags and both explicit version rows.' }
    if (($editable.targets | Where-Object { $null -eq $_.versionNo }).purpose -ne '2') { throw 'The editor did not return the item content purpose.' }
    Assert-TracedCommand 'editable-inventory' '$contentItems = Get-DeployRMetadata -Type ContentItem'
    Assert-TracedCommand 'editable-inventory' "`$item = Get-DeployRMetadata -Type ContentItem -Id '$contentId'"
    Assert-NoFixtureWrites -Since $beforeEdits
    $editRequest = $editBase.Clone()
    $editRequest.confirmed = $true
    $editRequest.status = 'Active'
    $editRequest.tagMode = 'Add'
    $editRequest.tags = @('new', 'KEEP')
    $editRequest.targets = @($editable.targets | Where-Object { $null -eq $_.versionNo -or $_.versionNo -eq 1 })
    $edited = Invoke-FixtureOperation -Name 'edit-item-and-v1' -Action EditContent -Request $editRequest -Session $editSession
    $savedItem = Get-Content "$env:COMPANION_TEST_LOG.editor-item" -Raw | ConvertFrom-Json
    $savedV1 = Get-Content "$env:COMPANION_TEST_LOG.editor-v1" -Raw | ConvertFrom-Json
    $savedV2 = Get-Content "$env:COMPANION_TEST_LOG.editor-v2" -Raw | ConvertFrom-Json
    if ($edited.updated -ne 2 -or $savedV1.status -ne 'Active' -or
        ($savedItem.tags -join ',') -ne 'keep,new' -or ($savedV1.tags -join ',') -ne 'keep,new' -or
        $savedV2.status -ne 'In_Development' -or ($savedV2.tags -join ',') -ne 'keep' -or
        $savedV1.hash -ne 'preserve-hash' -or $savedV1.installationCommandLine -ne 'preserve.exe' -or
        $savedItem.description -ne 'Preserve item notes') { throw 'Metadata edits changed unselected versions or unrelated fields.' }
    if ($savedItem.PSObject.Properties['versions']) { throw 'Item-tag updates must not send nested version metadata.' }
    $noopRequest = $editRequest.Clone()
    $noopRequest.targets = @(@{ contentId = $contentId; versionNo = 1; status = $savedV1.status; tags = @($savedV1.tags) })
    $beforeNoop = @(Get-Content $env:COMPANION_TEST_LOG).Count
    $noop = Invoke-FixtureOperation -Name 'edit-noop' -Action EditContent -Request $noopRequest -Session $editSession
    if ($noop.unchanged -ne 1 -or $noop.updated -ne 0) { throw 'An already-current target was unnecessarily updated.' }
    Assert-NoFixtureWrites -Since $beforeNoop
    ($editRequest.targets | Where-Object { $null -eq $_.versionNo }).tags = @($savedItem.tags)
    $editRequest.tags = @('would-change-first-target')
    $beforeStale = @(Get-Content $env:COMPANION_TEST_LOG).Count
    $staleRejected = $false
    try { $null = Invoke-FixtureOperation -Name 'edit-stale' -Action EditContent -Request $editRequest -Session $editSession }
    catch {
        if ($_.Exception.Message -notlike '*changed since it was loaded*') { throw }
        $staleRejected = $true
    }
    if (-not $staleRejected) { throw 'A stale metadata edit was accepted.' }
    Assert-NoFixtureWrites -Since $beforeStale
    foreach ($mode in @('Remove', 'Replace', 'Clear')) {
        $editable = Invoke-FixtureOperation -Name "editable-$mode" -Action EditInventory -Request $editBase -Session $editSession
        $editRequest.targets = @($editable.targets | Where-Object { $_.versionNo -eq 1 })
        $editRequest.status = ''
        $editRequest.tagMode = $mode
        $editRequest.tags = @('new')
        $edited = Invoke-FixtureOperation -Name "edit-$mode" -Action EditContent -Request $editRequest -Session $editSession
        $savedV1 = Get-Content "$env:COMPANION_TEST_LOG.editor-v1" -Raw | ConvertFrom-Json
        $expectedTags = switch ($mode) { 'Remove' { 'keep' } 'Replace' { 'new' } 'Clear' { '' } }
        if (($savedV1.tags -join ',') -ne $expectedTags -or $savedV1.status -ne 'Active') { throw "Incorrect $mode tag edit." }
    }
    # A tag that looks like a timestamp is saved exactly as typed, not as a reformatted date.
    if ((Get-Command ConvertFrom-Json).Parameters.ContainsKey('DateKind')) {
        $editable = Invoke-FixtureOperation -Name 'editable-timestamp-tag' -Action EditInventory -Request $editBase -Session $editSession
        $editRequest.targets = @($editable.targets | Where-Object { $_.versionNo -eq 1 })
        $editRequest.tagMode = 'Add'
        $editRequest.tags = @('2026-12-17T08:30:00Z')
        $edited = Invoke-FixtureOperation -Name 'edit-timestamp-tag' -Action EditContent -Request $editRequest -Session $editSession
        $savedV1 = Get-Content "$env:COMPANION_TEST_LOG.editor-v1" -Raw | ConvertFrom-Json -DateKind String
        if ($edited.updated -ne 1 -or ($savedV1.tags -join ',') -ne '2026-12-17T08:30:00Z') {
            throw "A timestamp-like tag was not saved as typed: $($savedV1.tags -join ',')"
        }
        Write-Host 'PASS: timestamp-like request values such as tags are kept as typed'
    }
    else { Write-Host 'SKIP: keeping timestamp-like request values as text requires PowerShell 7.5 or later.' }
    $editable = Invoke-FixtureOperation -Name 'editable-partial' -Action EditInventory -Request $editBase -Session $editSession
    $editRequest.targets = @($editable.targets | Where-Object { $null -ne $_.versionNo })
    $editRequest.tagMode = 'Add'
    $editRequest.tags = @('partial')
    'deny' | Set-Content "$env:COMPANION_TEST_LOG.editor-deny"
    $edited = Invoke-FixtureOperation -Name 'edit-partial' -Action EditContent -Request $editRequest -Session $editSession
    if ($edited.updated -ne 1 -or $edited.failed -ne 1 -or
        @($edited.results | Where-Object { $_.outcome -eq 'Failed' -and $_.error -like '*Permission denied (403)*' }).Count -ne 1) {
        throw 'Partial permission failure was not reported accurately.'
    }
    $editRequest.confirmed = $false
    $beforeUnconfirmed = @(Get-Content $env:COMPANION_TEST_LOG).Count
    $unconfirmedRejected = $false
    try { $null = Invoke-FixtureOperation -Name 'edit-unconfirmed' -Action EditContent -Request $editRequest -Session $editSession }
    catch {
        if ($_.Exception.Message -notlike '*Confirm the metadata changes*') { throw }
        $unconfirmedRejected = $true
    }
    if (-not $unconfirmedRejected) { throw 'Unconfirmed metadata edits were accepted.' }
    Assert-NoFixtureWrites -Since $beforeUnconfirmed
    Remove-Item -LiteralPath "$env:COMPANION_TEST_LOG.editor-item", "$env:COMPANION_TEST_LOG.editor-v1", "$env:COMPANION_TEST_LOG.editor-v2", "$env:COMPANION_TEST_LOG.editor-deny"
    Write-Host 'PASS: explicit activation/tag edits, field preservation, add/remove/replace/clear, stale and unconfirmed rejection, partial 403 reporting'

    # Keep one authenticated session across scan and apply, exactly as the window does.
    @{ id = $stepIds[0]; name = 'First' } | ConvertTo-Json | Set-Content "$env:COMPANION_TEST_LOG.steps"
    $policySession = @{}
    $before = @(Get-Content $env:COMPANION_TEST_LOG).Count
    $scan = Invoke-FixtureOperation -Name 'scan-guid' -Action Preflight -Request $request -Session $policySession
    Assert-NoFixtureWrites -Since $before
    Assert-TracedCommand 'scan-guid' 'Invoke-WebRequest -Uri ''https://*/StepDefJSONs/*'' -OutFile *'
    if (@($scan.items | Where-Object { $_.id -eq $stepIds[0] -and $_.action -eq 'Update' }).Count -ne 1) {
        throw 'The scan did not identify an existing step GUID.'
    }
    $applyRequest = @{ server = $request.server; modulePath = $module; planId = $scan.planId }
    $caught = $false
    try { Invoke-FixtureOperation -Name 'missing-approval' -Action Import -Request $applyRequest -Session $policySession | Out-Null }
    catch {
        if ($_.Exception.Message -notlike '*Overwrite approval is required*') { throw }
        $caught = $true
    }
    if (-not $caught) { throw 'An existing GUID was overwritten without approval.' }
    Assert-NoFixtureWrites -Since $before
    $applyRequest.decisions = @(@{ key = "StepDefinition/$($stepIds[0])"; action = 'Update'; approvedNameIds = @() })
    $before = @(Get-Content $env:COMPANION_TEST_LOG).Count
    $applied = Invoke-FixtureOperation -Name 'approved-guid' -Action Import -Request $applyRequest -Session $policySession
    $calls = @(Get-Content $env:COMPANION_TEST_LOG | Select-Object -Skip $before)
    if (($calls -join ',') -ne 'read,content,step-update,step,confirm,confirm' -or $applied.counts.Update -ne 1) { throw 'An approved existing step must update directly, never try to create first.' }
    if (($applied.confirmed -join ',') -ne 'First' -or @($applied.unconfirmed).Count -ne 2) { throw "An updated step was not confirmed on the server: $($applied.unconfirmed -join '; ')" }
    Write-Host 'PASS: read-only scan, mandatory GUID approval, direct updates, and shared authentication across scan/apply'

    $oneStepRequest = $request.Clone()
    $oneStepRequest.ids = @($stepIds[0])
    $scan = Invoke-FixtureOperation -Name 'scan-skip-guid' -Action Preflight -Request $oneStepRequest -Session $policySession
    $applyRequest.planId = $scan.planId
    $applyRequest.decisions = @(@{ key = "StepDefinition/$($stepIds[0])"; action = 'Skip' })
    $before = @(Get-Content $env:COMPANION_TEST_LOG).Count
    $skipped = Invoke-FixtureOperation -Name 'skip-guid' -Action Import -Request $applyRequest -Session $policySession
    Assert-NoFixtureWrites -Since $before
    if ($skipped.counts.Skip -ne 2) { throw 'Skipping the only step must not import its unused dependency.' }

    $automaticRequest = $oneStepRequest.Clone()
    $automaticRequest.alwaysOverwrite = $true
    $automatic = Invoke-FixtureOperation -Name 'automatic-guid' -Action Import -Request $automaticRequest -Session $policySession
    if ($automatic.counts.Update -ne 1 -or $automatic.counts.Create -ne 1) { throw 'Always-overwrite did not allow the GUID update.' }
    Remove-Item -LiteralPath "$env:COMPANION_TEST_LOG.steps"
    $changedContent = $contentMetadata | ConvertTo-Json -Depth 10 | ConvertFrom-Json
    $changedContent.versions[0].hash = 'different-hash'
    $changedContent | ConvertTo-Json -Depth 10 | Set-Content "$env:COMPANION_TEST_LOG.existing"
    $scan = Invoke-FixtureOperation -Name 'scan-skip-content' -Action Preflight -Request $request -Session $policySession
    $applyRequest.planId = $scan.planId
    $applyRequest.decisions = @(@{ key = "ContentItem/$contentId"; action = 'Skip' })
    $before = @(Get-Content $env:COMPANION_TEST_LOG).Count
    $skipped = Invoke-FixtureOperation -Name 'skip-content' -Action Import -Request $applyRequest -Session $policySession
    Assert-NoFixtureWrites -Since $before
    if ($skipped.counts.Skip -ne 3) { throw 'Skipping changed content must skip both dependent steps.' }
    Remove-Item -LiteralPath "$env:COMPANION_TEST_LOG.existing"
    Write-Host 'PASS: always-overwrite matches GUIDs; declined content skips dependent steps; skipped steps do not import unused content'

    $otherId = 'c0bfca9c-b7ca-440e-ad83-c9959455d94a'
    @{ id = $otherId; name = 'First' } | ConvertTo-Json | Set-Content "$env:COMPANION_TEST_LOG.steps"
    $scan = Invoke-FixtureOperation -Name 'scan-name' -Action Preflight -Request $oneStepRequest -Session $policySession
    $applyRequest.planId = $scan.planId
    $applyRequest.alwaysOverwrite = $true
    $applyRequest.decisions = @()
    $before = @(Get-Content $env:COMPANION_TEST_LOG).Count
    $caught = $false
    try { Invoke-FixtureOperation -Name 'name-without-approval' -Action Import -Request $applyRequest -Session $policySession | Out-Null }
    catch {
        if ($_.Exception.Message -notlike '*Separate confirmation is required*') { throw }
        $caught = $true
    }
    if (-not $caught) { throw 'Always-overwrite bypassed a name-only collision.' }
    Assert-NoFixtureWrites -Since $before
    $applyRequest.decisions = @(@{ key = "StepDefinition/$($stepIds[0])"; action = 'Create'; approvedNameIds = @($otherId) })
    $applied = Invoke-FixtureOperation -Name 'approved-name' -Action Import -Request $applyRequest -Session $policySession
    if ($applied.counts.Update -ne 0 -or $applied.counts.Create -ne 2) { throw 'A name-only collision must create under the incoming ID, never update the existing ID.' }
    Remove-Item -LiteralPath "$env:COMPANION_TEST_LOG.steps"

    # Step builder: review, create, update, and refuse anything that changed after the review.
    $builderSession = @{}
    $builderId = 'b5b1c9a4-6f1e-4b0a-8a55-0f5d3c1f7a10'
    $builderFile = Join-Path $root 'builder-step.json'
    function Save-BuilderStep([string]$Name, [string]$Script) {
        @{
            id = $builderId; name = $Name; description = 'Fixture'; readOnly = $false; typeName = 'BuilderStep'; tags = @()
            versions = @(@{ id = [guid]::NewGuid().ToString(); stepDefinitionId = $builderId; versionNo = 1; status = 'In_Development'
                options = @(@{ name = 'Script'; type = 'Script'; hidden = $true; defaultValue = $Script }) })
        } | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $builderFile
    }
    function Assert-BuilderRejected([string]$Name, [string]$Action, [hashtable]$Request, [string]$Message) {
        $before = @(Get-Content $env:COMPANION_TEST_LOG).Count
        $caught = $false
        try { Invoke-FixtureOperation -Name $Name -Action $Action -Request $Request -Session $builderSession | Out-Null }
        catch {
            if ($_.Exception.Message -notlike $Message) { throw }
            $caught = $true
        }
        if (-not $caught) { throw "The step builder accepted '$Name'." }
        Assert-NoFixtureWrites -Since $before
    }
    function Get-BuilderPublishRequest($Review) {
        $builderRequest + @{ hash = $Review.hash; serverHash = $Review.serverHash; expectedAction = $Review.action; existingName = $Review.existingName
            nameMatchIds = @($Review.nameMatches | ForEach-Object id); confirmed = $true }
    }
    $builderRequest = @{ server = $request.server; modulePath = $module; sourceFile = $builderFile }
    'save' | Set-Content "$env:COMPANION_TEST_LOG.save-steps"
    Save-BuilderStep 'Builder step' "if (`$true) { Write-Host 'open"
    Assert-BuilderRejected 'builder-syntax' StepBuilderCheck $builderRequest '*PowerShell syntax errors*Line 1*'

    @{ id = $otherId; name = 'Builder step' } | ConvertTo-Json | Set-Content "$env:COMPANION_TEST_LOG.steps"
    Save-BuilderStep 'Builder step' "Write-Host 'one'"
    $review = Invoke-FixtureOperation -Name 'builder-check' -Action StepBuilderCheck -Request $builderRequest -Session $builderSession
    if ($review.action -ne 'Create' -or @($review.nameMatches).Count -ne 1 -or $review.nameMatches[0].id -ne $otherId) { throw 'The step builder review missed a same-name step.' }
    $publish = Get-BuilderPublishRequest $review
    $unconfirmed = $publish.Clone(); $unconfirmed.confirmed = $false
    Assert-BuilderRejected 'builder-unconfirmed' StepBuilderPublish $unconfirmed '*Confirm the step definition*'
    $unreviewed = $publish.Clone(); $unreviewed.nameMatchIds = @()
    Assert-BuilderRejected 'builder-name' StepBuilderPublish $unreviewed '*changed since review*'
    Save-BuilderStep 'Builder step' "Write-Host 'changed'"
    Assert-BuilderRejected 'builder-stale' StepBuilderPublish $publish '*changed since review*'

    $review = Invoke-FixtureOperation -Name 'builder-check-create' -Action StepBuilderCheck -Request $builderRequest -Session $builderSession
    $publish = Get-BuilderPublishRequest $review
    $before = @(Get-Content $env:COMPANION_TEST_LOG).Count
    $created = Invoke-FixtureOperation -Name 'builder-create' -Action StepBuilderPublish -Request $publish -Session $builderSession
    $calls = @(Get-Content $env:COMPANION_TEST_LOG | Select-Object -Skip $before)
    if ($created.id -ne $builderId -or $created.action -ne 'Create' -or 'step' -notin $calls -or 'step-update' -in $calls) { throw "The step was not created once: $($calls -join ',')" }
    Assert-TracedCommand 'builder-create' 'Import-DeployRStepDefinition -SourceFile *'
    # The mock returns this file for an export, standing in for the full definition on the server.
    $builderExport = "$env:COMPANION_TEST_LOG.export-$builderId.json"
    Copy-Item -LiteralPath $builderFile -Destination $builderExport
    Assert-BuilderRejected 'builder-repeat' StepBuilderPublish $publish '*changed since review*'

    Save-BuilderStep 'Renamed builder step' "Write-Host 'two'"
    $review = Invoke-FixtureOperation -Name 'builder-check-outdated' -Action StepBuilderCheck -Request $builderRequest -Session $builderSession
    (Get-Content $builderExport -Raw).Replace("Write-Host 'changed'", "Write-Host 'edited in DeployR'") | Set-Content $builderExport
    if ((Get-Content $builderExport -Raw) -notlike '*edited in DeployR*') { throw 'The server edit fixture was not applied.' }
    Assert-BuilderRejected 'builder-server-edit' StepBuilderPublish (Get-BuilderPublishRequest $review) '*changed since review*'
    $review = Invoke-FixtureOperation -Name 'builder-check-update' -Action StepBuilderCheck -Request $builderRequest -Session $builderSession
    if ($review.action -ne 'Update' -or $review.existingName -ne 'Builder step') { throw 'The step builder review did not identify the existing step.' }
    $updated = Invoke-FixtureOperation -Name 'builder-update' -Action StepBuilderPublish -Request (Get-BuilderPublishRequest $review) -Session $builderSession
    $saved = Get-Content "$env:COMPANION_TEST_LOG.steps" -Raw | ConvertFrom-Json
    if ($updated.action -ne 'Update' -or $saved.name -ne 'Renamed builder step' -or $saved.versions[0].options[0].defaultValue -ne "Write-Host 'two'") { throw 'The step was not updated with the saved file.' }
    Remove-Item -LiteralPath "$env:COMPANION_TEST_LOG.steps", "$env:COMPANION_TEST_LOG.save-steps"
    $sequences = Invoke-FixtureOperation -Name 'inventory-tasks' -Action Inventory -Request @{ server = $request.server; modulePath = $module; section = 'tasks' } -Session $builderSession
    if (@($sequences.items).Count -ne 1 -or (@($sequences.items[0].versions.versionNo) -join ',') -ne '2,1') { throw 'The task-sequence inventory did not include its versions.' }
    Write-Host 'PASS: step builder syntax check, review, create, update, same-name approval, stale and unconfirmed requests, and task-sequence inventory'

    $scan = Invoke-FixtureOperation -Name 'scan-race' -Action Preflight -Request $oneStepRequest -Session $policySession
    @{ id = $stepIds[0]; name = 'First' } | ConvertTo-Json | Set-Content "$env:COMPANION_TEST_LOG.steps"
    $applyRequest.planId = $scan.planId
    $applyRequest.decisions = @()
    $before = @(Get-Content $env:COMPANION_TEST_LOG).Count
    $caught = $false
    try { Invoke-FixtureOperation -Name 'race' -Action Import -Request $applyRequest -Session $policySession | Out-Null }
    catch {
        if ($_.Exception.Message -notlike '*changed after scanning*') { throw }
        $caught = $true
    }
    if (-not $caught) { throw 'A newly appeared GUID did not require a new scan.' }
    Assert-NoFixtureWrites -Since $before
    Remove-Item -LiteralPath "$env:COMPANION_TEST_LOG.steps"
    'read failure' | Set-Content "$env:COMPANION_TEST_LOG.scan-error"
    $caught = $false
    try { Invoke-FixtureOperation -Name 'scan-error' -Action Preflight -Request $oneStepRequest -Session $policySession | Out-Null }
    catch {
        if ($_.Exception.Message -notlike '*Fixture inventory read failed*') { throw }
        $caught = $true
    }
    if (-not $caught) { throw 'A failed server scan was reported as successful.' }
    Assert-NoFixtureWrites -Since $before
    Remove-Item -LiteralPath "$env:COMPANION_TEST_LOG.scan-error"
    Write-Host 'PASS: name-only collisions require independent approval, IDs are not remapped, and stale/failed scans make no writes'

    # Catalog downloads use the commit the catalog was read from, falling back to main when it cannot be resolved.
    $commit = '0123456789abcdef0123456789abcdef01234567'
    $commit | Set-Content "$env:COMPANION_TEST_LOG.commit"
    $refreshed = Invoke-FixtureOperation -Name 'refresh-pinned' -Action Refresh -Request @{} -Session @{}
    if ($refreshed.sourceCommit -ne $commit -or (Get-Content "$env:COMPANION_TEST_LOG.refs" -Tail 1) -ne $commit) { throw 'The catalog was not read from the latest commit.' }
    Remove-Item -LiteralPath "$env:COMPANION_TEST_LOG.commit"
    $unpinned = Invoke-FixtureOperation -Name 'refresh-unpinned' -Action Refresh -Request @{} -Session @{}
    if ($unpinned.PSObject.Properties['sourceCommit'] -or (Get-Content "$env:COMPANION_TEST_LOG.refs" -Tail 1) -ne 'main' -or
        (Get-Content (Join-Path $root 'refresh-unpinned\activity.log') -Raw) -notlike '*Using the main branch*') {
        throw 'An unavailable commit lookup did not fall back to main with a warning.'
    }
    $pinnedManifest = Join-Path $root 'pinned-manifest.json'
    @{ sourceCommit = $commit; stepDefinitions = $definitions } | ConvertTo-Json -Depth 10 | Set-Content $pinnedManifest
    Remove-Item -LiteralPath "$env:COMPANION_TEST_LOG.refs"
    $pinnedRequest = $oneStepRequest.Clone()
    $pinnedRequest.manifestPath = $pinnedManifest
    $null = Invoke-FixtureOperation -Name 'scan-pinned' -Action Preflight -Request $pinnedRequest -Session $policySession
    $refs = @(Get-Content "$env:COMPANION_TEST_LOG.refs" | Sort-Object -Unique)
    if (($refs -join ',') -ne "$commit,ref=$commit") { throw "Scan downloads were not pinned to the catalog commit: $($refs -join ',')" }
    Write-Host 'PASS: catalog and scan downloads are pinned to one commit; an unavailable lookup falls back to main'

    # A step whose default content is neither on the server nor in the catalog stops the scan.
    $firstJson = Join-Path $global:CompanionTestFixtures 'StepDefJSONs\first.json'
    $missingId = '0e4c1b8e-55a8-4f0a-9d0e-0123456789ab'
    foreach ($default in @($missingId, $contentId)) {
        @{ id = $stepIds[0]; name = 'First'; versions = @(@{ versionNo = 1; options = @(@{ name = 'Branding'; type = 'Content'; defaultValue = "$default`:1" }) }) } |
            ConvertTo-Json -Depth 10 | Set-Content $firstJson
        $before = @(Get-Content $env:COMPANION_TEST_LOG).Count
        $caught = $false
        try { $null = Invoke-FixtureOperation -Name "scan-default-$default" -Action Preflight -Request $oneStepRequest -Session $policySession }
        catch {
            if ($_.Exception.Message -notlike "*Import stopped before any server changes*'First' option 'Branding' needs content item $missingId*Refresh catalog*") { throw }
            $caught = $true
        }
        Assert-NoFixtureWrites -Since $before
        if ($caught -ne ($default -eq $missingId)) { throw "The missing-default check gave the wrong result for $default." }
    }
    @{ id = $stepIds[0]; name = 'First' } | ConvertTo-Json | Set-Content $firstJson
    Write-Host 'PASS: scans stop before writes when a step defaults to content missing from the server and the catalog'

    # On the server, sample content gets a stable SourceRepo folder; existing files are never replaced.
    $sampleFolder = Join-Path $global:CompanionTestFixtures "StepDefRefContent\Shared\$contentId\1"
    Move-Item -LiteralPath (Join-Path $sampleFolder "$contentId.wim") -Destination (Join-Path $root 'fixture.wim')
    'catalog extra' | Set-Content (Join-Path $sampleFolder 'extra.txt')
    $sourceRoot = Join-Path $root 'SourceRepo\Companion Content'
    $sharedSource = Join-Path $sourceRoot 'Shared'
    New-Item -ItemType Directory -Path $sharedSource -Force | Out-Null
    'my notes' | Set-Content (Join-Path $sharedSource 'notes.txt')
    $sourceRequest = $oneStepRequest.Clone()
    $sourceRequest.contentSourceRoot = $sourceRoot
    $sourceRequest.alwaysOverwrite = $true
    $before = @(Get-Content $env:COMPANION_TEST_LOG).Count
    $imported = Invoke-FixtureOperation -Name 'import-sourcerepo' -Action Import -Request $sourceRequest -Session $policySession
    $calls = @(Get-Content $env:COMPANION_TEST_LOG | Select-Object -Skip $before)
    $updatedCopies = @(Get-ChildItem -LiteralPath (Join-Path $sourceRoot '_Updated samples\Shared') -Recurse -Filter notes.txt)
    $staged = Join-Path $imported.downloadRoot "$contentFolder\1"
    $stagedMetadata = Get-Content (Join-Path $imported.downloadRoot $metadataFile) -Raw | ConvertFrom-Json
    if ('content' -notin $calls -or
        (Get-Content (Join-Path $sharedSource 'notes.txt') -Raw).Trim() -ne 'my notes' -or
        (Get-Content (Join-Path $sharedSource 'extra.txt') -Raw).Trim() -ne 'catalog extra' -or
        $updatedCopies.Count -ne 1 -or (Get-Content $updatedCopies[0].FullName -Raw).Trim() -ne 'fixture notes' -or
        @($imported.sourceNotes).Count -ne 1 -or @($imported.sourceFolders)[0] -ne $sharedSource -or
        (Get-Content (Join-Path $staged 'notes.txt') -Raw).Trim() -ne 'my notes' -or
        $stagedMetadata.versions[0].description -ne $sharedSource) {
        throw 'New content was not built from SourceRepo with missing samples added, existing files kept and differences noted.'
    }
    $contentMetadata | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath "$env:COMPANION_TEST_LOG.existing"
    $before = @(Get-Content $env:COMPANION_TEST_LOG).Count
    Remove-Item -LiteralPath (Join-Path $sharedSource 'extra.txt')
    $kept = Invoke-FixtureOperation -Name 'import-sourcerepo-existing' -Action Import -Request $sourceRequest -Session $policySession
    if ('content' -in @(Get-Content $env:COMPANION_TEST_LOG | Select-Object -Skip $before) -or
        -not (Test-Path -LiteralPath (Join-Path $sharedSource 'extra.txt')) -or $kept.counts.Reuse -ne 1) {
        throw 'Existing content must stay unchanged on the server while missing SourceRepo samples are restored.'
    }
    Remove-Item -LiteralPath "$env:COMPANION_TEST_LOG.existing", (Join-Path $sampleFolder 'extra.txt')
    Move-Item -LiteralPath (Join-Path $root 'fixture.wim') -Destination (Join-Path $sampleFolder "$contentId.wim")
    Write-Host 'PASS: SourceRepo sample folders add missing files, keep user files, save differing samples separately and feed new uploads'

    $connectionRun = Join-Path $root 'connection'
    New-Item -ItemType Directory -Path $connectionRun | Out-Null
    $request | ConvertTo-Json -Depth 10 | Set-Content (Join-Path $connectionRun 'request.json')
    [Console]::SetIn([IO.StringReader]::new("test-passcode`n"))
    & $worker -Action Connect -WorkDirectory $connectionRun
    $connection = Get-Content (Join-Path $connectionRun 'result.json') -Raw | ConvertFrom-Json
    if ($connection.server -ne $request.server -or -not $connection.checkedAt -or
        (@(Get-Content $env:COMPANION_TEST_LOG | Select-Object -Last 2) -join ',') -ne 'connect,read') {
        throw 'A connection must verify authenticated metadata access.'
    }
    Write-Host 'PASS: connection verified using a read-only server operation'

    # Exercise the actual process/pipe protocol used by the app, not just flags.
    $harness = Join-Path $root 'SessionHarness.ps1'
    $harnessText = @'
param($Worker, $Directory, $Fixtures)
$global:CompanionTestFixtures = $Fixtures
'@
    foreach ($functionName in @('Invoke-WebRequest', 'Invoke-RestMethod')) {
        $definition = (Get-Item "function:\$functionName").Definition
        $harnessText += "`nfunction global:$functionName {`n$definition`n}`n"
    }
    $harnessText += "`n& `$Worker -Action Session -WorkDirectory `$Directory`n"
    $harnessText | Set-Content -LiteralPath $harness
    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.FileName = Join-Path $PSHOME 'pwsh.exe'
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    foreach ($argument in @('-NoProfile', '-NonInteractive', '-File', $harness, '-Worker', $worker, '-Directory', $root, '-Fixtures', $global:CompanionTestFixtures)) {
        $info.ArgumentList.Add($argument)
    }
    $sessionProcess = [Diagnostics.Process]::new()
    $sessionProcess.StartInfo = $info
    $null = $sessionProcess.Start()
    $outputTask = $sessionProcess.StandardOutput.ReadToEndAsync()
    $errorTask = $sessionProcess.StandardError.ReadToEndAsync()
    $callsBeforeSession = @(Get-Content $env:COMPANION_TEST_LOG).Count
    $number = 0
    foreach ($sessionAction in @('Connect', 'Connect', 'Import', 'Import', 'ForbiddenImport', 'Connect', 'ExpiredConnect', 'Connect')) {
        $number++
        $operationRun = Join-Path $root "session-$number"
        New-Item -ItemType Directory -Path $operationRun | Out-Null
        $request | ConvertTo-Json -Depth 10 | Set-Content (Join-Path $operationRun 'request.json')
        $operationAction = $sessionAction
        if ($sessionAction -eq 'ExpiredConnect') {
            'expired' | Set-Content -LiteralPath "$env:COMPANION_TEST_LOG.expired"
            $operationAction = 'Connect'
        }
        if ($sessionAction -eq 'ForbiddenImport') {
            'forbidden' | Set-Content -LiteralPath "$env:COMPANION_TEST_LOG.forbidden"
            $operationAction = 'Import'
        }
        @{ action = $operationAction; workDirectory = $operationRun; passcode = 'test-passcode'; resetConnection = $false } |
            ConvertTo-Json -Compress | ForEach-Object { $sessionProcess.StandardInput.WriteLine($_) }
        $sessionProcess.StandardInput.Flush()
        $completionPath = Join-Path $operationRun 'completion.json'
        for ($i = 0; $i -lt 100 -and -not (Test-Path -LiteralPath $completionPath); $i++) {
            if ($sessionProcess.HasExited) { throw "Session worker exited unexpectedly: $($errorTask.GetAwaiter().GetResult())" }
            Start-Sleep -Milliseconds 100
        }
        if (-not (Test-Path -LiteralPath $completionPath)) { throw 'Session operation did not complete.' }
        $completion = Get-Content -LiteralPath $completionPath -Raw | ConvertFrom-Json
        if ($sessionAction -eq 'ForbiddenImport') {
            Remove-Item -LiteralPath "$env:COMPANION_TEST_LOG.forbidden"
            if ($completion.success -or $completion.errorKind -ne 'ImportForbidden' -or
                $completion.errorMessage -notlike '*server refused this write*DeployR permission*' -or
                $completion.connection.server -ne $request.server -or -not $completion.connection.checkedAt) {
                throw 'A forbidden write must preserve the connection and report permission guidance.'
            }
            if (Test-Path -LiteralPath (Join-Path $operationRun 'result.json')) { throw 'Forbidden import produced a successful result.' }
            continue
        }
        if ($sessionAction -eq 'ExpiredConnect') {
            Remove-Item -LiteralPath "$env:COMPANION_TEST_LOG.expired"
            if ($completion.success) { throw 'An expired session was reported as connected.' }
            if (@(Get-Content $env:COMPANION_TEST_LOG | Select-Object -Skip $callsBeforeSession | Where-Object { $_ -eq 'connect' }).Count -ne 1) {
                throw 'An expired session silently started sign-in again.'
            }
            continue
        }
        if (-not $completion.success) {
            throw "Session operation failed: $(Get-Content (Join-Path $operationRun 'activity.log') -Raw)"
        }
    }
    $sessionCalls = @(Get-Content $env:COMPANION_TEST_LOG | Select-Object -Skip $callsBeforeSession)
    if (($sessionCalls -join ',') -ne 'connect,read,read,read,content,step,step,confirm,confirm,read,content,step,step,confirm,confirm,read,read,connect,read') {
        throw "Repeated operations did not reuse authentication: $($sessionCalls -join ',')"
    }
    $sessionProcess.StandardInput.Close()
    if (-not $sessionProcess.WaitForExit(10000)) { throw 'Idle session worker did not exit after the pipe closed.' }
    if ($sessionProcess.ExitCode -ne 0) { throw $errorTask.GetAwaiter().GetResult() }
    $null = $outputTask.GetAwaiter().GetResult()
    $sessionProcess.Dispose()
    $sessionProcess = $null
    Write-Host 'PASS: repeated Connect and Import requests reuse actual module authentication with a single sign-in'
    Write-Host 'PASS: expired sessions fail without prompting and permit explicit reconnection'
    Write-Host 'PASS: forbidden imports report permissions without losing authentication or importing dependent steps'

    $deniedRun = Join-Path $root 'connection-denied'
    New-Item -ItemType Directory -Path $deniedRun | Out-Null
    $request | ConvertTo-Json -Depth 10 | Set-Content (Join-Path $deniedRun 'request.json')
    $env:COMPANION_TEST_DENY_READ = 'true'
    'test-passcode' | & (Join-Path $PSHOME 'pwsh.exe') -NoProfile -NonInteractive -File $worker -Action Connect -WorkDirectory $deniedRun 2>&1 | Out-Null
    $env:COMPANION_TEST_DENY_READ = $originalDenyRead
    if ($LASTEXITCODE -eq 0 -or (Test-Path -LiteralPath (Join-Path $deniedRun 'result.json'))) {
        throw 'A failed server read must not produce a connected result.'
    }
    Write-Host 'PASS: metadata authorization failure is not reported as connected'

    # Use a native file with version resources to exercise actual version detection.
    $clientFixture = Join-Path $global:CompanionTestFixtures 'client'
    $fixtureModule = Join-Path $clientFixture 'PSModules\DeployR.Utility'
    New-Item -ItemType Directory -Path $fixtureModule -Force | Out-Null
    "@{ ModuleVersion = '9.8.7'; RootModule = 'DeployR.Utility.psm1' }" | Set-Content (Join-Path $fixtureModule 'DeployR.Utility.psd1')
    Copy-Item -LiteralPath $module -Destination (Join-Path $fixtureModule 'DeployR.Utility.psm1')
    Copy-Item -LiteralPath (Join-Path $PSHOME 'pwsh.exe') -Destination (Join-Path $clientFixture 'TwoPint.DeployR.ClientEngine.dll')
    . (Join-Path (Split-Path $PSScriptRoot) 'CompanionClient.ps1')
    $clientInfo = Get-CompanionClientInfo -ModulePath $fixtureModule
    if ($clientInfo.moduleVersion -ne '9.8.7' -or -not $clientInfo.clientVersion) { throw 'Version detection failed.' }
    $principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
    if ($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        $dataRoot = Join-Path $root 'data'
        foreach ($attempt in @(1, 2)) {
            $setupRun = Join-Path $root "setup-$attempt"
            New-Item -ItemType Directory -Path $setupRun | Out-Null
            @{ server = $request.server; dataRoot = $dataRoot } | ConvertTo-Json | Set-Content (Join-Path $setupRun 'request.json')
            & $worker -Action SetupClient -WorkDirectory $setupRun
            $setupResult = Get-Content (Join-Path $setupRun 'result.json') -Raw | ConvertFrom-Json
            $expectedRoot = Join-Path $dataRoot "Clients\$($clientInfo.clientVersion)"
            $expectedModule = Join-Path $expectedRoot 'PSModules\DeployR.Utility\DeployR.Utility.psd1'
            $tag = Get-Content (Join-Path $expectedRoot 'companion-client.json') -Raw | ConvertFrom-Json
            if ($setupResult.modulePath -ne $expectedModule -or $tag.modulePath -ne $expectedModule -or
                $tag.moduleVersion -ne '9.8.7' -or $tag.clientVersion -ne $clientInfo.clientVersion -or
                $tag.server -ne $request.server -or -not $tag.downloadedAt -or
                (Test-Path (Join-Path $setupRun 'client-extracted'))) {
                throw 'Client setup did not persist version metadata under the version-named folder.'
            }
        }
        if (@(Get-ChildItem (Join-Path $dataRoot 'Clients') -Directory).Count -ne 1) { throw 'Repeat setup should reuse the existing version.' }
        Write-Host 'PASS: version-named client setup, version tagging, and reuse'
    }
    else {
        Write-Host 'SKIP: client setup requires administrator rights; version detection passed'
    }

    # Run the failure case in another process because the worker exits on errors.
    $badRun = Join-Path $root 'bad-run'
    New-Item -ItemType Directory -Path $badRun | Out-Null
    $definitions[0].jsonFile = 'StepDefJSONs/../../outside.json'
    @{ stepDefinitions = @($definitions[0]) } | ConvertTo-Json -Depth 10 | Set-Content $manifestPath
    $request.ids = @($stepIds[0])
    $request.downloadPath = Join-Path $root 'bad-downloads'
    $request | ConvertTo-Json -Depth 10 | Set-Content (Join-Path $badRun 'request.json')
    'test-passcode' | & (Join-Path $PSHOME 'pwsh.exe') -NoProfile -NonInteractive -File $worker -Action Import -WorkDirectory $badRun 2>&1 | Out-Null
    if ($LASTEXITCODE -eq 0 -or (Test-Path -LiteralPath $request.downloadPath)) {
        throw 'Traversal path was not rejected before downloading.'
    }
    Write-Host 'PASS: path traversal rejected before downloading'
}
finally {
    if ($null -ne $sessionProcess) {
        if (-not $sessionProcess.HasExited) {
            Stop-Process -Id $sessionProcess.Id -Force
            $sessionProcess.WaitForExit()
        }
        $sessionProcess.Dispose()
    }
    [Console]::SetIn($originalInput)
    $env:COMPANION_TEST_LOG = $originalLog
    $env:COMPANION_TEST_DENY_READ = $originalDenyRead
    Remove-Item function:\Invoke-WebRequest -ErrorAction SilentlyContinue
    Remove-Item function:\Invoke-RestMethod -ErrorAction SilentlyContinue
    Remove-Item function:\Expand-WindowsImage -ErrorAction SilentlyContinue
    Remove-Variable CompanionTestFixtures -Scope Global -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $root -Recurse -Force
}
