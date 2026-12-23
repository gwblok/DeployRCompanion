#Requires -Version 7.2

<#
.SYNOPSIS
    Generates or validates the DeployR Companion step-definition catalog.

.DESCRIPTION
    Each step definition lives in its own source folder, StepDefinitions/StepDefSources/<Name>-<GUID>,
    containing StepDefinition.json and the PowerShell scripts it runs. Every Script option in
    StepDefinition.json names a .ps1 file in that folder; the build embeds the file's code into the
    option and writes the importable result to StepDefinitions/StepDefJSONs/<Name>-<GUID>.json, so
    no content item is needed to run the step.

    The catalog carries scripts plus a small set of shared data files. A Content option is normally left
    empty so each organization chooses its own content item. It may instead default to a content item
    hosted in StepDefRefContent/<Group>/ (metadata <Name>-<GUID>.json plus files in <GUID>/<versionNo>/);
    the manifest lists it so Companion imports it with the step. Content items hold data files only
    (images, .bin, .dat, .xml, .json, .txt), and each must be used by at least one step.

    Generate writes the importable JSON files and StepDefinitions.json. Validate rebuilds both in
    memory and checks that the committed files match, using the trusted main-branch manifest to
    preserve published descriptions and first-publication dates. The script parses contributions
    only; it never executes contributed scripts.

.PARAMETER RepositoryRoot
    Root of the repository tree to scan.

.PARAMETER BaselineManifestPath
    Trusted manifest used to preserve published descriptions and first-publication dates.

.PARAMETER ManifestPath
    Manifest to generate or validate. Defaults to StepDefinitions/StepDefinitions.json.

.PARAMETER Mode
    Generate writes the importable JSON files and catalog. Validate checks that the committed files match a build.

.EXAMPLE
    pwsh -File .github/scripts/Build-StepDefinitionCatalog.ps1 -Mode Generate

