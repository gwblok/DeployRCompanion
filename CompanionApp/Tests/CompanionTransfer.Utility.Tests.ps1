#Requires -Version 7.0
<#
.SYNOPSIS
    Exercises installed DeployR.Utility export/import functions with module-scoped mocks.
.DESCRIPTION
    All module network and download functions are replaced before invoking the
    real export/import functions. No DeployR connection is established.
.EXAMPLE
    pwsh -NoProfile -File .\Tests\CompanionTransfer.Utility.Tests.ps1
.NOTES
    Author: Copilot
    Created: 2026-12-15
    Change History:
    2026-12-15 - Verify installed command contracts and compressed WIM layout.
#>
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$modulePath = 'C:\Program Files\2Pint Software\DeployR\Client\PSModules\DeployR.Utility\DeployR.Utility.psd1'
if (-not (Test-Path -LiteralPath $modulePath -PathType Leaf)) {
    Write-Output 'Skipped installed DeployR.Utility contract tests: client not installed.'
    return
}
. (Join-Path (Split-Path $PSScriptRoot) 'CompanionTransfer.ps1')
$fixture = Join-Path $PSScriptRoot ("UtilityTransferFixtures-" + [guid]::NewGuid().ToString('N'))
function Assert-True([bool]$Condition, [string]$Message) { if (-not $Condition) { throw "Assertion failed: $Message" } }
try {
    New-Item -ItemType Directory -Path $fixture -ErrorAction Stop | Out-Null
    $module = Import-Module $modulePath -PassThru -Force -ErrorAction Stop
    $contentId = '44444444-4444-4444-4444-444444444444'
    $stepId = '33333333-3333-3333-3333-333333333333'
    $tsId = '11111111-1111-1111-1111-111111111111'
    & $module {
        param($ContentId, $StepId, $TsId)
        $script:mockCalls = [System.Collections.Generic.List[object]]::new()
        $script:mockItems = @{
            ContentItem = @{
                id = $ContentId; name = 'Content'; contentItemType = 'Folder'
                versions = @(
                    @{ id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa1'; versionNo = 1; relativePath = 'Content/source-one.wim'; contentSize = 10 },
                    @{ id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa2'; versionNo = 2; relativePath = 'Content/source-two.wim'; contentSize = 10 }
                )
            }
            StepDefinition = @{ id = $StepId; name = 'Step'; versions = @(@{ versionNo = 1; options = @(@{ type = 'Content'; defaultValue = "${ContentId}:1" }) }) }
            TaskSequence = @{ id = $TsId; name = 'Sequence'; versions = @(@{ versionNo = 1; steps = @(@{ typeId = $StepId; stepDefinitionVersionNo = 1 }) }) }
        }
        function script:Get-DeployRMetadata {
            [CmdletBinding()] param($Type, $Id, [switch]$Export)
            if (-not $Export -or $Id -ne $script:mockItems[$Type].id) { throw 'Unexpected metadata call; no server access permitted.' }
            return ($script:mockItems[$Type] | ConvertTo-Json -Depth 30 -Compress)
        }
        function script:InternalDownload {
            [CmdletBinding()] param($RelativeUri, $DestinationFile, [switch]$UseCurl)
            [IO.File]::WriteAllText($DestinationFile, "Original WIM $RelativeUri")
        }
        function script:Invoke-DeployRRestMethod {
            [CmdletBinding()] param($RelativeUri, $Method, $Body, $Form)
            $files = @()
            if ($Form) {
                $files = @($Form.files | ForEach-Object { @{ name = $_.Name; contents = [IO.File]::ReadAllText($_.FullName) } })
            }
            $script:mockCalls.Add(@{ uri = $RelativeUri; method = $Method; files = $files })
        }
        function script:Invoke-DeployRWebRequest { throw 'Unexpected web request; no server access permitted.' }
        function script:Connect-DeployR { throw 'Unexpected connection; no server access permitted.' }
        function script:New-WindowsImage { throw 'Unexpected WIM recompression.' }
        function script:Expand-WindowsImage { throw 'Unexpected WIM extraction.' }
    } $contentId $stepId $tsId
    $contentFolder = Join-Path $fixture 'ContentItem'
    $stepFolder = Join-Path $fixture 'StepDefinition'
    $tsFolder = Join-Path $fixture 'TaskSequence'
    & $module {
        param($ContentId, $StepId, $TsId, $ContentFolder, $StepFolder, $TsFolder)
        Export-DeployRContentItem -Id $ContentId -DestinationFolder $ContentFolder -Compressed -ErrorAction Stop
        Export-DeployRStepDefinition -Id $StepId -DestinationFolder $StepFolder -ErrorAction Stop
        Export-DeployRTaskSequence -Id $TsId -DestinationFolder $TsFolder -ErrorAction Stop
    } $contentId $stepId $tsId $contentFolder $stepFolder $tsFolder
    $exported = Get-Content -Raw -LiteralPath (Join-Path $contentFolder "$contentId.json") | ConvertFrom-Json
    Assert-True (Test-Path -LiteralPath (Join-Path $contentFolder "$contentId\1\source-one.wim")) 'installed export retains original WIM filename'
    Assert-True (Test-Path -LiteralPath (Join-Path $contentFolder "$contentId\2\source-two.wim")) 'installed export includes all versions'
    Assert-True ((Test-Path -LiteralPath (Join-Path $stepFolder "$stepId.json")) -and (Test-Path -LiteralPath (Join-Path $tsFolder "$tsId.json"))) 'installed task sequence and step export metadata names'
    ConvertTo-TransferImportLayout $exported $contentFolder
    Assert-TransferVersions $exported $contentFolder
    & $module {
        param($ContentFile, $StepFile, $TsFile)
        Import-DeployRContentItem -SourceFile $ContentFile -ErrorAction Stop
        Import-DeployRStepDefinition -SourceFile $StepFile -ErrorAction Stop
        Import-DeployRTaskSequence -SourceFile $TsFile -ErrorAction Stop
    } (Join-Path $contentFolder "$contentId.json") (Join-Path $stepFolder "$stepId.json") (Join-Path $tsFolder "$tsId.json")
    $calls = @(& $module { $script:mockCalls })
    Assert-True (@($calls | Where-Object { $_.method -eq 'POST' -and $_.uri -eq '/v1/ContentItem' }).Count -eq 1) 'installed content import creates metadata'
    foreach ($number in 1, 2) {
        $uploads = @($calls | Where-Object { $_.uri -eq "/v1/ContentItem/$contentId/Versions/$number/Upload?precompressed=true" })
        Assert-True ($uploads.Count -eq 1 -and $uploads[0].files.Count -eq 1 -and $uploads[0].files[0].name -eq "$contentId.wim") "installed importer accepts version $number without WIM recompression"
        Assert-True ($uploads[0].files[0].contents -eq "Original WIM Content/source-$(if ($number -eq 1) { 'one' } else { 'two' }).wim") "original WIM bytes for version $number"
    }
    Assert-True (@($calls | Where-Object { $_.method -eq 'POST' -and $_.uri -eq '/v1/StepDefinition' }).Count -eq 1) 'installed step import endpoint'
    Assert-True (@($calls | Where-Object { $_.method -eq 'POST' -and $_.uri -eq '/v1/TaskSequence' }).Count -eq 1) 'installed task sequence import endpoint'
    Write-Output 'Installed DeployR.Utility mocked contract tests passed.'
}
finally {
    if ($module) { Remove-Module $module -ErrorAction SilentlyContinue }
    if (Test-Path -LiteralPath $fixture) { Remove-Item -LiteralPath $fixture -Recurse -Force }
}
