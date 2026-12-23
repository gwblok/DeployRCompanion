#Requires -Version 7.0
<#
.SYNOPSIS
    Exercises server transfer with in-memory DeployR mocks; no server is contacted.
.EXAMPLE
    pwsh -NoProfile -File .\Tests\CompanionTransfer.Tests.ps1
.NOTES
    Author: Copilot
    Created: 2026-12-15
    Change History:
    2026-12-17 - Verify enrollment tokens are excluded without blocking dependent transfers.
    2026-12-17 - Verify server-generated single-file hashes against staged content.
    2026-12-17 - Verify selected items sharing a type and name are flagged for review at preflight.
    2026-12-16 - Verify DeployR commands are recorded in commands.log.
    2026-12-15 - Cover transfer dependency discovery, staging, conflicts and failures.
    2026-12-15 - Exercise real export reference shapes, pinned version IDs and WIM names.
    2026-12-15 - Verify built-in dependencies are never exported or imported and destination versions are checked.
    2026-12-15 - Verify transfer inventory progress and failures are reported accurately.
    2026-12-15 - Verify local export preserves staged content, dependencies, and manifest.
#>
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
. (Join-Path (Split-Path $PSScriptRoot) 'CompanionTransfer.ps1')
$oldProgramData = $env:ProgramData
$fixture = Join-Path $PSScriptRoot ("TransferFixtures-" + [guid]::NewGuid().ToString('N'))
$env:ProgramData = $fixture
$global:transferServer = 'source'
$global:transferWrites = [System.Collections.Generic.List[string]]::new()
$global:transferExports = [System.Collections.Generic.List[string]]::new()
$global:transferFail = ''
$global:transferFailUpload = ''
$global:transferGenerateUploadHash = $false
$global:transferOmitVersion = ''
$global:transferTargetExportMarker = ''
$global:transferSourceExportMarker = ''
$global:transferMutateBuiltInAt = 0
$global:transferBuiltInReads = 0
$global:transferInventoryFailType = ''
$ts = '11111111-1111-1111-1111-111111111111'
$child = '22222222-2222-2222-2222-222222222222'
$step = '33333333-3333-3333-3333-333333333333'
$stepVersion = '33333333-3333-3333-3333-333333333334'
$content = '44444444-4444-4444-4444-444444444444'