.EXAMPLE
    pwsh -File .github/scripts/Build-StepDefinitionCatalog.ps1 -Mode Validate `
        -BaselineManifestPath .\main-StepDefinitions.json

.NOTES
    Created: 2026-12-20
    Change History:
    2026-12-20 - Generate and validate the contributor catalog from exported files.
    2026-12-22 - Build step definitions from source folders with embedded scripts; content items are no longer accepted.
    2026-12-22 - Keep the retired shared scripts content item, unchanged, for existing task sequences.
    2026-12-23 - Remove the retired shared scripts content item; host data-only content items in
                 StepDefRefContent that steps can use as Content defaults and that Companion imports with them.
    2026-12-23 - Show definition IDs correctly in the pull request summary.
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
$sourceFileName = 'StepDefinition.json'
$scriptNamePattern = '^[A-Za-z0-9][A-Za-z0-9 ._()-]{0,99}\.ps1$'
$guidSuffixPattern = '(?i)-(?<id>[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})$'
$jsonWriteOptions = [System.Text.Json.JsonSerializerOptions]@{
    WriteIndented = $true
    Encoder = [System.Text.Encodings.Web.JavaScriptEncoder]::UnsafeRelaxedJsonEscaping
}
$jsonCompareOptions = [System.Text.Json.JsonSerializerOptions]@{
    Encoder = [System.Text.Encodings.Web.JavaScriptEncoder]::UnsafeRelaxedJsonEscaping
}

function Read-JsonFile([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Required catalog file was not found: $Path"
    }
    Get-Content -LiteralPath $Path -Raw -ErrorAction Stop | ConvertFrom-Json -Depth 100 -ErrorAction Stop
}

function Read-JsonNode([string]$Path) {
    try {
        Write-Output -NoEnumerate ([System.Text.Json.Nodes.JsonNode]::Parse([IO.File]::ReadAllText($Path)))
    }
    catch {
        throw "Invalid JSON in '$Path': $($_.Exception.Message)"
    }
}

function Get-NodeText($Node, [string]$Name) {
    $value = $Node[$Name]
    if ($null -eq $value -or $value.GetValueKind() -ne [System.Text.Json.JsonValueKind]::String) {
        return ''
    }
    $value.ToString()
}

function Get-NodeScalar($Node, [string]$Name) {
    $value = $Node[$Name]
    if ($null -eq $value) { return '' }
    switch ($value.GetValueKind()) {
        'String' { return $value.ToString() }
        'Number' { return $value.ToJsonString() }
        default { return '' }
    }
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

# Scripts are embedded with Windows line endings so a Linux checkout and a Windows checkout build identical JSON.
function Read-ScriptText([string]$Path) {
    $text = [IO.File]::ReadAllText($Path)
    if ([string]::IsNullOrWhiteSpace($text)) {
        throw "Script is empty: $Path"
    }
    $text -replace '\r?\n', "`r`n"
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

$sourcesRoot = Join-Path $catalogRoot 'StepDefSources'
$definitionsRoot = Join-Path $catalogRoot 'StepDefJSONs'
$metadataRoot = Join-Path $catalogRoot 'DefinitionMetadata'
if (-not (Test-Path -LiteralPath $sourcesRoot -PathType Container)) {
    throw "Required catalog folder was not found: $sourcesRoot"
}
# Catalog-hosted content items: StepDefRefContent/<Group>/<Name>-<GUID>.json describes the item and
# <Group>/<GUID>/<versionNo>/ holds its files. Only data files are accepted, never scripts or executables.
$contentRoot = Join-Path $catalogRoot 'StepDefRefContent'
$contentFileExtensions = @('.png', '.jpg', '.jpeg', '.bmp', '.gif', '.ico', '.bin', '.dat', '.xml', '.json', '.txt')
$catalogContent = @{}
$contentFiles = [System.Collections.Generic.List[string]]::new()
if (Test-Path -LiteralPath $contentRoot -PathType Container) {
    foreach ($stray in Get-ChildItem -LiteralPath $contentRoot -File -Force) {
        throw "Only group folders belong in StepDefRefContent: $($stray.FullName)"
    }
    foreach ($group in Get-ChildItem -LiteralPath $contentRoot -Directory -Force | Sort-Object Name) {
        if ($group.Name -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$') {
            throw "StepDefRefContent group folder names may use only letters, digits, '.', '_' and '-': $($group.Name)"
        }
        $groupIds = @{}
        foreach ($metadataFile in Get-ChildItem -LiteralPath $group.FullName -File -Force | Sort-Object Name) {
            if ($metadataFile.Extension -cne '.json' -or $metadataFile.BaseName -notmatch $guidSuffixPattern) {
                throw "StepDefRefContent/$($group.Name) holds only <Name>-<GUID>.json metadata files and <GUID> folders; found '$($metadataFile.Name)'."
            }
            $contentId = Get-CanonicalGuid $Matches.id "Content item '$($metadataFile.Name)'"
            if ($catalogContent.ContainsKey($contentId)) {
                throw "Content item GUID '$contentId' appears more than once in StepDefRefContent."
            }
            $metadata = Read-JsonNode $metadataFile.FullName
            if ((Get-CanonicalGuid (Get-NodeText $metadata 'id') "Content item '$($metadataFile.Name)'") -ne $contentId) {
                throw "Content item '$($metadataFile.Name)' has a different GUID inside the file."
            }
            $contentName = Get-NodeText $metadata 'name'
            if ([string]::IsNullOrWhiteSpace($contentName)) {
                throw "Content item '$($metadataFile.Name)' has no name."
            }
            if ((Get-NodeText $metadata 'contentItemType') -cne 'Folder') {
                throw "Content item '$contentName' must have contentItemType 'Folder'."
            }
            $contentFolder = Get-ChildItem -LiteralPath $group.FullName -Directory -Force | Where-Object Name -CEQ $contentId
            if (-not $contentFolder) {
                throw "Content item '$contentName' has no StepDefRefContent/$($group.Name)/$contentId folder."
            }
            $contentVersions = $metadata['versions']
            if ($null -eq $contentVersions -or $contentVersions.GetValueKind() -ne 'Array' -or $contentVersions.AsArray().Count -eq 0) {
                throw "Content item '$contentName' has no versions."
            }
            $contentVersionNumbers = @{}
            foreach ($contentVersion in $contentVersions.AsArray()) {
                $null = Get-CanonicalGuid (Get-NodeText $contentVersion 'id') "Version in content item '$contentName'"
                if ((Get-CanonicalGuid (Get-NodeText $contentVersion 'contentItemId') "Version in content item '$contentName'") -ne $contentId) {
                    throw "Content item '$contentName' contains a version linked to a different content item GUID."
                }
                $contentVersionNo = Get-NodeScalar $contentVersion 'versionNo'
                if ($contentVersionNo -notmatch '^[1-9][0-9]*$' -or $contentVersionNumbers.ContainsKey($contentVersionNo)) {
                    throw "Content item '$contentName' has a missing, invalid, or duplicate versionNo."
                }
                $contentVersionNumbers[$contentVersionNo] = $true
                $versionFolder = Get-ChildItem -LiteralPath $contentFolder.FullName -Directory -Force | Where-Object Name -CEQ $contentVersionNo
                $versionFiles = if ($versionFolder) { @(Get-ChildItem -LiteralPath $versionFolder.FullName -Force) } else { @() }
                if ($versionFiles.Count -eq 0) {
                    throw "Content item '$contentName' version $contentVersionNo has no files in StepDefRefContent/$($group.Name)/$contentId/$contentVersionNo."
                }
                foreach ($contentFile in $versionFiles) {
                    if ($contentFile.PSIsContainer -or $contentFile.Extension.ToLowerInvariant() -notin $contentFileExtensions) {
                        throw "Content item files must be data files ($($contentFileExtensions -join ', ')) with no subfolders: $($contentFile.FullName)"
                    }
                    $contentFiles.Add("StepDefinitions/StepDefRefContent/$($group.Name)/$contentId/$contentVersionNo/$($contentFile.Name)")
                }
            }
            foreach ($child in Get-ChildItem -LiteralPath $contentFolder.FullName -Force) {
                if (-not $child.PSIsContainer -or -not $contentVersionNumbers.ContainsKey($child.Name)) {
                    throw "'$($child.Name)' in StepDefRefContent/$($group.Name)/$contentId is not a version folder listed in its metadata."
                }
            }
            $groupIds[$contentId] = $true
            $catalogContent[$contentId] = [ordered]@{
                id = $contentId
                name = $contentName
                contentFolder = Get-SafeRelativePath "StepDefRefContent/$($group.Name)/$contentId"
                metadataFile = Get-SafeRelativePath "StepDefRefContent/$($group.Name)/$($metadataFile.Name)"
                versions = $contentVersionNumbers
                referencedBy = [System.Collections.Generic.List[object]]::new()
            }
        }
        foreach ($folder in Get-ChildItem -LiteralPath $group.FullName -Directory -Force) {
            if (-not $groupIds.ContainsKey($folder.Name) -or $folder.Name -cne $catalogContent[$folder.Name].id) {
                throw "StepDefRefContent/$($group.Name)/$($folder.Name) has no matching <Name>-$($folder.Name).json metadata file."
            }
        }
    }
}
foreach ($directory in @($definitionsRoot, $metadataRoot)) {
    if (-not (Test-Path -LiteralPath $directory -PathType Container)) {
        New-Item -Path $directory -ItemType Directory -Force | Out-Null
    }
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
    if ($file.Length -gt 5MB) {
        throw "Catalog file exceeds the 5 MiB limit: $($file.FullName)"
    }
    $totalBytes += $file.Length
}
if ($totalBytes -gt 100MB) {
    throw 'The step-definition catalog exceeds the 100 MiB total size limit.'
}

$definitionIds = @{}
$versionIds = @{}
$definitions = [System.Collections.Generic.List[object]]::new()
$builtFiles = [ordered]@{}
$scriptFiles = [System.Collections.Generic.List[string]]::new()
$sourceFolders = @(Get-ChildItem -LiteralPath $sourcesRoot -Directory -Force | Sort-Object Name)
if ($sourceFolders.Count -eq 0) {
    throw 'No step-definition source folders were found.'
}
foreach ($stray in Get-ChildItem -LiteralPath $sourcesRoot -File -Force) {
    throw "Only step-definition folders belong in StepDefSources: $($stray.FullName)"
}

foreach ($folder in $sourceFolders) {
    if ($folder.Name -notmatch $guidSuffixPattern) {
        throw "Step-definition folder name must end in its GUID: $($folder.Name)"
    }
    $folderId = Get-CanonicalGuid $Matches.id "Folder '$($folder.Name)'"
    foreach ($child in Get-ChildItem -LiteralPath $folder.FullName -Force) {
        if ($child.PSIsContainer) {
            throw "Subfolders are not allowed in a step-definition folder: $($child.FullName)"
        }
        if ($child.Name -cne $sourceFileName -and $child.Name -notmatch $scriptNamePattern) {
            throw "Only $sourceFileName and .ps1 scripts are allowed in '$($folder.Name)'; found '$($child.Name)'. Tools, images, and other content are not part of the catalog."
        }
    }

    $sourcePath = Join-Path $folder.FullName $sourceFileName
    if (-not (Test-Path -LiteralPath $sourcePath -PathType Leaf)) {
        throw "Step-definition folder '$($folder.Name)' is missing $sourceFileName."
    }
    $definition = Read-JsonNode $sourcePath
    $id = Get-CanonicalGuid (Get-NodeText $definition 'id') "Step definition '$($folder.Name)'"
    if ($id -ne $folderId) {
        throw "Folder GUID '$folderId' does not match the $sourceFileName GUID '$id'."
    }
    if ($definitionIds.ContainsKey($id)) {
        throw "Duplicate step-definition GUID '$id' appears in multiple folders."
    }
    $definitionIds[$id] = $true
    if ($id.StartsWith('0000', [StringComparison]::OrdinalIgnoreCase)) {
        throw "Built-in step definition '$id' cannot be contributed."
    }
    $name = Get-NodeText $definition 'name'
    if ([string]::IsNullOrWhiteSpace($name)) {
        throw "Step definition '$id' has no name."
    }
    $versions = $definition['versions']
    if ($null -eq $versions -or $versions.GetValueKind() -ne 'Array' -or $versions.AsArray().Count -eq 0) {
        throw "Step definition '$name' has no versions."
    }

    $usedScripts = @{}
    $stepContent = [ordered]@{}
    foreach ($version in $versions.AsArray()) {
        $versionId = Get-CanonicalGuid (Get-NodeText $version 'id') "Version in '$name'"
        if ($versionIds.ContainsKey($versionId)) {
            throw "Version GUID '$versionId' is duplicated in the catalog."
        }
        $versionIds[$versionId] = $true
        $parentId = Get-NodeText $version 'stepDefinitionId'
        if ($parentId -and (Get-CanonicalGuid $parentId "Version in '$name'") -ne $id) {
            throw "Step definition '$name' contains a version linked to a different definition GUID."
        }
        $versionNumber = Get-NodeScalar $version 'versionNo'
        if ($versionNumber -notmatch '^[1-9][0-9]*$') {
            throw "Step definition '$name' has a version without a valid versionNo."
        }
        $options = $version['options']
        if ($null -eq $options -or $options.GetValueKind() -ne 'Array') {
            continue
        }
        foreach ($option in $options.AsArray()) {
            $optionName = Get-NodeText $option 'name'
            $type = Get-NodeText $option 'type'
            $value = Get-NodeText $option 'defaultValue'
            if ($type -eq 'Content' -and -not [string]::IsNullOrWhiteSpace($value)) {
                # A Content default may only point at a content item hosted in StepDefRefContent, as <GUID>:<versionNo>.
                $contentId = $null
                if ($value -match '^(?<id>[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}):(?<version>[1-9][0-9]*)$') {
                    $contentVersionNo = $Matches.version
                    $contentId = Get-CanonicalGuid $Matches.id "'$name' option '$optionName'"
                }
                if (-not $contentId -or -not $catalogContent.ContainsKey($contentId) -or -not $catalogContent[$contentId].versions.ContainsKey($contentVersionNo)) {
                    throw "'$name' option '$optionName' has the default '$value'. A Content default must be <GUID>:<versionNo> of a content item in StepDefRefContent; otherwise leave it empty so users choose their own."
                }
                if (-not $stepContent.Contains($contentId)) {
                    $stepContent[$contentId] = [System.Collections.Generic.SortedSet[int]]::new()
                }
                $null = $stepContent[$contentId].Add([int]$versionNumber)
                continue
            }
            if ($type -in @('Content', 'ContentItem', 'StepDefinition', 'TaskSequence')) {
                if (-not [string]::IsNullOrWhiteSpace($value)) {
                    throw "'$name' option '$optionName' has a default $type reference. The catalog does not carry $type references; leave it empty so users choose their own."
                }
                continue
            }
            if ($type -ne 'Script') {
                continue
            }
            if ($value -notmatch $scriptNamePattern) {
                throw "'$name' version $versionNumber option '$optionName' must name a .ps1 file in '$($folder.Name)'."
            }
            $scriptPath = Join-Path $folder.FullName $value
            # Names are matched exactly so Linux and Windows checkouts resolve the same file.
            if (-not (Get-ChildItem -LiteralPath $folder.FullName -File -Force | Where-Object Name -CEQ $value)) {
                throw "'$name' option '$optionName' names '$value', which is not in '$($folder.Name)'."
            }
            $option['defaultValue'] = Read-ScriptText $scriptPath
            $usedScripts[$value] = $true
        }
    }
    foreach ($script in Get-ChildItem -LiteralPath $folder.FullName -Filter '*.ps1' -File -Force) {
        if (-not $usedScripts.ContainsKey($script.Name)) {
            throw "Script '$($script.Name)' in '$($folder.Name)' is not used by any Script option."
        }
        $scriptFiles.Add("StepDefinitions/StepDefSources/$($folder.Name)/$($script.Name)")
    }
    if ($usedScripts.Count -eq 0) {
        throw "Step definition '$name' has no Script option naming a .ps1 file."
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
        throw "New step definition '$name' requires StepDefinitions/DefinitionMetadata/$id.json with a description."
    }

    $jsonName = "$($folder.Name).json"
    $builtFiles[$jsonName] = $definition
    $entry = [ordered]@{
        id = $id
    }
    if ($baselineEntries.ContainsKey($id) -and $baselineEntries[$id].addedAt) {
        $entry.addedAt = $baselineEntries[$id].addedAt
    }
    else {
        $entry.addedAt = $null
    }
    $entry.name = $name
    $entry.description = $description
    $entry.jsonFile = "StepDefJSONs/$jsonName"
    $entry.sourceFolder = "StepDefSources/$($folder.Name)"
    $entry.referencedContentItems = @(
        foreach ($contentId in $stepContent.Keys) {
            $content = $catalogContent[$contentId]
            $stepVersions = @($stepContent[$contentId] | ForEach-Object { [string]$_ })
            [ordered]@{
                id = $content.id
                name = $content.name
                contentFolder = $content.contentFolder
                metadataFile = $content.metadataFile
                stepDefinitionVersions = $stepVersions
            }
            $content.referencedBy.Add([ordered]@{
                stepDefinitionId = $id
                stepDefinitionName = $name
                versions = $stepVersions
            })
        }
    )
    $definitions.Add($entry)
}

foreach ($content in $catalogContent.Values) {
    if ($content.referencedBy.Count -eq 0) {
        throw "Content item '$($content.name)' in $($content.metadataFile) is not the default of any step's Content option. Remove it or reference it."
    }
}

foreach ($file in Get-ChildItem -LiteralPath $metadataRoot -Filter '*.json' -File -Force) {
    $id = Get-CanonicalGuid $file.BaseName "Contribution metadata '$($file.Name)'"
    if (-not $definitionIds.ContainsKey($id)) {
        throw "Orphan contribution metadata has no step-definition folder: $($file.FullName)"
    }
}

$definitions = [System.Collections.Generic.List[object]]::new(@(
    $definitions | Sort-Object -Property @{ Expression = { $_.name }; Ascending = $true }, @{ Expression = { $_.id }; Ascending = $true }
))
$exportedAt = if ($baselineEntries.Count -gt 0) {
    (Read-JsonFile $BaselineManifestPath).exportedAt
}
else {
    [datetime]::UtcNow.ToString('o')
}
$generated = [ordered]@{
    exportedAt = $exportedAt
    stepDefinitions = $definitions.ToArray()
    referencedContentItems = @(
        foreach ($content in $catalogContent.Values | Sort-Object { $_.name }, { $_.id }) {
            [ordered]@{
                id = $content.id
                name = $content.name
                contentFolder = $content.contentFolder
                metadataFile = $content.metadataFile
                referencedBy = @($content.referencedBy | Sort-Object { $_.stepDefinitionName }, { $_.stepDefinitionId })
            }
        }
    )
}

if ($Mode -eq 'Generate') {
    $utf8 = [Text.UTF8Encoding]::new($false)
    foreach ($stale in Get-ChildItem -LiteralPath $definitionsRoot -File -Force) {
        if (-not $builtFiles.Contains($stale.Name)) {
            Remove-Item -LiteralPath $stale.FullName -Force
            Write-Host "Removed $($stale.Name); it has no source folder."
        }
    }
    foreach ($jsonName in $builtFiles.Keys) {
        [IO.File]::WriteAllText((Join-Path $definitionsRoot $jsonName), $builtFiles[$jsonName].ToJsonString($jsonWriteOptions) + "`n", $utf8)
    }
    $generated | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath $ManifestPath -Encoding utf8
    Write-Host "Generated catalog with $($definitions.Count) step definitions and $($scriptFiles.Count) scripts."
    return
}

