#Requires -Version 7.0

<#
.SYNOPSIS
    Reviews and packages new custom step definitions for the Companion catalog.
.DESCRIPTION
    Uses the connected DeployR session and public catalog to verify selected definitions,
    then stages a contribution ZIP in the worker operation directory without changing the
    server or publishing to GitHub.

    The catalog carries scripts only. Each step is written to
    StepDefinitions/StepDefSources/<Name>-<GUID>/ as StepDefinition.json plus one .ps1 file
    per script, matching .github/scripts/Build-StepDefinitionCatalog.ps1. Script options must
    contain their code; a Script option that only names a file in a content item is rejected.
    Hidden content options with a default are removed and visible ones are cleared, so users
    choose their own content items.
.EXAMPLE
    . .\CompanionStepContribution.ps1
.NOTES
    Created: 2026-12-20
    Change History:
    2026-12-20 - Add read-only review and contribution ZIP export.
    2026-12-22 - Export source folders with separate scripts; content items are no longer packaged.
#>

$script:StepContributionScriptPattern = '^[A-Za-z0-9][A-Za-z0-9 ._()-]{0,99}\.ps1$'

function Get-StepContributionCatalogIndex($Manifest) {
    if ($Manifest.stepDefinitions -isnot [array]) { throw 'The GitHub catalog is missing the stepDefinitions list.' }
    $index = @{}
    foreach ($item in $Manifest.stepDefinitions) {
        $id = Get-TransferGuid ([string]$item.id) 'GitHub catalog item'
        if ($index.ContainsKey($id)) { throw "Duplicate GitHub catalog ID: $id." }
        $index[$id] = $item
    }
    return $index
}

function Get-StepContributionSafeName([string]$Name) {
    $safe = ($Name -replace '[^A-Za-z0-9 ._()-]', '-' -replace '\s+', ' ').Trim(' ', '.', '-')
    if ($safe.Length -gt 80) { $safe = $safe.Substring(0, 80).TrimEnd(' ', '.', '-') }
    if (-not $safe) { $safe = 'StepDefinition' }
    return $safe
}

function Get-StepContributionNodeText($Node, [string]$Name) {
    $value = $Node[$Name]
    if ($null -eq $value -or $value.GetValueKind() -ne [System.Text.Json.JsonValueKind]::String) { return '' }
    return $value.ToString()
}

# Converts one exported definition in place and returns its scripts and review notes.
function ConvertTo-StepContributionSource($Definition) {
    $name = Get-StepContributionNodeText $Definition 'name'
    $safeName = Get-StepContributionSafeName $name
    $versions = @($Definition['versions'].AsArray())
    if ($versions.Count -eq 0) { throw "'$name' has no exported versions." }
    $scripts = [ordered]@{}
    $notes = [System.Collections.Generic.List[string]]::new()
    foreach ($version in $versions) {
        $versionNo = $version['versionNo'].ToJsonString()
        $options = $version['options'].AsArray()
        $scriptOptions = @($options | Where-Object { (Get-StepContributionNodeText $_ 'type') -eq 'Script' })
        for ($index = $options.Count - 1; $index -ge 0; $index--) {
            $option = $options[$index]
            $type = Get-StepContributionNodeText $option 'type'
            $optionName = Get-StepContributionNodeText $option 'name'
            if ($type -in @('ContentItem', 'StepDefinition', 'TaskSequence') -and (Get-StepContributionNodeText $option 'defaultValue')) {
                throw "'$name' option '$optionName' has a $type default, which the GitHub catalog does not support. Clear the default and export again."
            }
            if ($type -ne 'Content' -or -not (Get-StepContributionNodeText $option 'defaultValue')) { continue }
            if ($option['hidden'] -and $option['hidden'].GetValueKind() -eq 'True') {
                $options.RemoveAt($index)
                $notes.Add("Version ${versionNo}: hidden content option '$optionName' is removed.")
            }
            else {
                $option['defaultValue'] = ''
                $notes.Add("Version ${versionNo}: content option '$optionName' default is cleared; users choose their own content item.")
            }
        }
        foreach ($option in $scriptOptions) {
            $optionName = Get-StepContributionNodeText $option 'name'
            $code = Get-StepContributionNodeText $option 'defaultValue'
            if ([string]::IsNullOrWhiteSpace($code)) { throw "'$name' version $versionNo option '$optionName' has no script." }
            if (-not $code.Contains("`n") -and $code.Trim() -match '\.ps1$') {
                throw "'$name' option '$optionName' names the script file '$($code.Trim())' instead of containing the script, so it depends on a content item the catalog does not carry. Paste the script code into the option and export again."
            }
            $code = $code -replace '\r?\n', "`r`n"
            $fileName = @($scripts.Keys | Where-Object { $scripts[$_] -ceq $code })[0]
            if (-not $fileName) {
                $fileName = $safeName
                if ($scriptOptions.Count -gt 1) { $fileName += ".$(Get-StepContributionSafeName $optionName)" }
                if ($scripts.Contains("$fileName.ps1")) { $fileName += ".v$versionNo" }
                $fileName += '.ps1'
                if ($fileName -cnotmatch $script:StepContributionScriptPattern -or $scripts.Contains($fileName)) {
                    throw "'$name' option '$optionName' cannot be given a valid script file name."
                }
                $scripts[$fileName] = $code
            }
            $option['defaultValue'] = $fileName
        }
    }
    if ($scripts.Count -eq 0) { throw "'$name' has no Script option. The GitHub catalog shares script-based steps only." }
    @{ folder = "$safeName-$(Get-StepContributionNodeText $Definition 'id')"; scripts = $scripts; notes = @($notes) }
}

