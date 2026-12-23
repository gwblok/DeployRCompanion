#Requires -Version 7.2

<#
.SYNOPSIS
    Converts exported DeployR step-definition JSON files into catalog source folders.

.DESCRIPTION
    Writes StepDefinitions/StepDefSources/<Name>-<GUID>/StepDefinition.json plus one .ps1 file per
    script, the layout Build-StepDefinitionCatalog.ps1 builds from. Each Script option's code is moved
    into a .ps1 file and the option is set to that file's name.

    A Script option that already names a file (the older style, where the script came from a content
    item) is resolved from -ScriptSourcePath. When the code matches a file in -ScriptSourcePath, that
    file's name is reused; otherwise an existing folder's file names are kept, and new files are named
    after the step.

    The catalog carries scripts only. A hidden Content option with a default is removed, since it only
    delivered scripts and users cannot change it; a visible one is kept with its default cleared so
    users choose their own content item. Existing source folders for the same GUID are updated in
    place, and scripts they no longer use are deleted.

    The script only reads the given JSON files and writes under -RepositoryRoot; it never runs scripts.

.PARAMETER Path
    One or more exported step-definition JSON files.

.PARAMETER RepositoryRoot
    Root of the DeployR Companion repository.

.PARAMETER ScriptSourcePath
    Optional folder of scripts used to resolve Script options that name a file, and to reuse file names.

.PARAMETER Contributor
    Contributor name for new DefinitionMetadata files. Metadata is created only when this and
    -TestedWithDeployR are given and the file does not already exist.

.PARAMETER TestedWithDeployR
    DeployR version the steps were tested with, for new DefinitionMetadata files.

.EXAMPLE
    .\ConvertTo-StepDefinitionSource.ps1 -Path .\Export\*.json -Contributor 'Jane Doe' -TestedWithDeployR '1.2.3'

.EXAMPLE
    .\ConvertTo-StepDefinitionSource.ps1 -Path .\Export\*.json -ScriptSourcePath .\Scripts

.NOTES
    Created: 2026-12-22
    Change History:
    2026-12-22 - Convert exported step definitions to source folders with separate .ps1 scripts.
#>

[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)]
    [string[]]$Path,
    [string]$RepositoryRoot = (Resolve-Path (Join-Path (Join-Path $PSScriptRoot '..') '..')).Path,
    [string]$ScriptSourcePath,
    [string]$Contributor,
    [string]$TestedWithDeployR
)

$ErrorActionPreference = 'Stop'
$scriptNamePattern = '^[A-Za-z0-9][A-Za-z0-9 ._()-]{0,99}\.ps1$'
$sourcesRoot = Join-Path $RepositoryRoot 'StepDefinitions\StepDefSources'
$metadataRoot = Join-Path $RepositoryRoot 'StepDefinitions\DefinitionMetadata'
$jsonOptions = [System.Text.Json.JsonSerializerOptions]@{
    WriteIndented = $true
    Encoder = [System.Text.Encodings.Web.JavaScriptEncoder]::UnsafeRelaxedJsonEscaping
}
$utf8 = [Text.UTF8Encoding]::new($false)
$utf8Bom = [Text.UTF8Encoding]::new($true)

function Get-NodeText($Node, [string]$Name) {
    $value = $Node[$Name]
    if ($null -eq $value -or $value.GetValueKind() -ne [System.Text.Json.JsonValueKind]::String) { return '' }
    $value.ToString()
}

function Get-NormalizedScript([string]$Text) {
    ($Text -replace '\r?\n', "`r`n")
}

function Get-SafeName([string]$Name) {
    $safe = ($Name -replace '[^A-Za-z0-9 ._()-]', '-' -replace '\s+', ' ').Trim(' ', '.', '-')
    if ($safe.Length -gt 80) { $safe = $safe.Substring(0, 80).TrimEnd(' ', '.', '-') }
    if (-not $safe) { $safe = 'StepDefinition' }
    $safe
}

