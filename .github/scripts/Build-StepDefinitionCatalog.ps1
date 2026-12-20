#Requires -Version 7.0

<#
.SYNOPSIS
    Generates or validates the DeployR Companion step-definition catalog.

.DESCRIPTION
    Builds StepDefinitions.json from the exported step definitions, description metadata,
    and referenced content files. Validation compares a pull-request catalog with a
    deterministic build based on the trusted main-branch manifest. The script parses
    contributions only; it never executes contributed scripts or content.

.PARAMETER RepositoryRoot
    Root of the repository tree to scan.

.PARAMETER BaselineManifestPath
    Trusted manifest used to preserve published descriptions and first-publication dates.

.PARAMETER ManifestPath
    Manifest to generate or validate. Defaults to StepDefinitions/StepDefinitions.json.

.PARAMETER Mode
    Generate writes a catalog. Validate checks that the checked-in catalog matches a build.

.EXAMPLE
    pwsh -File .github/scripts/Build-StepDefinitionCatalog.ps1 -Mode Generate

.EXAMPLE
    pwsh -File .github/scripts/Build-StepDefinitionCatalog.ps1 -Mode Validate `
        -BaselineManifestPath .\main-StepDefinitions.json

.NOTES
    Created: 2026-12-20
    Change History:
    2026-12-20 - Generate and validate the contributor catalog from exported files.
#>

[CmdletBinding()]
param(
    [string]$RepositoryRoot = (Resolve-Path (Join-Path (Join-Path $PSScriptRoot '..') '..')).Path,
    [ValidateSet('Generate', 'Validate')]
    [string]$Mode = 'Generate',
    [string]$BaselineManifestPath,
    [string]$ManifestPath
)

$ErrorActionPreference = 'Stop'
$catalogRoot = Join-Path $RepositoryRoot 'StepDefinitions'
if (-not $ManifestPath) {
    $ManifestPath = Join-Path $catalogRoot 'StepDefinitions.json'
}

function Read-JsonFile([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Required catalog file was not found: $Path"
    }
    Get-Content -LiteralPath $Path -Raw -ErrorAction Stop | ConvertFrom-Json -Depth 100 -ErrorAction Stop
}

function Get-CanonicalGuid([object]$Value, [string]$Context) {
    $parsed = [guid]::Empty
    if (-not [guid]::TryParse([string]$Value, [ref]$parsed) -or $parsed -eq [guid]::Empty) {
        throw "$Context has an invalid GUID: '$Value'."
    }
    $parsed.ToString()
}

function Get-UtcTimestamp([object]$Value) {
    if ($Value -is [datetimeoffset]) {
        return $Value.UtcDateTime.ToString('o')
    }
    if ($Value -is [datetime]) {
        if ($Value.Kind -eq [DateTimeKind]::Utc) {
            return $Value.ToString('o', [cultureinfo]::InvariantCulture)
        }
        if ($Value.Kind -eq [DateTimeKind]::Local) {
            return $Value.ToUniversalTime().ToString('o', [cultureinfo]::InvariantCulture)
        }
        return [datetime]::SpecifyKind($Value, [DateTimeKind]::Utc).ToString('o', [cultureinfo]::InvariantCulture)
    }
    ([datetimeoffset]::Parse([string]$Value, [cultureinfo]::InvariantCulture)).UtcDateTime.ToString('o')
}

function Get-SafeRelativePath([string]$Path) {
    if ([string]::IsNullOrWhiteSpace($Path) -or $Path.Contains('\') -or $Path.Contains(':') -or
        $Path.StartsWith('/') -or $Path.Split('/') -contains '..' -or $Path.Split('/') -contains '.') {
        throw "Unsafe catalog path: '$Path'."
    }
    $Path
}

function Get-CatalogRelativePath([string]$FullPath) {
    $relativePath = [IO.Path]::GetRelativePath($catalogRoot, $FullPath).Replace('\', '/')
    Get-SafeRelativePath $relativePath
}

function Read-ManifestEntries([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return @{}
    }
    $manifest = Read-JsonFile $Path
    if ($null -eq $manifest.stepDefinitions) {
        throw "Manifest has no stepDefinitions array: $Path"
    }
    $entries = @{}
    foreach ($entry in $manifest.stepDefinitions) {
        $id = Get-CanonicalGuid $entry.id "Manifest entry '$($entry.name)'"
        if ($entries.ContainsKey($id)) {
            throw "Manifest contains duplicate definition GUID '$id'."
        }
        $entries[$id] = $entry
    }
    $entries
}

function Get-ContentMetadataIndex([string]$ContentRoot) {
    $index = @{}
    foreach ($file in Get-ChildItem -LiteralPath $ContentRoot -Filter '*.json' -File -Recurse -Force) {
        $metadata = Read-JsonFile $file.FullName
        $id = Get-CanonicalGuid $metadata.id "Content metadata '$($file.FullName)'"
        if ($file.BaseName -notmatch "(?i)(?:^|-)${id}$") {
            throw "Content metadata filename must end in its GUID '$id': $($file.FullName)"
        }
        if ($index.ContainsKey($id)) {
            throw "Duplicate content metadata GUID '$id'."
        }
        $index[$id] = [pscustomobject]@{
            Metadata = $metadata
            File = $file
            Folder = Join-Path $file.DirectoryName $id
        }
    }
    $index
}

function Add-GitHubSummary([string]$Text) {
    $summaryPath = $env:GITHUB_STEP_SUMMARY
    if ($summaryPath) {
        Add-Content -LiteralPath $summaryPath -Value $Text -Encoding utf8
    }
}

if (-not (Test-Path -LiteralPath $catalogRoot -PathType Container)) {
    throw "StepDefinitions folder was not found: $catalogRoot"
}
if (-not $BaselineManifestPath) {
    $BaselineManifestPath = $ManifestPath
}
$baselineEntries = Read-ManifestEntries $BaselineManifestPath

$definitionsRoot = Join-Path $catalogRoot 'StepDefJSONs'
$contentRoot = Join-Path $catalogRoot 'StepDefRefContent'
$metadataRoot = Join-Path $catalogRoot 'DefinitionMetadata'
foreach ($directory in @($definitionsRoot, $contentRoot)) {
    if (-not (Test-Path -LiteralPath $directory -PathType Container)) {
        throw "Required catalog folder was not found: $directory"
    }
}
if (-not (Test-Path -LiteralPath $metadataRoot -PathType Container)) {
    New-Item -Path $metadataRoot -ItemType Directory -Force | Out-Null
}

# Bound repository growth and reject links so a contribution cannot escape the catalog tree.
$catalogItems = @(Get-ChildItem -LiteralPath $catalogRoot -Recurse -Force)
$files = @($catalogItems | Where-Object { -not $_.PSIsContainer })
$totalBytes = [long]0
foreach ($item in $catalogItems) {
    if ($item.LinkType -or $item.LinkTarget) {
        throw "Symbolic links are not allowed in the step-definition catalog: $($item.FullName)"
    }
}
foreach ($file in $files) {
    if ($file.Length -gt 95MB) {
        throw "Catalog file exceeds the 95 MiB contribution limit: $($file.FullName)"
    }
    $totalBytes += $file.Length
}
if ($totalBytes -gt 500MB) {
    throw 'The step-definition catalog exceeds the 500 MiB total size limit.'
}

$contentItems = Get-ContentMetadataIndex $contentRoot
$referencedIds = @{}
$referencedById = @{}
$definitionIds = @{}
$versionIds = @{}
$definitions = [System.Collections.Generic.List[object]]::new()
$definitionFiles = @(Get-ChildItem -LiteralPath $definitionsRoot -Filter '*.json' -File -Force)
if ($definitionFiles.Count -eq 0) {
    throw 'No step-definition exports were found.'
}

foreach ($file in $definitionFiles | Sort-Object Name) {
    if ($file.BaseName -notmatch '(?i)(?<id>[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})$') {
        throw "Step-definition filename must end in its GUID: $($file.Name)"
    }
    $fileId = Get-CanonicalGuid $Matches.id "Filename '$($file.Name)'"
    $definition = Read-JsonFile $file.FullName
    $id = Get-CanonicalGuid $definition.id "Step definition '$($file.Name)'"
    if ($id -ne $fileId) {
        throw "Step-definition filename GUID '$fileId' does not match JSON GUID '$id'."
    }
    if ($definitionIds.ContainsKey($id)) {
        throw "Duplicate step-definition GUID '$id' appears in multiple export files."
    }
    $definitionIds[$id] = $true
    if ($id.StartsWith('0000', [StringComparison]::OrdinalIgnoreCase)) {
        throw "Built-in step definition '$id' cannot be contributed."
    }
    if ([string]::IsNullOrWhiteSpace([string]$definition.name)) {
        throw "Step definition '$id' has no name."
    }
    if ($definition.versions -isnot [array] -or $definition.versions.Count -eq 0) {
        throw "Step definition '$id' has no exported versions."
    }

    $references = @{}
    foreach ($version in $definition.versions) {
        $versionId = Get-CanonicalGuid $version.id "Version in '$($definition.name)'"
        if ($versionIds.ContainsKey($versionId)) {
            throw "Version GUID '$versionId' is duplicated in the catalog."
        }
        $versionIds[$versionId] = $true
        if ($version.stepDefinitionId -and
            (Get-CanonicalGuid $version.stepDefinitionId "Version in '$($definition.name)'") -ne $id) {
            throw "Step definition '$id' contains a version linked to a different definition GUID."
        }
        $versionNumber = [string]$version.versionNo
        if ([string]::IsNullOrWhiteSpace($versionNumber)) {
            throw "Step definition '$id' has a version without a versionNo."
        }
        foreach ($option in @($version.options | Where-Object { $_.type -eq 'Content' })) {
            $value = [string]$option.defaultValue
            if ([string]::IsNullOrWhiteSpace($value)) {
                continue
            }
            $parts = $value -split ':', 2
            $contentId = Get-CanonicalGuid $parts[0] "Content reference in '$($definition.name)'"
            if ($parts.Count -ne 2 -or $parts[1] -notmatch '^\d+$') {
                throw "Content reference in '$($definition.name)' must include an item GUID and numeric version."
            }
            if (-not $contentItems.ContainsKey($contentId)) {
                throw "Step definition '$($definition.name)' references content '$contentId', but its metadata is missing."
            }
            if (-not $references.ContainsKey($contentId)) {
                $references[$contentId] = @{
                    StepVersions = [System.Collections.Generic.SortedSet[string]]::new([StringComparer]::Ordinal)
                    ContentVersions = [System.Collections.Generic.SortedSet[string]]::new([StringComparer]::Ordinal)
                }
            }
            [void]$references[$contentId].StepVersions.Add($versionNumber)
            [void]$references[$contentId].ContentVersions.Add($parts[1])
            $referencedIds[$contentId] = $true
        }
    }

    $relatedContent = [System.Collections.Generic.List[object]]::new()
    foreach ($contentId in $references.Keys | Sort-Object) {
        $indexed = $contentItems[$contentId]
        $metadata = $indexed.Metadata
        if ([string]::IsNullOrWhiteSpace([string]$metadata.name)) {
            throw "Referenced content '$contentId' has no name in its metadata."
        }
        $metadataRelativePath = Get-CatalogRelativePath $indexed.File.FullName
        $folderRelativePath = Get-CatalogRelativePath $indexed.Folder
        if (-not (Test-Path -LiteralPath $indexed.Folder -PathType Container)) {
            throw "Referenced content '$contentId' is missing its ID-named content folder."
        }

        $knownVersions = @{}
        foreach ($contentVersion in $metadata.versions) {
            $contentVersionNumber = [string]$contentVersion.versionNo
            if (-not $contentVersionNumber -or $contentVersionNumber -notmatch '^\d+$') {
                throw "Content '$contentId' has an invalid exported version number."
            }
            $knownVersions[$contentVersionNumber] = $true
            $relativePayload = [string]$contentVersion.relativePath
            if (-not $relativePayload -or $relativePayload -notmatch "(?i)^Content/$contentId/$contentVersionNumber/[^/]+$") {
                throw "Content '$contentId' version '$contentVersionNumber' has an invalid relativePath."
            }
            $payloadName = [IO.Path]::GetFileName($relativePayload)
            $payloadPath = Join-Path (Join-Path $indexed.Folder $contentVersionNumber) $payloadName
            if (-not (Test-Path -LiteralPath $payloadPath -PathType Leaf) -or (Get-Item -LiteralPath $payloadPath).Length -eq 0) {
                throw "Content '$contentId' version '$contentVersionNumber' is missing payload '$payloadName'."
            }
        }
        foreach ($versionNumber in $references[$contentId].ContentVersions) {
            if (-not $knownVersions.ContainsKey($versionNumber)) {
                throw "Step definition '$($definition.name)' references missing content version '$versionNumber' of '$contentId'."
            }
        }
        $relatedContent.Add([ordered]@{
            id = $contentId
            name = [string]$metadata.name
            contentFolder = $folderRelativePath
            metadataFile = $metadataRelativePath
            stepDefinitionVersions = @($references[$contentId].StepVersions)
        })

        if (-not $referencedById.ContainsKey($contentId)) {
            $referencedById[$contentId] = [System.Collections.Generic.List[object]]::new()
        }
        $referencedById[$contentId].Add([ordered]@{
            stepDefinitionId = $id
            stepDefinitionName = [string]$definition.name
            versions = @($references[$contentId].StepVersions)
        })
    }

    $description = $null
    $descriptionFile = Join-Path $metadataRoot "$id.json"
    if (Test-Path -LiteralPath $descriptionFile -PathType Leaf) {
        $contributionMetadata = Read-JsonFile $descriptionFile
        if (-not $contributionMetadata.id -or
            (Get-CanonicalGuid $contributionMetadata.id "Contribution metadata '$descriptionFile'") -ne $id) {
            throw "Contribution metadata GUID does not match its filename: $descriptionFile"
        }
        $description = [string]$contributionMetadata.description
        if ([string]::IsNullOrWhiteSpace($description) -or $description.Length -gt 500) {
            throw "Contribution metadata must include a description of 1 to 500 characters: $descriptionFile"
        }
        if ([string]::IsNullOrWhiteSpace([string]$contributionMetadata.contributor) -or
            $contributionMetadata.contributor.Length -gt 100 -or
            [string]::IsNullOrWhiteSpace([string]$contributionMetadata.testedWithDeployR) -or
            $contributionMetadata.testedWithDeployR.Length -gt 100) {
            throw "Contribution metadata must include contributor and testedWithDeployR values of 1 to 100 characters: $descriptionFile"
        }
    }
    elseif ($baselineEntries.ContainsKey($id)) {
        $description = [string]$baselineEntries[$id].description
    }
    else {
        throw "New step definition '$($definition.name)' requires StepDefinitions/DefinitionMetadata/$id.json with a description."
    }

    $entry = [ordered]@{
        id = $id
    }
    if ($baselineEntries.ContainsKey($id) -and $baselineEntries[$id].addedAt) {
        $entry.addedAt = $baselineEntries[$id].addedAt
    }
    else {
        $entry.addedAt = $null
    }
    $entry.name = [string]$definition.name
    $entry.description = $description
    $entry.jsonFile = "StepDefJSONs/$($file.Name)"
    $entry.referencedContentItems = $relatedContent.ToArray()
    $definitions.Add($entry)
}

foreach ($file in Get-ChildItem -LiteralPath $metadataRoot -Filter '*.json' -File -Force) {
    $id = Get-CanonicalGuid $file.BaseName "Contribution metadata '$($file.Name)'"
    if (-not ($definitions | Where-Object id -CEQ $id)) {
        throw "Orphan contribution metadata has no step-definition export: $($file.FullName)"
    }
}
foreach ($contentId in $contentItems.Keys) {
    if (-not $referencedIds.ContainsKey($contentId)) {
        throw "Orphan referenced-content export '$contentId' is not used by any step definition."
    }
}

$definitions = [System.Collections.Generic.List[object]]::new(@(
    $definitions | Sort-Object -Property @{ Expression = { $_.name }; Ascending = $true }, @{ Expression = { $_.id }; Ascending = $true }
))
$allContentItems = @(
    foreach ($contentId in $referencedById.Keys | Sort-Object) {
        $indexed = $contentItems[$contentId]
        $relativeMetadata = Get-CatalogRelativePath $indexed.File.FullName
        $relativeFolder = Get-CatalogRelativePath $indexed.Folder
        [ordered]@{
            id = $contentId
            name = [string]$indexed.Metadata.name
            contentFolder = $relativeFolder
            metadataFile = $relativeMetadata
            referencedBy = $referencedById[$contentId].ToArray()
        }
    }
)

$exportedAt = if ($baselineEntries.Count -gt 0) {
    (Read-JsonFile $BaselineManifestPath).exportedAt
}
else {
    [datetime]::UtcNow.ToString('o')
}
$generated = [ordered]@{
    exportedAt = $exportedAt
    stepDefinitions = $definitions.ToArray()
    referencedContentItems = $allContentItems
}

if ($Mode -eq 'Generate') {
    $generated | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath $ManifestPath -Encoding utf8
    Write-Host "Generated catalog with $($definitions.Count) step definitions and $($allContentItems.Count) referenced content items."
    return
}

$candidateManifest = Read-JsonFile $ManifestPath
$trustedRoot = Split-Path (Split-Path $BaselineManifestPath -Parent) -Parent
foreach ($entry in $candidateManifest.stepDefinitions) {
    $id = Get-CanonicalGuid $entry.id 'Pull-request manifest'
    if (-not $entry.addedAt -or -not $baselineEntries.ContainsKey($id) -or $baselineEntries[$id].addedAt) {
        continue
    }

    $gitOutput = & git --no-pager -C $trustedRoot log --first-parent --reverse "-S`"$id`"" --format=%H -- StepDefinitions/StepDefinitions.json
    if ($LASTEXITCODE -ne 0 -or -not $gitOutput) {
        throw "Could not verify the first main-branch publication commit for '$id'."
    }
    $firstPublishedCommit = @($gitOutput)[0]
    $publishedAt = & git --no-pager -C $trustedRoot show -s --format=%cI $firstPublishedCommit
    if ($LASTEXITCODE -ne 0 -or -not $publishedAt) {
        throw "Could not read the publication time for '$id'."
    }
    $expectedDate = Get-UtcTimestamp $publishedAt
    $providedDate = Get-UtcTimestamp $entry.addedAt
    if ($providedDate -cne $expectedDate) {
        throw "The addedAt date for '$id' is '$providedDate'; it must match its first commit on main ('$expectedDate')."
    }
    ($generated.stepDefinitions | Where-Object id -CEQ $id).addedAt = $entry.addedAt
}
$candidate = $candidateManifest | ConvertTo-Json -Depth 100 -Compress
$expected = $generated | ConvertTo-Json -Depth 100 -Compress
if ($candidate -cne $expected) {
    throw 'StepDefinitions.json is out of date or contains hand-edited catalog data. Run Build-StepDefinitionCatalog.ps1 -Mode Generate and commit the manifest.'
}