function Read-StepContributionMetadata([string]$Id) {
    Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters ([ordered]@{ Type = 'StepDefinition'; Id = $Id; Export = [switch]$true }) -Why 'Reads the exported metadata for contribution review.'
    $text = Get-DeployRMetadata -Type 'StepDefinition' -Id $Id -Export -ErrorAction Stop
    $item = $text | ConvertFrom-Json
    if ((Get-TransferGuid ([string]$item.id) 'server export') -ne $Id -or [string]::IsNullOrWhiteSpace([string]$item.name)) {
        throw "The server returned invalid StepDefinition export metadata for $Id."
    }
    if ($item.readOnly -eq $true) { throw "Built-in step definition '$($item.name)' ($Id) cannot be shared." }
    foreach ($version in @($item.versions)) {
        if ([string]$version.versionNo -cnotmatch '^[1-9][0-9]*$' -or
            (Get-TransferGuid ([string]$version.stepDefinitionId) 'step version parent') -ne $Id) {
            throw "'$($item.name)' has invalid version metadata."
        }
    }
    return @{ item = $item; node = [System.Text.Json.Nodes.JsonNode]::Parse([string]($text -join "`n")) }
}

function Get-StepContributionReview([object[]]$Ids, $Manifest) {
    if ($Ids.Count -eq 0) { throw 'Select at least one unpublished definition.' }
    $published = Get-StepContributionCatalogIndex $Manifest
    $steps = @{}
    $rows = @(
        foreach ($value in $Ids) {
            $id = Get-TransferGuid ([string]$value) 'selected definition'
            if ($steps.ContainsKey($id)) { throw "Duplicate selected step definition: $id." }
            if ($id.StartsWith('0000')) { throw "Built-in step definition $id cannot be shared." }
            if ($published.ContainsKey($id)) { throw "Step '$($published[$id].name)' ($id) is already in the GitHub catalog. Check the catalog again." }
            $export = Read-StepContributionMetadata $id
            $steps[$id] = $export.item
            $source = ConvertTo-StepContributionSource $export.node
            $notes = @("Script file(s): $($source.scripts.Keys -join ', ')") + $source.notes
            @{ id = $id; name = [string]$export.item.name; description = [string]$export.item.description; notes = $notes }
        }
    )
    @{
        steps = $steps
        result = @{ definitions = $rows; fingerprint = Get-TransferObjectHash @{ steps = $steps; catalog = $Manifest } }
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
    $exports = Join-Path $stage 'exports'
    $package = Join-Path $stage 'package'
    $sources = Join-Path $package 'StepDefinitions\StepDefSources'
    $metadata = Join-Path $package 'StepDefinitions\DefinitionMetadata'
    $zip = Join-Path $WorkDirectory 'contribution.zip'
    $jsonOptions = [System.Text.Json.JsonSerializerOptions]@{
        WriteIndented = $true
        Encoder = [System.Text.Encodings.Web.JavaScriptEncoder]::UnsafeRelaxedJsonEscaping
    }
    $scriptCount = 0
    Assert-TransferNoLinks $WorkDirectory
    New-Item -Path $stage -ItemType Directory -ErrorAction Stop | Out-Null
    try {
        New-Item -Path $exports, $sources, $metadata -ItemType Directory -Force | Out-Null
        foreach ($id in $Review.steps.Keys | Sort-Object) {
            Write-Activity "Exporting step '$($Review.steps[$id].name)' ($id)."
            Write-CommandTrace -Command 'Export-DeployRStepDefinition' -Parameters ([ordered]@{ Id = $id; DestinationFolder = $exports }) -Why 'Exports the reviewed custom step to the contribution package.'
            Export-DeployRStepDefinition -Id $id -DestinationFolder $exports -ErrorAction Stop | Out-Null
            $file = Join-Path $exports "$id.json"
            Assert-TransferNoLinks $file
            $text = [IO.File]::ReadAllText($file)
            if ((Get-TransferObjectHash ($text | ConvertFrom-Json)) -cne (Get-TransferObjectHash $Review.steps[$id])) {
                throw "Step '$($Review.steps[$id].name)' ($id) changed during export."
            }
            $node = [System.Text.Json.Nodes.JsonNode]::Parse($text)
            $source = ConvertTo-StepContributionSource $node
            $folder = Join-Path $sources $source.folder
            New-Item -Path $folder -ItemType Directory -Force | Out-Null
            foreach ($scriptName in $source.scripts.Keys) {
                [IO.File]::WriteAllText((Join-Path $folder $scriptName), $source.scripts[$scriptName], [Text.UTF8Encoding]::new($true))
                $scriptCount++
            }
            [IO.File]::WriteAllText((Join-Path $folder 'StepDefinition.json'), $node.ToJsonString($jsonOptions) + "`n", [Text.UTF8Encoding]::new($false))
            [ordered]@{ id = $id; description = $descriptions[$id]; contributor = $contributor; testedWithDeployR = $testedVersion } |
                ConvertTo-Json | Set-Content -LiteralPath (Join-Path $metadata "$id.json") -Encoding utf8
        }
        $bytes = [long]0
        foreach ($file in Get-ChildItem -LiteralPath $package -Force -Recurse) {
            if ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Unexpected link in contribution export: $($file.FullName)" }
            if ($file.PSIsContainer) { continue }
            if ($file.Length -gt 5MB) { throw "File '$($file.Name)' exceeds the catalog's 5 MiB limit." }
            $bytes += $file.Length
        }
        if ($bytes -gt 100MB) { throw "The contribution exceeds the catalog's 100 MiB total size limit." }
        [IO.Compression.ZipFile]::CreateFromDirectory($package, $zip)
        @{ zipPath = $zip; definitions = $Review.steps.Count; scripts = $scriptCount }
    }
    finally { Remove-Item -LiteralPath $stage -Recurse -Force }
}