function Assert-True([bool]$Condition, [string]$Message) { if (-not $Condition) { throw "Assertion failed: $Message" } }
function Assert-Throws([scriptblock]$Block, [string]$Pattern) {
    try { & $Block; throw 'Expected failure did not occur.' }
    catch { if ($_.Exception.Message -notmatch $Pattern) { throw "Expected '$Pattern', got '$($_.Exception.Message)'." } }
}
function Copy-TransferFixture($Object) { return ($Object | ConvertTo-Json -Depth 100 | ConvertFrom-Json) }
function Get-ServerUrl([string]$Value) { return ([uri]$Value).GetLeftPart([UriPartial]::Authority) }
function Get-DeployRMetadata {
    [CmdletBinding()] param([string]$Type, [string]$Id, [switch]$Export)
    $collection = if ($global:transferServer -eq 'source') { $global:transferSource } else { $global:transferTarget }
    if ($Id) {
        if (-not $collection[$Type].ContainsKey($Id)) { throw "Mock item missing: $Type/$Id" }
        if ($global:transferServer -eq 'target' -and $Id -eq '00000001-0000-0000-0000-000000000002' -and -not $Export) {
            $global:transferBuiltInReads++
            if ($global:transferMutateBuiltInAt -and $global:transferBuiltInReads -eq $global:transferMutateBuiltInAt) {
                $collection[$Type][$Id].versions[0].id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa4'
            }
        }
        $result = Copy-TransferFixture $collection[$Type][$Id]
        if ($Export) {
            if ($global:transferServer -eq 'source' -and $global:transferSourceExportMarker) {
                $result | Add-Member -NotePropertyName exportMarker -NotePropertyValue $global:transferSourceExportMarker -Force
            }
            if ($global:transferServer -eq 'target' -and $global:transferTargetExportMarker) {
                $result | Add-Member -NotePropertyName exportMarker -NotePropertyValue $global:transferTargetExportMarker -Force
            }
            return ($result | ConvertTo-Json -Depth 100 -Compress)
        }
        return $result
    }
    if ($Type -eq $global:transferInventoryFailType) { throw "Mock $Type inventory failed." }
    return @($collection[$Type].Values | ForEach-Object { Copy-TransferFixture $_ })
}
function Export-TransferMock([string]$Type, [string]$Id, [string]$DestinationFolder) {
    $global:transferExports.Add("$Type/$Id")
    $item = Get-DeployRMetadata -Type $Type -Id $Id
    $item | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath (Join-Path $DestinationFolder "$Id.json")
    if ($Type -eq 'ContentItem') {
        foreach ($version in $item.versions) {
            if ([string]$version.versionNo -eq $global:transferOmitVersion) { continue }
            $folder = Join-Path (Join-Path $DestinationFolder $Id) ([string]$version.versionNo)
            New-Item -ItemType Directory -Path $folder -Force | Out-Null
            [IO.File]::WriteAllText((Join-Path $folder (Split-Path -Path $version.relativePath -Leaf)), "WIM version $($version.versionNo)")
        }
    }
}
function Export-DeployRContentItem {
    [CmdletBinding()] param([string]$Id, [string]$DestinationFolder, [switch]$Compressed)
    if (-not $Compressed) { throw 'Mock requires compressed export.' }
    Export-TransferMock 'ContentItem' $Id $DestinationFolder
}
function Export-DeployRStepDefinition {
    [CmdletBinding()] param([string]$Id, [string]$DestinationFolder)
    Export-TransferMock 'StepDefinition' $Id $DestinationFolder
}
function Export-DeployRTaskSequence {
    [CmdletBinding()] param([string]$Id, [string]$DestinationFolder)
    Export-TransferMock 'TaskSequence' $Id $DestinationFolder
}
function Import-TransferMock([string]$Type, [string]$SourceFile) {
    $item = Get-Content -LiteralPath $SourceFile -Raw | ConvertFrom-Json
    $global:transferWrites.Add("$Type/$($item.id)")
    if ($global:transferFail -eq "$Type/$($item.id)") { throw 'Mock upload failed.' }
    $global:transferTarget[$Type][[string]$item.id] = $item
}
function Import-DeployRContentItem {
    [CmdletBinding()] param([string]$SourceFile, [switch]$Force)
    if ($Force) { throw 'Unexpected Force on create.' }
    Import-TransferMock 'ContentItem' $SourceFile
}
function Import-DeployRStepDefinition {
    [CmdletBinding()] param([string]$SourceFile, [switch]$Force)
    Import-TransferMock 'StepDefinition' $SourceFile
}
function Import-DeployRTaskSequence {
    [CmdletBinding()] param([string]$SourceFile, [switch]$Force)
    Import-TransferMock 'TaskSequence' $SourceFile
}
function Invoke-DeployRRestMethod {
    [CmdletBinding()] param([string]$RelativeUri, [string]$Method, $Body, $Form)
    $global:transferWrites.Add("$Method $RelativeUri")
    if ($Method -eq 'POST' -and $RelativeUri -eq '/v1/ContentItem') {
        $item = $Body | ConvertFrom-Json
        if ($global:transferFail -eq "ContentItem/$($item.id)") { throw 'Mock upload failed.' }
        $global:transferTarget.ContentItem[[string]$item.id] = $item
    }
    elseif ($Method -eq 'PUT') {
        $parts = $RelativeUri.Split('/')
        $global:transferTarget[$parts[2]][$parts[3]] = ($Body | ConvertFrom-Json)
    }
    elseif ($Method -eq 'POST' -and $RelativeUri -like '*Upload*') {
        if ($global:transferFailUpload -and $RelativeUri -like "*/Versions/$($global:transferFailUpload)/Upload*") { throw 'Mock version upload failed.' }
        if (@($Form.files).Count -ne 1) { throw 'Expected one original file.' }
        if ($Form.files[0].Extension -eq '.wim' -and $RelativeUri -notlike '*precompressed=true') { throw 'Expected a precompressed WIM upload.' }
        if ($Form.files[0].Extension -ne '.wim' -and $RelativeUri -like '*precompressed=true') { throw 'Single-file content must not use the precompressed WIM flag.' }
        if ($global:transferGenerateUploadHash) {
            $parts = $RelativeUri.Split('/')
            $version = @($global:transferTarget.ContentItem[$parts[3]].versions | Where-Object { [string]$_.versionNo -eq $parts[5] })[0]
            $version.hash = (Get-FileHash -LiteralPath $Form.files[0].FullName -Algorithm SHA256).Hash
        }
    }
    else { throw "Unexpected mock REST call $Method $RelativeUri" }
}
function New-Choices($Preflight) {
    return @($Preflight.items | ForEach-Object { @{ key = $_.key; action = if ($_.action -eq 'Review') { 'Overwrite' } else { $_.action }; stateToken = $_.stateToken } })
}

