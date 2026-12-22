#Requires -Version 7.0

<#
.SYNOPSIS
    Reviews and packages new custom step definitions for the Companion catalog.
.DESCRIPTION
    Uses the connected DeployR session and public catalog to verify selected definitions
    and their content dependencies. Stages a contribution ZIP in the worker operation
    directory without changing the server or publishing to GitHub.
.EXAMPLE
    . .\CompanionStepContribution.ps1
.NOTES
    Author: Copilot
    Created: 2026-12-20
    Change History:
    2026-12-20 - Add read-only review and contribution ZIP export.
#>


function Get-StepContributionCatalogIndex($Manifest, [string]$Property) {
    if ($Manifest.$Property -isnot [array]) { throw "The GitHub catalog is missing the $Property list." }
    $index = @{}
    foreach ($item in $Manifest.$Property) {
        $id = Get-TransferGuid ([string]$item.id) 'GitHub catalog item'
        if ($index.ContainsKey($id)) { throw "Duplicate GitHub catalog ID: $id." }
        $index[$id] = $item
    }
    return $index
}

function Get-StepContributionReferences($Definition) {
    if (-not $Definition.versions.Count) { throw "'$($Definition.name)' has no exported versions." }
    $versionIds = @{}
    foreach ($version in $Definition.versions) {
        $id = Get-TransferGuid ([string]$version.id) 'step version'
        if ($versionIds.ContainsKey($id) -or [string]$version.versionNo -cnotmatch '^[1-9][0-9]*$' -or
            (Get-TransferGuid ([string]$version.stepDefinitionId) 'step version parent') -ne $Definition.id) {
            throw "'$($Definition.name)' has invalid or duplicate version metadata."
        }
        $versionIds[$id] = $true
        foreach ($option in @($version.options | Where-Object { $_ })) {
            if ($option.type -in @('ContentItem', 'StepDefinition', 'TaskSequence') -and
                -not [string]::IsNullOrWhiteSpace([string]$option.defaultValue)) {
                throw "'$($Definition.name)' option '$($option.name)' uses a reference type not supported by the GitHub catalog: $($option.type)."
            }
        }
    }
    foreach ($reference in Get-TransferReferences 'StepDefinition' $Definition) {
        if ($reference.version -cnotmatch '^[1-9][0-9]*$') {
            throw "'$($Definition.name)' must specify a content version for $($reference.id)."
        }
        $reference
    }
}

function Read-StepContributionMetadata([string]$Type, [string]$Id) {
    Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters ([ordered]@{ Type = $Type; Id = $Id; Export = [switch]$true }) -Why 'Reads the exported metadata for contribution review.'
    $item = Get-DeployRMetadata -Type $Type -Id $Id -Export -ErrorAction Stop | ConvertFrom-Json
    if ((Get-TransferGuid ([string]$item.id) 'server export') -ne $Id -or [string]::IsNullOrWhiteSpace([string]$item.name)) {
        throw "The server returned invalid $Type export metadata for $Id."
    }
    if ($item.readOnly -eq $true) { throw "Built-in $Type '$($item.name)' ($Id) cannot be shared." }
    return $item
}

function Get-StepContributionReview([object[]]$Ids, $Manifest) {
    if ($Ids.Count -eq 0) { throw 'Select at least one unpublished definition.' }
    $publishedSteps = Get-StepContributionCatalogIndex $Manifest 'stepDefinitions'
    $publishedContent = Get-StepContributionCatalogIndex $Manifest 'referencedContentItems'
    $steps = @{}
    $content = @{}
    $rows = @(
        foreach ($value in $Ids) {
            $id = Get-TransferGuid ([string]$value) 'selected definition'
            if ($steps.ContainsKey($id)) { throw "Duplicate selected step definition: $id." }
            if ($id.StartsWith('0000')) { throw "Built-in step definition $id cannot be shared." }
            if ($publishedSteps.ContainsKey($id)) { throw "Step '$($publishedSteps[$id].name)' ($id) is already in the GitHub catalog. Check the catalog again." }
            $step = Read-StepContributionMetadata 'StepDefinition' $id
            $steps[$id] = $step
            $dependencies = @(
                foreach ($group in @(Get-StepContributionReferences $step | Group-Object id)) {
                    $contentId = $group.Name
                    if (Test-TransferEnrollmentToken 'ContentItem' $contentId) {
                        throw "'$($step.name)' references a DeployR enrollment token, which cannot be shared."
                    }
                    if (-not $content.ContainsKey($contentId)) {
                        $item = Read-StepContributionMetadata 'ContentItem' $contentId
                        Assert-TransferContentMetadata $item
                        $content[$contentId] = $item
                    }
                    $item = $content[$contentId]
                    $versions = @($group.Group.version | Sort-Object -Unique)
                    foreach ($version in $versions) {
                        if ($version -notin $item.versions.versionNo) {
                            throw "'$($step.name)' requires missing version $version of '$($item.name)' ($contentId)."
                        }
                    }
                    @{ id = $contentId; name = [string]$item.name; versions = $versions; published = $publishedContent.ContainsKey($contentId) }
                }
            )
            @{ id = $id; name = [string]$step.name; description = [string]$step.description; dependencies = $dependencies }
        }
    )
    @{
        steps = $steps; content = $content; publishedContent = $publishedContent
        result = @{ definitions = $rows; fingerprint = Get-TransferObjectHash @{ steps = $steps; content = $content; catalog = $Manifest } }
    }
}

