#Requires -Version 7.0

<#
.SYNOPSIS
    Performs catalog, client setup, imports, and content metadata edits for DeployR Companion.
.DESCRIPTION
    This helper is launched by DeployR Companion. Client setup downloads and
    extracts the server's x64 client WIM and requires administrator rights. Imports connect
    to the configured server and can replace existing items after confirmation in
    the app. Session mode retains authentication in a background process. Passcodes
    are received through standard input and are not saved. Confirmed metadata edits
    change tags/status on explicitly selected items/versions without uploading
    content or regenerating boot images; partial updates are reported per target.
    Office and application uploads use the authenticated DeployR session.
    Failed uploads can leave server metadata.
    WinPE driver-pack actions require an elevated worker, use official vendor
    sources, and publish to the selected DeployR server without rebuilding boot images.
    The WinPE status check is read-only and does not require administrator rights.
    WinGet preflight is read-only; WinGet publishing uses identity and stale-state
    checks and appends verified installer content only as an In Development version.
    Boot-image regeneration requires confirmation and queues a full rebuild on the connected server.
    Step-definition contribution review and export read server metadata and stage local ZIPs only.
.PARAMETER Action
    Operation to perform.
.PARAMETER WorkDirectory
    Directory containing the request, result, and log files.
.PARAMETER Session
    In-memory connection state shared between operations in session mode.
.PARAMETER ConnectionPasscode
    Passcode supplied in memory by session mode. Standalone operations read it
    from standard input when this parameter is omitted.
.PARAMETER DashboardCredential
    StifleR Dashboard Windows credential used for Dashboard application uploads.
.EXAMPLE
    pwsh -NoProfile -File .\CompanionWorker.ps1 -Action Refresh -WorkDirectory C:\Temp\CompanionRun
.NOTES
    Author: Copilot
    Created: 2026-12-10
    Change History:
    2026-12-24 - Add review and import of steps created in the step builder, and a task-sequence inventory for Bootstrap.json.
    2026-12-20 - Add read-only review and ZIP packaging for GitHub step-definition contributions.
    2026-12-19 - Add the Events troubleshooting scope with a 1, 3, 7, or 30 day window.
    2026-12-19 - Add the PlatformR troubleshooting scope for license and infrastructure service checks.
    2026-12-19 - Scope troubleshooting runs to one diagnostics page or the full report.
    2026-12-19 - Run read-only health and boot-image diagnostics on the local DeployR server.
    2026-12-19 - Include content purposes in inventory and bulk-edit targets for filtering.
    2026-12-18 - Pass the optional detected StifleR SQL History selection to full backups.
    2026-12-18 - Pass optional DeployR content, StifleR and iPXE selections to full server backups.
    2026-12-18 - Add WinGet identity-conflict reporting, architecture-scoped duplicate checks, and append-only uploads with stale checks.
    2026-12-18 - Publish Office content through the connected DeployR API without Dashboard credentials.
    2026-12-17 - Return all selected content-item and version metadata for the details view.
    2026-12-17 - Queue confirmed boot-image regeneration after checking the selected image and its assignments.
    2026-12-17 - Compare interactive application checks and uploads against builds of the selected architecture/language, still counting untagged versions.
    2026-12-17 - Keep ISO-8601-looking request and session values such as tags and passcodes as text on PowerShell 7.5 and later.
    2026-12-17 - List every entry of multi-file GitHub content folders, upload only the exported WIM for precompressed updates, guard the StifleR uploaded-build parse, and add tags case-insensitively to match removal.
    2026-12-17 - Add the read-only WinPEDriverStatus action that lists the WinPE driver packs already on the server.
    2026-12-16 - Record the DeployR commands each action runs in commands.log for the app's PowerShell console.
    2026-12-16 - Record step-definition file downloads, server inventory reads, and content-edit reads in commands.log so failed imports and page loads show what ran.
    2026-12-16 - Pass ZIP and Downloads folders to product checks and add the confirmed ProductCleanup action.
    2026-12-16 - Ignore unparseable or oversized build numbers in Office/application versions and keep a locked temporary image from failing a verified upload.
    2026-12-16 - Delete a confirmed content item after validating its current version list.
    2026-12-16 - Read the DeployR boot-image generation status from lastGeneratedStatus.
    2026-12-16 - Allow elevated WinPE preparation and publishing to remote DeployR servers.
    2026-12-14 - Write plain language-code tags and accept legacy Language: tags when matching scheduled versions.
    2026-12-10 - Initial companion operations.
    2026-12-10 - Verify server connections and store downloaded clients in version-named folders.
    2026-12-11 - Keep authenticated connections in a persistent worker session.
    2026-12-11 - Distinguish forbidden imports from failed server connections.
    2026-12-11 - Reuse referenced content when its metadata and version hashes already match.
    2026-12-11 - Scan import conflicts and require approvals before explicit create/update operations.
    2026-12-11 - Expose read-only local client information to the WinUI front end.
    2026-12-11 - Browse custom server steps, content items, and Windows x64 boot-image references.
    2026-12-11 - Show item and version tags when browsing full content-item metadata.
    2026-12-11 - Activate selected versions and bulk-edit content tags/status with stale checks and per-target results.
    2026-12-12 - Create Office application versions and upload prepared offline content.
    2026-12-13 - Upload Office folders through the authenticated StifleR Dashboard.
    2026-12-13 - Calculate chunk lengths using 64-bit file sizes.
    2026-12-13 - Describe downloaded Office builds and overwrite version 1 unless a new version is requested.
    2026-12-13 - Tag Office architecture/languages and skip builds that are not newer than uploaded content.
    2026-12-13 - Read Office item existence, update time, and uploaded builds through the connected DeployR session.
    2026-12-13 - Normalize DeployR Unix-second update timestamps for the Office status panel.
    2026-12-13 - Share folder uploads with application installers and add separate item/version tags.
    2026-12-13 - Rebrand worker functions, protocol identifiers, scripts, and GitHub sources as Companion.
    2026-12-13 - Upload applications through the authenticated DeployR API using the connection passcode.
    2026-12-14 - Maintain GUID-bound existing applications through unattended new-version uploads.
    2026-12-13 - Load existing application tags and replace item/version tag sets on upload.
    2026-12-13 - Upload remote application content through the authenticated Dashboard API.
    2026-12-14 - Expose server-local 2Pint release discovery and explicitly confirmed upgrades.
    2026-12-14 - Separate generated application item descriptions from per-version application numbers.
    2026-12-14 - Preserve application status tag arrays when they contain zero, one, or multiple tags.
    2026-12-14 - Expose read-only DeployRService status for local connection-failure diagnostics.
    2026-12-14 - Allow scheduled single-version replacement; append instead when multiple content versions exist.
    2026-12-14 - Apply and verify the scheduled job's Active or In Development status after content upload.
    2026-12-14 - Prepare verified StifleR Client packages and publish user-supplied settings through DeployR.
    2026-12-15 - Prepare and publish official HP, Dell, and Panasonic WinPE driver packs with stale-state protection.
    2026-12-15 - Transfer staged server content using independently authenticated worker sessions.
    2026-12-15 - Report transfer inventory and export progress.
    2026-12-15 - Discover and back up local product databases after confirmation.
    2026-12-22 - Scan and refresh task-sequence steps made from catalog step definitions.
    2026-12-23 - Pin catalog downloads to the commit the catalog was read from, stop scans when a step's default content is missing, keep existing content items unchanged, and build sample content folders in SourceRepo.
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('Refresh', 'ContributionReview', 'ContributionExport', 'StepBuilderCheck', 'StepBuilderPublish', 'SetupClient', 'ClientInfo', 'ServiceStatus', 'Connect', 'Inventory', 'RegenerateBootImage', 'DeleteContent', 'ContentUsage', 'EditInventory', 'EditContent', 'Preflight', 'Import', 'OfficeStatus', 'OfficeCheck', 'OfficeUpload', 'ApplicationStatus', 'ApplicationCheck', 'ApplicationUpload', 'DashboardApplicationUpload', 'WinGetCheck', 'WinGetUpload', 'ProductStatus', 'ProductUpgrade', 'ProductCleanup', 'StifleRClientStatus', 'StifleRClientPrepare', 'StifleRClientCheck', 'StifleRClientUpload', 'WinPEDriverPrepare', 'WinPEDriverStatus', 'WinPEDriverCheck', 'WinPEDriverPublish', 'TransferInventory', 'TransferPrepare', 'TransferPreflight', 'TransferApply', 'TransferExport', 'BackupStatus', 'BackupCreate', 'FullBackupCreate', 'Troubleshooting', 'TaskSequenceRefreshScan', 'TaskSequenceRefreshApply', 'Session')]
    [string]$Action,

    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$WorkDirectory,

    [hashtable]$Session,

    [AllowEmptyString()]
    [string]$ConnectionPasscode,

    [pscredential]$DashboardCredential
)

$ErrorActionPreference = 'Stop'
# Keep ISO-8601-looking request and session values (passcodes, names, tags) as the exact text the app sent;
# ConvertFrom-Json otherwise turns them into dates. -DateKind exists from PowerShell 7.5; older versions keep that conversion.
$jsonTextDates = if ((Get-Command ConvertFrom-Json).Parameters.ContainsKey('DateKind')) { @{ DateKind = 'String' } } else { @{} }
$persistent = $PSBoundParameters.ContainsKey('Session')
if ($null -eq $Session) { $Session = @{} }
$passcode = if ($PSBoundParameters.ContainsKey('ConnectionPasscode')) { $ConnectionPasscode } else { $null }
. (Join-Path $PSScriptRoot 'CompanionClient.ps1')
. (Join-Path $PSScriptRoot 'CompanionCommandTrace.ps1')
$logPath = Join-Path $WorkDirectory 'activity.log'
$commandLogPath = Join-Path $WorkDirectory 'commands.log'
$resultPath = Join-Path $WorkDirectory 'result.json'
$headers = @{ 'User-Agent' = 'DeployRCompanionApp'; Accept = 'application/vnd.github+json' }
$apiRepo = 'https://api.github.com/repos/gwblok/DeployRCompanion'
$apiRoot = "$apiRepo/contents"
# Downloads use the commit the catalog was read from, so steps and their content always match.
$script:catalogRef = 'main'
$importContext = $null

function Write-Activity {
    param([string]$Message)
    Add-Content -LiteralPath $logPath -Value ("{0} {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message) -Encoding utf8
}

function Get-CatalogRepoRoot {
    return "https://raw.githubusercontent.com/gwblok/DeployRCompanion/$($script:catalogRef)/StepDefinitions"
}

function Get-PublishedStepCatalog {
    Write-Activity 'Downloading the Companion catalog from GitHub.'
    $commit = $null
    try {
        # Branch URLs on raw.githubusercontent.com can be cached for about 5 minutes; a commit URL never is stale.
        $shaHeaders = $headers.Clone()
        $shaHeaders['Accept'] = 'application/vnd.github.sha'
        $commit = ([string](Invoke-RestMethod -Uri "$apiRepo/commits/main" -Headers $shaHeaders -TimeoutSec 30)).Trim()
        if ($commit -notmatch '^[0-9a-f]{40}$') { throw "Unexpected commit ID '$commit'." }
    }
    catch {
        Write-Activity "WARNING: The latest catalog commit could not be read ($($_.Exception.Message)). Using the main branch, which GitHub can cache for up to 5 minutes."
        $commit = $null
    }
    $script:catalogRef = if ($commit) { $commit } else { 'main' }
    $catalogHeaders = $headers.Clone()
    $catalogHeaders['Cache-Control'] = 'no-cache'
    $manifest = Invoke-RestMethod -Uri "$(Get-CatalogRepoRoot)/StepDefinitions.json" -Headers $catalogHeaders -TimeoutSec 60
    if ($manifest.stepDefinitions -isnot [array] -or $manifest.stepDefinitions.Count -eq 0) {
        throw 'The step-definition catalog is empty or invalid.'
    }
    if ($commit) {
        $manifest | Add-Member -NotePropertyName sourceCommit -NotePropertyValue $commit -Force
        Write-Activity "Catalog read from commit $commit."
    }
    return $manifest
}

function Get-ContentFolderName {
    param([string]$Name)
    $invalid = [IO.Path]::GetInvalidFileNameChars()
    $clean = (-join ($Name.ToCharArray() | ForEach-Object { if ($_ -in $invalid) { '_' } else { $_ } })).Trim().TrimEnd('.')
    if ([string]::IsNullOrWhiteSpace($clean)) { throw "The content item name '$Name' cannot be used as a folder name." }
    return $clean
}

function Sync-SampleContentToSourceRepo {
    <# Adds catalog sample files to SourceRepo\Companion Content\<item name> without replacing existing files. #>
    param([object]$Item, [string]$SourceRoot)
    $versions = @($Item.expected.versions)
    $staged = if ($versions.Count -eq 1) { Join-Path (Split-Path $Item.sourceFile) "$($Item.id)\$($versions[0].versionNo)" }
    if ($Item.expected.contentItemType -ne 'Folder' -or $versions.Count -ne 1 -or
        (Test-Path -LiteralPath (Join-Path $staged "$($Item.id).wim"))) {
        Write-Activity "SourceRepo: $($Item.name) was not copied to SourceRepo; only single-version, uncompressed folder content is supported."
        return $null
    }
    $name = Get-ContentFolderName ([string]$Item.name)
    $target = Join-Path $SourceRoot $name
    New-Item -ItemType Directory -Path $target -Force | Out-Null
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $notes = [Collections.Generic.List[string]]::new()
    $added = 0
    foreach ($file in @(Get-ChildItem -LiteralPath $staged -Recurse -File)) {
        $relative = [IO.Path]::GetRelativePath($staged, $file.FullName)
        $destination = Join-Path $target $relative
        if (-not (Test-Path -LiteralPath $destination)) {
            New-Item -ItemType Directory -Path (Split-Path $destination) -Force | Out-Null
            Copy-Item -LiteralPath $file.FullName -Destination $destination
            $added++
        }
        elseif ((Get-FileHash -LiteralPath $destination).Hash -ne (Get-FileHash -LiteralPath $file.FullName).Hash) {
            $copy = Join-Path $SourceRoot "_Updated samples\$name\$stamp\$relative"
            New-Item -ItemType Directory -Path (Split-Path $copy) -Force | Out-Null
            Copy-Item -LiteralPath $file.FullName -Destination $copy
            $notes.Add("Kept your $relative in '$target'. The catalog sample differs and was saved to '$copy' for review.")
        }
    }
    Write-Activity "SourceRepo: $($Item.name) source folder is '$target' ($added sample file(s) added)."
    foreach ($note in $notes) { Write-Activity "SourceRepo NOTE: $note" }
    return [pscustomobject]@{ folder = $target; notes = @($notes) }
}

function Get-MissingDefaultContent {
    <# Lists Content options whose default content item is neither on the server nor part of the import. #>
    param([object]$StepDefinition, [string[]]$KnownContentIds)
    foreach ($version in @($StepDefinition.versions)) {
        foreach ($option in @($version.options | Where-Object { $_ -and $_.type -eq 'Content' })) {
            if ([string]$option.defaultValue -match '^(?<id>[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12})(:\d+)?$' -and
                $Matches.id -notin $KnownContentIds) {
                "'$($StepDefinition.name)' option '$($option.name)' needs content item $($Matches.id)"
            }
        }
    }
}

function Get-SafePath {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path) -or $Path.StartsWith('/') -or $Path.Contains('\') -or $Path.Contains(':')) {
        throw "Invalid companion path: '$Path'."
    }
    $segments = $Path -split '/'
    foreach ($segment in $segments) {
        if ([string]::IsNullOrWhiteSpace($segment) -or $segment -in @('.', '..') -or
            $segment.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0 -or
            $segment.EndsWith('.') -or $segment.EndsWith(' ')) {
            throw "Invalid companion path: '$Path'."
        }
    }
    return ($segments -join '/')
}

function Get-EncodedPath {
    param([string]$Path)
    return (((Get-SafePath $Path) -split '/' | ForEach-Object { [uri]::EscapeDataString($_) }) -join '/')
}