$previousIds = @($baselineEntries.Keys)
$currentIds = @($definitions | ForEach-Object id)
$added = @($definitions | Where-Object { $_.id -notin $previousIds })
$removed = @($baselineEntries.Values | Where-Object { $_.id -notin $currentIds })
$baselineManifest = Read-JsonFile $BaselineManifestPath
$baselineRoot = Split-Path $BaselineManifestPath -Parent
function Get-PathDigest([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return 'Missing' }
    if (Test-Path -LiteralPath $Path -PathType Leaf) { return (Get-FileHash -LiteralPath $Path).Hash }
    $items = @(Get-ChildItem -LiteralPath $Path -File -Recurse -Force | Sort-Object FullName | ForEach-Object {
        "$($_.FullName.Substring($Path.Length)): $((Get-FileHash -LiteralPath $_.FullName).Hash)"
    })
    $items -join "`n"
}
$updated = @(
    foreach ($entry in $definitions) {
        if (-not $baselineEntries.ContainsKey($entry.id)) { continue }
        $old = $baselineEntries[$entry.id]
        $oldFile = Join-Path $baselineRoot (Get-SafeRelativePath $old.jsonFile)
        $newFile = Join-Path $catalogRoot $entry.jsonFile
        $oldReferences = ConvertTo-Json -InputObject @($old.referencedContentItems) -Depth 20 -Compress
        $newReferences = ConvertTo-Json -InputObject @($entry.referencedContentItems) -Depth 20 -Compress
        if ($old.name -cne $entry.name -or $old.description -cne $entry.description -or
            $oldFile -notlike '*StepDefJSONs*' -or
            (Get-PathDigest $oldFile) -cne (Get-PathDigest $newFile) -or
            $oldReferences -cne $newReferences) {
            $entry
        }
    }
)
$baselineContent = @{}
foreach ($item in $baselineManifest.referencedContentItems) {
    $baselineContent[(Get-CanonicalGuid $item.id 'Baseline content item')] = $item
}
$updatedContent = @(
    foreach ($item in $allContentItems) {
        if (-not $baselineContent.ContainsKey($item.id)) { continue }
        $old = $baselineContent[$item.id]
        $oldMetadata = Join-Path $baselineRoot (Get-SafeRelativePath $old.metadataFile)
        $oldFolder = Join-Path $baselineRoot (Get-SafeRelativePath $old.contentFolder)
        $newMetadata = Join-Path $catalogRoot $item.metadataFile
        $newFolder = Join-Path $catalogRoot $item.contentFolder
        if ((Get-PathDigest $oldMetadata) -cne (Get-PathDigest $newMetadata) -or
            (Get-PathDigest $oldFolder) -cne (Get-PathDigest $newFolder)) {
            $item
        }
    }
)
$addedContent = @($allContentItems | Where-Object { $_.id -notin $baselineContent.Keys })
$removedContent = @($baselineContent.Values | Where-Object { $_.id -notin @($allContentItems | ForEach-Object id) })
$contentFileCount = @($files | Where-Object FullName -Match ([regex]::Escape($contentRoot))).Count
$reviewFlags = @($files | Where-Object { $_.Extension -match '^\.(exe|dll|msi|msix|bat|cmd|vbs|js|ps1|psm1|psd1|com|scr)$' })
$summary = @(
    '## Step-definition catalog validation'
    ''
    "| Result | Count |"
    "| --- | ---: |"
    "| Added definitions | $($added.Count) |"
    "| Updated definitions | $($updated.Count) |"
    "| Removed definitions | $($removed.Count) |"
    "| Added content items | $($addedContent.Count) |"
    "| Updated content items | $($updatedContent.Count) |"
    "| Removed content items | $($removedContent.Count) |"
    "| Referenced content items | $($allContentItems.Count) |"
    "| Referenced content files | $contentFileCount |"
    "| Catalog size | $([math]::Round($totalBytes / 1MB, 2)) MiB (95 MiB max per file) |"
    ''
    '### Definition changes'
)
foreach ($entry in $added) { $summary += "- **Added:** $($entry.name) (`$($entry.id)`)" }
foreach ($entry in $updated) { $summary += "- **Updated:** $($entry.name) (`$($entry.id)`)" }
foreach ($entry in $removed) { $summary += "- **Removed:** $($entry.name) (`$($entry.id)`)" }
foreach ($item in $addedContent) { $summary += "- **Added content:** $($item.name) (`$($item.id)`)" }
foreach ($item in $updatedContent) { $summary += "- **Updated content:** $($item.name) (`$($item.id)`)" }
foreach ($item in $removedContent) { $summary += "- **Removed content:** $($item.name) (`$($item.id)`)" }
if ($reviewFlags.Count -gt 0) {
    $summary += ''
    $summary += '### Manual review required'
    $summary += 'These potentially executable files are never run by validation; review them before merging:'
    foreach ($file in $reviewFlags) {
        $summary += ('- `{0}`' -f $file.FullName.Substring($RepositoryRoot.Length).TrimStart('\','/'))
    }
}
$summary += ''
$summary += 'Referenced WIM and other binary payloads are validated for presence, size, and manifest consistency, but their contents are opaque in GitHub review. Review binary changes before merging.'
Add-GitHubSummary ($summary -join "`n")
Write-Host "Catalog validation passed: $($definitions.Count) definitions, $($allContentItems.Count) content items."