if (-not (Test-Path -LiteralPath (Join-Path $RepositoryRoot 'StepDefinitions') -PathType Container)) {
    throw "StepDefinitions folder was not found under '$RepositoryRoot'."
}
if ($ScriptSourcePath -and -not (Test-Path -LiteralPath $ScriptSourcePath -PathType Container)) {
    throw "Script source folder was not found: $ScriptSourcePath"
}
New-Item -Path $sourcesRoot, $metadataRoot -ItemType Directory -Force -WhatIf:$false | Out-Null

# Index the script source folder by normalized code so embedded scripts keep their original file names.
$knownScripts = @{}
if ($ScriptSourcePath) {
    foreach ($file in Get-ChildItem -LiteralPath $ScriptSourcePath -Filter '*.ps1' -File) {
        $code = Get-NormalizedScript ([IO.File]::ReadAllText($file.FullName))
        if (-not $knownScripts.ContainsKey($code)) { $knownScripts[$code] = $file.Name }
    }
}

$inputFiles = @(foreach ($item in $Path) { Get-ChildItem -Path $item -File })
if ($inputFiles.Count -eq 0) { throw 'No step-definition JSON files matched -Path.' }

foreach ($inputFile in $inputFiles) {
    $definition = [System.Text.Json.Nodes.JsonNode]::Parse([IO.File]::ReadAllText($inputFile.FullName))
    $parsedId = [guid]::Empty
    if (-not [guid]::TryParse((Get-NodeText $definition 'id'), [ref]$parsedId) -or $parsedId -eq [guid]::Empty) {
        throw "'$($inputFile.Name)' has no valid step-definition id."
    }
    $id = $parsedId.ToString()
    $name = Get-NodeText $definition 'name'
    if (-not $name) { throw "'$($inputFile.Name)' has no name." }
    if ($definition['readOnly'] -and $definition['readOnly'].GetValueKind() -eq 'True') {
        throw "'$name' is a built-in step definition and cannot be contributed."
    }

    $existingFolder = @(Get-ChildItem -LiteralPath $sourcesRoot -Directory | Where-Object Name -Like "*-$id")
    if ($existingFolder.Count -gt 1) { throw "More than one source folder ends in '$id'." }
    $folderName = "$(Get-SafeName $name)-$id"
    $folder = Join-Path $sourcesRoot $folderName
    $previousNames = @{}
    if ($existingFolder.Count -eq 1) {
        $previousSource = Join-Path $existingFolder[0].FullName 'StepDefinition.json'
        if (Test-Path -LiteralPath $previousSource) {
            $previous = [System.Text.Json.Nodes.JsonNode]::Parse([IO.File]::ReadAllText($previousSource))
            foreach ($version in $previous['versions'].AsArray()) {
                foreach ($option in @($version['options'].AsArray())) {
                    if ((Get-NodeText $option 'type') -eq 'Script') {
                        $previousNames["$($version['versionNo'].ToJsonString())/$(Get-NodeText $option 'name')"] = Get-NodeText $option 'defaultValue'
                    }
                }
            }
        }
        if ($existingFolder[0].Name -cne $folderName -and $PSCmdlet.ShouldProcess($existingFolder[0].Name, "Rename to $folderName")) {
            Move-Item -LiteralPath $existingFolder[0].FullName -Destination $folder
        }
        elseif ($existingFolder[0].Name -ceq $folderName) {
            $folder = $existingFolder[0].FullName
        }
    }

    $versions = @($definition['versions'].AsArray())
    $scripts = [ordered]@{}
    $warnings = [System.Collections.Generic.List[string]]::new()
    foreach ($version in $versions) {
        $versionNo = $version['versionNo'].ToJsonString()
        $options = $version['options'].AsArray()
        $scriptOptions = @($options | Where-Object { (Get-NodeText $_ 'type') -eq 'Script' })
        for ($index = $options.Count - 1; $index -ge 0; $index--) {
            $option = $options[$index]
            $type = Get-NodeText $option 'type'
            if ($type -notin @('Content', 'ContentItem', 'StepDefinition', 'TaskSequence') -or -not (Get-NodeText $option 'defaultValue')) { continue }
            $hidden = $option['hidden'] -and $option['hidden'].GetValueKind() -eq 'True'
            if ($hidden) {
                $options.RemoveAt($index)
                $warnings.Add("removed hidden $type option '$(Get-NodeText $option 'name')'")
            }
            else {
                $option['defaultValue'] = ''
                $warnings.Add("cleared the default of $type option '$(Get-NodeText $option 'name')'")
            }
        }
        foreach ($option in $scriptOptions) {
            $optionName = Get-NodeText $option 'name'
            $value = Get-NodeText $option 'defaultValue'
            if ([string]::IsNullOrWhiteSpace($value)) { throw "'$name' version $versionNo option '$optionName' has no script." }

            if ($value -match $scriptNamePattern -and -not $value.Contains("`n")) {
                $sourceFile = if ($ScriptSourcePath) { Join-Path $ScriptSourcePath $value }
                $folderFile = Join-Path $folder $value
                if ($sourceFile -and (Test-Path -LiteralPath $sourceFile -PathType Leaf)) { $code = [IO.File]::ReadAllText($sourceFile) }
                elseif (Test-Path -LiteralPath $folderFile -PathType Leaf) { $code = [IO.File]::ReadAllText($folderFile) }
                else { throw "'$name' option '$optionName' names '$value', which is not in -ScriptSourcePath or the source folder." }
                $code = Get-NormalizedScript $code
                $fileName = $value
            }
            else {
                $code = Get-NormalizedScript $value
                $fileName = $previousNames["$versionNo/$optionName"]
                if ($knownScripts.ContainsKey($code)) { $fileName = $knownScripts[$code] }
                elseif (-not $fileName -or $fileName -notmatch $scriptNamePattern) {
                    $fileName = Get-SafeName $name
                    if ($scriptOptions.Count -gt 1) { $fileName += ".$(Get-SafeName $optionName)" }
                    $fileName += '.ps1'
                }
            }
            # Reuse one file for identical code; give different code under a taken name a distinct name.
            $sameCode = @($scripts.Keys | Where-Object { $scripts[$_] -ceq $code })
            if ($sameCode.Count -gt 0) { $fileName = $sameCode[0] }
            elseif ($scripts.Contains($fileName)) {
                $fileName = "$([IO.Path]::GetFileNameWithoutExtension($fileName)).v$versionNo.$(Get-SafeName $optionName).ps1"
            }
            $scripts[$fileName] = $code
            $option['defaultValue'] = $fileName
        }
    }
    if ($scripts.Count -eq 0) { throw "'$name' has no Script option, so there is nothing to share." }

    if (-not $PSCmdlet.ShouldProcess($folder, "Write $name with $($scripts.Count) script(s)")) { continue }
    New-Item -Path $folder -ItemType Directory -Force | Out-Null
    foreach ($stale in Get-ChildItem -LiteralPath $folder -File) {
        if ($stale.Name -ne 'StepDefinition.json' -and -not $scripts.Contains($stale.Name)) {
            Remove-Item -LiteralPath $stale.FullName -Force
        }
    }
    foreach ($fileName in $scripts.Keys) {
        [IO.File]::WriteAllText((Join-Path $folder $fileName), $scripts[$fileName], $utf8Bom)
    }
    [IO.File]::WriteAllText((Join-Path $folder 'StepDefinition.json'), $definition.ToJsonString($jsonOptions) + "`n", $utf8)

    $metadataFile = Join-Path $metadataRoot "$id.json"
    if (-not (Test-Path -LiteralPath $metadataFile) -and $Contributor -and $TestedWithDeployR) {
        $description = (Get-NodeText $definition 'description').Trim()
        if (-not $description) { $description = $name }
        if ($description.Length -gt 500) { $description = $description.Substring(0, 497) + '...' }
        [ordered]@{ id = $id; description = $description; contributor = $Contributor.Trim(); testedWithDeployR = $TestedWithDeployR.Trim() } |
            ConvertTo-Json | Set-Content -LiteralPath $metadataFile -Encoding utf8
    }
    $note = if ($warnings.Count) { "; $($warnings -join '; ')" } else { '' }
    Write-Host "Wrote $folderName ($($scripts.Count) script(s))$note."
}