function Get-LocalPath {
    param([string]$Root, [string]$RelativePath)
    $safe = Get-SafePath $RelativePath
    $fullRoot = [IO.Path]::GetFullPath($Root).TrimEnd('\') + '\'
    $fullPath = [IO.Path]::GetFullPath((Join-Path $Root ($safe -replace '/', '\')))
    if (-not $fullPath.StartsWith($fullRoot, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Path is outside the download folder: '$RelativePath'."
    }
    return $fullPath
}

function Save-CompanionFile {
    param([string]$RelativePath, [string]$Root)
    $safe = Get-SafePath $RelativePath
    if (-not $safe.StartsWith('StepDefJSONs/', [StringComparison]::OrdinalIgnoreCase) -and
        -not $safe.StartsWith('StepDefRefContent/', [StringComparison]::OrdinalIgnoreCase)) {
        throw "Unexpected companion file path: '$safe'."
    }
    $destination = Get-LocalPath $Root $safe
    New-Item -ItemType Directory -Path (Split-Path $destination) -Force | Out-Null
    Write-Activity "Downloading $safe"
    $uri = "$(Get-CatalogRepoRoot)/$(Get-EncodedPath $safe)"
    Write-CommandTrace -Command 'Invoke-WebRequest' -Parameters ([ordered]@{ Uri = $uri; OutFile = $destination }) -Why "Downloads $safe from the Companion GitHub repository."
    Invoke-WebRequest -Uri $uri -Headers $headers -OutFile $destination -TimeoutSec 300
    return $destination
}

function Save-ContentDirectory {
    param([string]$RepositoryPath, [string]$ContentRoot, [string]$DestinationRoot)
    $encoded = Get-EncodedPath $RepositoryPath
    # Invoke-RestMethod emits a JSON array as one object; assign it first so @() yields each folder entry.
    $response = Invoke-RestMethod -Uri "$apiRoot/$encoded`?ref=$($script:catalogRef)" -Headers $headers -TimeoutSec 60
    $items = @($response)
    if ($items.Count -eq 0) { throw "The content folder '$RepositoryPath' is empty or unavailable." }
    foreach ($item in $items) {
        $path = Get-SafePath ([string]$item.path)
        if (-not $path.StartsWith("$ContentRoot/", [StringComparison]::OrdinalIgnoreCase)) {
            throw "Unexpected GitHub content path: '$path'."
        }
        if ($item.type -eq 'dir') {
            Save-ContentDirectory -RepositoryPath $path -ContentRoot $ContentRoot -DestinationRoot $DestinationRoot
        }
        elseif ($item.type -eq 'file') {
            $relative = $path.Substring('StepDefinitions/'.Length)
            $null = Save-CompanionFile -RelativePath $relative -Root $DestinationRoot
        }
        else {
            throw "Unsupported GitHub content type '$($item.type)' at '$path'."
        }
    }
}

function Get-ServerUrl {
    param([string]$Value)
    $url = $null
    if (-not [uri]::TryCreate($Value, [UriKind]::Absolute, [ref]$url) -or
        $url.Scheme -ne 'https' -or $url.UserInfo -or $url.Query -or $url.Fragment -or $url.AbsolutePath -ne '/') {
        throw 'Enter an HTTPS server URL without credentials, a path, query, or fragment.'
    }
    return $url.GetLeftPart([UriPartial]::Authority)
}

function Get-HttpStatusCode {
    param([Exception]$Exception)
    $current = $Exception
    while ($null -ne $current) {
        if ($current -is [Net.Http.HttpRequestException] -and $null -ne $current.StatusCode) {
            return [int]$current.StatusCode
        }
        if ($current.PSObject.Properties['Response'] -and $null -ne $current.Response -and
            $current.Response.PSObject.Properties['StatusCode']) {
            return [int]$current.Response.StatusCode
        }
        $current = $current.InnerException
    }
    # DeployR.Utility may wrap HTTP errors as strings, discarding the typed response.
    if ($Exception.Message -match '\b(?<status>403|404)\s*\((?:Forbidden|Not Found)\)') { return [int]$Matches.status }
    return $null
}

function Connect-CompanionServer {
    param([string]$Server, [string]$ModulePath, [string]$Passcode)
    if ($Session.server -eq $Server -and $Session.modulePath -eq $ModulePath) {
        Write-Activity "Reusing authenticated connection to $Server."
    }
    else {
        $Session.Clear()
        Write-Activity "Connecting to $Server."
        Write-CommandTrace -Command 'Import-Module' -Parameters ([ordered]@{ Name = $ModulePath; Global = [switch]$true }) -Why 'Loads the DeployR.Utility module that ships with the DeployR client.'
        Import-Module -Name $ModulePath -Global -ErrorAction Stop
        if ([string]::IsNullOrWhiteSpace($Passcode)) {
            Write-CommandTrace -Command 'Connect-DeployR' -Parameters ([ordered]@{ Url = $Server }) -Why 'Signs in to the DeployR server.'
            Connect-DeployR -Url $Server -ErrorAction Stop | Out-Null
        }
        else {
            Write-CommandTrace -Command 'Connect-DeployR' -Parameters ([ordered]@{ Url = $Server; Passcode = $Passcode }) -Why 'Signs in with the server passcode; the app never shows or saves it.'
            Connect-DeployR -Url $Server -Passcode $Passcode -ErrorAction Stop | Out-Null
        }
    }
    # Check that the retained authentication still works without triggering sign-in again.
    try {
        Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters ([ordered]@{ Type = 'StepDefinition' }) -Assign '$stepDefinitions' -Why 'Lists the step definitions on the server; this also confirms the sign-in works.' -Once 'list-StepDefinition'
        $Session.stepDefinitions = @(Get-DeployRMetadata -Type StepDefinition -ErrorAction Stop | Where-Object { $_ })
    }
    catch {
        $Session.Clear()
        throw "Server access could not be verified. Select Connect to sign in again. $($_.Exception.Message)"
    }
    $Session.server = $Server
    $Session.modulePath = $ModulePath
    $Session.checkedAt = [DateTimeOffset]::UtcNow.ToString('o')
}

function New-ImportPlanItem {
    param([string]$Type, [object]$Expected, [string]$SourceFile, [object[]]$Inventory, [string[]]$References = @())
    $existing = @($Inventory | Where-Object { [string]$_.id -eq [string]$Expected.id })
    if ($existing.Count -gt 1) { throw "The server returned duplicate IDs for '$($Expected.id)'." }
    $nameMatches = @($Inventory | Where-Object {
        ([string]$_.name).Trim() -eq ([string]$Expected.name).Trim() -and [string]$_.id -ne [string]$Expected.id
    } | Select-Object id, name | Sort-Object id)
    # Existing content items are never overwritten; users may have replaced the sample files.
    $action = if (-not $existing.Count) { 'Create' } elseif ($Type -eq 'ContentItem') { 'Reuse' } else { 'Update' }
    return [pscustomobject]@{
        key = "$Type/$($Expected.id)"
        type = $Type
        id = [string]$Expected.id
        name = [string]$Expected.name
        sourceFile = $SourceFile
        expected = $Expected
        action = $action
        exists = $existing.Count -eq 1
        existingName = if ($existing.Count) { [string]$existing[0].name } else { '' }
        nameMatches = $nameMatches
        references = @($References)
    }
}

function Get-CompanionBootReferenceFields {
    [ordered]@{
        certificateContentItem = 'Certificate'
        driversContentItem = 'Drivers'
        stifleRClientContentItem = 'StifleR client'
        winREContentItem = 'Windows recovery environment'
        extraFilesContentItem = 'Extra files'
    }
}

function Get-CompanionInventory {
    param(
        [ValidateSet('steps', 'content', 'boot', 'tasks')][string]$Section,
        [string]$ContentId
    )

    $items = switch ($Section) {
        'steps' {
            foreach ($step in @($Session.stepDefinitions | Where-Object { $_.readOnly -ne $true } | Sort-Object name)) {
                @{
                    id = [string]$step.id; name = [string]$step.name
                    summary = [string]$step.typeName
                    details = [string]$step.description
                    references = @()
                }
            }
        }
        'content' {
            $contentItems = if ($ContentId) {
                Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters ([ordered]@{ Type = 'ContentItem'; Id = $ContentId }) -Assign '$item' -Why 'Reads the selected content item with its versions.'
                Get-DeployRMetadata -Type ContentItem -Id $ContentId -ErrorAction Stop
            }
            else {
                Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters ([ordered]@{ Type = 'ContentItem' }) -Assign '$contentItems' -Why 'Lists the content items on the server.' -Once 'list-ContentItem'
                Get-DeployRMetadata -Type ContentItem -ErrorAction Stop
            }
            foreach ($content in @($contentItems | Where-Object { $_ } | Sort-Object name)) {
                if ($ContentId -and -not $content.PSObject.Properties['versions']) {
                    throw 'The server did not include versions in the selected content item.'
                }
                $tags = @($content.tags | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
                $metadata = [ordered]@{}
                if ($ContentId) {
                    foreach ($property in $content.PSObject.Properties) {
                        if ($property.Name -ne 'versions') { $metadata[$property.Name] = $property.Value }
                    }
                }
                @{
                    id = [string]$content.id; name = [string]$content.name; purpose = [string]$content.contentItemPurpose
                    summary = "$($content.contentItemType) | $($content.contentItemPurpose)"
                    details = @(
                        [string]$content.description
                        "Content item tags: $(if ($tags.Count) { $tags -join ', ' } else { 'None' })"
                    ) -join "`n`n"
                    metadata = $metadata
                    references = @()
                    versions = @($content.versions | Where-Object { $_ } | Sort-Object versionNo -Descending | ForEach-Object {
                        @{
                            contentId = [string]$content.id; name = [string]$content.name
                            versionNo = [int]$_.versionNo; status = [string]$_.status; tags = @($_.tags | Where-Object { $_ })
                            metadata = if ($ContentId) { $_ } else { @{} }
                        }
                    })
                }
            }
        }
        'tasks' {
            Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters ([ordered]@{ Type = 'TaskSequence' }) -Assign '$taskSequences' -Why 'Lists the task sequences that Bootstrap.json can start.' -Once 'list-TaskSequence'
            foreach ($summary in @(Get-DeployRMetadata -Type TaskSequence -ErrorAction Stop | Where-Object { $_ } | Sort-Object name)) {
                # The list omits versions, and TSID needs one.
                $task = Get-DeployRMetadata -Type TaskSequence -Id ([string]$summary.id) -ErrorAction Stop
                @{
                    id = [string]$summary.id; name = [string]$summary.name; summary = ''; details = ''; references = @()
                    versions = @($task.versions | Where-Object { $_ } | Sort-Object versionNo -Descending | ForEach-Object {
                        @{ contentId = [string]$summary.id; name = [string]$summary.name; versionNo = [int]$_.versionNo; status = [string]$_.status; tags = @(); metadata = @{} }
                    })
                }
            }
        }
        'boot' {
            Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters ([ordered]@{ Type = 'BootImage' }) -PipeTo "Where-Object { `$_.platform -eq 'Windows' -and `$_.architecture -eq 'x64' }" -Assign '$bootImages' -Why 'Lists the x64 Windows boot images.'
            $images = @(Get-DeployRMetadata -Type BootImage -ErrorAction Stop |
                Where-Object { $_.platform -eq 'Windows' -and $_.architecture -eq 'x64' } | Sort-Object name)
            Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters ([ordered]@{ Type = 'ContentItem' }) -Assign '$contentItems' -Why 'Lists the content items so each boot-image reference can be shown by name.' -Once 'list-ContentItem'
            $contentItems = @(Get-DeployRMetadata -Type ContentItem -ErrorAction Stop | Where-Object { $_ })
            $referenceFields = Get-CompanionBootReferenceFields
            foreach ($image in $images) {
                $references = @(
                    foreach ($field in $referenceFields.Keys) {
                        $value = [string]$image.$field
                        $contentId = ''
                        $version = ''
                        $name = 'Not set'
                        if (-not [string]::IsNullOrWhiteSpace($value)) {
                            $parts = $value -split ':', 2
                            $contentId = $parts[0]
                            $version = if ($parts.Count -eq 2) { $parts[1] } else { '' }
                            $match = $contentItems | Where-Object { [string]$_.id -eq $contentId } | Select-Object -First 1
                            $name = if ($match) { [string]$match.name } else { "Unavailable content item ($contentId)" }
                        }
                        @{ label = $referenceFields[$field]; id = $contentId; name = $name; version = $version }
                    }
                )
                @{
                    id = [string]$image.id; name = [string]$image.name
                    summary = "$($image.architecture) | $($image.platform) | $($image.status)"
                    details = @(
                        [string]$image.description
                        "Architecture: $($image.architecture)"
                        "Platform: $($image.platform)"
                        "Status: $($image.status)"
                        "Relative path: $($image.relativePath)"
                        "Last generation status: $($image.lastGeneratedStatus)"
                    ) -join "`n`n"
                    references = $references
                }
            }
        }
    }
    return @{ section = $Section; items = @($items | Where-Object { $_ }) }
}

function Get-ContentEditTargets {
    Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters ([ordered]@{ Type = 'ContentItem' }) -Assign '$contentItems' -Why 'Lists the content items whose tags and version status can be edited.' -Once 'list-ContentItem'
    foreach ($content in @(Get-DeployRMetadata -Type ContentItem -ErrorAction Stop | Where-Object { $_ } | Sort-Object name)) {
        Write-Activity "Loading editable metadata for $($content.name)."
        Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters ([ordered]@{ Type = 'ContentItem'; Id = [string]$content.id }) -Assign '$item' -Why 'Reads one item with its versions and tags. Companion repeats this for every content item; only the first is shown.' -Once 'edit-item-detail'
        $detail = Get-DeployRMetadata -Type ContentItem -Id $content.id -ErrorAction Stop
        if ([string]$detail.id -ne [string]$content.id) { throw 'The server returned a different content item.' }
        @{ contentId = [string]$detail.id; name = [string]$detail.name; purpose = [string]$detail.contentItemPurpose
            versionNo = $null; status = ''; tags = @($detail.tags | Where-Object { $_ }) }
        foreach ($version in @($detail.versions | Where-Object { $_ } | Sort-Object versionNo -Descending)) {
            @{
                contentId = [string]$detail.id; name = [string]$detail.name; versionNo = [int]$version.versionNo
                status = [string]$version.status; tags = @($version.tags | Where-Object { $_ })
            }
        }
    }
}

function Get-ComparableTags {
    param([object[]]$Tags)
    return (ConvertTo-Json -InputObject @($Tags | Where-Object { $_ } | Sort-Object -CaseSensitive -Unique) -Compress)
}

function Invoke-ContentMetadataEdit {
    param([object]$Request)

    if ($Request.confirmed -isnot [bool] -or -not $Request.confirmed) { throw 'Confirm the metadata changes before applying them.' }
    $status = [string]$Request.status
    $tagMode = [string]$Request.tagMode
    if ($status -notin @('', 'Active', 'In_Development', 'Deprecated')) { throw 'Invalid version status.' }
    if ($tagMode -notin @('None', 'Add', 'Remove', 'Replace', 'Clear')) { throw 'Invalid tag operation.' }
    $tags = @($Request.tags | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ } | Select-Object -Unique)
    if ($tagMode -in @('Add', 'Remove', 'Replace') -and $tags.Count -eq 0) { throw 'Specify at least one tag, or choose Clear to remove all tags.' }
    if (-not $status -and $tagMode -eq 'None') { throw 'Choose a status or tag change.' }
    $targets = @($Request.targets | Where-Object { $_ })
    if ($targets.Count -eq 0) { throw 'Select content items or versions to edit.' }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $changes = @(
        foreach ($target in $targets) {
            $id = [guid]::Empty
            if (-not [guid]::TryParse([string]$target.contentId, [ref]$id)) { throw 'Invalid content-item ID.' }
            $isVersion = $null -ne $target.versionNo
            $version = 0
            if ($isVersion -and (-not [int]::TryParse([string]$target.versionNo, [ref]$version) -or $version -lt 1)) { throw 'Invalid content version number.' }
            if (-not $isVersion -and $tagMode -eq 'None') { throw 'Status changes apply to explicitly selected versions, not content-item rows.' }
            $key = "$id/$(if ($isVersion) { $version } else { 'item' })"
            if (-not $seen.Add($key)) { throw "Duplicate metadata target: $key." }
            $type = if ($isVersion) { 'ContentItemVersion' } else { 'ContentItem' }
            $lookup = @{ Type = $type; Id = $id.ToString(); ErrorAction = 'Stop' }
            if ($isVersion) { $lookup.Version = $version }
            $traceLookup = [ordered]@{ Type = $type; Id = $id.ToString() }
            if ($isVersion) { $traceLookup.Version = $version }
            Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters $traceLookup -Assign '$object' -Why "Reads the current metadata for $key so the change is applied to fresh data." -Once "get-$key"
            $current = Get-DeployRMetadata @lookup
            if ($null -eq $current -or
                ($isVersion -and ([string]$current.contentItemId -ne $id.ToString() -or [int]$current.versionNo -ne $version)) -or
                (-not $isVersion -and [string]$current.id -ne $id.ToString())) { throw "The server did not return the selected target $key." }
            if (($tagMode -ne 'None' -and (Get-ComparableTags $current.tags) -cne (Get-ComparableTags $target.tags)) -or
                ($isVersion -and $status -and [string]$current.status -cne [string]$target.status)) {
                throw "Metadata for $key changed since it was loaded. Refresh and review the selection again. No changes were made."
            }
            $updatedTags = @($current.tags | Where-Object { $_ })
            switch ($tagMode) {
                'Add' {
                    # A tag that differs only by case is already present, matching Remove's case-insensitive -notin.
                    $updatedTags = @($updatedTags | Select-Object -Unique)
                    foreach ($tag in @($tags)) { if ($tag -notin $updatedTags) { $updatedTags += $tag } }
                }
                'Remove' { $updatedTags = @($updatedTags | Where-Object { $_ -notin $tags }) }
                'Replace' { $updatedTags = @($tags) }
                'Clear' { $updatedTags = @() }
            }
            $changed = ($tagMode -ne 'None' -and (Get-ComparableTags $current.tags) -cne (Get-ComparableTags $updatedTags)) -or
                ($isVersion -and $status -and [string]$current.status -cne $status)
            if ($tagMode -ne 'None') { $current | Add-Member -NotePropertyName tags -NotePropertyValue $updatedTags -Force }
            if ($isVersion -and $status) { $current.status = $status }
            # Version metadata belongs to its own endpoint, never an item-tag PUT with stale nested versions.
            if (-not $isVersion) { $current.PSObject.Properties.Remove('versions') }
            @{
                key = $key; type = $type; lookup = $lookup; object = $current; changed = $changed
                tags = $updatedTags; checkStatus = ($isVersion -and $status)
            }
        }
    )
    # Validate every selected target before the first write. Each PUT preserves unrelated metadata.
    $results = @(
        foreach ($change in $changes) {
            $outcome = 'Unchanged'
            $errorMessage = ''
            if ($change.changed) {
                try {
                    Write-CommandTrace -Command 'Set-DeployRMetadata' -Parameters ([ordered]@{ Type = $change.type; Object = (New-CommandTraceRaw '$object') }) -Why "Saves the edited tags or status for $($change.key). `$object is the item or version read with Get-DeployRMetadata, with the change applied." -Once "set-$($change.key)"
                    Set-DeployRMetadata -Type $change.type -Object $change.object -ErrorAction Stop | Out-Null
                    $lookup = $change.lookup
                    $saved = Get-DeployRMetadata @lookup
                    if ($null -eq $saved -or
                        ($tagMode -ne 'None' -and (Get-ComparableTags $saved.tags) -cne (Get-ComparableTags $change.tags)) -or
                        ($change.checkStatus -and [string]$saved.status -cne $status)) { throw 'The server did not retain the requested metadata changes.' }
                    $outcome = 'Updated'
                    Write-Activity "Updated metadata: $($change.key)."
                }
                catch {
                    $outcome = 'Failed'
                    $errorMessage = $_.Exception.Message
                    if ((Get-HttpStatusCode $_.Exception) -eq 403) { $errorMessage = "Permission denied (403). Check content metadata edit permissions. $errorMessage" }
                    Write-Activity "ERROR updating $($change.key): $errorMessage"
                }
            }
            @{ key = $change.key; outcome = $outcome; error = $errorMessage }
        }
    )
    return @{
        results = $results
        updated = @($results | Where-Object outcome -eq 'Updated').Count
        failed = @($results | Where-Object outcome -eq 'Failed').Count
        unchanged = @($results | Where-Object outcome -eq 'Unchanged').Count
    }
}

function Get-DashboardBaseUrl {
    param([string]$Value)
    $url = $null
    if (-not [uri]::TryCreate($Value, [UriKind]::Absolute, [ref]$url) -or
        $url.Scheme -ne 'https' -or $url.UserInfo -or $url.Query -or $url.Fragment -or
        $url.AbsolutePath.TrimEnd('/') -notin @('', '/Dashboard')) {
        throw 'Enter the HTTPS StifleR Dashboard URL without credentials, query, or fragment.'
    }
    return $url.GetLeftPart([UriPartial]::Authority)
}

function Invoke-DashboardRequest {
    param([string]$Uri, [string]$Method = 'GET', [object]$Body, [switch]$Multipart)
    $parameters = @{
        Uri = $Uri; Method = $Method; Credential = $DashboardCredential
        MaximumRedirection = 0; TimeoutSec = 0; ErrorAction = 'Stop'
    }
    if ($null -ne $Body) {
        $parameters.Body = $Body
        if (-not $Multipart) { $parameters.ContentType = 'application/json' }
    }
    Invoke-RestMethod @parameters
}

function ConvertTo-CompanionVersion {
    param([string]$Text)
    # A description can hold a number larger than Int32 (for example a timestamp); skip it
    # instead of letting the cast abort the whole status or upload request.
    $parsed = $null
    if ([version]::TryParse($Text, [ref]$parsed)) { return $parsed }
    return $null
}

function Get-UploadedOfficeBuild {
    param([string]$BaseUrl, [string]$Id, [switch]$Application)
    $builds = @()
    $page = 0
    do {
        $result = Invoke-DashboardRequest -Uri "$BaseUrl/api/content-items/$Id/versions?pageSize=100&lastValue=$page"
        if ($null -eq $result.values) { throw 'The dashboard returned an invalid version listing.' }
        foreach ($version in $result.values) {
            if ($version.contentSize -le 0) { continue }
            $pattern = if ($Application) { '\b\d+\.\d+(?:\.\d+){0,2}\b' } else { '\b\d+\.\d+\.\d+\.\d+\b' }
            foreach ($match in [regex]::Matches([string]$version.description, $pattern)) {
                $build = ConvertTo-CompanionVersion $match.Value
                if ($null -eq $build) { continue }
                $builds += if ($Application) { [version]::new($build.Major, $build.Minor, [Math]::Max($build.Build, 0), [Math]::Max($build.Revision, 0)) } else { $build }
            }
        }
        if ($result.nextPageToken -and @($result.values).Count -eq 0) { throw 'The dashboard returned an empty version page with a continuation.' }
        $page++
    } while ($result.nextPageToken)
    return $builds | Sort-Object -Descending | Select-Object -First 1
}

function Get-OfficeContentMatch {
    param([string]$Name, [string]$BaseUrl)
    if ([string]::IsNullOrWhiteSpace($Name)) { throw 'Enter an Office application name.' }
    $matches = @()
    $page = 0
    do {
        $result = Invoke-DashboardRequest -Uri "$BaseUrl/api/content-items?pageSize=100&lastValue=$page&searchTerm=$([uri]::EscapeDataString($Name))"
        if ($null -eq $result -or $null -eq $result.values -or $null -eq $result.totalRecords) {
            throw 'The dashboard returned an invalid content-item listing.'
        }
        $matches += @($result.values | Where-Object { ([string]$_.name).Trim() -eq $Name })
        if ($result.nextPageToken -and @($result.values).Count -eq 0) { throw 'The dashboard returned an empty content-item page with a continuation.' }
        $page++
    } while ($result.nextPageToken)
    if ($matches.Count -gt 1) { throw "More than one content item is named '$Name'. Resolve the duplicate names before continuing." }
    if ($matches.Count -eq 1) {
        $item = $matches[0]
        if ([string]$item.contentItemType -notin @('1', 'Folder') -or [string]$item.contentItemPurpose -notin @('1', 'Application')) {
            throw "Existing content item '$Name' is not a folder-type Application."
        }
        if (-not [guid]::TryParse([string]$item.id, [ref]([guid]::Empty))) { throw 'The existing content item has an invalid ID.' }
        return $item
    }
}

function Get-ApplicationContentMatch {
    param([string]$Name)
    if ([string]::IsNullOrWhiteSpace($Name)) { throw 'Enter an application name.' }
    Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters ([ordered]@{ Type = 'ContentItem' }) -PipeTo ("Where-Object name -eq " + (ConvertTo-CommandTraceValue $Name)) -Assign '$matches' -Why 'Finds the existing content item with this name.' -Once "match-$Name"
    $matches = @(Get-DeployRMetadata -Type ContentItem -ErrorAction Stop |
        Where-Object { ([string]$_.name).Trim() -eq $Name })
    if ($matches.Count -gt 1) { throw "More than one content item is named '$Name'. Resolve the duplicate names before continuing." }
    if ($matches.Count -eq 0) { return $null }
    Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters ([ordered]@{ Type = 'ContentItem'; Id = [string]$matches[0].id }) -Assign '$item' -Why 'Reads the matching item with its versions.' -Once "item-$($matches[0].id)"
    $item = Get-DeployRMetadata -Type ContentItem -Id ([string]$matches[0].id) -ErrorAction Stop
    if ($null -eq $item -or [string]$item.id -ne [string]$matches[0].id) {
        throw 'The matching application content item could not be read.'
    }
    if ([string]$item.contentItemType -notin @('1', 'Folder') -or
        [string]$item.contentItemPurpose -notin @('1', 'Application')) {
        throw "Existing content item '$Name' is not a folder-type Application."
    }
    if (-not [guid]::TryParse([string]$item.id, [ref]([guid]::Empty))) {
        throw 'The existing application has an invalid content item ID.'
    }
    return $item
}

function Get-WinGetPackageState {
    param([string]$Name, [string]$PackageId, [string]$Version, [string]$Architecture)

    if ([string]::IsNullOrWhiteSpace($Name) -or $Name -match '[\p{Cc}]') {
        throw 'The WinGet application name must not contain control characters or newlines.'
    }
    $name = $Name.Trim()
    if (-not $name -or $name.Length -gt 256) { throw 'Enter a WinGet package name of 1–256 characters.' }
    if ($PackageId -notmatch '^[A-Za-z0-9][A-Za-z0-9_-]*(?:\.[A-Za-z0-9][A-Za-z0-9_-]*)+$') {
        throw 'The WinGet package ID is invalid.'
    }
    if ($Version -notmatch '^[A-Za-z0-9][A-Za-z0-9._+-]{0,127}$') {
        throw 'The WinGet package version contains unsupported characters.'
    }
    if ($Architecture -notin @('x64', 'x86', 'arm64')) { throw 'WinGet architecture must be x64, x86, or arm64.' }
    $marker = "WinGet package ID: $PackageId"
    Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters ([ordered]@{ Type = 'ContentItem' }) `
        -Assign '$inventory' -Why 'Checks both the WinGet package identity and item name before any write.' -Once 'winget-identity-inventory'
    $inventory = @(Get-DeployRMetadata -Type ContentItem -ErrorAction Stop)
    $named = @($inventory | Where-Object { ([string]$_.name).Trim() -ieq $name })
    $identified = @($inventory | Where-Object {
        ([string]$_.description -split '\r?\n') -contains $marker
    })
    if ($named.Count -gt 1 -or $identified.Count -gt 1) {
        return @{ item = $null; id = ''; uploadedBuild = ''; duplicate = $false; identityConflict = $true }
    }
    $summary = if ($identified.Count -eq 1) { $identified[0] } else { $null }
    if (($named.Count -eq 1 -and $null -eq $summary) -or
        ($named.Count -eq 1 -and $summary -and [string]$named[0].id -ine [string]$summary.id) -or
        ($summary -and ([string]$summary.name).Trim() -ine $name)) {
        return @{ item = $null; id = ''; uploadedBuild = ''; duplicate = $false; identityConflict = $true }
    }
    if (-not $summary) {
        return @{ item = $null; id = ''; uploadedBuild = ''; duplicate = $false; identityConflict = $false }
    }
    if (-not [guid]::TryParse([string]$summary.id, [ref]([guid]::Empty))) {
        return @{ item = $null; id = ''; uploadedBuild = ''; duplicate = $false; identityConflict = $true }
    }
    Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters ([ordered]@{ Type = 'ContentItem'; Id = [string]$summary.id }) `
        -Assign '$item' -Why "Reads the WinGet item '$name' with its complete version state." -Once "winget-item-$($summary.id)"
    $item = Get-DeployRMetadata -Type ContentItem -Id ([string]$summary.id) -ErrorAction Stop
    if ($null -eq $item -or [string]$item.id -ne [string]$summary.id -or
        [string]$item.name -ine $name -or
        ([string]$item.description -split '\r?\n') -notcontains $marker -or
        [string]$item.contentItemType -notin @('1', 'Folder') -or
        [string]$item.contentItemPurpose -notin @('1', 'Application')) {
        return @{ item = $null; id = ''; uploadedBuild = ''; duplicate = $false; identityConflict = $true }
    }
    $versions = @($item.versions | Where-Object { $_ })
    if (@($versions | Where-Object {
        $tags = @($_.tags | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } | ForEach-Object { [string]$_ })
        $architectures = @($tags | Where-Object { $_ -in @('x64', 'x86', 'arm64') })
        $windowsTags = @($tags | Where-Object { $_ -ieq 'Windows' })
        ([string]$_.description -notmatch '^WinGet version: .+$') -or $_.contentSize -le 0 -or
            $architectures.Count -ne 1 -or $windowsTags.Count -ne 1
    }).Count -gt 0) {
        return @{ item = $null; id = ''; uploadedBuild = ''; duplicate = $false; identityConflict = $true }
    }
    $architectureVersions = @($versions | Where-Object { $Architecture -in @($_.tags) })
    $completed = @($architectureVersions | Where-Object { $_.contentSize -gt 0 } |
        Sort-Object { [int]$_.versionNo } -Descending)
    $latest = if ($completed.Count) {
        ([regex]::Match([string]$completed[0].description, '^WinGet version: (?<version>.+)$')).Groups['version'].Value
    } else { '' }
    $alreadyUploaded = @($architectureVersions | Where-Object {
        ([regex]::Match([string]$_.description, '^WinGet version: (?<version>.+)$')).Groups['version'].Value -ieq $Version
    }).Count -gt 0
    return @{
        item = $item; id = [string]$item.id; uploadedBuild = $latest
        duplicate = $alreadyUploaded; identityConflict = $false
    }
}

function Assert-WinGetInstallerCommand {
    param([string]$InstallerFile, [string]$InstallationCommand)
    $extension = [IO.Path]::GetExtension($InstallerFile)
    if ($extension -eq '.msi') {
        if ($InstallationCommand -cne "msiexec.exe /i `"$InstallerFile`" /qn /norestart") {
            throw 'The WinGet MSI installation command must use the safe quiet msiexec command.'
        }
        return
    }
    if ($extension -ne '.exe' -or
        -not $InstallationCommand.StartsWith("`"$InstallerFile`" ", [StringComparison]::Ordinal)) {
        throw 'The WinGet EXE installation command must refer to the selected installer file.'
    }
    $switches = $InstallationCommand.Substring($InstallerFile.Length + 3)
    if ($switches.Length -gt 512 -or $switches -match '[;&|<>`$%(){}\[\]\r\n]' -or
        $switches -notmatch '^(?:--?[A-Za-z0-9][A-Za-z0-9_.:+/=-]*|/[A-Za-z0-9][A-Za-z0-9_.:+/=-]*)(?:\s+(?:--?[A-Za-z0-9][A-Za-z0-9_.:+/=-]*|/[A-Za-z0-9][A-Za-z0-9_.:+/=-]*))*$') {
        throw 'The WinGet silent-install switches contain unsafe or unsupported values.'
    }
}

function Test-ApplicationLanguageTag {
    param([string[]]$Tags, [string]$Language)
    return (-not $Language -or $Language -in $Tags -or "Language:$Language" -in $Tags)
}

function ConvertTo-ApplicationTags {
    param([object[]]$Tags)
    $Tags | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } |
        ForEach-Object { ([string]$_ -replace '^Language:', '').Trim() } |
        Where-Object { $_ } | Sort-Object -Unique
}

function Get-UploadedApplicationBuild {
    param([object]$Item, [string]$Architecture, [string]$Language, [switch]$IncludeUntagged)
    $builds = @(
        foreach ($version in @($Item.versions | Where-Object { $_.contentSize -gt 0 })) {
            $tags = @($version.tags | Where-Object { $_ } | ForEach-Object { [string]$_ })
            # Interactive checks also count versions with no architecture or language tag, such as older or manual uploads.
            $untaggedArchitecture = $IncludeUntagged -and -not ($tags | Where-Object { $_ -in @('x64', 'x86', 'arm64') })
            $untaggedLanguage = $IncludeUntagged -and -not ($tags | Where-Object { $_ -in @('en-US', 'de', 'fr', 'es-ES') -or $_ -like 'Language:*' })
            if ($Architecture -and $Architecture -notin $tags -and -not $untaggedArchitecture) { continue }
            if (-not $untaggedLanguage -and -not (Test-ApplicationLanguageTag -Tags $tags -Language $Language)) { continue }
            foreach ($match in [regex]::Matches([string]$version.description, '\b\d+\.\d+(?:\.\d+){0,2}\b')) {
                $value = ConvertTo-CompanionVersion $match.Value
                if ($null -eq $value) { continue }
                [version]::new($value.Major, $value.Minor, [Math]::Max($value.Build, 0), [Math]::Max($value.Revision, 0))
            }
        }
    )
    return $builds | Sort-Object -Descending | Select-Object -First 1
}

function Get-UploadedOfficeItemBuild {
    param([object]$Item)
    $builds = @(
        foreach ($version in @($Item.versions | Where-Object { $_.contentSize -gt 0 })) {
            foreach ($match in [regex]::Matches([string]$version.description, '\b\d+\.\d+\.\d+\.\d+\b')) {
                $build = ConvertTo-CompanionVersion $match.Value
                if ($null -ne $build) { $build }
            }
        }
    )
    return $builds | Sort-Object -Descending | Select-Object -First 1
}

function New-ApplicationContentImage {
    param([string]$Folder, [string]$Installer, [string]$ImagePath)
    if (-not [IO.Path]::IsPathFullyQualified($Folder)) { throw 'The prepared application folder must be an absolute path.' }
    $root = [IO.Path]::GetFullPath($Folder).TrimEnd('\') + '\'
    $installerPath = [IO.Path]::GetFullPath((Join-Path $Folder $Installer))
    if (-not $installerPath.StartsWith($root, [StringComparison]::OrdinalIgnoreCase) -or
        -not (Test-Path -LiteralPath $installerPath -PathType Leaf)) {
        throw 'The prepared application installer is missing or outside its content folder.'
    }
    $entries = @(Get-Item -LiteralPath $Folder -ErrorAction Stop) +
        @(Get-ChildItem -LiteralPath $Folder -Recurse -Force -ErrorAction Stop)
    foreach ($entry in $entries) {
        if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw "Application content cannot include a symbolic link or junction: $($entry.FullName)"
        }
    }
    if ([IO.Path]::GetFullPath($ImagePath).StartsWith($root, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'The temporary application image must be outside the prepared content folder.'
    }
    Get-Command New-WindowsImage -ErrorAction Stop | Out-Null
    Write-CommandTrace -Command 'New-WindowsImage' -Parameters ([ordered]@{ CapturePath = $Folder; ImagePath = $ImagePath; Name = 'Folder' }) -Why 'Captures the installer folder into a WIM; DeployR stores folder content as a precompressed image.'
    New-WindowsImage -CapturePath $Folder -ImagePath $ImagePath -Name 'Folder' -ErrorAction Stop | Out-Null
    if (-not (Test-Path -LiteralPath $ImagePath -PathType Leaf) -or (Get-Item -LiteralPath $ImagePath).Length -le 0) {
        throw 'The application content image was not created.'
    }
}

function Send-OfficeFolder {
    param([string]$Folder, [string]$Endpoint)
    $root = [IO.Path]::GetFullPath($Folder).TrimEnd('\') + '\'
    $entries = @(Get-Item -LiteralPath $Folder) + @(Get-ChildItem -LiteralPath $Folder -Recurse -Force)
    foreach ($entry in $entries) {
        if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw "Office content cannot include a symbolic link or junction: $($entry.FullName)"
        }
    }
    $files = @($entries | Where-Object { -not $_.PSIsContainer })
    if ($files.Count -eq 0) { throw 'The prepared Office folder contains no files.' }
    foreach ($file in $files) {
        if (($file.Attributes -band [IO.FileAttributes]::ReparsePoint) -or -not $file.FullName.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)) {
            throw "Unsupported Office content path: $($file.FullName)"
        }
    }
    Invoke-DashboardRequest -Uri "$Endpoint/UploadChunkStart" -Method POST | Out-Null
    $chunkSize = 32MB
    $buffer = [byte[]]::new($chunkSize)
    foreach ($file in $files) {
        # The dashboard strips the selected folder name; prepend one for every file.
        $relative = 'content/' + [IO.Path]::GetRelativePath($Folder, $file.FullName).Replace('\', '/')
        $stream = [IO.File]::Open($file.FullName, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
        try {
            $length = $stream.Length
            $count = [Math]::Max(1, [Math]::Ceiling($length / $chunkSize))
            for ($index = 0; $index -lt $count; $index++) {
                $offset = [long]$index * $chunkSize
                $wanted = [int][Math]::Min([long]$chunkSize, $length - $offset)
                $read = 0
                while ($read -lt $wanted) {
                    $n = $stream.Read($buffer, $read, $wanted - $read)
                    if ($n -eq 0) { throw "Office file changed during upload: $($file.FullName)" }
                    $read += $n
                }
                $form = [Net.Http.MultipartFormDataContent]::new()
                try {
                    $form.Add([Net.Http.ByteArrayContent]::new($buffer, 0, $read), 'files', $relative)
                    $form.Add([Net.Http.StringContent]::new([string]$index), 'chunk-index')
                    $form.Add([Net.Http.StringContent]::new([string]$count), 'total-chunk')
                    Invoke-DashboardRequest -Uri "$Endpoint/UploadChunk" -Method POST -Body $form -Multipart | Out-Null
                }
                finally { $form.Dispose() }
            }
            if ($stream.Length -ne $length) { throw "Office file changed during upload: $($file.FullName)" }
        }
        finally { $stream.Dispose() }
        Write-Activity "Uploaded $relative"
    }
    Invoke-DashboardRequest -Uri "$Endpoint/UploadChunkStop" -Method POST | Out-Null
}

# Keep module-scoped authentication alive between requests; the pipe carries secrets
# in memory only. Completion files contain status, never credentials or tokens.
if ($Action -eq 'Session') {
    $connection = @{}
    while ($null -ne ($line = [Console]::In.ReadLine())) {
        $command = $line | ConvertFrom-Json @jsonTextDates
        $operationDirectory = [string]$command.workDirectory
        $success = $false
        $errorMessage = $null
        $errorKind = $null
        try {
            if ($command.action -notin @('Refresh', 'ContributionReview', 'ContributionExport', 'StepBuilderCheck', 'StepBuilderPublish', 'SetupClient', 'ClientInfo', 'ServiceStatus', 'Connect', 'Inventory', 'RegenerateBootImage', 'DeleteContent', 'ContentUsage', 'EditInventory', 'EditContent', 'Preflight', 'Import', 'OfficeStatus', 'OfficeCheck', 'OfficeUpload', 'ApplicationStatus', 'ApplicationCheck', 'ApplicationUpload', 'DashboardApplicationUpload', 'WinGetCheck', 'WinGetUpload', 'ProductStatus', 'ProductUpgrade', 'ProductCleanup', 'StifleRClientStatus', 'StifleRClientPrepare', 'StifleRClientCheck', 'StifleRClientUpload', 'WinPEDriverPrepare', 'WinPEDriverStatus', 'WinPEDriverCheck', 'WinPEDriverPublish', 'TransferInventory', 'TransferPrepare', 'TransferPreflight', 'TransferApply', 'TransferExport', 'BackupStatus', 'BackupCreate', 'FullBackupCreate', 'Troubleshooting', 'TaskSequenceRefreshScan', 'TaskSequenceRefreshApply')) { throw 'Invalid session operation.' }
            if ($command.resetConnection) { $connection.Clear() }
            $dashboardCredential = $null
            if ($command.dashboardCredentials) {
                $secure = ConvertTo-SecureString ([string]$command.dashboardCredentials.password) -AsPlainText -Force
                $dashboardCredential = [pscredential]::new([string]$command.dashboardCredentials.username, $secure)
            }
            & $PSCommandPath -Action $command.action -WorkDirectory $operationDirectory -Session $connection -ConnectionPasscode ([string]$command.passcode) -DashboardCredential $dashboardCredential
            $success = $true
        }
        catch {
            $errorMessage = $_.Exception.Message
            $errorKind = [string]$_.Exception.Data['CompanionErrorKind']
            [Console]::Error.WriteLine($_.Exception.ToString())
        }
        finally {
            $command = $null
            $line = $null
            $dashboardCredential = $null
            $secure = $null
        }
        $completion = Join-Path $operationDirectory 'completion.tmp'
        $connectionStatus = if ($connection.server) {
            @{ server = $connection.server; checkedAt = $connection.checkedAt }
        } else { $null }
        @{
            success = $success
            errorMessage = $errorMessage
            errorKind = $errorKind
            connection = $connectionStatus
        } | ConvertTo-Json | Set-Content -LiteralPath $completion -Encoding utf8
        Move-Item -LiteralPath $completion -Destination (Join-Path $operationDirectory 'completion.json') -Force
    }
    return
}

try {
    $request = Get-Content -LiteralPath (Join-Path $WorkDirectory 'request.json') -Raw | ConvertFrom-Json @jsonTextDates
    switch ($Action) {
        'Troubleshooting' {
            . (Join-Path $PSScriptRoot 'CompanionProductUpdates.ps1')
            . (Join-Path $PSScriptRoot 'CompanionBackup.ps1')
            . (Join-Path $PSScriptRoot 'CompanionTroubleshooting.ps1')
            $scope = if ($request.scope) { [string]$request.scope } else { 'All' }
            if ($scope -notin 'All', 'Prerequisites', 'Databases', 'Boot', 'PlatformR', 'Events') { throw 'Invalid troubleshooting scope.' }
            $eventDays = if ($null -ne $request.eventDays) { [int]$request.eventDays } else { 3 }
            if ($eventDays -notin 1, 3, 7, 30) { throw 'Invalid event log window.' }
            $server = Get-ServerUrl ([string]$request.server)
            Assert-TwoPintLocalServer -Server $server -Administrator
            Write-Activity "Running read-only $($scope.ToLowerInvariant()) checks on the local DeployR server."
            $checks = @(
                Get-DiagnosticHealth -Scope $scope -EventDays $eventDays
                if ($scope -in 'All', 'Boot') {
                    Write-Activity 'Checking Windows x64 boot images and content assignments.'
                    if ($persistent -and $Session.server -eq $server) {
                        Get-DiagnosticBootHealth
                    }
                    else {
                        Invoke-DiagnosticCheck 'x64 boot images' 'Boot image inventory' {
                            New-DiagnosticResult Skipped 'Connect to the local DeployR server in Companion to check boot images and assignments.'
                        }
                    }
                }
            )
            @{ machine = $env:COMPUTERNAME; checkedAt = [DateTimeOffset]::UtcNow.ToString('o'); scope = $scope; checks = $checks } |
                ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $resultPath -Encoding utf8
            Write-Activity "Troubleshooting finished with $($checks.Count) check results."
        }
        { $_ -in @('BackupStatus', 'BackupCreate', 'FullBackupCreate') } {
            . (Join-Path $PSScriptRoot 'CompanionProductUpdates.ps1')
            . (Join-Path $PSScriptRoot 'CompanionBackup.ps1')
            Assert-TwoPintLocalServer -Server ([string]$request.server) -Administrator:($Action -ne 'BackupStatus')
            if ($Action -eq 'BackupStatus') {
                $result = Get-BackupInventory
            }
            else {
                if ($request.confirmed -ne $true) { throw 'Explicit backup confirmation is required.' }
                if ($Action -eq 'FullBackupCreate') {
                    . (Join-Path $PSScriptRoot 'CompanionTransfer.ps1')
                    $server = Get-ServerUrl ([string]$request.server)
                    $clientInfo = Get-CompanionClientInfo -ModulePath ([string]$request.modulePath)
                    if (-not $persistent -or $Session.server -ine $server -or $Session.modulePath -ine $clientInfo.modulePath) {
                        throw 'Connect to the selected local DeployR server before creating a full backup.'
                    }
                }
                $lockPath = Join-Path (Join-Path $env:ProgramData 'DeployRCompanion') 'database-backup.lock'
                $lock = [IO.File]::Open($lockPath, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
                try {
                    if ($Action -eq 'FullBackupCreate') {
                        $includeContent = [bool]$request.includeContent
                        $result = New-CompanionFullBackup -Root ([string]$request.root) -Server $server -ExpectedType ([string]$request.expectedType) -ExpectedDetails ([string]$request.expectedDetails) -ExpectedContentRoot ([string]$request.expectedContentRoot) -IncludeContent $includeContent -IncludeStifleR ([bool]$request.includeStifler) -ExpectedStifleRServer ([bool]$request.expectedStifleRServer) -IncludeStifleRSqlHistory ([bool]$request.includeStifleRSqlHistory) -StifleRSqlInstance ([string]$request.stiflerSqlInstance) -StifleRSqlDatabase ([string]$request.stiflerSqlDatabase) -IncludeIpxe ([bool]$request.includeIpxe) -ExpectedIpxeWs ([bool]$request.expectedIpxeWs) -ExpectedTwoPxe ([bool]$request.expectedTwoPxe) -IpxeInstance ([string]$request.ipxeInstance) -IpxeDatabase ([string]$request.ipxeDatabase) -Activity ${function:Write-Activity}
                    }
                    else {
                        $result = New-CompanionDatabaseBackup -Root ([string]$request.root) -ExpectedType ([string]$request.expectedType) -ExpectedDetails ([string]$request.expectedDetails) -IncludeStifleR ([bool]$request.includeStifler) -IncludeIpxe ([bool]$request.includeIpxe) -IpxeInstance ([string]$request.ipxeInstance) -IpxeDatabase ([string]$request.ipxeDatabase) -Activity ${function:Write-Activity}
                    }
                }
                finally { $lock.Dispose() }
            }
            $result | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $resultPath -Encoding utf8
        }
        { $_ -in @('TransferInventory', 'TransferPrepare', 'TransferPreflight', 'TransferApply', 'TransferExport') } {
            . (Join-Path $PSScriptRoot 'CompanionTransfer.ps1')
            $server = Get-ServerUrl ([string]$request.server)
            $clientInfo = Get-CompanionClientInfo -ModulePath ([string]$request.modulePath)
            if (-not $persistent -or $Session.server -ine $server -or $Session.modulePath -ine $clientInfo.modulePath) {
                throw 'Connect this worker session to the selected server before transferring. Use a separate worker session for each server.'
            }
            Write-Activity "$Action started for $server."
            $result = switch ($Action) {
                'TransferInventory' { Get-TransferInventoryResult -Activity ${function:Write-Activity} }
                'TransferPrepare' { New-TransferPlan -Server $server -Items @($request.items) -StagingRoot ([string]$request.stagingRoot) -Activity ${function:Write-Activity} }
                'TransferExport' {
                    if ($request.confirmed -ne $true) { throw 'Explicit export confirmation is required.' }
                    Export-TransferPlan -Path ([string]$request.planPath) -Server $server -Destination ([string]$request.destination) -Activity ${function:Write-Activity}
                }
                'TransferPreflight' {
                    $loaded = Read-TransferPlan -Path ([string]$request.planPath) -Server $server
                    Get-TransferPreflight -Loaded $loaded -Server $server -Activity ${function:Write-Activity}
                }
                'TransferApply' {
                    $loaded = Read-TransferPlan -Path ([string]$request.planPath) -Server $server
                    Invoke-TransferApply -Loaded $loaded -Server $server -Decisions @($request.decisions) -Confirmed $request.confirmed
                }
            }
            $result | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath $resultPath -Encoding utf8
            Write-Activity "$Action completed for $server."
        }
        'WinPEDriverPrepare' {
            . (Join-Path $PSScriptRoot 'CompanionProductUpdates.ps1')
            . (Join-Path $PSScriptRoot 'CompanionWinPEDrivers.ps1')
            $server = Get-ServerUrl ([string]$request.server)
            if (-not (Test-TwoPintAdministrator)) { throw 'Run Companion as administrator to prepare WinPE driver packs.' }
            $make = [string]$request.make
            $storageRoot = [string]$request.storageRoot
            Write-Activity "Discovering the current official $make x64 WinPE driver pack."
            $result = Save-WinPEDriverPack -Make $make -StorageRoot $storageRoot
            $result | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $resultPath -Encoding utf8
            Write-Activity "Prepared $make WinPE pack $($result.version) at $($result.folder)."
        }
        'WinPEDriverStatus' {
            . (Join-Path $PSScriptRoot 'CompanionWinPEDrivers.ps1')
            $server = Get-ServerUrl ([string]$request.server)
            if (-not $PSBoundParameters.ContainsKey('ConnectionPasscode')) { $passcode = [Console]::In.ReadLine() }
            $clientInfo = Get-CompanionClientInfo -ModulePath ([string]$request.modulePath)
            Connect-CompanionServer -Server $server -ModulePath $clientInfo.modulePath -Passcode $passcode
            $passcode = $null
            $result = Get-WinPEDriverServerStatus
            $result | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $resultPath -Encoding utf8
            Write-Activity "Checked the HP, Dell, Panasonic and Lenovo WinPE driver packs on $server. No server changes made."
        }
        { $_ -in @('WinPEDriverCheck', 'WinPEDriverPublish') } {
            . (Join-Path $PSScriptRoot 'CompanionProductUpdates.ps1')
            . (Join-Path $PSScriptRoot 'CompanionWinPEDrivers.ps1')
            $server = Get-ServerUrl ([string]$request.server)
            if (-not (Test-TwoPintAdministrator)) { throw 'Run Companion as administrator to publish WinPE driver packs.' }
            $clientInfo = Get-CompanionClientInfo -ModulePath ([string]$request.modulePath)
            if (-not $PSBoundParameters.ContainsKey('ConnectionPasscode')) { $passcode = [Console]::In.ReadLine() }
            Connect-CompanionServer -Server $server -ModulePath $clientInfo.modulePath -Passcode $passcode
            $passcode = $null
            $make = [string]$request.make
            if ($Action -eq 'WinPEDriverCheck') {
                $result = Get-WinPEDriverPublishCheck -Make $make
                $result | ConvertTo-Json -Depth 15 | Set-Content -LiteralPath $resultPath -Encoding utf8
                Write-Activity "Checked $make WinPE driver-pack state on the selected DeployR server. No server changes made."
                break
            }
            if ($request.createNewVersion -isnot [bool]) { throw 'Append or overwrite must be explicitly selected for an existing driver pack.' }
            $temporaryDirectory = New-WinPEDriverPublishTemporaryDirectory -Folder ([string]$request.folder)
            $imagePath = Join-Path $temporaryDirectory 'winpe-driver-pack.wim'
            try {
                $result = Invoke-WinPEDriverPublish -Make $make -Folder ([string]$request.folder) `
                    -Fingerprint ([string]$request.fingerprint) -Version ([string]$request.version) `
                    -SourceUrl ([string]$request.sourceUrl) -ExistingId ([string]$request.existingId) `
                    -ExpectedVersion ([int]$request.expectedVersion) -ExpectedStateToken ([string]$request.expectedStateToken) `
                    -CreateNewVersion $request.createNewVersion -ImagePath $imagePath
                $result | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $resultPath -Encoding utf8
                Write-Activity "Published and verified $make WinPE driver pack item $($result.id), version $($result.version), status $($result.status)."
            }
            finally {
                if (Test-Path -LiteralPath $temporaryDirectory) {
                    try { Remove-Item -LiteralPath $temporaryDirectory -Recurse -Force -ErrorAction Stop }
                    catch { Write-Activity "WARNING: Could not remove temporary WinPE files at $temporaryDirectory : $($_.Exception.Message)" }
                }
            }
        }
        { $_ -in @('StifleRClientStatus', 'StifleRClientPrepare') } {
            . (Join-Path $PSScriptRoot 'CompanionProductUpdates.ps1')
            . (Join-Path $PSScriptRoot 'CompanionStifleRClient.ps1')
            $result = if ($Action -eq 'StifleRClientStatus') { Get-StifleRClientStatus $request } else { Save-StifleRClient $request }
            $result | ConvertTo-Json -Depth 15 | Set-Content -LiteralPath $resultPath -Encoding utf8
        }
        'ServiceStatus' {
            $service = Get-Service -Name 'DeployRService' -ErrorAction Stop
            @{ name = $service.Name; status = [string]$service.Status } |
                ConvertTo-Json | Set-Content -LiteralPath $resultPath -Encoding utf8
            Write-Activity "Local DeployRService status: $($service.Status). No service changes made."
        }
        'ProductStatus' {
            . (Join-Path $PSScriptRoot 'CompanionProductUpdates.ps1')
            @{ products = @(Get-TwoPintProductStatus ([string]$request.server) ([bool]$request.includePreview) ([string]$request.zipFolder) ([string]$request.downloadsFolder) -ResumeIds @($request.resumeIds | Where-Object { $_ })) } |
                ConvertTo-Json -Depth 15 | Set-Content -LiteralPath $resultPath -Encoding utf8
        }
        'ProductUpgrade' {
            . (Join-Path $PSScriptRoot 'CompanionProductUpdates.ps1')
            Invoke-TwoPintUpgrade $request | ConvertTo-Json -Depth 15 | Set-Content -LiteralPath $resultPath -Encoding utf8
        }
        'ProductCleanup' {
            . (Join-Path $PSScriptRoot 'CompanionProductUpdates.ps1')
            Invoke-TwoPintCleanup $request | ConvertTo-Json -Depth 15 | Set-Content -LiteralPath $resultPath -Encoding utf8
        }
        'Refresh' {
            $manifest = Get-PublishedStepCatalog
            $manifest | ConvertTo-Json -Depth 30 | Set-Content -LiteralPath $resultPath -Encoding utf8
            Write-Activity "Found $(@($manifest.stepDefinitions).Count) step definitions."
        }
        { $_ -in @('ContributionReview', 'ContributionExport') } {
            . (Join-Path $PSScriptRoot 'CompanionTransfer.ps1')
            . (Join-Path $PSScriptRoot 'CompanionStepContribution.ps1')
            $server = Get-ServerUrl ([string]$request.server)
            $clientInfo = Get-CompanionClientInfo -ModulePath ([string]$request.modulePath)
            if (-not $PSBoundParameters.ContainsKey('ConnectionPasscode')) { $passcode = [Console]::In.ReadLine() }
            Connect-CompanionServer -Server $server -ModulePath $clientInfo.modulePath -Passcode $passcode
            $passcode = $null
            $review = Get-StepContributionReview @($request.ids) (Get-PublishedStepCatalog)
            $result = if ($Action -eq 'ContributionReview') { $review.result }
            else { Save-StepContributionZip $review $request $WorkDirectory }
            $result | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $resultPath -Encoding utf8
        }
        { $_ -in @('StepBuilderCheck', 'StepBuilderPublish') } {
            . (Join-Path $PSScriptRoot 'CompanionStepBuilder.ps1')
            $server = Get-ServerUrl ([string]$request.server)
            # Find file and syntax problems before signing in.
            $null = Read-StepBuilderFile ([string]$request.sourceFile)
            $clientInfo = Get-CompanionClientInfo -ModulePath ([string]$request.modulePath)
            if (-not $PSBoundParameters.ContainsKey('ConnectionPasscode')) { $passcode = [Console]::In.ReadLine() }
            Connect-CompanionServer -Server $server -ModulePath $clientInfo.modulePath -Passcode $passcode
            $passcode = $null
            $result = if ($Action -eq 'StepBuilderCheck') {
                $plan = Get-StepBuilderPlan ([string]$request.sourceFile) $Session.stepDefinitions
                Write-Activity 'The step definition is ready to review. No server changes made.'
                @{ hash = $plan.hash; serverHash = $plan.serverHash; action = $plan.item.action; existingName = $plan.item.existingName; nameMatches = @($plan.item.nameMatches) }
            }
            else {
                $importContext = 'importing the step definition'
                Import-StepBuilderDefinition $request $Session.stepDefinitions
            }
            $result | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $resultPath -Encoding utf8
        }
        'SetupClient' {
            $server = Get-ServerUrl ([string]$request.server)
            $principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
            if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
                throw 'Client extraction requires an elevated app. Restart CompanionApp as administrator.'
            }
            if ([System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture -ne [System.Runtime.InteropServices.Architecture]::X64) {
                throw 'Automatic client setup currently supports x64 Windows only.'
            }
            $id = '00000000-0000-0000-0001-000000000001'
            $stagingRoot = Join-Path $WorkDirectory 'client-extracted'
            $wim = Join-Path $WorkDirectory 'client.wim'
            New-Item -ItemType Directory -Path $stagingRoot -ErrorAction Stop | Out-Null
            Write-Activity 'Downloading the DeployR client WIM. This may take several minutes.'
            Invoke-WebRequest -Uri "$server/Content/$id/1/$id.wim" -OutFile $wim -TimeoutSec 1800
            Write-Activity 'Extracting the client; no task sequence will be started.'
            Expand-WindowsImage -ImagePath $wim -Index 1 -ApplyPath $stagingRoot -ErrorAction Stop | Out-Null
            $module = Join-Path $stagingRoot 'PSModules\DeployR.Utility\DeployR.Utility.psd1'
            if (-not (Test-Path -LiteralPath $module -PathType Leaf)) { throw 'The extracted client does not contain DeployR.Utility.' }
            $clientInfo = Get-CompanionClientInfo -ModulePath $module
            if (-not $clientInfo.clientVersion) { throw 'Cannot determine the downloaded client version. The staged files were retained in the operation folder.' }
            $clientsRoot = Join-Path ([string]$request.dataRoot) 'Clients'
            $clientRoot = Join-Path $clientsRoot $clientInfo.clientVersion
            New-Item -ItemType Directory -Path $clientsRoot -Force | Out-Null
            if (Test-Path -LiteralPath $clientRoot) {
                $existing = Get-CompanionClientInfo -ModulePath (Join-Path $clientRoot 'PSModules\DeployR.Utility\DeployR.Utility.psd1')
                if ($existing.clientVersion -ne $clientInfo.clientVersion -or $existing.moduleVersion -ne $clientInfo.moduleVersion) {
                    throw "The existing client folder '$clientRoot' has different version information. It was not overwritten."
                }
                Write-Activity "Reusing existing client version $($clientInfo.clientVersion)."
                Remove-Item -LiteralPath $stagingRoot -Recurse -Force
            }
            else {
                Move-Item -LiteralPath $stagingRoot -Destination $clientRoot -ErrorAction Stop
            }
            $clientInfo = Get-CompanionClientInfo -ModulePath (Join-Path $clientRoot 'PSModules\DeployR.Utility\DeployR.Utility.psd1')
            $tag = [ordered]@{
                server = $server
                downloadedAt = [DateTimeOffset]::UtcNow.ToString('o')
                modulePath = $clientInfo.modulePath
                moduleVersion = $clientInfo.moduleVersion
                clientVersion = $clientInfo.clientVersion
            }
            $tag | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $clientRoot 'companion-client.json') -Encoding utf8
            Remove-Item -LiteralPath $wim -Force
            $tag | ConvertTo-Json | Set-Content -LiteralPath $resultPath -Encoding utf8
            Write-Activity "Client extracted to $clientRoot; client version: $($clientInfo.clientVersion); module version: $($clientInfo.moduleVersion)"
        }
        'ClientInfo' {
            Get-CompanionClientInfo -ModulePath ([string]$request.modulePath) |
                ConvertTo-Json | Set-Content -LiteralPath $resultPath -Encoding utf8
            Write-Activity 'Read local DeployR client and module file versions.'
        }
        'Connect' {
            $server = Get-ServerUrl ([string]$request.server)
            $clientInfo = Get-CompanionClientInfo -ModulePath ([string]$request.modulePath)
            if (-not $PSBoundParameters.ContainsKey('ConnectionPasscode')) { $passcode = [Console]::In.ReadLine() }
            Connect-CompanionServer -Server $server -ModulePath $clientInfo.modulePath -Passcode $passcode
            $passcode = $null
            @{
                server = $server
                checkedAt = [DateTimeOffset]::UtcNow.ToString('o')
                moduleVersion = $clientInfo.moduleVersion
                clientVersion = $clientInfo.clientVersion
            } | ConvertTo-Json | Set-Content -LiteralPath $resultPath -Encoding utf8
            Write-Activity "Connection verified to $server."
        }
        'Inventory' {
            $server = Get-ServerUrl ([string]$request.server)
            if (-not $PSBoundParameters.ContainsKey('ConnectionPasscode')) { $passcode = [Console]::In.ReadLine() }
            $clientInfo = Get-CompanionClientInfo -ModulePath ([string]$request.modulePath)
            Connect-CompanionServer -Server $server -ModulePath $clientInfo.modulePath -Passcode $passcode
            $passcode = $null
            Write-Activity "Reading server inventory: $($request.section). No server changes will be made."
            Get-CompanionInventory -Section ([string]$request.section) -ContentId ([string]$request.contentId) |
                ConvertTo-Json -Depth 100 | Set-Content -LiteralPath $resultPath -Encoding utf8
            Write-Activity 'Server inventory refreshed.'
        }
        'ContentUsage' {
            . (Join-Path $PSScriptRoot 'CompanionContentUsage.ps1')
            $server = Get-ServerUrl ([string]$request.server)
            if (-not $PSBoundParameters.ContainsKey('ConnectionPasscode')) { $passcode = [Console]::In.ReadLine() }
            $clientInfo = Get-CompanionClientInfo -ModulePath ([string]$request.modulePath)
            Connect-CompanionServer -Server $server -ModulePath $clientInfo.modulePath -Passcode $passcode
            $passcode = $null
            Write-Activity 'Looking for unused content. No server changes will be made.'
            $usage = Get-CompanionContentUsage
            $usage | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $resultPath -Encoding utf8
            Write-Activity "Content usage scan finished: $(@($usage.items | Where-Object { $_.state -eq 'Unused' }).Count) of $($usage.items.Count) item(s) are not used."
        }
        'RegenerateBootImage' {
            if ($request.confirmed -isnot [bool] -or -not $request.confirmed) { throw 'Confirm boot-image regeneration before continuing.' }
            $id = [guid]::Empty
            if (-not [guid]::TryParse([string]$request.imageId, [ref]$id) -or $id -eq [guid]::Empty -or
                [string]::IsNullOrWhiteSpace([string]$request.name)) { throw 'A valid boot-image ID and name are required.' }
            $referenceFields = Get-CompanionBootReferenceFields
            $expected = @($request.references)
            if ($expected.Count -ne $referenceFields.Count -or
                @($expected.label | Sort-Object -Unique).Count -ne $referenceFields.Count) {
                throw 'All reviewed boot-image assignments are required.'
            }
            $server = Get-ServerUrl ([string]$request.server)
            $clientInfo = Get-CompanionClientInfo -ModulePath ([string]$request.modulePath)
            if (-not $PSBoundParameters.ContainsKey('ConnectionPasscode')) { $passcode = [Console]::In.ReadLine() }
            Connect-CompanionServer -Server $server -ModulePath $clientInfo.modulePath -Passcode $passcode
            $passcode = $null
            Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters ([ordered]@{ Type = 'BootImage' }) -Assign '$bootImages' -Why 'Checks the selected image and its assignments before regeneration.'
            $images = @(Get-DeployRMetadata -Type BootImage -ErrorAction Stop | Where-Object { [string]$_.id -eq $id.ToString() })
            if ($images.Count -ne 1 -or [string]$images[0].name -cne [string]$request.name -or
                $images[0].platform -ne 'Windows' -or $images[0].architecture -ne 'x64') {
                throw 'The selected boot image changed or is no longer available. Refresh and review it again.'
            }
            foreach ($field in $referenceFields.Keys) {
                $reference = @($expected | Where-Object { $_.label -ceq $referenceFields[$field] })
                if ($reference.Count -ne 1) { throw 'All reviewed boot-image assignments are required.' }
                $value = [string]$reference[0].id
                if ([string]$reference[0].version) { $value += ":$($reference[0].version)" }
                if ($value -cne [string]$images[0].$field) {
                    throw 'Boot-image assignments changed since review. Refresh and review them again.'
                }
            }
            $uri = "/v1/BootImage/$id/Generate?regenerate=true"
            Write-Activity "Requesting full regeneration of $($request.name) [$id] on $server."
            Write-CommandTrace -Command 'Invoke-DeployRRestMethod' -Parameters ([ordered]@{ RelativeUri = $uri; Method = 'POST' }) -Why 'Queues a full regeneration of the selected boot image.'
            try { Invoke-DeployRRestMethod -RelativeUri $uri -Method POST -ErrorAction Stop | Out-Null }
            catch { throw "The regeneration request failed or its outcome is unknown. Refresh the image status before retrying. $($_.Exception.Message)" }
            @{ id = $id.ToString() } | ConvertTo-Json | Set-Content -LiteralPath $resultPath -Encoding utf8
            Write-Activity 'DeployR accepted the regeneration request. Refresh server to monitor its status.'
        }
        'DeleteContent' {
            if ($request.confirmed -isnot [bool] -or -not $request.confirmed) { throw 'Confirm the content-item deletion before continuing.' }
            $id = [guid]::Empty
            if (-not [guid]::TryParse([string]$request.contentId, [ref]$id) -or $id -eq [guid]::Empty) { throw 'Invalid content-item ID.' }
            if ([string]::IsNullOrWhiteSpace([string]$request.name) -or $null -eq $request.versions) { throw 'The confirmed item and version list are required.' }
            $server = Get-ServerUrl ([string]$request.server)
            $clientInfo = Get-CompanionClientInfo -ModulePath ([string]$request.modulePath)
            if (-not $PSBoundParameters.ContainsKey('ConnectionPasscode')) { $passcode = [Console]::In.ReadLine() }
            Connect-CompanionServer -Server $server -ModulePath $clientInfo.modulePath -Passcode $passcode
            $passcode = $null
            Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters ([ordered]@{ Type = 'ContentItem'; Id = $id.ToString() }) -Assign '$item' -Why 'Reads the item again so nothing changed since you confirmed.'
            $item = Get-DeployRMetadata -Type ContentItem -Id $id.ToString() -ErrorAction Stop
            if ($null -eq $item -or [string]$item.id -ne $id.ToString() -or
                [string]$item.name -cne [string]$request.name -or -not $item.PSObject.Properties['versions']) {
                throw 'The selected content item changed or could not be read. Refresh and review it again.'
            }
            $expected = @($request.versions | ForEach-Object { "$($_.versionNo):$($_.status)" } | Sort-Object)
            $actual = @($item.versions | Where-Object { $_ } | ForEach-Object { "$($_.versionNo):$($_.status)" } | Sort-Object)
            if (($expected -join "`n") -cne ($actual -join "`n")) {
                throw 'The content-item versions changed since confirmation. Refresh and review them again. No deletion was requested.'
            }
            Write-Activity "Requesting deletion of content item $($item.name) [$id] and its versions."
            Write-CommandTrace -Command 'Remove-DeployRMetadata' -Parameters ([ordered]@{ Type = 'ContentItem'; Object = (New-CommandTraceRaw '$item') }) -Why "Deletes content item '$($item.name)' and all of its versions. This cannot be undone."
            Remove-DeployRMetadata -Type ContentItem -Object $item -ErrorAction Stop | Out-Null
            Write-Activity 'DeployR accepted the deletion request; checking the item list.'
            try { $remaining = @(Get-DeployRMetadata -Type ContentItem -ErrorAction Stop | Where-Object { [string]$_.id -eq $id.ToString() }) }
            catch { throw "The deletion request was sent, but the result could not be verified. Refresh the server inventory before retrying. $($_.Exception.Message)" }
            if ($remaining.Count) { throw 'DeployR accepted the deletion request, but the item is still listed. Refresh the server inventory before retrying.' }
            @{ id = $id.ToString() } | ConvertTo-Json | Set-Content -LiteralPath $resultPath -Encoding utf8
            Write-Activity "Content item $id is no longer listed."
        }
        { $_ -in @('OfficeStatus', 'ApplicationStatus') } {
            $server = Get-ServerUrl ([string]$request.server)
            if (-not $PSBoundParameters.ContainsKey('ConnectionPasscode')) { $passcode = [Console]::In.ReadLine() }
            $clientInfo = Get-CompanionClientInfo -ModulePath ([string]$request.modulePath)
            Connect-CompanionServer -Server $server -ModulePath $clientInfo.modulePath -Passcode $passcode
            $passcode = $null
            $names = if ($Action -eq 'OfficeStatus') { @([string]$request.name) } else { @($request.names) }
            if ($names.Count -eq 0) { throw 'Select an application to check.' }
            Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters ([ordered]@{ Type = 'ContentItem' }) -Assign '$inventory' -Why 'Lists every content item so the app can find the application by name.' -Once 'list-ContentItem'
            $inventory = @(Get-DeployRMetadata -Type ContentItem -ErrorAction Stop)
            $statuses = @(foreach ($requestedName in $names) {
                $name = ([string]$requestedName).Trim()
                if (-not $name) { throw 'Enter an application name.' }
                $matches = @($inventory |
                    Where-Object { ([string]$_.name).Trim() -eq $name })
                if ($matches.Count -gt 1) { throw "More than one content item is named '$name'. Resolve the duplicate names." }
                $item = if ($matches.Count) {
                    Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters ([ordered]@{ Type = 'ContentItem'; Id = [string]$matches[0].id }) -Assign '$item' -Why "Reads '$name' with its versions to see which builds are already uploaded." -Once "item-$($matches[0].id)"
                    Get-DeployRMetadata -Type ContentItem -Id $matches[0].id -ErrorAction Stop
                } else { $null }
                if ($matches.Count -and ($null -eq $item -or [string]$item.id -ne [string]$matches[0].id)) {
                    throw 'The matching application content item could not be read.'
                }
                # Only completed content versions provide evidence of an uploaded build.
                $builds = @(
                    foreach ($version in @($item.versions | Where-Object { $_.contentSize -gt 0 })) {
                        $pattern = if ($Action -eq 'OfficeStatus') { '\b\d+\.\d+\.\d+\.\d+\b' } else { '\b\d+\.\d+(?:\.\d+){0,2}\b' }
                        foreach ($match in [regex]::Matches([string]$version.description, $pattern)) {
                            $value = ConvertTo-CompanionVersion $match.Value
                            if ($null -eq $value) { continue }
                            if ($Action -eq 'OfficeStatus') { $value }
                            else { [version]::new($value.Major, $value.Minor, [Math]::Max($value.Build, 0), [Math]::Max($value.Revision, 0)) }
                        }
                    }
                )
                $build = $builds | Sort-Object -Descending | Select-Object -First 1
                $tagVersion = $null
                if ($Action -eq 'ApplicationStatus' -and $item) {
                    $itemVersions = @($item.versions)
                    $tagVersion = $itemVersions | Where-Object { [int]$_.versionNo -eq 1 } | Select-Object -First 1
                    if (-not $tagVersion) {
                        $tagVersion = $itemVersions | Where-Object { $_.contentSize -gt 0 } |
                            Sort-Object { [int]$_.versionNo } -Descending | Select-Object -First 1
                    }
                }
                # DeployR returns Unix seconds; keep ISO dates compatible with other client versions.
                $updated = if ($item) { [string]$item.lastModifiedDate } else { '' }
                if ($item.lastModifiedDate -is [datetime] -or $item.lastModifiedDate -is [DateTimeOffset]) {
                    $updated = $item.lastModifiedDate.ToString('o')
                }
                elseif ($updated.Length -gt 0) {
                    $timestamp = 0L
                    if ([long]::TryParse($updated, [Globalization.NumberStyles]::Integer,
                        [Globalization.CultureInfo]::InvariantCulture, [ref]$timestamp)) {
                        $updated = [DateTimeOffset]::FromUnixTimeSeconds($timestamp).ToString('o')
                    }
                }
                @{
                    id = if ($item) { [string]$item.id } else { '' }
                    name = $name
                    lastModifiedDate = $updated
                    uploadedBuild = if ($build) { $build.ToString() } else { '' }
                    itemTags = @(if ($Action -eq 'ApplicationStatus' -and $item) {
                        $item.tags | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) }
                    })
                    versionTags = @(if ($tagVersion) {
                        $tagVersion.tags | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) }
                    })
                }
            })
            $result = if ($Action -eq 'OfficeStatus') { $statuses[0] } else { @{ items = $statuses } }
            $result | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $resultPath -Encoding utf8
            Write-Activity "Application status checked on $server. No server changes made."
        }
        { $_ -in @('EditInventory', 'EditContent') } {
            $server = Get-ServerUrl ([string]$request.server)
            if (-not $PSBoundParameters.ContainsKey('ConnectionPasscode')) { $passcode = [Console]::In.ReadLine() }
            $clientInfo = Get-CompanionClientInfo -ModulePath ([string]$request.modulePath)
            Connect-CompanionServer -Server $server -ModulePath $clientInfo.modulePath -Passcode $passcode
            $passcode = $null
            $result = if ($Action -eq 'EditInventory') {
                @{ targets = @(Get-ContentEditTargets) }
            }
            else {
                Invoke-ContentMetadataEdit -Request $request
            }
            $result | ConvertTo-Json -Depth 30 | Set-Content -LiteralPath $resultPath -Encoding utf8
        }
        { $_ -in @('WinGetCheck', 'WinGetUpload') } {
            $server = Get-ServerUrl ([string]$request.server)
            $clientInfo = Get-CompanionClientInfo -ModulePath ([string]$request.modulePath)
            if (-not $PSBoundParameters.ContainsKey('ConnectionPasscode')) { $passcode = [Console]::In.ReadLine() }
            Connect-CompanionServer -Server $server -ModulePath $clientInfo.modulePath -Passcode $passcode
            $passcode = $null

            $name = ([string]$request.name).Trim()
            $packageId = [string]$request.wingetPackageId
            $applicationVersion = [string]$request.applicationVersion
            $architecture = [string]$request.architecture
            if ($architecture -notin @('x64', 'x86', 'arm64')) { throw 'WinGet architecture must be x64, x86, or arm64.' }
            $state = Get-WinGetPackageState -Name $name -PackageId $packageId -Version $applicationVersion `
                -Architecture $architecture

            if ($Action -eq 'WinGetCheck') {
                @{
                    id = $state.id
                    uploadedBuild = $state.uploadedBuild
                    duplicate = [bool]$state.duplicate
                    identityConflict = [bool]$state.identityConflict
                } | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $resultPath -Encoding utf8
                Write-Activity "Checked WinGet package $packageId $applicationVersion on $server. No server changes made."
                break
            }

            if ($request.createNewVersion -isnot [bool] -or $request.createNewVersion -ne $true) {
                throw 'WinGet uploads always append a new In Development version; createNewVersion must be true.'
            }
            foreach ($field in @('itemTags', 'versionTags')) {
                if (-not $request.PSObject.Properties[$field] -or $null -eq $request.$field -or
                    @($request.$field).Count -ne 0) {
                    throw 'WinGet uploads do not accept item or version tags; both arrays must be empty.'
                }
            }
            if (-not $request.PSObject.Properties['existingId']) {
                throw 'The WinGet upload is missing existingId from the latest WinGetCheck result.'
            }
            if (-not $request.PSObject.Properties['expectedUploadedBuild']) {
                throw 'The WinGet upload is missing expectedUploadedBuild from the latest WinGetCheck result. Recheck the server before uploading.'
            }
            $expectedId = [string]$request.existingId
            if ([string]$state.id -cne $expectedId -or [string]$state.uploadedBuild -cne [string]$request.expectedUploadedBuild) {
                throw 'The WinGet item or uploaded version changed after preflight. Refresh and review the package again; no server changes were made.'
            }
            if ($state.identityConflict) {
                throw 'A content item name or WinGet package identity collision was found. Resolve the duplicate before uploading.'
            }
            if ($state.duplicate) {
                throw "WinGet package $packageId version $applicationVersion is already uploaded. No server changes were made."
            }

            $folder = [string]$request.contentFolder
            $installer = [string]$request.installerFile
            $installCommand = [string]$request.installationCommand
            if (-not [IO.Path]::IsPathFullyQualified($folder) -or
                [string]::IsNullOrWhiteSpace($installer) -or $installer -ne [IO.Path]::GetFileName($installer) -or
                $installer.EndsWith('.') -or $installer.EndsWith(' ') -or
                $installer.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0 -or
                $installer -match '^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\.|$)' -or
                [IO.Path]::GetExtension($installer) -notin @('.exe', '.msi')) {
                throw 'The prepared WinGet installer folder or filename is invalid.'
            }
            $folder = [IO.Path]::GetFullPath($folder)
            $installerPath = [IO.Path]::GetFullPath((Join-Path $folder $installer))
            $folderRoot = $folder.TrimEnd('\') + '\'
            if (-not $installerPath.StartsWith($folderRoot, [StringComparison]::OrdinalIgnoreCase) -or
                -not (Test-Path -LiteralPath $installerPath -PathType Leaf)) {
                throw 'The prepared WinGet installer is missing or outside its folder.'
            }
            $entries = @(Get-Item -LiteralPath $folder -ErrorAction Stop) +
                @(Get-ChildItem -LiteralPath $folder -Recurse -Force -ErrorAction Stop)
            if (@($entries | Where-Object { $_.Attributes -band [IO.FileAttributes]::ReparsePoint }).Count -gt 0) {
                throw 'WinGet content cannot include a symbolic link or junction.'
            }
            $installers = @($entries | Where-Object {
                -not $_.PSIsContainer -and [IO.Path]::GetExtension($_.Name) -in @('.exe', '.msi')
            })
            if ($installers.Count -ne 1 -or
                [IO.Path]::GetFullPath($installers[0].FullName) -cne $installerPath) {
                throw 'The WinGet folder must contain exactly the selected installer and no additional installers.'
            }
            Assert-WinGetInstallerCommand -InstallerFile $installer -InstallationCommand $installCommand
            $expectedHash = [string]$request.sha256
            if ($expectedHash -notmatch '^[A-Fa-f0-9]{64}$') {
                throw 'The WinGet upload requires the verified prepared installer SHA-256 value.'
            }
            Get-Command New-WindowsImage -ErrorAction Stop | Out-Null
            Get-Command Invoke-DeployRRestMethod -ErrorAction Stop | Out-Null
            $imagePath = Join-Path $WorkDirectory 'winget-content.wim'
            try {
                $installerLease = [IO.File]::Open($installerPath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
                try {
                    $actualHash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($installerLease))
                    if ($actualHash -ine $expectedHash) {
                        throw 'The prepared WinGet installer changed after manifest verification. Prepare it again.'
                    }
                    $installerLease.Position = 0
                    Write-Activity "Creating a local WinGet application WIM for $name before any server changes."
                    New-ApplicationContentImage -Folder $folder -Installer $installer -ImagePath $imagePath
                    $installerLease.Position = 0
                    $capturedHash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($installerLease))
                    if ($capturedHash -ine $expectedHash) {
                        throw 'The WinGet installer changed during WIM capture. Prepare it again; no server changes were made.'
                    }
                }
                finally { $installerLease.Dispose() }

                $current = Get-WinGetPackageState -Name $name -PackageId $packageId -Version $applicationVersion `
                    -Architecture $architecture
                if ($current.identityConflict -or $current.duplicate -or
                    [string]$current.id -cne $expectedId -or
                    [string]$current.uploadedBuild -cne [string]$request.expectedUploadedBuild) {
                    throw 'The WinGet item, identity, or uploaded version changed while preparing the content. Refresh and review again; no content was uploaded.'
                }

                $itemDescription = "Generated by DeployR Companion`nWinGet package ID: $packageId"
                if ($current.item) {
                    $item = $current.item
                    $id = [string]$item.id
                }
                else {
                    Write-Activity "Creating folder-type WinGet application '$name' through DeployR."
                    Write-CommandTrace -Command 'New-DeployRContentItem' -Parameters ([ordered]@{
                        Name = $name; Description = $itemDescription; Type = 'Folder'; Purpose = 'Application'; Tags = @()
                    }) -Assign '$item' -Why 'Creates an identity-bound content item for this WinGet package.'
                    $item = New-DeployRContentItem -Name $name -Description $itemDescription -Type Folder `
                        -Purpose Application -Tags @() -ErrorAction Stop
                    $id = [string]$item.id
                    if (-not [guid]::TryParse($id, [ref]([guid]::Empty))) {
                        throw 'DeployR did not return a valid ID for the new WinGet content item.'
                    }
                }

                $expectedVersion = 1
                if ($current.item) {
                    $highest = @($current.item.versions | ForEach-Object { [int]$_.versionNo } | Measure-Object -Maximum).Maximum
                    if ($highest) { $expectedVersion = [int]$highest + 1 }
                }
                $versionDescription = "WinGet version: $applicationVersion"
                $versionTags = @('Windows', $architecture)
                Write-CommandTrace -Command 'New-DeployRContentItemVersion' -Parameters ([ordered]@{
                    ContentItemId = $id; Description = $versionDescription
                    InstallationCommandLine = $installCommand; Tags = $versionTags
                }) -Assign '$version' -Why 'Appends a new version tagged Windows and its architecture, kept In Development.'
                $version = New-DeployRContentItemVersion -ContentItemId $id -Description $versionDescription `
                    -InstallationCommandLine $installCommand -Tags $versionTags -ErrorAction Stop
                $versionNumber = [int]$version.versionNo
                if ($versionNumber -ne $expectedVersion) {
                    throw "DeployR returned version $versionNumber instead of expected version $expectedVersion. No content was uploaded."
                }
                $version.status = 2
                $version.tags = @($versionTags)
                Write-CommandTrace -Command 'Set-DeployRMetadata' -Parameters ([ordered]@{
                    Type = 'ContentItemVersion'; Object = (New-CommandTraceRaw '$version')
                }) -Why 'Sets the new WinGet version to In Development and verifies its platform tags before uploading content.'
                Set-DeployRMetadata -Type ContentItemVersion -Object $version -ErrorAction Stop | Out-Null
                $pendingVersion = Get-DeployRMetadata -Type ContentItemVersion -Id $id -Version $versionNumber -ErrorAction Stop
                if ($null -eq $pendingVersion -or [string]$pendingVersion.status -notin @('2', 'In_Development') -or
                    @(Compare-Object -ReferenceObject $versionTags -DifferenceObject @($pendingVersion.tags) -CaseSensitive:$false).Count -gt 0) {
                    throw 'The new WinGet version could not be verified as In Development with its Windows and architecture tags. No content was uploaded.'
                }
                $upload = @{ files = Get-Item -LiteralPath $imagePath -ErrorAction Stop }
                Write-CommandTrace -Command 'Invoke-DeployRRestMethod' -Parameters ([ordered]@{
                    RelativeUri = "/v1/ContentItem/$id/Versions/$versionNumber/Upload?precompressed=true"
                    Method = 'POST'; Form = (New-CommandTraceRaw "@{ files = Get-Item -LiteralPath $(ConvertTo-CommandTraceValue $imagePath) }")
                }) -Why 'Uploads the WIM as the content of the new WinGet version.'
                Invoke-DeployRRestMethod -RelativeUri "/v1/ContentItem/$id/Versions/$versionNumber/Upload?precompressed=true" `
                    -Method POST -Form $upload -ErrorAction Stop | Out-Null
                $savedVersion = Get-DeployRMetadata -Type ContentItemVersion -Id $id -Version $versionNumber -ErrorAction Stop
                if ($null -eq $savedVersion -or [int]$savedVersion.versionNo -ne $versionNumber -or
                    $savedVersion.contentSize -le 0 -or
                    [string]$savedVersion.description -cne $versionDescription -or
                    [string]$savedVersion.installationCommandLine -cne $installCommand) {
                    throw "WinGet version $versionNumber was uploaded but could not be verified. Check the server before retrying."
                }
                $verified = $savedVersion
                if ($null -eq $verified -or $verified.contentSize -le 0 -or
                    [string]$verified.status -notin @('2', 'In_Development') -or
                    [string]$verified.description -cne $versionDescription -or
                    @(Compare-Object -ReferenceObject $versionTags -DifferenceObject @($verified.tags) -CaseSensitive:$false).Count -gt 0) {
                    throw 'WinGet content uploaded, but the In Development status or Windows/architecture version tags could not be verified.'
                }
                @{ id = $id; version = $versionNumber; uploadedBuild = $applicationVersion; status = 'In Development' } |
                    ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $resultPath -Encoding utf8
                Write-Activity "WinGet content uploaded and verified: $id version $versionNumber (In Development)."
            }
            finally {
                if (Test-Path -LiteralPath $imagePath) {
                    try { Remove-Item -LiteralPath $imagePath -Force -ErrorAction Stop }
                    catch { Write-Activity "Could not remove temporary WinGet image $imagePath." }
                }
            }
        }
        { $_ -in @('OfficeCheck', 'OfficeUpload', 'ApplicationCheck', 'ApplicationUpload', 'StifleRClientCheck', 'StifleRClientUpload') } {
            $isOffice = $Action -in @('OfficeCheck', 'OfficeUpload')
            $stifleRClient = $Action -in @('StifleRClientCheck', 'StifleRClientUpload')
            if ($stifleRClient) {
                . (Join-Path $PSScriptRoot 'CompanionProductUpdates.ps1')
                . (Join-Path $PSScriptRoot 'CompanionStifleRClient.ps1')
                Assert-TwoPintLocalServer ([string]$request.server)
            }
            $server = Get-ServerUrl ([string]$request.server)
            $clientInfo = Get-CompanionClientInfo -ModulePath ([string]$request.modulePath)
            if (-not $PSBoundParameters.ContainsKey('ConnectionPasscode')) { $passcode = [Console]::In.ReadLine() }
            Connect-CompanionServer -Server $server -ModulePath $clientInfo.modulePath -Passcode $passcode
            $passcode = $null
            $name = ([string]$request.name).Trim()
            if ($null -ne $request.scheduled -and $request.scheduled -isnot [bool]) { throw 'Scheduled mode must be true or false.' }
            $scheduled = $request.scheduled -eq $true
            $targetStatus = 2
            $targetStatusName = 'In Development'
            if (($scheduled -or $stifleRClient) -and $null -ne $request.versionStatus) {
                if ($request.versionStatus -isnot [string] -or $request.versionStatus -cnotin @('Active', 'In Development')) {
                    throw 'Scheduled uploaded version status must be Active or In Development.'
                }
                $targetStatusName = $request.versionStatus
                if ($targetStatusName -eq 'Active') { $targetStatus = 0 }
            }
            $expectedStatusValues = if ($targetStatus -eq 0) { @('0', 'Active') } else { @('2', 'In_Development') }
            if ($scheduled) {
                if (-not [guid]::TryParse([string]$request.existingId, [ref]([guid]::Empty))) { throw 'Scheduled updates require an existing content item GUID.' }
                if ([string]$request.architecture -notin @('x64', 'x86', 'arm64') -or
                    [string]$request.language -notin @('', 'en-US', 'de', 'fr', 'es-ES')) { throw 'Invalid scheduled architecture or language.' }
                Get-Command New-WindowsImage -ErrorAction Stop | Out-Null
                Get-Command Invoke-DeployRRestMethod -ErrorAction Stop | Out-Null
                $existing = Get-DeployRMetadata -Type ContentItem -Id ([string]$request.existingId) -ErrorAction Stop
                if ($null -eq $existing -or [string]$existing.id -ne [string]$request.existingId -or
                    [string]$existing.contentItemType -notin @('1', 'Folder') -or
                    [string]$existing.contentItemPurpose -notin @('1', 'Application')) {
                    throw 'The scheduled content item is missing or is no longer a folder-type Application. No replacement will be created.'
                }
                $uploadedBuild = Get-UploadedApplicationBuild -Item $existing -Architecture ([string]$request.architecture) -Language ([string]$request.language)
                if (-not $uploadedBuild) {
                    throw "No completed version matches the selected architecture/language for '$name'. Verify the version has its architecture tag and, for localized apps, a language-code tag (for example en-US)."
                }
            }
            else {
                $existing = Get-ApplicationContentMatch -Name $name
                # Compare against builds of the selected architecture/language so switching either one is not
                # reported as already uploaded. Callers that send neither keep the any-build comparison.
                $architecture = [string]$request.architecture
                $language = [string]$request.language
                if ($architecture -notin @('', 'x64', 'x86', 'arm64') -or $language -notin @('', 'en-US', 'de', 'fr', 'es-ES')) {
                    throw 'Invalid application architecture or language.'
                }
                $uploadedBuild = if ($isOffice) { Get-UploadedOfficeItemBuild -Item $existing }
                    else { Get-UploadedApplicationBuild -Item $existing -Architecture $architecture -Language $language -IncludeUntagged }
            }
            if ($stifleRClient) {
                $stifleRState = Get-StifleRContentState $existing
                $uploadedBuild = if ($stifleRState.uploadedBuild) { ConvertTo-CompanionVersion ([string]$stifleRState.uploadedBuild) } else { $null }
            }
            if ($Action -eq 'StifleRClientCheck') {
                $stifleRState | ConvertTo-Json | Set-Content -LiteralPath $resultPath -Encoding utf8
            }
            elseif ($Action -in @('OfficeCheck', 'ApplicationCheck')) {
                @{ id = if ($existing) { [string]$existing.id } else { '' }; name = $name
                    uploadedBuild = if ($uploadedBuild) { $uploadedBuild.ToString() } else { '' } } |
                    ConvertTo-Json | Set-Content -LiteralPath $resultPath -Encoding utf8
                Write-Activity "Application content checked through DeployR: $name. No server changes made."
            }
            else {
                $expectedId = [string]$request.existingId
                $currentId = if ($existing) { [string]$existing.id } else { '' }
                if ($expectedId -ne $currentId) { throw 'The matching content item changed since confirmation. Review the application again.' }
                $folder = [string]$request.contentFolder
                if ($isOffice) {
                    $installer = 'setup.exe'
                    if (-not [IO.Path]::IsPathFullyQualified($folder) -or
                        -not (Test-Path -LiteralPath (Join-Path $folder $installer) -PathType Leaf) -or
                        -not (Test-Path -LiteralPath (Join-Path $folder 'configuration.xml') -PathType Leaf) -or
                        -not (Test-Path -LiteralPath (Join-Path $folder 'Office') -PathType Container)) {
                        throw 'The prepared Office folder is incomplete.'
                    }
                    $builds = @(Get-ChildItem -LiteralPath (Join-Path $folder 'Office\Data') -Directory -ErrorAction Stop |
                        Where-Object { $_.Name -match '^\d+\.\d+\.\d+\.\d+$' -and
                            $null -ne (ConvertTo-CompanionVersion $_.Name) -and
                            @(Get-ChildItem -LiteralPath $_.FullName -File -Recurse).Count -gt 0 } |
                        Select-Object -ExpandProperty Name | Sort-Object { [version]$_ } -Unique)
                    if ($builds.Count -eq 0) { throw 'No downloaded Office build could be identified in Office\Data.' }
                    $downloadedBuild = [version]$builds[-1]
                    $xmlSettings = [Xml.XmlReaderSettings]::new()
                    $xmlSettings.DtdProcessing = [Xml.DtdProcessing]::Prohibit
                    $xmlSettings.XmlResolver = $null
                    $reader = [Xml.XmlReader]::Create((Join-Path $folder 'configuration.xml'), $xmlSettings)
                    try {
                        $configuration = [Xml.XmlDocument]::new()
                        $configuration.Load($reader)
                    }
                    finally { $reader.Dispose() }
                    $add = $configuration.SelectSingleNode('/Configuration/Add')
                    if ($null -eq $add) { throw 'The downloaded Office configuration has no Add element.' }
                    $architecture = $add.GetAttribute('OfficeClientEdition')
                    if ($architecture -notin @('32', '64')) { throw 'Office configuration must specify 32-bit or 64-bit architecture for tagging.' }
                    $languages = @($add.SelectNodes('Product/Language') | ForEach-Object { $_.GetAttribute('ID') } | Sort-Object -Unique)
                    if ($languages.Count -eq 0 -or @($languages | Where-Object { $_ -notmatch '^[a-zA-Z]{2,3}-[a-zA-Z0-9-]+$' }).Count -gt 0) {
                        throw 'Office configuration must specify explicit language IDs for tagging.'
                    }
                    $platformTags = @('Windows', $(if ($architecture -eq '64') { 'x64' } else { 'x86' })) + $languages
                    $versionDescription = "Offline Office installation - build $($builds -join ', ')"
                    $itemDescription = $versionDescription
                    $installCommand = 'setup.exe /configure configuration.xml'
                }
                else {
                    $installer = [string]$request.installerFile
                    if (-not [IO.Path]::IsPathFullyQualified($folder) -or
                        $installer -ne [IO.Path]::GetFileName($installer) -or
                        [IO.Path]::GetExtension($installer) -notin @('.exe', '.msi') -or
                        -not (Test-Path -LiteralPath (Join-Path $folder $installer) -PathType Leaf)) {
                        throw 'The prepared application installer folder is incomplete.'
                    }
                    $versionText = [string]$request.applicationVersion
                    if ($versionText -notmatch '^\d+\.\d+(?:\.\d+){0,2}$') { throw 'Invalid application version.' }
                    $value = [version]$versionText
                    $downloadedBuild = [version]::new($value.Major, $value.Minor, [Math]::Max($value.Build, 0), [Math]::Max($value.Revision, 0))
                    $installCommand = [string]$request.installationCommand
                    if ([string]::IsNullOrWhiteSpace($installCommand)) { throw 'Enter an application installation command.' }
                    if ([string]$request.architecture -notin @('x64', 'x86', 'arm64')) { throw 'Invalid application architecture.' }
                    $platformTags = @('Windows', [string]$request.architecture)
                    if ([string]$request.language) {
                        if ([string]$request.language -notin @('en-US', 'de', 'fr', 'es-ES')) { throw 'Invalid application language.' }
                        $platformTags += [string]$request.language
                    }
                    $itemDescription = 'Generated by DeployR Companion'
                    $versionDescription = $versionText
                }
                if ($stifleRClient -and $uploadedBuild -and $downloadedBuild -lt $uploadedBuild) {
                    throw 'The prepared StifleR Client is older than the uploaded client. No content was changed.'
                }
                if (-not $stifleRClient -and $uploadedBuild -and $downloadedBuild -le $uploadedBuild) {
                    Write-Activity "Application version $versionText is not newer than $uploadedBuild. No server changes made."
                    @{ id = $currentId; skipped = $true; contentFolder = $folder } |
                        ConvertTo-Json | Set-Content -LiteralPath $resultPath -Encoding utf8
                    break
                }
                foreach ($field in @('itemTags', 'versionTags')) {
                    if ($null -ne $request.$field -and @($request.$field | Where-Object { $_ -isnot [string] }).Count -gt 0) {
                        throw 'Application tags must be text values.'
                    }
                }
                if ($null -ne $request.createNewVersion -and $request.createNewVersion -isnot [bool]) {
                    throw 'Create new version must be true or false.'
                }
                $itemTags = @(ConvertTo-ApplicationTags -Tags ($platformTags + @($request.itemTags)))
                $versionTags = @(ConvertTo-ApplicationTags -Tags ($platformTags + @($request.versionTags)))
                if ($isOffice) {
                    $itemTags = @($platformTags + @($request.itemTags) | Where-Object { $_ } | Sort-Object -Unique)
                    $versionTags = @($platformTags + @($request.versionTags) | Where-Object { $_ } | Sort-Object -Unique)
                }
                if ($isOffice -and $existing) {
                    $itemTags = @($platformTags + @($request.itemTags) + @($existing.tags) | Where-Object { $_ } | Sort-Object -Unique)
                    if (-not $request.createNewVersion) {
                        $priorVersion = @($existing.versions | Where-Object { [int]$_.versionNo -eq 1 } | Select-Object -First 1)
                        if ($priorVersion.Count -eq 0 -and @($existing.versions).Count -gt 0) {
                            throw 'Version 1 is missing; select a new version instead. No content was changed.'
                        }
                        if ($priorVersion.Count -eq 1) {
                            $versionTags = @($platformTags + @($request.versionTags) + @($priorVersion[0].tags) | Where-Object { $_ } | Sort-Object -Unique)
                        }
                    }
                }
                if ($scheduled -or $stifleRClient) {
                    if ($null -eq $request.createNewVersion) { throw 'Scheduled updates require an explicit Append or Overwrite choice.' }
                    $previousVersion = $existing.versions | Where-Object {
                        $_.contentSize -gt 0 -and ($stifleRClient -or [string]$request.architecture -in @($_.tags)) -and
                        (Test-ApplicationLanguageTag -Tags @($_.tags) -Language ([string]$request.language))
                    } | Sort-Object { [int]$_.versionNo } -Descending | Select-Object -First 1
                    $itemTags = @(ConvertTo-ApplicationTags -Tags ($platformTags + @($existing.tags)))
                    $versionTags = @(ConvertTo-ApplicationTags -Tags ($platformTags + @($previousVersion.tags)))
                }
                $imagePath = Join-Path $WorkDirectory 'application-content.wim'
                $clientLeases = [Collections.Generic.List[IO.FileStream]]::new()
                try {
                    if ($stifleRClient) {
                        foreach ($file in @('StifleR-ClientApp-x64.msi', 'StifleRClient.2psImport')) {
                            $clientLeases.Add([IO.File]::Open((Join-Path $folder $file), 'Open', 'Read', 'Read'))
                        }
                        Assert-StifleRPreparedContent $request
                        if ($stifleRState.latestVersion -ne $request.expectedVersion) { throw 'The content version changed. Refresh and review again.' }
                    }
                    # Prepare the WIM before changing server metadata, so local capture failures leave no partial item/version.
                    Write-Activity "Creating a local application WIM for $name before any server changes."
                    $officeSnapshot = if ($isOffice -and $existing) { $existing | ConvertTo-Json -Depth 30 -Compress } else { '' }
                    New-ApplicationContentImage -Folder $folder -Installer $installer -ImagePath $imagePath
                    if ($isOffice) {
                        $current = Get-ApplicationContentMatch -Name $name
                        $currentSnapshot = if ($current) { $current | ConvertTo-Json -Depth 30 -Compress } else { '' }
                        if ($officeSnapshot -cne $currentSnapshot) {
                            throw 'The Office content item changed during preparation. Review it again; no content was uploaded.'
                        }
                    }
                    if (-not $existing) {
                        Write-Activity "Creating folder-type application '$name' through DeployR."
                        Write-CommandTrace -Command 'New-DeployRContentItem' -Parameters ([ordered]@{ Name = $name; Description = $itemDescription; Type = 'Folder'; Purpose = 'Application'; Tags = $itemTags }) -Assign '$existing' -Why 'Creates the content item that will hold the application versions.'
                        $existing = New-DeployRContentItem -Name $name -Description $itemDescription -Type Folder -Purpose Application -Tags $itemTags -ErrorAction Stop
                        if (-not $existing.id) { throw 'The server did not return the new content item ID. Check the server before retrying.' }
                    }
                    $id = [string]$existing.id
                    if (-not [guid]::TryParse($id, [ref]([guid]::Empty))) { throw 'The server returned an invalid content item ID.' }
                    if ($scheduled -or $stifleRClient) {
                        Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters ([ordered]@{ Type = 'ContentItem'; Id = $id }) -Assign '$existing' -Why 'Reads the item again to make sure it did not change while the content was prepared.' -Once "reread-$id"
                        $existing = Get-DeployRMetadata -Type ContentItem -Id $id -ErrorAction Stop
                        if ($null -eq $existing -or [string]$existing.id -ne $id -or
                            [string]$existing.contentItemType -notin @('1', 'Folder') -or
                            [string]$existing.contentItemPurpose -notin @('1', 'Application')) {
                            throw 'The scheduled content item changed during preparation. No content was uploaded.'
                        }
                        if ($stifleRClient -and (Get-StifleRContentState $existing).latestVersion -ne $request.expectedVersion) {
                            throw 'The content version changed during preparation. No content was uploaded.'
                        }
                    }
                    $versionOne = @($existing.versions | Where-Object { [int]$_.versionNo -eq 1 } | Select-Object -First 1)
                    $replacement = @(if ($stifleRClient) {
                        @($existing.versions | Sort-Object { [int]$_.versionNo } -Descending | Select-Object -First 1)
                    } elseif ($scheduled) { @($existing.versions) } else { $versionOne })
                    $highestVersion = @($existing.versions | ForEach-Object { [int]$_.versionNo } | Measure-Object -Maximum).Maximum
                    $expectedVersion = if ($highestVersion) { $highestVersion + 1 } else { 1 }
                    if ($request.createNewVersion -or @($replacement).Count -ne 1) {
                        if ($scheduled -and -not $request.createNewVersion) {
                            Write-Activity "Overwrite requested, but $(@($replacement).Count) content versions exist. Appending a new version instead."
                        }
                        Write-CommandTrace -Command 'New-DeployRContentItemVersion' -Parameters ([ordered]@{ ContentItemId = $id; Description = $versionDescription; InstallationCommandLine = $installCommand; Tags = $versionTags }) -Assign '$version' -Why 'Adds a new version to the content item.'
                        $version = New-DeployRContentItemVersion -ContentItemId $id -Description $versionDescription `
                            -InstallationCommandLine $installCommand -Tags $versionTags -ErrorAction Stop
                        $versionNumber = [int]$version.versionNo
                        if ($versionNumber -ne $expectedVersion) {
                            throw "The server returned unexpected version $versionNumber; expected $expectedVersion. No content was uploaded."
                        }
                    }
                    else {
                        $versionNumber = [int]@($replacement)[0].versionNo
                        if ($versionNumber -le 0) { throw 'The replacement content version number is invalid. No content was uploaded.' }
                        Write-Activity "Overwriting DeployR content version $versionNumber. Existing references will use the new content; its status will be $targetStatusName."
                    }
                    $upload = @{ files = Get-Item -LiteralPath $imagePath -ErrorAction Stop }
                    Write-CommandTrace -Command 'Invoke-DeployRRestMethod' -Parameters ([ordered]@{ RelativeUri = "/v1/ContentItem/$id/Versions/$versionNumber/Upload?precompressed=true"; Method = 'POST'; Form = (New-CommandTraceRaw "@{ files = Get-Item -LiteralPath $(ConvertTo-CommandTraceValue $imagePath) }") }) -Why 'Uploads the WIM as the content of this version.'
                    Invoke-DeployRRestMethod -RelativeUri "/v1/ContentItem/$id/Versions/$versionNumber/Upload?precompressed=true" `
                        -Method POST -Form $upload -ErrorAction Stop | Out-Null
                    Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters ([ordered]@{ Type = 'ContentItemVersion'; Id = $id; Version = $versionNumber }) -Assign '$version' -Why 'Reads the version back to confirm the upload.'
                    $version = Get-DeployRMetadata -Type ContentItemVersion -Id $id -Version $versionNumber -ErrorAction Stop
                    if ($null -eq $version) { throw "The uploaded version $versionNumber could not be read back." }
                    if ([int]$version.versionNo -ne $versionNumber -or $version.contentSize -le 0) {
                        throw "The uploaded version $versionNumber does not have confirmed content. The requested status was not applied."
                    }
                    $version.description = $versionDescription
                    $version.status = $targetStatus
                    $version.installationCommandLine = $installCommand
                    $version.tags = @($versionTags)
                    Write-CommandTrace -Note "Set the version's description, status, install command and tags (status $targetStatusName) on `$version, then save it."
                    Write-CommandTrace -Command 'Set-DeployRMetadata' -Parameters ([ordered]@{ Type = 'ContentItemVersion'; Object = (New-CommandTraceRaw '$version') }) -Why 'Saves the version metadata.'
                    Set-DeployRMetadata -Type ContentItemVersion -Object $version -ErrorAction Stop | Out-Null
                    $item = Get-DeployRMetadata -Type ContentItem -Id $id -ErrorAction Stop
                    if ($null -eq $item) { throw "The uploaded content item $id could not be read back." }
                    $item.description = $itemDescription
                    $item.tags = @($itemTags)
                    Write-CommandTrace -Note "Set the item's description and tags on `$item, then save it."
                    Write-CommandTrace -Command 'Set-DeployRMetadata' -Parameters ([ordered]@{ Type = 'ContentItem'; Object = (New-CommandTraceRaw '$item') }) -Why 'Saves the content item metadata.'
                    Set-DeployRMetadata -Type ContentItem -Object $item -ErrorAction Stop | Out-Null
                    $savedItem = Get-DeployRMetadata -Type ContentItem -Id $id -ErrorAction Stop
                    $savedVersion = Get-DeployRMetadata -Type ContentItemVersion -Id $id -Version $versionNumber -ErrorAction Stop
                    if ($null -eq $savedItem -or $savedItem.description -ne $itemDescription -or
                        $null -eq $savedVersion -or [int]$savedVersion.versionNo -ne $versionNumber -or
                        $savedVersion.contentSize -le 0 -or $savedVersion.description -ne $versionDescription -or
                        [string]$savedVersion.installationCommandLine -ne $installCommand -or
                        [string]$savedVersion.status -notin $expectedStatusValues) {
                        throw "Application content uploaded, but the build description, content, or requested status '$targetStatusName' could not be verified."
                    }
                    $savedItemTags = @($savedItem.tags | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } | Sort-Object -Unique)
                    $savedVersionTags = @($savedVersion.tags | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } | Sort-Object -Unique)
                    if (@(Compare-Object -ReferenceObject $itemTags -DifferenceObject $savedItemTags).Count -gt 0 -or
                        @(Compare-Object -ReferenceObject $versionTags -DifferenceObject $savedVersionTags).Count -gt 0) {
                        throw 'Application content uploaded, but the item/version tag sets could not be verified.'
                    }
                    @{ id = $id; version = $versionNumber; contentFolder = $folder; status = $targetStatusName } |
                        ConvertTo-Json | Set-Content -LiteralPath $resultPath -Encoding utf8
                    Write-Activity "Application content uploaded and verified through DeployR: $id version $versionNumber ($targetStatusName)."
                }
                finally {
                    foreach ($lease in $clientLeases) { $lease.Dispose() }
                    # A locked temporary image (for example, antivirus) must not turn a verified upload into a failure or hide the real error.
                    if (Test-Path -LiteralPath $imagePath) {
                        try { Remove-Item -LiteralPath $imagePath -Force -ErrorAction Stop }
                        catch { Write-Activity "Could not remove the temporary image $imagePath. Delete it manually. $($_.Exception.Message)" }
                    }
                }
            }
        }
        'DashboardApplicationUpload' {
            $dashboard = Get-DashboardBaseUrl ([string]$request.dashboardUrl)
            if ($null -eq $DashboardCredential) { throw 'Enter StifleR Dashboard credentials to continue.' }
            $name = ([string]$request.name).Trim()
            $existing = Get-OfficeContentMatch -Name $name -BaseUrl $dashboard
            $uploadedBuild = if ($existing) { Get-UploadedOfficeBuild -BaseUrl $dashboard -Id ([string]$existing.id) -Application } else { $null }
            $expectedId = [string]$request.existingId
            $currentId = if ($existing) { [string]$existing.id } else { '' }
            if ($expectedId -ne $currentId) { throw 'The matching content item changed since confirmation. Review the application again.' }
            $folder = [string]$request.contentFolder
            $installer = [string]$request.installerFile
            if (-not [IO.Path]::IsPathFullyQualified($folder) -or
                $installer -ne [IO.Path]::GetFileName($installer) -or
                [IO.Path]::GetExtension($installer) -notin @('.exe', '.msi') -or
                -not (Test-Path -LiteralPath (Join-Path $folder $installer) -PathType Leaf)) {
                throw 'The prepared application installer folder is incomplete.'
            }
            $versionText = [string]$request.applicationVersion
            if ($versionText -notmatch '^\d+\.\d+(?:\.\d+){0,2}$') { throw 'Invalid application version.' }
            $value = [version]$versionText
            $downloadedBuild = [version]::new($value.Major, $value.Minor, [Math]::Max($value.Build, 0), [Math]::Max($value.Revision, 0))
            if ($uploadedBuild -and $downloadedBuild -le $uploadedBuild) {
                Write-Activity "Application version $versionText is not newer than $uploadedBuild. No server changes made."
                @{ id = $currentId; skipped = $true; contentFolder = $folder } |
                    ConvertTo-Json | Set-Content -LiteralPath $resultPath -Encoding utf8
                break
            }
            $installCommand = [string]$request.installationCommand
            if ([string]::IsNullOrWhiteSpace($installCommand)) { throw 'Enter an application installation command.' }
            if ([string]$request.architecture -notin @('x64', 'x86', 'arm64')) { throw 'Invalid application architecture.' }
            $officeTags = @('Windows', [string]$request.architecture)
            if ([string]$request.language) {
                if ([string]$request.language -notin @('en-US', 'de', 'fr', 'es-ES')) { throw 'Invalid application language.' }
                $officeTags += [string]$request.language
            }
            $itemDescription = 'Generated by DeployR Companion'
            $versionDescription = $versionText
            foreach ($field in @('itemTags', 'versionTags')) {
                if ($null -ne $request.$field -and @($request.$field | Where-Object { $_ -isnot [string] }).Count -gt 0) {
                    throw 'Application tags must be text values.'
                }
            }
            $itemTags = @($officeTags) + @($request.itemTags | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
            $versionTags = @($officeTags) + @($request.versionTags | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
            $itemTags = @(ConvertTo-ApplicationTags -Tags $itemTags)
            $versionTags = @(ConvertTo-ApplicationTags -Tags $versionTags)
            if ($null -ne $request.createNewVersion -and $request.createNewVersion -isnot [bool]) {
                throw 'Create new version must be true or false.'
            }
            if (-not $existing) {
                Write-Activity "Creating folder-type application '$name'."
                $body = @{ name = $name; contentItemType = 1; contentItemPurpose = 1; tags = @(); flags = 0 } | ConvertTo-Json -Compress
                $existing = Invoke-DashboardRequest -Uri "$dashboard/api/content-items" -Method POST -Body $body
                if (-not $existing.id) { throw 'The server did not return the new content item ID. Check the server before retrying.' }
            }
            $id = [string]$existing.id
            if (-not [guid]::TryParse($id, [ref]([guid]::Empty))) { throw 'The server returned an invalid content item ID.' }
            $version = $null
            if (-not $request.createNewVersion) {
                try { $version = Invoke-DashboardRequest -Uri "$dashboard/api/content-items/$id/versions/1" }
                catch {
                    if ((Get-HttpStatusCode $_.Exception) -ne 404) { throw }
                }
            }
            if ($null -eq $version) {
                Write-Activity "Creating an in-development version for content item $id."
                $body = @{ contentItemId = $id; status = 2; installationCommandLine = $installCommand
                    description = $versionDescription; tags = @() } | ConvertTo-Json -Compress
                $version = Invoke-DashboardRequest -Uri "$dashboard/api/content-items/versions" -Method POST -Body $body
            }
            else {
                if ([int]$version.versionNo -ne 1) { throw 'The dashboard returned an unexpected version for the version 1 overwrite.' }
                Write-Activity "Replacing version 1 content for $id. Other versions will not be changed."
            }
            if ([int]$version.versionNo -le 0) { throw "The server did not return a version number for $id. Check the server before retrying." }
            if (-not $request.createNewVersion -and [int]$version.versionNo -ne 1) {
                throw 'The server created a version other than 1. No content was uploaded; review the item before retrying.'
            }
            $endpoint = "$dashboard/api/content-items/$id/versions/$([int]$version.versionNo)"
            Write-Activity "Uploading application content to $id version $($version.versionNo). The item/version will remain if upload fails."
            Send-OfficeFolder -Folder $folder -Endpoint $endpoint
            $uploaded = Invoke-DashboardRequest -Uri $endpoint
            if ([int]$uploaded.versionNo -ne [int]$version.versionNo -or $uploaded.contentSize -le 0) {
                throw "Upload could not be verified for $id version $($version.versionNo). Check the server before retrying."
            }
            $uploaded.description = $versionDescription
            $uploaded.status = 2
            $uploaded.installationCommandLine = $installCommand
            $uploaded.tags = @(@($uploaded.tags) + $versionTags | Where-Object { $_ } | Sort-Object -Unique)
            $uploaded.tags = @(ConvertTo-ApplicationTags -Tags $uploaded.tags)
            Invoke-DashboardRequest -Uri "$dashboard/api/content-items/versions" -Method PUT -Body ($uploaded | ConvertTo-Json -Depth 30 -Compress) | Out-Null
            $item = Invoke-DashboardRequest -Uri "$dashboard/api/content-items/$id"
            $item.description = $itemDescription
            $item.tags = @(@($item.tags) + $itemTags | Where-Object { $_ } | Sort-Object -Unique)
            $item.tags = @(ConvertTo-ApplicationTags -Tags $item.tags)
            Invoke-DashboardRequest -Uri "$dashboard/api/content-items" -Method PUT -Body ($item | ConvertTo-Json -Depth 30 -Compress) | Out-Null
            $savedItem = Invoke-DashboardRequest -Uri "$dashboard/api/content-items/$id"
            $savedVersion = Invoke-DashboardRequest -Uri $endpoint
            if ($savedItem.description -ne $itemDescription -or $savedVersion.description -ne $versionDescription -or [int]$savedVersion.status -ne 2 -or $savedVersion.installationCommandLine -ne $installCommand) {
                throw 'Application content uploaded, but the build description or version status could not be verified.'
            }
            if (@($itemTags | Where-Object { $_ -notin $savedItem.tags }).Count -gt 0 -or
                @($versionTags | Where-Object { $_ -notin $savedVersion.tags }).Count -gt 0) {
                throw 'Application content uploaded, but the item/version tags could not be verified.'
            }
            @{ id = $id; version = $version.versionNo; contentFolder = $folder } |
                ConvertTo-Json | Set-Content -LiteralPath $resultPath -Encoding utf8
            Write-Activity "Application content uploaded and verified: $id version $($version.versionNo)."
        }
        { $_ -in @('TaskSequenceRefreshScan', 'TaskSequenceRefreshApply') } {
            . (Join-Path $PSScriptRoot 'CompanionTaskSequenceRefresh.ps1')
            $server = Get-ServerUrl ([string]$request.server)
            if (-not $PSBoundParameters.ContainsKey('ConnectionPasscode')) { $passcode = [Console]::In.ReadLine() }
            $clientInfo = Get-CompanionClientInfo -ModulePath ([string]$request.modulePath)
            $manifest = Get-Content -LiteralPath ([string]$request.manifestPath) -Raw | ConvertFrom-Json
            $catalogIds = @($manifest.stepDefinitions | ForEach-Object { [string]$_.id })
            Connect-CompanionServer -Server $server -ModulePath $clientInfo.modulePath -Passcode $passcode
            $passcode = $null
            # Apply scans again so it never writes from a stale view; the fingerprint proves nothing moved since the review.
            $plan = Get-TaskSequenceRefreshPlan $catalogIds
            if ($Action -eq 'TaskSequenceRefreshScan') {
                ConvertTo-TaskSequenceRefreshResult $plan | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $resultPath -Encoding utf8
                $count = @($plan.sequences).Count
                Write-Activity "Refresh scan finished: $count task sequence(s) have steps to refresh."
            }
            else {
                if ($request.confirmed -ne $true) { throw 'Explicit refresh confirmation is required.' }
                $backupRoot = [string]$request.backupRoot
                if ([string]::IsNullOrWhiteSpace($backupRoot) -or -not [IO.Path]::IsPathFullyQualified($backupRoot)) { throw 'A full backup folder path is required.' }
                $result = Invoke-TaskSequenceRefresh $plan ([string]$request.fingerprint) $backupRoot
                $result | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $resultPath -Encoding utf8
                Write-Activity "Refresh finished: $($result.updated) updated, $($result.failed) failed, $($result.skipped) skipped."
            }
        }
        { $_ -in @('Preflight', 'Import') } {
            $server = Get-ServerUrl ([string]$request.server)
            if (-not $PSBoundParameters.ContainsKey('ConnectionPasscode')) { $passcode = [Console]::In.ReadLine() }
            $module = [string]$request.modulePath
            if (-not (Test-Path -LiteralPath $module -PathType Leaf) -and -not (Test-Path -LiteralPath $module -PathType Container)) {
                throw "DeployR.Utility was not found at '$module'. Set the module path or use Download client."
            }
            $clientInfo = Get-CompanionClientInfo -ModulePath $module
            if ($request.planId) {
                $plan = $Session.importPlan
                if ($null -eq $plan -or $plan.planId -ne $request.planId -or $plan.server -ne $server -or $plan.modulePath -ne $clientInfo.modulePath) {
                    throw 'The import scan is no longer available for this connection. Scan the selection again.'
                }
                $downloadRoot = $plan.downloadRoot
            }
            else {
                $selectedIds = @($request.ids | ForEach-Object { [string]$_ })
                if ($selectedIds.Count -eq 0) { throw 'Select at least one step definition.' }
                $manifest = Get-Content -LiteralPath ([string]$request.manifestPath) -Raw | ConvertFrom-Json
                $definitions = @($manifest.stepDefinitions | Where-Object { [string]$_.id -in $selectedIds })
                if ($definitions.Count -ne $selectedIds.Count) { throw 'The selection does not match the saved catalog. Refresh and retry.' }
                $script:catalogRef = if ($manifest.PSObject.Properties['sourceCommit'] -and [string]$manifest.sourceCommit -match '^[0-9a-f]{40}$') { [string]$manifest.sourceCommit } else { 'main' }
                Write-Activity "Downloading catalog files from $(if ($script:catalogRef -eq 'main') { 'the main branch' } else { "commit $($script:catalogRef)" })."
                $sourceRoot = [string]$request.contentSourceRoot
                if ($sourceRoot -and (-not [IO.Path]::IsPathFullyQualified($sourceRoot) -or -not (Test-Path -LiteralPath $sourceRoot -PathType Container))) {
                    throw "The SourceRepo content folder '$sourceRoot' is not available."
                }
                $contentItems = @{}
                foreach ($definition in $definitions) {
                    $id = [guid]::Empty
                    if (-not [guid]::TryParse([string]$definition.id, [ref]$id)) { throw 'Invalid step-definition ID.' }
                    $stepPath = Get-SafePath ([string]$definition.jsonFile)
                    if (-not $stepPath.StartsWith('StepDefJSONs/', [StringComparison]::OrdinalIgnoreCase)) { throw 'Invalid step-definition path.' }
                    foreach ($reference in @($definition.referencedContentItems | Where-Object { $_ })) {
                        $contentId = [string]$reference.id
                        if (-not [guid]::TryParse($contentId, [ref]$id)) { throw 'Invalid content-item ID.' }
                        $folder = Get-SafePath ([string]$reference.contentFolder)
                        $metadata = Get-SafePath ([string]$reference.metadataFile)
                        $parts = $folder -split '/'
                        $metadataParts = $metadata -split '/'
                        if ($parts.Count -notin @(2, 3) -or $parts[0] -ne 'StepDefRefContent' -or $parts[-1] -ne $contentId -or
                            $metadataParts.Count -ne $parts.Count -or
                            ($metadataParts[0..($metadataParts.Count - 2)] -join '/') -ne ($parts[0..($parts.Count - 2)] -join '/') -or
                            -not $metadataParts[-1].EndsWith('.json', [StringComparison]::OrdinalIgnoreCase)) {
                            throw "Invalid content paths for '$contentId'."
                        }
                        if ($contentItems.ContainsKey($contentId) -and
                            ($contentItems[$contentId].contentFolder -ne $folder -or $contentItems[$contentId].metadataFile -ne $metadata)) {
                            throw "Conflicting content paths for '$contentId'."
                        }
                        $contentItems[$contentId] = $reference
                    }
                }
                $downloadRoot = Join-Path ([string]$request.downloadPath) ("CompanionImport-{0}-{1}" -f (Get-Date -Format 'yyyyMMdd-HHmmss'), [guid]::NewGuid().ToString('N').Substring(0, 8))
                New-Item -ItemType Directory -Path $downloadRoot -ErrorAction Stop | Out-Null
                foreach ($definition in $definitions) {
                    $path = Save-CompanionFile -RelativePath ([string]$definition.jsonFile) -Root $downloadRoot
                    $json = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
                    if ([string]$json.id -ne [string]$definition.id) { throw "Step-definition ID mismatch in '$path'." }
                }
                foreach ($contentId in $contentItems.Keys) {
                    $reference = $contentItems[$contentId]
                    $path = Save-CompanionFile -RelativePath ([string]$reference.metadataFile) -Root $downloadRoot
                    $json = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
                    if ([string]$json.id -ne $contentId) { throw "Content-item ID mismatch in '$path'." }
                    $repoPath = "StepDefinitions/$($reference.contentFolder)"
                    Save-ContentDirectory -RepositoryPath $repoPath -ContentRoot $repoPath -DestinationRoot $downloadRoot
                }
            }
            Connect-CompanionServer -Server $server -ModulePath $clientInfo.modulePath -Passcode $passcode
            $passcode = $null
            Write-Activity 'Scanning the server for matching GUIDs and names.'
            $inventory = @{
                StepDefinition = @($Session.stepDefinitions)
                ContentItem = @(Get-DeployRMetadata -Type ContentItem -ErrorAction Stop | Where-Object { $_ })
            }
            if (-not $request.planId) {
                # A stale catalog can omit the content a step defaults to; stop before the step is imported without it.
                $knownContent = @(@($inventory.ContentItem | ForEach-Object { [string]$_.id }) + @($contentItems.Keys))
                $missing = @(foreach ($definition in $definitions) {
                    $stepJson = Get-Content -LiteralPath (Get-LocalPath $downloadRoot ([string]$definition.jsonFile)) -Raw | ConvertFrom-Json
                    Get-MissingDefaultContent -StepDefinition $stepJson -KnownContentIds $knownContent
                })
                if ($missing.Count) {
                    throw "Import stopped before any server changes. These steps default to content items that are not on the server and are not included in the catalog you loaded:`n$($missing -join "`n")`nSelect Refresh catalog, then import again. If this still happens, report it on the Companion GitHub repository."
                }
                $items = @(
                    foreach ($contentId in $contentItems.Keys) {
                        $path = Get-LocalPath $downloadRoot ([string]$contentItems[$contentId].metadataFile)
                        $expected = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
                        New-ImportPlanItem -Type ContentItem -Expected $expected -SourceFile $path -Inventory $inventory.ContentItem
                    }
                    foreach ($definition in $definitions) {
                        $path = Get-LocalPath $downloadRoot ([string]$definition.jsonFile)
                        $expected = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
                        $references = @($definition.referencedContentItems | Where-Object { $_ } | ForEach-Object { [string]$_.id })
                        New-ImportPlanItem -Type StepDefinition -Expected $expected -SourceFile $path -Inventory $inventory.StepDefinition -References $references
                    }
                )
                $plan = [pscustomobject]@{
                    planId = [guid]::NewGuid().ToString('N'); server = $server; modulePath = $clientInfo.modulePath
                    downloadRoot = $downloadRoot; sourceRoot = $sourceRoot; items = $items
                }
            }
            else {
                # All conflict checks finish before any write, including changes while dialogs were open.
                foreach ($item in $plan.items) {
                    $current = New-ImportPlanItem -Type $item.type -Expected $item.expected -SourceFile $item.sourceFile -Inventory $inventory[$item.type] -References $item.references
                    if ($current.action -ne $item.action -or $current.existingName -cne $item.existingName -or
                        (@($current.nameMatches.id) -join ',') -ne (@($item.nameMatches.id) -join ',')) {
                        throw "The server matches for '$($item.name)' changed after scanning. Scan the selection again."
                    }
                }
            }
            if ($Action -eq 'Preflight') {
                $Session.importPlan = $plan
                @{
                    planId = $plan.planId; server = $server; checkedAt = $Session.checkedAt
                    items = @($plan.items | Select-Object key, type, id, name, action, exists, existingName, nameMatches, references)
                } | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $resultPath -Encoding utf8
                Write-Activity "Scan complete. $($plan.items.Count) item(s) checked; no server changes made."
                break
            }
            $decisions = @{}
            foreach ($decision in @($request.decisions | Where-Object { $_ })) {
                if ($decisions.ContainsKey([string]$decision.key) -or [string]$decision.key -notin @($plan.items.key)) { throw 'Invalid or duplicate import decision.' }
                $decisions[[string]$decision.key] = $decision
            }
            $actions = @{}
            foreach ($item in $plan.items) {
                $decision = $decisions[$item.key]
                if ($null -ne $decision -and $decision.action -eq 'Skip') {
                    $actions[$item.key] = 'Skip'
                    continue
                }
                if ($null -ne $decision -and $decision.action -ne $item.action) { throw "Invalid import action for '$($item.name)'." }
                if ($item.action -ne 'Reuse') {
                    if ($item.action -eq 'Update' -and $request.alwaysOverwrite -ne $true -and $null -eq $decision) {
                        throw "Overwrite approval is required for '$($item.name)' ($($item.id))."
                    }
                    if ($item.nameMatches.Count -gt 0 -and
                        ($null -eq $decision -or (@($decision.approvedNameIds | Sort-Object) -join ',') -ne (@($item.nameMatches.id | Sort-Object) -join ','))) {
                        throw "Separate confirmation is required for the name-only conflict '$($item.name)'."
                    }
                }
                $actions[$item.key] = $item.action
            }
            $activeSteps = @($plan.items | Where-Object { $_.type -eq 'StepDefinition' -and $actions[$_.key] -ne 'Skip' })
            foreach ($item in $activeSteps) {
                if (@($item.references | Where-Object { $actions["ContentItem/$_"] -eq 'Skip' }).Count -gt 0) {
                    $actions[$item.key] = 'Skip'
                    Write-Activity "Skipping step definition $($item.name) because a required content item was skipped."
                }
            }
            $activeSteps = @($activeSteps | Where-Object { $actions[$_.key] -ne 'Skip' })
            $requiredContent = @($activeSteps.references | Sort-Object -Unique)
            $null = $Session.Remove('importPlan')
            $counts = @{ Create = 0; Update = 0; Reuse = 0; Skip = 0 }
            $sourceNotes = [Collections.Generic.List[string]]::new()
            $sourceFolders = [Collections.Generic.List[string]]::new()
            $written = [Collections.Generic.List[object]]::new()
            foreach ($item in $plan.items) {
                $itemAction = $actions[$item.key]
                if ($item.type -eq 'ContentItem' -and $item.id -notin $requiredContent) { $itemAction = 'Skip' }
                $counts[$itemAction]++
                if ($itemAction -eq 'Skip') {
                    Write-Activity "Skipping $($item.type) $($item.name) ($($item.id))."
                    continue
                }
                $source = $null
                if ($item.type -eq 'ContentItem' -and $plan.sourceRoot) {
                    $source = Sync-SampleContentToSourceRepo -Item $item -SourceRoot $plan.sourceRoot
                    if ($source) {
                        $sourceFolders.Add($source.folder)
                        foreach ($note in $source.notes) { $sourceNotes.Add($note) }
                    }
                }
                if ($itemAction -eq 'Reuse') {
                    $hint = if ($source) { " To use the sample files, update it from '$($source.folder)'." } else { '' }
                    Write-Activity "Keeping existing content item $($item.name) ($($item.id)); content items already on the server are never overwritten.$hint"
                    continue
                }
                $importContext = "importing $($item.type) '$($item.name)'"
                $verb = if ($itemAction -eq 'Create') { 'Creating' } else { 'Updating' }
                Write-Activity "$verb $($item.type) $($item.name) ($($item.id))."
                if ($itemAction -eq 'Update') {
                    Write-CommandTrace -Command 'Set-DeployRMetadata' -Parameters ([ordered]@{ Type = 'StepDefinition'; Object = (New-CommandTraceRaw "(Get-Content -LiteralPath $(ConvertTo-CommandTraceValue $item.sourceFile) -Raw | ConvertFrom-Json)") }) -Why "Replaces the existing step definition '$($item.name)' with the downloaded file."
                    Set-DeployRMetadata -Type StepDefinition -Object $item.expected -ErrorAction Stop | Out-Null
                }
                elseif ($item.type -eq 'ContentItem') {
                    if ($source) {
                        # Upload what is in SourceRepo, including files the user already placed there.
                        $staged = Join-Path (Split-Path $item.sourceFile) "$($item.id)\$($item.expected.versions[0].versionNo)"
                        Remove-Item -LiteralPath $staged -Recurse -Force
                        Copy-Item -LiteralPath $source.folder -Destination $staged -Recurse
                        $metadata = $item.expected | ConvertTo-Json -Depth 50 | ConvertFrom-Json
                        $metadata.versions[0].description = $source.folder
                        $metadata | ConvertTo-Json -Depth 50 | Set-Content -LiteralPath $item.sourceFile -Encoding utf8
                    }
                    Write-CommandTrace -Command 'Import-DeployRContentItem' -Parameters ([ordered]@{ SourceFile = $item.sourceFile }) -Why "Creates the content item '$($item.name)' from the downloaded file."
                    Import-DeployRContentItem -SourceFile $item.sourceFile -ErrorAction Stop | Out-Null
                }
                else {
                    Write-CommandTrace -Command 'Import-DeployRStepDefinition' -Parameters ([ordered]@{ SourceFile = $item.sourceFile }) -Why "Creates the step definition '$($item.name)' from the downloaded file."
                    Import-DeployRStepDefinition -SourceFile $item.sourceFile -ErrorAction Stop | Out-Null
                }
                $written.Add($item)
            }
            $confirmed = [Collections.Generic.List[string]]::new()
            $unconfirmed = [Collections.Generic.List[string]]::new()
            foreach ($item in $written) {
                # The write already succeeded, so a failed check is reported without calling the import a failure.
                try {
                    Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters ([ordered]@{ Type = $item.type; Id = $item.id }) -Why 'Reads each imported item back to confirm that it is on the server.' -Once 'import-confirm'
                    $saved = @(Get-DeployRMetadata -Type $item.type -Id $item.id -ErrorAction Stop | Where-Object { [string]$_.id -eq [string]$item.id })
                    if ($saved.Count -ne 1) { throw 'the server did not return it' }
                    if ([string]$saved[0].name -cne [string]$item.name) { throw "the server shows the name '$($saved[0].name)'" }
                    $missing = @($item.expected.versions | Where-Object { $_ -and [string]$_.versionNo -notin @($saved[0].versions | ForEach-Object { [string]$_.versionNo }) })
                    if ($missing.Count) { throw "version $($missing.versionNo -join ', ') is missing" }
                    $confirmed.Add([string]$item.name)
                    Write-Activity "Confirmed on the server: $($item.type) $($item.name) ($($item.id))."
                }
                catch {
                    $unconfirmed.Add("$($item.name): $($_.Exception.Message)")
                    Write-Activity "WARNING: Could not confirm $($item.type) $($item.name) ($($item.id)): $($_.Exception.Message)"
                }
            }
            @{
                confirmed = @($confirmed); unconfirmed = @($unconfirmed)
                downloadRoot = $downloadRoot; server = $server; checkedAt = [DateTimeOffset]::UtcNow.ToString('o'); counts = $counts
                sourceFolders = @($sourceFolders); sourceNotes = @($sourceNotes)
            } | ConvertTo-Json | Set-Content -LiteralPath $resultPath -Encoding utf8
            Write-Activity "Import complete. Created: $($counts.Create), updated: $($counts.Update), reused: $($counts.Reuse), skipped: $($counts.Skip). Downloads: $downloadRoot"
        }
    }
}
catch {
    $failure = $_.Exception
    if ($importContext -and (Get-HttpStatusCode -Exception $failure) -eq 403) {
        $message = "DeployR returned HTTP 403 (Forbidden) while $importContext. The connection and read check succeeded, but the server refused this write. Check that the signed-in account has DeployR permission to create or update content items and step definitions. Changing accounts requires a new connection. Downloads are retained at '$downloadRoot'."
        $failure = [UnauthorizedAccessException]::new($message, $failure)
        $failure.Data['CompanionErrorKind'] = 'ImportForbidden'
    }
    Write-Activity "ERROR: $($failure.Message)"
    if ($persistent) { throw $failure }
    [Console]::Error.WriteLine($failure.ToString())
    exit 1
}