function Get-StepContributionPayloads($Item, [string]$Folder) {
    foreach ($version in $Item.versions) {
        $relative = Get-SafePath ([string]$version.relativePath)
        $prefix = "Content/$($Item.id)/$($version.versionNo)/"
        if (-not $relative.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) -or $relative.Substring($prefix.Length).Contains('/')) {
            throw "Content '$($Item.name)' version $($version.versionNo) has a path the GitHub catalog does not support."
        }
        $path = Get-LocalPath $Folder "$($version.versionNo)/$($relative.Substring($prefix.Length))"
        @{ version = [string]$version.versionNo; name = $relative.Substring($prefix.Length); path = $path }
    }
}

function Save-StepContributionZip($Review, $Request, [string]$WorkDirectory) {
    $contributor = ([string]$Request.contributor).Trim()
    $testedVersion = ([string]$Request.testedWithDeployR).Trim()
    if ($contributor.Length -lt 1 -or $contributor.Length -gt 100 -or $testedVersion.Length -lt 1 -or $testedVersion.Length -gt 100) {
        throw 'Contributor name and tested DeployR version must each be 1 to 100 characters.'
    }
    if ($Request.fingerprint -cne $Review.result.fingerprint) {
        throw 'The server exports or GitHub catalog changed during review. Review the selection again.'
    }
    $descriptions = @{}
    foreach ($entry in $Request.definitions) {
        $id = Get-TransferGuid ([string]$entry.id) 'description'
        $text = ([string]$entry.description).Trim()
        if ($descriptions.ContainsKey($id) -or -not $Review.steps.ContainsKey($id) -or $text.Length -lt 1 -or $text.Length -gt 500) {
            throw "Provide one description of 1 to 500 characters for '$($Review.steps[$id].name)' ($id)."
        }
        $descriptions[$id] = $text
    }
    if ($descriptions.Count -ne $Review.steps.Count) { throw 'A description is required for every selected step.' }

    $stage = Join-Path $WorkDirectory 'contribution-stage'
    $package = Join-Path $stage 'package'
    $steps = Join-Path $package 'StepDefinitions\StepDefJSONs'
    $metadata = Join-Path $package 'StepDefinitions\DefinitionMetadata'
    $content = Join-Path $package 'StepDefinitions\StepDefRefContent'
    $zip = Join-Path $WorkDirectory 'contribution.zip'
    Assert-TransferNoLinks $WorkDirectory
    New-Item -Path $stage -ItemType Directory -ErrorAction Stop | Out-Null
    try {
        New-Item -Path $steps, $metadata, $content -ItemType Directory -Force | Out-Null
        foreach ($id in $Review.steps.Keys | Sort-Object) {
            Write-Activity "Exporting step '$($Review.steps[$id].name)' ($id)."
            Write-CommandTrace -Command 'Export-DeployRStepDefinition' -Parameters ([ordered]@{ Id = $id; DestinationFolder = $steps }) -Why 'Exports the reviewed custom step to the contribution package.'
            Export-DeployRStepDefinition -Id $id -DestinationFolder $steps -ErrorAction Stop | Out-Null
            $file = Join-Path $steps "$id.json"
            Assert-TransferNoLinks $file
            if ((Get-TransferObjectHash (Get-Content -LiteralPath $file -Raw | ConvertFrom-Json)) -cne (Get-TransferObjectHash $Review.steps[$id])) {
                throw "Step '$($Review.steps[$id].name)' ($id) changed during export."
            }
            [ordered]@{ id = $id; description = $descriptions[$id]; contributor = $contributor; testedWithDeployR = $testedVersion } |
                ConvertTo-Json | Set-Content -LiteralPath (Join-Path $metadata "$id.json") -Encoding utf8
        }
        $included = 0
        foreach ($id in $Review.content.Keys | Sort-Object) {
            $item = $Review.content[$id]
            $published = $Review.publishedContent[$id]
            $folder = Join-Path $(if ($published) { Join-Path $stage 'reuse' } else { $content }) $id
            New-Item -Path $folder -ItemType Directory -Force | Out-Null
            Write-Activity "Exporting dependency '$($item.name)' ($id)."
            Write-CommandTrace -Command 'Export-DeployRContentItem' -Parameters ([ordered]@{ Id = $id; DestinationFolder = $folder; Compressed = [switch]$true }) -Why 'Exports all versions of the reviewed dependency without expanding folder content.'
            Export-DeployRContentItem -Id $id -DestinationFolder $folder -Compressed -ErrorAction Stop | Out-Null
            $file = Join-Path $folder "$id.json"
            Assert-TransferNoLinks $file
            $actual = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
            if ((Get-TransferObjectHash $actual) -cne (Get-TransferObjectHash $item)) {
                throw "Content '$($item.name)' ($id) changed during export."
            }
            ConvertTo-TransferImportLayout $actual $folder
            Assert-TransferVersions $actual $folder
            $payloads = @(Get-StepContributionPayloads $actual (Join-Path $folder $id))
            foreach ($payload in $payloads) {
                Assert-TransferNoLinks $payload.path
                if (-not (Test-Path -LiteralPath $payload.path -PathType Leaf)) {
                    throw "Export of '$($item.name)' is missing '$($payload.name)' for version $($payload.version)."
                }
            }
            if ($published) {
                Write-Activity "Checking that published content '$($item.name)' ($id) can be reused."
                $baseline = Join-Path $stage 'published'
                $publishedFolder = Get-SafePath ([string]$published.contentFolder)
                if (-not $publishedFolder.StartsWith('StepDefRefContent/', [StringComparison]::OrdinalIgnoreCase) -or
                    $publishedFolder.Split('/')[-1] -ine $id) {
                    throw "Invalid GitHub content folder for '$($item.name)' ($id)."
                }
                $publishedFile = Save-CompanionFile -RelativePath ([string]$published.metadataFile) -Root $baseline
                $expected = Get-Content -LiteralPath $publishedFile -Raw | ConvertFrom-Json
                $conflict = "Content '$($item.name)' ($id) is already in GitHub with different metadata or files. Use the published content or prepare a separate, reviewed update."
                if ((Get-TransferObjectHash (ConvertTo-TransferComparison $expected 'ContentItem')) -cne
                    (Get-TransferObjectHash (ConvertTo-TransferComparison $actual 'ContentItem'))) { throw $conflict }
                $publishedPayloads = @(Get-StepContributionPayloads $expected (Get-LocalPath $baseline $publishedFolder))
                foreach ($payload in $payloads) {
                    $match = @($publishedPayloads | Where-Object { $_.version -eq $payload.version -and $_.name -ceq $payload.name })
                    if ($match.Count -ne 1) { throw $conflict }
                    $remote = Save-CompanionFile -RelativePath "$publishedFolder/$($payload.version)/$($payload.name)" -Root $baseline
                    if ((Get-FileHash -LiteralPath $remote).Hash -ne (Get-FileHash -LiteralPath $payload.path).Hash) { throw $conflict }
                }
            }
            else { $included++ }
        }
        $bytes = [long]0
        foreach ($file in Get-ChildItem -LiteralPath $package -Force -Recurse) {
            if ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Unexpected link in contribution export: $($file.FullName)" }
            if ($file.PSIsContainer) { continue }
            if ($file.Length -gt 95MB) { throw "File '$($file.Name)' exceeds the catalog's 95 MiB limit." }
            $bytes += $file.Length
        }
        if ($bytes -gt 500MB) { throw "The contribution exceeds the catalog's 500 MiB total size limit." }
        [IO.Compression.ZipFile]::CreateFromDirectory($package, $zip)
        @{ zipPath = $zip; definitions = $Review.steps.Count; includedContent = $included; reusedContent = $Review.content.Count - $included }
    }
    finally { Remove-Item -LiteralPath $stage -Recurse -Force }
}