# Validate: the committed importable JSON must be exactly what the source folders build.
foreach ($stale in Get-ChildItem -LiteralPath $definitionsRoot -Force) {
    if ($stale.PSIsContainer -or -not $builtFiles.Contains($stale.Name)) {
        throw "StepDefJSONs/$($stale.Name) has no matching StepDefSources folder. Run Build-StepDefinitionCatalog.ps1 -Mode Generate and commit the result."
    }
}
foreach ($jsonName in $builtFiles.Keys) {
    $committedPath = Join-Path $definitionsRoot $jsonName
    if (-not (Test-Path -LiteralPath $committedPath -PathType Leaf)) {
        throw "StepDefJSONs/$jsonName is missing. Run Build-StepDefinitionCatalog.ps1 -Mode Generate and commit the result."
    }
    $committed = (Read-JsonNode $committedPath).ToJsonString($jsonCompareOptions)
    if ($committed -cne $builtFiles[$jsonName].ToJsonString($jsonCompareOptions)) {
        throw "StepDefJSONs/$jsonName does not match its source folder or was edited by hand. Run Build-StepDefinitionCatalog.ps1 -Mode Generate and commit the result."
    }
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
$baselineRoot = Split-Path $BaselineManifestPath -Parent
$updated = @(
    foreach ($entry in $definitions) {
        if (-not $baselineEntries.ContainsKey($entry.id)) { continue }
        $old = $baselineEntries[$entry.id]
        $oldFile = Join-Path $baselineRoot (Get-SafeRelativePath $old.jsonFile)
        $newText = $builtFiles[$entry.jsonFile.Substring('StepDefJSONs/'.Length)].ToJsonString($jsonCompareOptions)
        $oldText = if (Test-Path -LiteralPath $oldFile -PathType Leaf) { (Read-JsonNode $oldFile).ToJsonString($jsonCompareOptions) } else { '' }
        if ($old.name -cne $entry.name -or $old.description -cne $entry.description -or $oldText -cne $newText) {
            $entry
        }
    }
)
$summary = @(
    '## Step-definition catalog validation'
    ''
    "| Result | Count |"
    "| --- | ---: |"
    "| Added definitions | $($added.Count) |"
    "| Updated definitions | $($updated.Count) |"
    "| Removed definitions | $($removed.Count) |"
    "| Scripts | $($scriptFiles.Count) |"
    "| Content items | $($catalogContent.Count) |"
    "| Content files | $($contentFiles.Count) |"
    "| Catalog size | $([math]::Round($totalBytes / 1MB, 2)) MiB |"
    ''
    '### Definition changes'
)
foreach ($entry in $added) { $summary += "- **Added:** $($entry.name) (``$($entry.id)``)" }
foreach ($entry in $updated) { $summary += "- **Updated:** $($entry.name) (``$($entry.id)``)" }
foreach ($entry in $removed) { $summary += "- **Removed:** $($entry.name) (``$($entry.id)``)" }
$summary += ''
$summary += 'Scripts are never run by validation. Review every changed .ps1 file in StepDefSources before merging; the matching StepDefJSONs file only embeds it.'
$summary += 'Review every changed file in StepDefRefContent too: content items are imported with the steps that use them.'
Add-GitHubSummary ($summary -join "`n")
Write-Host "Catalog validation passed: $($definitions.Count) definitions, $($scriptFiles.Count) scripts."