try {
    New-Item -ItemType Directory -Path $fixture -ErrorAction Stop | Out-Null
    $global:transferSource = @{ TaskSequence = @{}; StepDefinition = @{}; ContentItem = @{} }
    $global:transferTarget = @{ TaskSequence = @{}; StepDefinition = @{}; ContentItem = @{} }
    $global:transferSource.ContentItem[$content] = [pscustomobject]@{
        id = $content; name = 'Shared content'; contentItemType = 'Folder'
        versions = @(
            @{ id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa1'; versionNo = 1; relativePath = 'content\first.wim'; contentSize = 10; hash = 'one' },
            @{ id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa2'; versionNo = 2; relativePath = 'content\second.wim'; contentSize = 20; hash = 'two' }
        )
    }
    $global:transferSource.StepDefinition[$step] = [pscustomobject]@{
        id = $step; name = 'Install'; versions = @(@{ id = $stepVersion; versionNo = 1; options = @(@{ type = 'Content'; defaultValue = "${content}:2" }) })
    }
    $global:transferSource.TaskSequence[$child] = [pscustomobject]@{
        id = $child; name = 'Child'; versions = @(@{ versionNo = 1; steps = @(@{ typeId = $step; stepDefinitionVersionNo = 1; stepDefinitionVersionId = $stepVersion; contentItems = @{ install = "${content}:1" } }) })
    }
    $global:transferSource.TaskSequence[$ts] = [pscustomobject]@{
        id = $ts; name = 'Parent'; versions = @(@{ versionNo = 1; steps = @(
            @{ isGroup = $true; groupMembers = @(@{ typeId = $step; stepDefinitionVersionNo = 1; stepDefinitionVersionId = $stepVersion; settings = @{ childTaskSequenceId = "${child}:1" } }) }
        ) })
    }
    $selected = @(@{ type = 'TaskSequence'; id = $ts })
    $modulePath = Join-Path $fixture 'MockDeployR.psm1'
    Set-Content -LiteralPath $modulePath -Value '# Functions are supplied by the test scope.'
    $work = Join-Path $fixture 'work'
    New-Item -ItemType Directory -Path $work | Out-Null
    @{ server = 'https://source.example'; modulePath = $modulePath } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $work 'request.json')
    $session = @{ server = 'https://source.example'; modulePath = $modulePath }
    & (Join-Path (Split-Path $PSScriptRoot) 'CompanionWorker.ps1') -Action TransferInventory -WorkDirectory $work -Session $session -ConnectionPasscode ''
    $inventoryResult = Get-Content -LiteralPath (Join-Path $work 'result.json') -Raw | ConvertFrom-Json
    Assert-True ($inventoryResult.taskSequences.Count -eq 2 -and $inventoryResult.contentItems.Count -eq 1 -and $inventoryResult.stepDefinitions.Count -eq 1) 'worker dispatch and inventory protocol'
    $activity = Get-Content -LiteralPath (Join-Path $work 'activity.log') -Raw
    $workerTrace = Get-Content -LiteralPath (Join-Path $work 'commands.log') -Raw
    Assert-True (@($workerTrace -split "`n" | Where-Object { $_ -match 'Get-DeployRMetadata -Type' }).Count -ge 3) 'worker TransferInventory records its DeployR commands'
    foreach ($type in @('TaskSequence', 'ContentItem', 'StepDefinition')) {
        Assert-True ($activity -match "Loading $type inventory" -and $activity -match "Loaded \d+ $type items in") "worker reports $type inventory progress"
    }
    $global:transferInventoryFailType = 'ContentItem'
    $messages = [System.Collections.Generic.List[string]]::new()
    Assert-Throws { Get-TransferInventory -Activity { param($message) $messages.Add($message) } } 'Mock ContentItem inventory failed'
    Assert-True (($messages -join "`n") -match 'Loading ContentItem inventory' -and ($messages -join "`n") -notmatch 'Loaded \d+ ContentItem items') 'failed inventory is not reported as loaded'
    $global:transferInventoryFailType = ''
    Assert-Throws {
        & (Join-Path (Split-Path $PSScriptRoot) 'CompanionWorker.ps1') -Action TransferInventory -WorkDirectory $work -Session @{} -ConnectionPasscode ''
    } 'Connect this worker'
    $global:transferOmitVersion = '2'
    Assert-Throws { New-TransferPlan -Server 'https://source.example' -Items $selected } 'missing content'
    $global:transferOmitVersion = ''
    $global:transferSource.StepDefinition[$step].versions[0].options[0].defaultValue = 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee:1'
    Assert-Throws { New-TransferPlan -Server 'https://source.example' -Items $selected } 'missing or ambiguous'
    $global:transferSource.StepDefinition[$step].versions[0].options[0].defaultValue = "${content}:99"
    Assert-Throws { New-TransferPlan -Server 'https://source.example' -Items $selected } 'requires missing version'
    $global:transferSource.StepDefinition[$step].versions[0].options[0].defaultValue = "${content}:2"
    $global:transferSource.StepDefinition[$step].versions[0].id = '33333333-3333-3333-3333-333333333335'
    Assert-Throws { New-TransferPlan -Server 'https://source.example' -Items $selected } 'requires version GUID'
    $global:transferSource.StepDefinition[$step].versions[0].id = $stepVersion
    $global:transferSource.ContentItem[$content].versions[0].versionNo = '..\outside'
    Assert-Throws { New-TransferPlan -Server 'https://source.example' -Items $selected } 'Invalid or duplicate content version'
    $global:transferSource.ContentItem[$content].versions[0].versionNo = 1
    $global:transferSource.ContentItem[$content].versions[0].relativePath = '..\outside.wim'
    Assert-Throws { New-TransferPlan -Server 'https://source.example' -Items $selected } 'unsafe relative path'
    $global:transferSource.ContentItem[$content].versions[0].relativePath = 'content\first.wim'
    $global:transferSourceExportMarker = 'different from export file'
    Assert-Throws { New-TransferPlan -Server 'https://source.example' -Items $selected } 'changed during export'
    $global:transferSourceExportMarker = ''
    $commandLogPath = Join-Path $fixture 'commands.log'
    $prepared = New-TransferPlan -Server 'https://source.example' -Items $selected
    $traceText = Get-Content -LiteralPath $commandLogPath -Raw
    Assert-True ($traceText -match 'Export-DeployRContentItem -Id' -and $traceText -match 'Export-DeployRStepDefinition -Id' -and $traceText -match 'Export-DeployRTaskSequence -Id') 'transfer prepare records each DeployR export command'
    Assert-True ($prepared.counts.total -eq 4 -and $prepared.counts.dependencies -eq 3)     'recursive dependencies and child task sequence'
    $stagedContent = Join-Path (Split-Path $prepared.planPath) "ContentItem\$content\$content"
    Assert-True ((Test-Path (Join-Path $stagedContent "1\$content.wim")) -and (Test-Path (Join-Path $stagedContent "2\$content.wim"))) 'all versions remain WIM files'
    Assert-True ([IO.File]::ReadAllText((Join-Path $stagedContent "1\$content.wim")) -eq 'WIM version 1') 'non-ID export filename renamed without recompression'
    $exported = Export-TransferPlan -Path $prepared.planPath -Server 'https://source.example' -Destination (Join-Path $fixture 'exports') -Activity { param($message) }
    Assert-True (Test-Path -LiteralPath (Join-Path $exported.folder "ContentItem\$content\$content\1\$content.wim")) 'local export includes compressed content'
    Assert-True (Test-Path -LiteralPath (Join-Path $exported.folder 'plan.json')) 'local export includes its dependency manifest'
    Assert-Throws { Export-TransferPlan -Path $prepared.planPath -Server 'https://other.example' -Destination (Join-Path $fixture 'exports') -Activity { param($message) } } 'does not match'
    Assert-Throws { Export-TransferPlan -Path $prepared.planPath -Server 'https://source.example' -Destination (Join-Path (Split-Path $prepared.planPath) 'inside') -Activity { param($message) } } 'inside the staging'
    $parentItem = @($prepared.items | Where-Object { $_.key -eq "TaskSequence/$ts" })[0]
    Assert-True (@($parentItem.references | Where-Object { $_.type -eq 'StepDefinition' -and $_.id -eq $step -and $_.version -eq '1' -and $_.versionId -eq $stepVersion }).Count -eq 1) 'nested real-format step version ID and number captured'
    $global:transferServer = 'target'
    Assert-Throws { Read-TransferPlan $prepared.planPath 'https://source.example' } 'different servers'
    Assert-Throws { Read-TransferPlan (Join-Path $fixture 'other\plan.json') 'https://target.example' } 'GUID operation'
    $loaded = Read-TransferPlan $prepared.planPath 'https://target.example'
    $preflight = Get-TransferPreflight $loaded 'https://target.example'
    Assert-True (@($preflight.items | Where-Object { $_.action -ne 'Create' }).Count -eq 0) 'empty destination creates all'
    Assert-Throws { Invoke-TransferApply $loaded 'https://target.example' (New-Choices $preflight) $false } 'confirmation'
    Assert-True ($global:transferWrites.Count -eq 0) 'no writes before confirmation'
    $global:transferTarget.ContentItem[$content] = Copy-TransferFixture $global:transferSource.ContentItem[$content]
    Assert-Throws { Invoke-TransferApply $loaded 'https://target.example' (New-Choices $preflight) $true } 'state changed'
    $preflight = Get-TransferPreflight $loaded 'https://target.example'
    Assert-True (@($preflight.items | Where-Object { $_.key -eq "ContentItem/$content" -and $_.action -eq 'Reuse' }).Count -eq 1) 'exact matching content can be reused'
    $global:transferTarget.ContentItem[$content].name = 'Older content'
    $global:transferTargetExportMarker = 'before'
    $preflight = Get-TransferPreflight $loaded 'https://target.example'
    $staleChoices = New-Choices $preflight
    $global:transferTargetExportMarker = 'after'
    Assert-Throws { Invoke-TransferApply $loaded 'https://target.example' $staleChoices $true } 'state changed'
    $global:transferTargetExportMarker = ''
    $preflight = Get-TransferPreflight $loaded 'https://target.example'
    $result = Invoke-TransferApply $loaded 'https://target.example' (New-Choices $preflight) $true
    Assert-True $result.success 'overwrite and dependent imports succeed'
    $traceText = Get-Content -LiteralPath $commandLogPath -Raw
    Assert-True ($traceText -match 'Invoke-DeployRRestMethod -RelativeUri' -and $traceText -match 'Import-DeployRTaskSequence|Invoke-DeployRRestMethod -RelativeUri ''/v1/TaskSequence') 'transfer apply records the import commands'
    Assert-True (@($global:transferWrites | Where-Object { $_ -like '*precompressed=true' }).Count -eq 2) 'every WIM version uploaded without recompression'
    Assert-True (-not (Test-Path $prepared.planPath)) 'successful staging removed'
    Assert-True ($global:transferWrites[-1] -eq "TaskSequence/$ts") 'child task sequence imported before parent'

    $global:transferServer = 'source'
    $prepared = New-TransferPlan -Server 'https://source.example' -Items @(@{ type = 'ContentItem'; id = $content })
    $global:transferServer = 'target'
    $global:transferTarget = @{ TaskSequence = @{}; StepDefinition = @{}; ContentItem = @{} }
    $global:transferWrites.Clear()
    $loaded = Read-TransferPlan $prepared.planPath 'https://target.example'
    $preflight = Get-TransferPreflight $loaded 'https://target.example'
    $result = Invoke-TransferApply $loaded 'https://target.example' (New-Choices $preflight) $true
    Assert-True ($result.success -and @($global:transferWrites | Where-Object { $_ -eq 'POST /v1/ContentItem' }).Count -eq 1) 'content creation uses explicit metadata POST'
    Assert-True (@($global:transferWrites | Where-Object { $_ -like '*precompressed=true' }).Count -eq 2) 'new content uploads both original WIMs precompressed'

    $global:transferServer = 'source'
    $single = '77777777-7777-7777-7777-777777777777'
    $global:transferSource.ContentItem[$single] = [pscustomobject]@{
        id = $single; name = 'Single file'; contentItemType = 'SingleFile'
        versions = @(@{ id = '77777777-7777-7777-7777-777777777778'; versionNo = 1; relativePath = 'Content\file.txt'; contentSize = 10; hash = 'file-hash' })
    }
    $prepared = New-TransferPlan -Server 'https://source.example' -Items @(@{ type = 'ContentItem'; id = $single })
    $global:transferServer = 'target'
    $global:transferWrites.Clear()
    $loaded = Read-TransferPlan $prepared.planPath 'https://target.example'
    $preflight = Get-TransferPreflight $loaded 'https://target.example'
    $result = Invoke-TransferApply $loaded 'https://target.example' (New-Choices $preflight) $true
    Assert-True ($result.success -and @($global:transferWrites | Where-Object { $_ -eq "POST /v1/ContentItem/$single/Versions/1/Upload" }).Count -eq 1) 'single-file content uses regular upload endpoint'

    $global:transferServer = 'source'
    $global:transferSource.ContentItem[$single].versions[0].hash = $null
    $prepared = New-TransferPlan -Server 'https://source.example' -Items @(@{ type = 'ContentItem'; id = $single })
    $global:transferServer = 'target'
    $loaded = Read-TransferPlan $prepared.planPath 'https://target.example'
    $singleItem = @($loaded.plan.items | Where-Object id -eq $single)[0]
    $singleExport = Join-Path $loaded.operation $singleItem.exportPath
    $singleFile = Get-ChildItem -LiteralPath (Join-Path $loaded.operation "ContentItem\$single\$single\1") -File
    $global:transferTarget.ContentItem[$single] = Copy-TransferFixture $global:transferSource.ContentItem[$single]
    $global:transferTarget.ContentItem[$single].versions[0].hash = (Get-FileHash -LiteralPath $singleFile.FullName -Algorithm SHA256).Hash
    Assert-TransferImported $singleItem $singleExport
    $global:transferTarget.ContentItem[$single].versions[0].hash = 'incorrect'
    Assert-Throws { Assert-TransferImported $singleItem $singleExport } 'content hash differs'
    $global:transferTarget.ContentItem[$single].versions[0].hash = (Get-FileHash -LiteralPath $singleFile.FullName -Algorithm SHA256).Hash
    $global:transferTarget.ContentItem[$single] | Add-Member -NotePropertyName unexpectedMetadata -NotePropertyValue 'different'
    Assert-Throws { Assert-TransferImported $singleItem $singleExport } 'metadata does not match'
    $global:transferGenerateUploadHash = $true
    $preflight = Get-TransferPreflight $loaded 'https://target.example'
    $result = Invoke-TransferApply $loaded 'https://target.example' (New-Choices $preflight) $true
    $global:transferGenerateUploadHash = $false
    Assert-True $result.success 'single-file import accepts the verified server-generated hash'

    $global:transferServer = 'source'
    $prepared = New-TransferPlan -Server 'https://source.example' -Items $selected
    $global:transferServer = 'target'
    $global:transferTarget = @{ TaskSequence = @{}; StepDefinition = @{}; ContentItem = @{} }
    $other = '55555555-5555-5555-5555-555555555555'
    $global:transferTarget.ContentItem[$other] = [pscustomobject]@{ id = $other; name = 'Shared content'; versions = @() }
    $loaded = Read-TransferPlan $prepared.planPath 'https://target.example'
    $preflight = Get-TransferPreflight $loaded 'https://target.example'
    Assert-True (@($preflight.items | Where-Object { $_.conflict -eq 'SameNameDifferentId' }).Count -eq 1) 'different GUID name collision'
    Assert-Throws { Invoke-TransferApply $loaded 'https://target.example' (New-Choices $preflight) $true } 'not safe'
    $choices = New-Choices $preflight
    ($choices | Where-Object { $_.key -eq "ContentItem/$content" }).action = 'Skip'
    $result = Invoke-TransferApply $loaded 'https://target.example' $choices $true
    Assert-True (-not $result.success -and @($result.results | Where-Object { $_.status -eq 'Blocked' }).Count -eq 3) 'skipped dependency blocks all dependents'
    Assert-True (Test-Path $prepared.planPath) 'partial staging retained'

    $global:transferTarget.ContentItem.Clear()
    $global:transferFailUpload = '2'
    $preflight = Get-TransferPreflight $loaded 'https://target.example'
    $result = Invoke-TransferApply $loaded 'https://target.example' (New-Choices $preflight) $true
    Assert-True (@($result.results | Where-Object { $_.status -eq 'Failed' }).Count -eq 1) 'failed upload is reported'
    Assert-True (@($result.results | Where-Object { $_.status -eq 'Blocked' }).Count -eq 3) 'failed dependency blocks downstream imports'
    Assert-True ($global:transferTarget.ContentItem.ContainsKey($content)) 'partial metadata creation is visible after failed second version'
    Assert-True (@($result.results | Where-Object { $_.status -eq 'Failed' -and $_.error -match 'partially changed' }).Count -eq 1) 'partial failure explains destination may have changed'
    $global:transferFailUpload = ''
    Add-Content -LiteralPath (Join-Path (Split-Path $prepared.planPath) "ContentItem\$content\$content\1\$content.wim") -Value 'tamper'
    Assert-Throws { Read-TransferPlan $prepared.planPath 'https://target.example' } 'changed since preparation'

    $global:transferServer = 'source'
    $builtInStep = '00000001-0000-0000-0000-000000000002'
    $builtInVersion = '5f666533-9e61-407c-f8bb-08dc9ff6a5e9'
    $builtInContent = '00000000-0000-0000-0000-000000000002'
    $global:transferSource.StepDefinition[$builtInStep] = [pscustomobject]@{
        id = $builtInStep; name = 'Built-in step'; readOnly = $true
        versions = @(@{ id = $builtInVersion; versionNo = 1; options = @() })
    }
    $global:transferSource.ContentItem[$builtInContent] = [pscustomobject]@{
        id = $builtInContent; name = 'DeployR Windows content'; readOnly = $true; contentItemType = 'Folder'
        versions = @(@{ id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa3'; versionNo = 1; hash = 'source' })
    }
    $global:transferSource.TaskSequence[$ts].versions[0].steps = @(
        @{ typeId = $builtInStep; stepDefinitionVersionNo = 1; stepDefinitionVersionId = $builtInVersion
           contentItems = @{ windows = "${builtInContent}:1" } }
    )
    $inventoryResult = Get-TransferInventoryResult
    Assert-True (@($inventoryResult.contentItems | Where-Object id -eq $builtInContent).Count -eq 0 -and
        @($inventoryResult.stepDefinitions | Where-Object id -eq $builtInStep).Count -eq 0) 'built-ins are hidden from selectable inventory'
    Assert-Throws { New-TransferPlan -Server 'https://source.example' -Items @(@{ type = 'StepDefinition'; id = $builtInStep }) } 'built-in and cannot be selected'
    Assert-Throws { New-TransferPlan -Server 'https://source.example' -Items @(@{ type = 'ContentItem'; id = $builtInContent }) } 'built-in and cannot be selected'
    $global:transferExports.Clear()
    $prepared = New-TransferPlan -Server 'https://source.example' -Items $selected
    Assert-True (@($prepared.items | Where-Object { $_.builtIn }).Count -eq 2) 'built-ins recorded as dependencies'
    Assert-True (@($global:transferExports | Where-Object { $_ -in @("StepDefinition/$builtInStep", "ContentItem/$builtInContent") }).Count -eq 0) 'built-ins were not exported'
    Assert-True (-not (Test-Path (Join-Path (Split-Path $prepared.planPath) "ContentItem\$builtInContent"))) 'built-in WIM not staged'
    $global:transferServer = 'target'
    $global:transferTarget = @{ TaskSequence = @{}; StepDefinition = @{}; ContentItem = @{} }
    $global:transferWrites.Clear()
    $global:transferTarget.StepDefinition[$builtInStep] = Copy-TransferFixture $global:transferSource.StepDefinition[$builtInStep]
    $global:transferTarget.ContentItem[$builtInContent] = Copy-TransferFixture $global:transferSource.ContentItem[$builtInContent]
    $global:transferTarget.ContentItem[$builtInContent].name = 'Destination Windows content'
    $global:transferTarget.ContentItem[$builtInContent].versions[0].hash = 'different-destination-content'
    $loaded = Read-TransferPlan $prepared.planPath 'https://target.example'
    $preflight = Get-TransferPreflight $loaded 'https://target.example'
    Assert-True (@($preflight.items | Where-Object { $_.builtIn -and $_.action -eq 'Reuse' -and $_.conflict -eq 'BuiltInAvailable' }).Count -eq 2) 'different built-in metadata needs no review'
    $staleChoices = New-Choices $preflight
    Assert-Throws { Invoke-TransferImport (@($loaded.plan.items | Where-Object { $_.builtIn })[0]) '' 'Create' } 'cannot be transferred'
    $global:transferTarget.StepDefinition[$builtInStep].versions[0].id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa4'
    Assert-Throws { Invoke-TransferApply $loaded 'https://target.example' $staleChoices $true } 'state changed'
    $preflight = Get-TransferPreflight $loaded 'https://target.example'
    Assert-True (@($preflight.items | Where-Object { $_.key -eq "StepDefinition/$builtInStep" -and $_.conflict -eq 'BuiltInUnavailable' }).Count -eq 1) 'missing pinned built-in version is unavailable'
    $global:transferTarget.StepDefinition[$builtInStep].versions[0].id = $builtInVersion
    $global:transferTarget.ContentItem[$builtInContent].readOnly = $false
    $preflight = Get-TransferPreflight $loaded 'https://target.example'
    Assert-True (@($preflight.items | Where-Object { $_.key -eq "ContentItem/$builtInContent" -and $_.conflict -eq 'BuiltInUnavailable' }).Count -eq 1) 'matching custom destination item is not treated as built-in'
    $global:transferTarget.ContentItem[$builtInContent].readOnly = $true
    $global:transferTarget.ContentItem.Remove($builtInContent)
    $preflight = Get-TransferPreflight $loaded 'https://target.example'
    Assert-True (@($preflight.items | Where-Object { $_.key -eq "ContentItem/$builtInContent" -and $_.action -eq 'Skip' }).Count -eq 1) 'missing built-in content is skipped automatically'
    $result = Invoke-TransferApply $loaded 'https://target.example' (New-Choices $preflight) $true
    Assert-True (-not $result.success -and @($result.results | Where-Object { $_.key -eq "TaskSequence/$ts" -and $_.status -eq 'Blocked' }).Count -eq 1 -and $global:transferWrites.Count -eq 0) 'missing built-in blocks dependents without writes'
    $global:transferTarget.ContentItem[$builtInContent] = Copy-TransferFixture $global:transferSource.ContentItem[$builtInContent]
    $global:transferTarget.ContentItem[$builtInContent].versions[0].hash = 'different-destination-content'
    $preflight = Get-TransferPreflight $loaded 'https://target.example'
    $global:transferBuiltInReads = 0
    $global:transferMutateBuiltInAt = 4
    $result = Invoke-TransferApply $loaded 'https://target.example' (New-Choices $preflight) $true
    Assert-True (-not $result.success -and $global:transferWrites.Count -eq 0 -and
        @($result.results | Where-Object { $_.key -eq "TaskSequence/$ts" -and $_.error -match 'Built-in dependency.*changed' }).Count -eq 1) 'built-in change after reuse prevents dependent writes'
    $global:transferMutateBuiltInAt = 0
    $global:transferTarget.StepDefinition[$builtInStep].versions[0].id = $builtInVersion
    $preflight = Get-TransferPreflight $loaded 'https://target.example'
    $result = Invoke-TransferApply $loaded 'https://target.example' (New-Choices $preflight) $true
    Assert-True ($result.success -and @($result.results | Where-Object { $_.status -eq 'Reused' }).Count -eq 2) 'built-ins reused without requiring matching content'
    Assert-True ($global:transferWrites.Count -eq 1 -and $global:transferWrites[0] -eq "TaskSequence/$ts") 'only custom task sequence was imported'

    $enrollmentToken = '00000000-0000-0000-0000-000000000007'
    $global:transferServer = 'source'
    $global:transferSource.ContentItem[$enrollmentToken] = [pscustomobject]@{
        id = $enrollmentToken; name = 'DeployR Entra ID join bulk enrollment token'; readOnly = $false
        contentItemType = 'Folder'; versions = @()
    }
    $tokenFixture = Copy-TransferFixture $global:transferSource.ContentItem[$enrollmentToken]
    $global:transferSource.TaskSequence[$ts].versions[0].steps = @(
        @{ isGroup = $true; contentItems = @{ token = "${enrollmentToken}:1" } }
    )
    $inventoryResult = Get-TransferInventoryResult
    Assert-True (@($inventoryResult.contentItems | Where-Object id -eq $enrollmentToken).Count -eq 0) 'editable enrollment token is hidden from selection'
    Assert-Throws { New-TransferPlan -Server 'https://source.example' -Items @(@{ type = 'ContentItem'; id = $enrollmentToken }) } 'enrollment token'
    Assert-Throws { Invoke-TransferImport ([pscustomobject]@{ type = 'ContentItem'; id = $enrollmentToken; key = "ContentItem/$enrollmentToken"; builtIn = $false; readOnly = $false }) '' 'Create' } 'cannot be transferred'
    foreach ($targetHasToken in @($false, $true)) {
        $global:transferServer = 'source'
        if ($targetHasToken) { $global:transferSource.ContentItem.Remove($enrollmentToken) }
        $global:transferExports.Clear()
        $prepared = New-TransferPlan -Server 'https://source.example' -Items $selected
        Assert-True (@($global:transferExports | Where-Object { $_ -eq "ContentItem/$enrollmentToken" }).Count -eq 0) 'enrollment token is never exported'
        Assert-True (-not (Test-Path (Join-Path (Split-Path $prepared.planPath) "ContentItem\$enrollmentToken"))) 'no enrollment token is staged'
        $exported = Export-TransferPlan -Path $prepared.planPath -Server 'https://source.example' -Destination (Join-Path $fixture 'exports') -Activity { param($message) }
        Assert-True (-not (Test-Path (Join-Path $exported.folder "ContentItem\$enrollmentToken"))) 'local export excludes enrollment token'
        $global:transferServer = 'target'
        $global:transferTarget = @{ TaskSequence = @{}; StepDefinition = @{}; ContentItem = @{} }
        if ($targetHasToken) { $global:transferTarget.ContentItem[$enrollmentToken] = Copy-TransferFixture $tokenFixture }
        $global:transferWrites.Clear()
        $loaded = Read-TransferPlan $prepared.planPath 'https://target.example'
        $preflight = Get-TransferPreflight $loaded 'https://target.example'
        Assert-True (@($preflight.items | Where-Object { $_.id -eq $enrollmentToken -and $_.action -eq 'Omit' -and $_.reason -match 'not exported or transferred' }).Count -eq 1) 'enrollment token is reported as intentionally omitted'
        $result = Invoke-TransferApply $loaded 'https://target.example' (New-Choices $preflight) $true
        Assert-True ($result.success -and @($result.results | Where-Object { $_.id -eq $enrollmentToken -and $_.status -eq 'NotTransferred' -and $_.note -match 'not exported or transferred' }).Count -eq 1) 'omitted token does not fail the transfer'
        Assert-True ($global:transferWrites.Count -eq 1 -and $global:transferWrites[0] -eq "TaskSequence/$ts") 'dependent task sequence imports without token writes'
    }
    $global:transferServer = 'source'
    $prepared = New-TransferPlan -Server 'https://source.example' -Items $selected
    $operation = Split-Path $prepared.planPath
    $modifiedPlan = Get-Content -LiteralPath $prepared.planPath -Raw | ConvertFrom-Json
    $modifiedToken = @($modifiedPlan.items | Where-Object id -eq $enrollmentToken)[0]
    $modifiedToken.builtIn = $false
    $modifiedPlan | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath $prepared.planPath
    Assert-Throws { Read-TransferPlan $prepared.planPath 'https://target.example' } 'Enrollment token content cannot be exported or transferred'
    $modifiedToken.builtIn = $true
    $tokenFolder = Join-Path $operation "ContentItem\$enrollmentToken"
    New-Item -ItemType Directory -Path $tokenFolder -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $tokenFolder 'fixture.txt') -Value 'not a real token'
    $modifiedPlan.files = @(Get-TransferFiles $operation)
    $modifiedPlan | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath $prepared.planPath
    Assert-Throws { Read-TransferPlan $prepared.planPath 'https://target.example' } 'Enrollment token content cannot be exported or transferred'

    $global:transferServer = 'source'
    $duplicateA = '88888888-8888-8888-8888-888888888881'
    $duplicateB = '88888888-8888-8888-8888-888888888882'
    $global:transferSource.StepDefinition[$duplicateA] = [pscustomobject]@{ id = $duplicateA; name = 'Duplicate step'; versions = @(@{ id = '88888888-8888-8888-8888-888888888883'; versionNo = 1; options = @() }) }
    $global:transferSource.StepDefinition[$duplicateB] = [pscustomobject]@{ id = $duplicateB; name = ' duplicate STEP'; versions = @(@{ id = '88888888-8888-8888-8888-888888888884'; versionNo = 1; options = @() }) }
    $prepared = New-TransferPlan -Server 'https://source.example' -Items @(@{ type = 'StepDefinition'; id = $duplicateA }, @{ type = 'StepDefinition'; id = $duplicateB })
    $global:transferServer = 'target'
    $global:transferTarget = @{ TaskSequence = @{}; StepDefinition = @{}; ContentItem = @{} }
    $global:transferWrites.Clear()
    $loaded = Read-TransferPlan $prepared.planPath 'https://target.example'
    $preflight = Get-TransferPreflight $loaded 'https://target.example'
    $duplicateItems = @($preflight.items | Where-Object { $_.action -eq 'Review' -and $_.conflict -eq 'SameNameDifferentId' -and $_.reason -match 'Another selected item has the same name' })
    Assert-True ($duplicateItems.Count -eq 2) 'two new same-named step definitions are both flagged for review at preflight'
    Assert-True (@($duplicateItems | Where-Object { $_.id -eq $duplicateA -and @($_.nameConflicts).Count -eq 1 -and $_.nameConflicts[0].id -eq $duplicateB }).Count -eq 1) 'duplicate review lists the other selected item'
    Assert-Throws { Invoke-TransferApply $loaded 'https://target.example' (New-Choices $preflight) $true } 'not safe'
    Assert-True ($global:transferWrites.Count -eq 0) 'duplicate names cannot be created'
    Write-Host 'PASS: selected items with the same type and name are flagged for review before any import'

    $a = '{"id":"11111111-1111-1111-1111-111111111111","settings":{"relativePath":"first"}}' | ConvertFrom-Json
    $b = '{"id":"11111111-1111-1111-1111-111111111111","settings":{"relativePath":"second"}}' | ConvertFrom-Json
    Assert-True ((Get-TransferObjectHash (ConvertTo-TransferComparison $a 'TaskSequence')) -ne (Get-TransferObjectHash (ConvertTo-TransferComparison $b 'TaskSequence'))) 'task setting relativePath is significant'
    $existingExport = 'D:\GitHub\2Pint-DeployR\Samples\PreCache\PreCacheTSImportFile.json'
    if (Test-Path -LiteralPath $existingExport) {
        $actualReferences = @(Get-TransferReferences 'TaskSequence' (Get-Content -LiteralPath $existingExport -Raw | ConvertFrom-Json))
        Assert-True (@($actualReferences | Where-Object { $_.type -eq 'StepDefinition' -and $_.id -eq '00000001-0000-0000-0000-000000000002' -and $_.version -eq '1' -and $_.versionId -eq '5f666533-9e61-407c-f8bb-08dc9ff6a5e9' }).Count -eq 1) 'existing export pinned built-in step version'
        Assert-True (@($actualReferences | Where-Object { $_.type -eq 'ContentItem' -and $_.id -eq '00000000-0000-0000-0000-000000000002' -and $_.version -eq '1' }).Count -eq 1) 'existing export nested group content reference'
    }
    'Companion transfer mock tests passed.'
}
finally {
    $env:ProgramData = $oldProgramData
    if (Test-Path -LiteralPath $fixture) { Remove-Item -LiteralPath $fixture -Recurse -Force }
}
