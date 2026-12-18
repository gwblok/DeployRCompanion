#Requires -Version 7.0
<#
.SYNOPSIS
    Stages and transfers DeployR items between independently authenticated workers.
.DESCRIPTION
    TransferPrepare writes a GUID-named operation under ProgramData\DeployRCompanion\Transfer.
    TransferPreflight is read-only. TransferApply requires confirmed=true and one
    decision with its preflight stateToken for every item. The plan binds the
    source URL, dependency graph and SHA-256 hashes of every staged file.
    Failed or skipped operations are retained for review; a completely successful
    operation is removed. No credentials are included in the plan.

    All actions use an already-connected, independent WorkerSession. Requests:
      TransferInventory: {server,modulePath}
      TransferPrepare: {server,modulePath,items:[{type,id}],stagingRoot?}
      TransferPreflight: {server,modulePath,planPath}
      TransferApply: {server,modulePath,planPath,confirmed:true,
                      decisions:[{key,action,stateToken}]}
    Inventory returns taskSequences, contentItems, stepDefinitions arrays of
    {id,name}. Prepare returns planPath, sourceServer, counts and items with
    key, type, id, name, isDependency, exportPath, sourceFingerprint and
    references. Preflight returns planPath, sourceServer, destinationServer and
    items with key, type, id, name, isDependency, action (Create/Reuse/Review/Omit),
    conflict (None/SameId/SameNameDifferentId/BuiltInAvailable/BuiltInUnavailable/EnrollmentTokenExcluded), existingName,
    nameConflicts, readOnly, reason and stateToken. SameNameDifferentId is also reported when another
    selected item of the same type has the same name. Every item requires a decision. Create and Reuse also allow Skip;
    SameId Review allows Skip or Overwrite; SameNameDifferentId only allows Skip.
    Built-in step definitions and content items are never exported or imported.
    Dependencies are usable only when the destination has the required IDs and versions.
    Enrollment-token references are omitted without blocking dependents.
    Apply returns success, planPath, stagingRetained and per-item results with
    key, type, id, action, status, error and optional note. Check success even if worker
    execution completed: Failed or Blocked results indicate a partial transfer.
.NOTES
    Author: Copilot
    Created: 2026-12-15
    Change History:
    2026-12-17 - Exclude enrollment-token content without blocking dependent transfers.
    2026-12-17 - Verify server-generated single-file hashes when the source has no hash.
    2026-12-17 - Flag selected items that share a type and name as Review before any import.
    2026-12-15 - Add isolated server-to-server transfer operations.
    2026-12-16 - Record the DeployR export and import commands for the app's PowerShell console.
    2026-12-16 - Check the current item for built-in content and report accurately whether a failed item may have changed the destination.
    2026-12-15 - Validate pinned step versions and match installed compressed import layout.
    2026-12-15 - Exclude built-in content and verify destination dependencies without transferring them.
    2026-12-15 - Report inventory and export progress during transfers.
    2026-12-15 - Export verified staged items to a user-selected local folder.
#>

# Loaded here so the script also works when dot-sourced on its own; the trace is skipped when no log path is set.
if (-not (Get-Command Write-CommandTrace -ErrorAction SilentlyContinue)) { . (Join-Path $PSScriptRoot 'CompanionCommandTrace.ps1') }

function Test-TransferEnrollmentToken {
    param([string]$Type, [string]$Id)
    return $Type -eq 'ContentItem' -and $Id -ieq '00000000-0000-0000-0000-000000000007'
}

function Get-TransferHash {
    param([string]$Text)
    $bytes = [Text.Encoding]::UTF8.GetBytes($Text)
    return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
}

function ConvertTo-TransferCanonical {
    param([AllowNull()][object]$Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [array]) {
        $result = [object[]]::new($Value.Length)
        for ($i = 0; $i -lt $Value.Length; $i++) { $result[$i] = ConvertTo-TransferCanonical $Value[$i] }
        return ,$result
    }
    if ($Value -is [System.Collections.IDictionary]) {
        $result = [ordered]@{}
        foreach ($key in @($Value.Keys | Sort-Object)) { $result[$key] = ConvertTo-TransferCanonical $Value[$key] }
        return $result
    }
    if ($Value -is [pscustomobject]) {
        $result = [ordered]@{}
        foreach ($property in @($Value.PSObject.Properties | Sort-Object Name)) {
            $result[$property.Name] = ConvertTo-TransferCanonical $property.Value
        }
        return $result
    }
    return $Value
}

function Get-TransferObjectHash {
    param([object]$Value)
    return Get-TransferHash ((ConvertTo-TransferCanonical $Value | ConvertTo-Json -Depth 100 -Compress))
}

function ConvertTo-TransferComparison {
    param([AllowNull()][object]$Value, [string]$Type, [int]$Depth = 0, [bool]$ContentVersion = $false)
    if ($null -eq $Value) { return $null }
    if ($Value -is [array]) {
        $result = [object[]]::new($Value.Length)
        for ($i = 0; $i -lt $Value.Length; $i++) { $result[$i] = ConvertTo-TransferComparison $Value[$i] $Type $Depth $ContentVersion }
        return ,$result
    }
    if ($Value -is [pscustomobject]) {
        $result = [ordered]@{}
        foreach ($property in @($Value.PSObject.Properties | Sort-Object Name)) {
            if ($property.Name -in @('createdDate', 'lastModifiedDate') -and $Value.PSObject.Properties['id']) { continue }
            if ($property.Name -eq 'versionsCount' -and $Depth -eq 0) { continue }
            if ($property.Name -eq 'relativePath' -and $ContentVersion) { continue }
            $versionObject = $Depth -eq 0 -and $Type -eq 'ContentItem' -and $property.Name -eq 'versions'
            $result[$property.Name] = ConvertTo-TransferComparison $property.Value $Type ($Depth + 1) $versionObject
        }
        return $result
    }
    return $Value
}

function Get-TransferGuid {
    param([string]$Value, [string]$Context)
    $parsed = [guid]::Empty
    if (-not [guid]::TryParse($Value, [ref]$parsed) -or $parsed -eq [guid]::Empty) {
        throw "Invalid $Context GUID '$Value'."
    }
    return $parsed.ToString()
}

function Get-TransferRoot {
    if ([string]::IsNullOrWhiteSpace($env:ProgramData)) { throw 'ProgramData is not available.' }
    return [IO.Path]::GetFullPath((Join-Path $env:ProgramData 'DeployRCompanion\Transfer'))
}

function Protect-TransferOperation {
    param([string]$Path)
    if (-not $IsWindows) { throw 'Transfer staging requires Windows access control.' }
    $currentUser = [Security.Principal.WindowsIdentity]::GetCurrent().User
    $acl = [Security.AccessControl.DirectorySecurity]::new()
    $acl.SetAccessRuleProtection($true, $false)
    $acl.SetOwner($currentUser)
    $inheritance = [Security.AccessControl.InheritanceFlags]'ContainerInherit, ObjectInherit'
    foreach ($sid in @($currentUser, [Security.Principal.SecurityIdentifier]::new('S-1-5-18'), [Security.Principal.SecurityIdentifier]::new('S-1-5-32-544'))) {
        $rule = [Security.AccessControl.FileSystemAccessRule]::new($sid, [Security.AccessControl.FileSystemRights]::FullControl, $inheritance, [Security.AccessControl.PropagationFlags]::None, [Security.AccessControl.AccessControlType]::Allow)
        $acl.AddAccessRule($rule)
    }
    Set-Acl -LiteralPath $Path -AclObject $acl -ErrorAction Stop
}

function Assert-TransferOperationSecurity {
    param([string]$Path)
    if (-not $IsWindows) { throw 'Transfer staging requires Windows access control.' }
    $currentUser = [Security.Principal.WindowsIdentity]::GetCurrent().User
    $acl = Get-Acl -LiteralPath $Path -ErrorAction Stop
    if (-not $acl.AreAccessRulesProtected -or $acl.GetOwner([Security.Principal.SecurityIdentifier]) -ne $currentUser) {
        throw 'Transfer staging ownership or access control is unsafe. Prepare the transfer again.'
    }
    $allowed = @($currentUser.Value, 'S-1-5-18', 'S-1-5-32-544')
    foreach ($rule in $acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])) {
        if ($rule.IsInherited -or ($rule.AccessControlType -eq [Security.AccessControl.AccessControlType]::Allow -and $rule.IdentityReference.Value -notin $allowed)) {
            throw 'Transfer staging access control is unsafe. Prepare the transfer again.'
        }
    }
}

function Assert-TransferNoLinks {
    param([string]$Path)
    $current = [IO.Path]::GetFullPath($Path)
    while ($current) {
        if (Test-Path -LiteralPath $current) {
            $entry = Get-Item -LiteralPath $current -Force -ErrorAction Stop
            if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                throw "Transfer staging cannot contain or traverse a link: $current"
            }
        }
        $parent = [IO.Path]::GetDirectoryName($current)
        if ($parent -eq $current) { break }
        $current = $parent
    }
}

function Resolve-TransferPlanPath {
    param([string]$Path)
    $root = Get-TransferRoot
    $full = [IO.Path]::GetFullPath($Path)
    $operation = [IO.Path]::GetDirectoryName($full)
    if ([IO.Path]::GetFileName($full) -cne 'plan.json' -or
        [IO.Path]::GetDirectoryName($operation) -ine $root -or
        [IO.Path]::GetFileName($operation) -cnotmatch '^[0-9a-f]{32}$') {
        throw 'The transfer plan must be plan.json in a GUID operation folder under ProgramData\DeployRCompanion\Transfer.'
    }
    Assert-TransferNoLinks $full
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { throw "Transfer plan not found: $full" }
    Assert-TransferOperationSecurity $operation
    return $full
}

function Get-TransferFiles {
    param([string]$Operation, [string]$ItemFolder)
    Assert-TransferNoLinks $Operation
    $scanRoot = if ($ItemFolder) { $ItemFolder } else { $Operation }
    Assert-TransferNoLinks $scanRoot
    $files = @()
    foreach ($entry in @(Get-ChildItem -LiteralPath $scanRoot -Force -Recurse)) {
        if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Transfer staging contains a link: $($entry.FullName)" }
        if ($entry.PSIsContainer -or $entry.FullName -ieq (Join-Path $Operation 'plan.json')) { continue }
        $relative = [IO.Path]::GetRelativePath($Operation, $entry.FullName)
        $files += [ordered]@{ path = $relative; hash = (Get-FileHash -LiteralPath $entry.FullName -Algorithm SHA256).Hash.ToLowerInvariant(); length = $entry.Length }
    }
    return @($files | Sort-Object path)
}

function Assert-TransferItemStaged {
    param([hashtable]$Loaded, [object]$Item)
    $null = Resolve-TransferPlanPath $Loaded.path
    $plan = Get-Content -LiteralPath $Loaded.path -Raw | ConvertFrom-Json
    if ((Get-TransferObjectHash $plan) -cne $Loaded.planHash) { throw 'The staged plan changed since review; prepare and review again.' }
    if ($Item.builtIn) { return }
    $relative = Join-Path $Item.type $Item.id
    $folder = Join-Path $Loaded.operation $relative
    $prefix = $relative.TrimEnd('\') + '\'
    $expected = @($Loaded.plan.files | Where-Object { ([string]$_.path).StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) } | Sort-Object path)
    if ((Get-TransferObjectHash $expected) -cne (Get-TransferObjectHash @(Get-TransferFiles $Loaded.operation $folder))) {
        throw "Staged files changed for $($Item.key); prepare and review again."
    }
}

function Get-TransferInventory {
    param([scriptblock]$Activity)
    $result = @{}
    foreach ($type in @('TaskSequence', 'ContentItem', 'StepDefinition')) {
        if ($Activity) { & $Activity "Loading $type inventory from the server..." }
        $timer = [Diagnostics.Stopwatch]::StartNew()
        Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters ([ordered]@{ Type = $type }) -Assign ('$' + $type + 'Items') -Why "Lists every $type on the server for the transfer picker." -Once "list-$type"
        $items = @(Get-DeployRMetadata -Type $type -ErrorAction Stop | Where-Object { $_ })
        $seen = @{}
        $result[$type] = @($items | ForEach-Object {
            $id = Get-TransferGuid ([string]$_.id) "$type inventory"
            if ($seen.ContainsKey($id)) { throw "Duplicate $type ID $id on the server." }
            $seen[$id] = $true
            [pscustomobject]@{ id = $id; name = [string]$_.name; readOnly = ($_.readOnly -eq $true) }
        } | Sort-Object name, id)
        if ($Activity) { & $Activity ("Loaded {0} {1} items in {2:N1} seconds." -f $result[$type].Count, $type, $timer.Elapsed.TotalSeconds) }
    }
    return $result
}

function Get-TransferInventoryResult {
    param([scriptblock]$Activity)
    $inventory = Get-TransferInventory -Activity $Activity
    return @{
        taskSequences = @($inventory.TaskSequence)
        contentItems = @($inventory.ContentItem | Where-Object { -not $_.readOnly -and -not (Test-TransferEnrollmentToken 'ContentItem' $_.id) })
        stepDefinitions = @($inventory.StepDefinition | Where-Object { -not $_.readOnly })
    }
}

function Get-TransferDetail {
    param([string]$Type, [string]$Id)
    $detail = @(Get-DeployRMetadata -Type $Type -Id $Id -ErrorAction Stop)
    if ($detail.Count -ne 1 -or (Get-TransferGuid ([string]$detail[0].id) "$Type detail") -ne $Id) {
        throw "Server returned invalid $Type detail for $Id."
    }
    return $detail[0]
}

function Get-TransferReferences {
    param([string]$Type, [object]$Item)
    $refs = [System.Collections.Generic.List[object]]::new()
    function Add-TransferReference([string]$ReferenceType, [string]$Value, [string]$Location, [string]$VersionId = '') {
        if ([string]::IsNullOrWhiteSpace($Value)) { return }
        $parts = $Value -split ':', 2
        $id = Get-TransferGuid $parts[0] "$Location reference"
        if ($VersionId) { $VersionId = Get-TransferGuid $VersionId "$Location version" }
        $refs.Add([pscustomobject]@{ type = $ReferenceType; id = $id; version = if ($parts.Count -eq 2) { $parts[1] } else { '' }; versionId = $VersionId })
    }
    function Visit-TransferStep([object]$Step) {
        if ($null -eq $Step) { throw 'A task sequence contains an empty step.' }
        $typeId = [string]$Step.typeId
        if (-not $typeId -and $Step.type) { $typeId = [string]$Step.type.id }
        if (-not $typeId -and $Step.type.versions) { $typeId = [string]$Step.type.versions[0].stepDefinitionId }
        if ($typeId) {
            $version = [string]$Step.stepDefinitionVersionNo
            if ($version) { $typeId = "${typeId}:$version" }
            Add-TransferReference 'StepDefinition' $typeId 'step definition' ([string]$Step.stepDefinitionVersionId)
        }
        elseif (-not $Step.isGroup) { throw "Task sequence step '$($Step.name)' has no step definition ID." }
        if ($Step.contentItems) {
            foreach ($p in $Step.contentItems.PSObject.Properties) {
                Add-TransferReference 'ContentItem' ([string]$p.Value) "step content '$($p.Name)'"
            }
        }
        if ($Step.settings -and $Step.settings.childTaskSequenceId) {
            Add-TransferReference 'TaskSequence' ([string]$Step.settings.childTaskSequenceId) 'child task sequence'
        }
        foreach ($member in @($Step.groupMembers | Where-Object { $_ })) { Visit-TransferStep $member }
    }
    if ($Type -eq 'TaskSequence') {
        if ($null -eq $Item.versions) { throw "Task sequence $($Item.id) has no version metadata." }
        foreach ($version in @($Item.versions)) {
            foreach ($step in @($version.steps | Where-Object { $_ })) { Visit-TransferStep $step }
        }
    }
    elseif ($Type -eq 'StepDefinition') {
        if ($null -eq $Item.versions) { throw "Step definition $($Item.id) has no version metadata." }
        foreach ($version in @($Item.versions)) {
            foreach ($option in @($version.options | Where-Object { $_ })) {
                $referenceType = switch ([string]$option.type) {
                    'Content' { 'ContentItem' }
                    'ContentItem' { 'ContentItem' }
                    'TaskSequence' { 'TaskSequence' }
                    'StepDefinition' { 'StepDefinition' }
                    default { '' }
                }
                if ($referenceType) { Add-TransferReference $referenceType ([string]$option.defaultValue) "step definition option '$($option.name)'" }
            }
        }
    }
    return @($refs | Sort-Object type, id, version, versionId -Unique)
}

function Assert-TransferContentMetadata {
    param([object]$Item)
    $seen = @{}
    if (@($Item.versions | Where-Object { $null -ne $_ }).Count -eq 0) { throw "Content $($Item.id) has no content versions to export." }
    foreach ($version in @($Item.versions)) {
        $number = [string]$version.versionNo
        if ($number -cnotmatch '^[1-9][0-9]*$' -or $seen.ContainsKey($number)) { throw "Invalid or duplicate content version '$number' on $($Item.id)." }
        $seen[$number] = $true
        if (-not $version.relativePath -or [long]$version.contentSize -le 0) { throw "Content $($Item.id) version $number has no downloadable content." }
        $relative = ([string]$version.relativePath).Replace('/', '\')
        if ($relative.StartsWith('\') -and -not $relative.StartsWith('\\')) { $relative = $relative.Substring(1) }
        $segments = @($relative -split '\\')
        if ([IO.Path]::IsPathRooted($relative) -or $relative.Contains(':') -or
            @($segments | Where-Object { -not $_ -or $_ -in @('.', '..') -or $_.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0 -or $_.EndsWith('.') -or $_.EndsWith(' ') }).Count -gt 0) {
            throw "Content $($Item.id) version $number has an unsafe relative path."
        }
    }
}

function ConvertTo-TransferImportLayout {
    param([object]$Item, [string]$Folder)
    if ($Item.contentItemType -ne 'Folder') { return }
    Assert-TransferContentMetadata $Item
    foreach ($version in @($Item.versions)) {
        $directory = Join-Path (Join-Path $Folder ([string]$Item.id)) ([string]$version.versionNo)
        Assert-TransferNoLinks $directory
        if (-not (Test-Path -LiteralPath $directory -PathType Container)) { throw "Export is missing content $($Item.id) version $($version.versionNo)." }
        $entries = @(Get-ChildItem -LiteralPath $directory -Force)
        if ($entries.Count -ne 1 -or $entries[0].PSIsContainer -or ($entries[0].Attributes -band [IO.FileAttributes]::ReparsePoint) -or
            $entries[0].Length -le 0 -or $entries[0].Extension -ine '.wim') {
            throw "Export of folder content $($Item.id) version $($version.versionNo) must contain exactly one nonempty compressed WIM."
        }
        $expectedName = "$($Item.id).wim"
        if ($entries[0].Name -ine $expectedName) {
            Rename-Item -LiteralPath $entries[0].FullName -NewName $expectedName -ErrorAction Stop
        }
    }
}

function Assert-TransferVersions {
    param([object]$Item, [string]$Folder)
    Assert-TransferContentMetadata $Item
    foreach ($version in @($Item.versions)) {
        $number = [string]$version.versionNo
        $directory = Join-Path (Join-Path $Folder ([string]$Item.id)) $number
        if (-not (Test-Path -LiteralPath $directory -PathType Container)) { throw "Export is missing content $($Item.id) version $number." }
        $files = @(Get-ChildItem -LiteralPath $directory -Force -File)
        if ($files.Count -ne 1 -or $files[0].Length -le 0) { throw "Export of content $($Item.id) version $number must contain exactly one nonempty file." }
        if ($Item.contentItemType -eq 'Folder' -and $files[0].Name -ine "$($Item.id).wim") {
            throw "Export of folder content $($Item.id) version $number is not the expected compressed WIM."
        }
    }
}

function Assert-TransferReferenceVersions {
    param([object[]]$Items, [string]$Operation)
    foreach ($item in $Items) {
        foreach ($ref in @($item.references)) {
            $refKey = "$($ref.type)/$(Get-TransferGuid ([string]$ref.id) 'dependency')"
            $dependencies = @($Items | Where-Object { $_.key -eq $refKey })
            if ($dependencies.Count -ne 1) { throw "Missing or ambiguous dependency $refKey required by $($item.key)." }
            if ($ref.version -or $ref.versionId) {
                if ([string]$ref.version -cnotmatch '^[1-9][0-9]*$') { throw "Unsupported dependency version '$($ref.version)' in $($item.key)." }
                if (Test-TransferEnrollmentToken $ref.type $ref.id) { continue }
                $export = if ($dependencies[0].builtIn) { $dependencies[0] } else {
                    Get-Content -LiteralPath (Join-Path $Operation $dependencies[0].exportPath) -Raw | ConvertFrom-Json
                }
                if (@($export.versions | Where-Object { [string]$_.versionNo -eq [string]$ref.version }).Count -ne 1) {
                    throw "$($item.key) requires missing version $($ref.version) of $refKey."
                }
                if ($ref.versionId) {
                    $versionId = Get-TransferGuid ([string]$ref.versionId) 'dependency version'
                    $match = @($export.versions | Where-Object { [string]$_.versionNo -eq [string]$ref.version })[0]
                    if ((Get-TransferGuid ([string]$match.id) 'export version') -ne $versionId) {
                        throw "$($item.key) requires version GUID $versionId of $refKey version $($ref.version), but the source returned a different GUID."
                    }
                }
            }
        }
    }
}

function New-TransferPlan {
    param([string]$Server, [object[]]$Items, [string]$StagingRoot, [scriptblock]$Activity)
    $root = Get-TransferRoot
    if ($StagingRoot -and [IO.Path]::GetFullPath($StagingRoot).TrimEnd('\') -ine $root.TrimEnd('\')) { throw 'The staging root must be ProgramData\DeployRCompanion\Transfer.' }
    if (@($Items).Count -eq 0) { throw 'Select at least one item to transfer.' }
    $command = Get-Command Export-DeployRContentItem -ErrorAction Stop
    if (-not $command.Parameters.ContainsKey('Compressed')) { throw 'The selected DeployR.Utility does not support Export-DeployRContentItem -Compressed. Install a compatible client.' }
    Assert-TransferNoLinks $root
    New-Item -ItemType Directory -Path $root -Force | Out-Null
    Assert-TransferNoLinks $root
    $operation = Join-Path $root ([guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $operation -ErrorAction Stop | Out-Null
    try {
        Protect-TransferOperation $operation
        $inventory = Get-TransferInventory -Activity $Activity
        $queue = [System.Collections.Generic.Queue[object]]::new()
        $selected = @{}
        foreach ($item in $Items) {
            $type = [string]$item.type
            if ($type -cnotin @('TaskSequence', 'ContentItem', 'StepDefinition')) { throw "Unknown transfer type '$type'." }
            $id = Get-TransferGuid ([string]$item.id) 'selected item'
            $key = "$type/$id"
            if ($selected.ContainsKey($key)) { throw "Duplicate selected item $key." }
            $selected[$key] = $true
            $queue.Enqueue(@{ type = $type; id = $id })
        }
        $seen = @{}
        $planned = [System.Collections.Generic.List[object]]::new()
        while ($queue.Count) {
            $next = $queue.Dequeue()
            $key = "$($next.type)/$($next.id)"
            if ($seen.ContainsKey($key)) { continue }
            $seen[$key] = $true
            if ($Activity) { & $Activity "Inspecting $key and its dependencies..." }
            if (Test-TransferEnrollmentToken $next.type $next.id) {
                if ($selected.ContainsKey($key)) { throw "$key is an enrollment token and cannot be selected for export or transfer." }
                $planned.Add([ordered]@{
                    key = $key; type = $next.type; id = $next.id; name = 'DeployR Entra ID join bulk enrollment token'
                    isDependency = $true; builtIn = $true; readOnly = $true; exportPath = ''
                    sourceFingerprint = ''; versions = @(); references = @()
                })
                continue
            }
            if (@($inventory[$next.type] | Where-Object { $_.id -eq $next.id }).Count -ne 1) { throw "Referenced $key is missing or ambiguous on the source." }
            $detail = Get-TransferDetail $next.type $next.id
            $builtIn = $next.type -in @('ContentItem', 'StepDefinition') -and $detail.readOnly -eq $true
            if ($builtIn) {
                if ($selected.ContainsKey($key)) { throw "$key is built-in and cannot be selected for transfer." }
                if ([string]::IsNullOrWhiteSpace([string]$detail.name)) { throw "Built-in $key has no name." }
                $planned.Add([ordered]@{
                    key = $key; type = $next.type; id = $next.id; name = [string]$detail.name
                    isDependency = $true; builtIn = $true; readOnly = $true; exportPath = ''
                    sourceFingerprint = Get-TransferObjectHash $detail
                    versions = @($detail.versions | ForEach-Object { [ordered]@{ id = [string]$_.id; versionNo = $_.versionNo } })
                    references = @()
                })
                continue
            }
            if ($next.type -eq 'ContentItem') { Assert-TransferContentMetadata $detail }
            $before = Get-TransferObjectHash $detail
            $sourceExport = Get-DeployRMetadata -Type $next.type -Id $next.id -Export -ErrorAction Stop | ConvertFrom-Json
            if ((Get-TransferGuid ([string]$sourceExport.id) 'source export') -ne $next.id) { throw "Source returned a different export ID for $key." }
            if ($next.type -in @('ContentItem', 'StepDefinition') -and $sourceExport.readOnly -eq $true) {
                throw "$key is marked built-in in its export but not its detail; refusing to transfer it."
            }
            if ($next.type -eq 'ContentItem') { Assert-TransferContentMetadata $sourceExport }
            $exportHash = Get-TransferObjectHash $sourceExport
            $folder = Join-Path (Join-Path $operation $next.type) $next.id
            New-Item -ItemType Directory -Path $folder -Force | Out-Null
            if ($Activity) { & $Activity "Exporting $key from the source server..." }
            switch ($next.type) {
                'ContentItem' {
                    Write-CommandTrace -Command 'Export-DeployRContentItem' -Parameters ([ordered]@{ Id = $next.id; DestinationFolder = $folder; Compressed = [switch]$true }) -Why "Exports '$key' with its content, still compressed, from the source server."
                    Export-DeployRContentItem -Id $next.id -DestinationFolder $folder -Compressed -ErrorAction Stop | Out-Null
                }
                'StepDefinition' {
                    Write-CommandTrace -Command 'Export-DeployRStepDefinition' -Parameters ([ordered]@{ Id = $next.id; DestinationFolder = $folder }) -Why "Exports '$key' from the source server."
                    Export-DeployRStepDefinition -Id $next.id -DestinationFolder $folder -ErrorAction Stop | Out-Null
                }
                'TaskSequence' {
                    Write-CommandTrace -Command 'Export-DeployRTaskSequence' -Parameters ([ordered]@{ Id = $next.id; DestinationFolder = $folder }) -Why "Exports '$key' from the source server."
                    Export-DeployRTaskSequence -Id $next.id -DestinationFolder $folder -ErrorAction Stop | Out-Null
                }
            }
            $file = Join-Path $folder "$($next.id).json"
            if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { throw "Export did not create metadata for $key." }
            Assert-TransferNoLinks $file
            $export = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
            if ($next.type -in @('ContentItem', 'StepDefinition') -and ($detail.readOnly -eq $true -or $export.readOnly -eq $true)) {
                throw "Built-in $key cannot be included as an exported transfer item."
            }
            if ((Get-TransferGuid ([string]$export.id) 'export') -ne $next.id) { throw "Export returned a different ID for $key." }
            if ((Get-TransferObjectHash $export) -cne $exportHash) { throw "$key changed during export. Prepare the transfer again." }
            $latestExport = Get-DeployRMetadata -Type $next.type -Id $next.id -Export -ErrorAction Stop | ConvertFrom-Json
            if ((Get-TransferObjectHash $latestExport) -cne $exportHash) { throw "$key changed during export. Prepare the transfer again." }
            if ([string]::IsNullOrWhiteSpace([string]$export.name)) { throw "Export of $key has no name." }
            $detailVersions = @($detail.versions | ForEach-Object { "$($_.versionNo):$($_.id)" } | Sort-Object)
            $exportVersions = @($export.versions | ForEach-Object { "$($_.versionNo):$($_.id)" } | Sort-Object)
            if ((Get-TransferObjectHash $detailVersions) -ne (Get-TransferObjectHash $exportVersions)) { throw "Export of $key is missing or changed versions." }
            if ($next.type -eq 'ContentItem') {
                ConvertTo-TransferImportLayout $export $folder
                Assert-TransferVersions $export $folder
            }
            if ((Get-TransferObjectHash (Get-TransferDetail $next.type $next.id)) -ne $before) { throw "$key changed during export. Prepare the transfer again." }
            $refs = @(Get-TransferReferences $next.type $export)
            foreach ($reference in $refs) { $queue.Enqueue(@{ type = $reference.type; id = $reference.id }) }
            $planned.Add([ordered]@{
                key = $key; type = $next.type; id = $next.id; name = [string]$export.name
                isDependency = -not $selected.ContainsKey($key)
                exportPath = [IO.Path]::GetRelativePath($operation, $file)
                sourceFingerprint = $before; exportFingerprint = $exportHash; builtIn = $false
                readOnly = [bool]($detail.readOnly -or $export.readOnly); references = $refs
            })
        }
        foreach ($item in $planned) {
            if (Test-TransferEnrollmentToken $item.type $item.id) { continue }
            if ((Get-TransferObjectHash (Get-TransferDetail $item.type $item.id)) -ne $item.sourceFingerprint) {
                throw "$($item.key) changed while the transfer was being prepared. Prepare the transfer again."
            }
            if ($item.builtIn) { continue }
            $latestExport = Get-DeployRMetadata -Type $item.type -Id $item.id -Export -ErrorAction Stop | ConvertFrom-Json
            if ((Get-TransferObjectHash $latestExport) -cne $item.exportFingerprint) {
                throw "$($item.key) changed while the transfer was being prepared. Prepare the transfer again."
            }
        }
        Assert-TransferReferenceVersions @($planned) $operation
        $plan = [ordered]@{
            schema = 1; sourceServer = $Server; createdAt = [DateTimeOffset]::UtcNow.ToString('o')
            items = @($planned); files = @(Get-TransferFiles $operation)
        }
        $path = Join-Path $operation 'plan.json'
        $plan | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath $path -Encoding utf8 -ErrorAction Stop
        return @{ planPath = $path; sourceServer = $Server; items = @($planned); counts = @{ selected = $selected.Count; total = $planned.Count; dependencies = $planned.Count - $selected.Count } }
    }
    catch { throw "Transfer preparation failed. Staging retained at '$operation'. $($_.Exception.Message)" }
}

function Read-TransferPlan {
    param([string]$Path, [string]$Server)
    $path = Resolve-TransferPlanPath $Path
    $operation = Split-Path -Parent $path
    $plan = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
    if ($plan.schema -ne 1 -or -not $plan.sourceServer -or @($plan.items).Count -eq 0) { throw 'The transfer plan is invalid.' }
    if ((Get-ServerUrl ([string]$plan.sourceServer)) -ieq $Server) { throw 'The source and destination must be different servers.' }
    if ((Get-TransferObjectHash @($plan.files)) -ne (Get-TransferObjectHash @(Get-TransferFiles $operation))) { throw 'Staged transfer files changed since preparation. Prepare the transfer again.' }
    foreach ($file in @($plan.files)) {
        $relative = ([string]$file.path).Replace('/', '\')
        if ($relative -imatch '^ContentItem\\00000000-0000-0000-0000-000000000007\\') {
            throw 'Enrollment token content cannot be exported or transferred. Prepare the transfer again.'
        }
    }
    $seen = @{}
    foreach ($item in $plan.items) {
        if ($item.type -cnotin @('TaskSequence', 'ContentItem', 'StepDefinition')) { throw 'Invalid item type in transfer plan.' }
        $id = Get-TransferGuid ([string]$item.id) 'plan item'
        $key = "$($item.type)/$id"
        if ($item.key -cne $key -or $seen.ContainsKey($key)) { throw "Invalid or duplicate plan item $key." }
        $seen[$key] = $true
        if ((Test-TransferEnrollmentToken $item.type $id) -and -not $item.builtIn) {
            throw 'Enrollment token content cannot be exported or transferred. Prepare the transfer again.'
        }
        if ($item.builtIn) {
            if ($item.type -notin @('ContentItem', 'StepDefinition') -or -not $item.readOnly -or
                -not $item.isDependency -or $item.exportPath -or @($item.references).Count -ne 0) {
                throw "Invalid built-in dependency $key."
            }
            continue
        }
        $expected = Join-Path (Join-Path $item.type $id) "$id.json"
        if ([string]$item.exportPath -cne $expected) { throw "Invalid export path for $key." }
        $file = Join-Path $operation $expected
        Assert-TransferNoLinks $file
        $export = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
        if ((Get-TransferGuid ([string]$export.id) 'export') -ne $id -or [string]$export.name -cne [string]$item.name -or
            ($export.readOnly -and -not $item.readOnly)) { throw "Export identity changed for $key." }
        if ((Get-TransferObjectHash $export) -cne [string]$item.exportFingerprint) { throw "Export metadata changed for $key." }
        if ((Get-TransferObjectHash @(Get-TransferReferences $item.type $export)) -ne (Get-TransferObjectHash @($item.references))) { throw "Dependencies changed for $key." }
        if ($item.type -eq 'ContentItem') { Assert-TransferVersions $export (Split-Path -Parent $file) }
    }
    Assert-TransferReferenceVersions @($plan.items) $operation
    return @{ path = $path; operation = $operation; plan = $plan; planHash = Get-TransferObjectHash $plan }
}

function Export-TransferPlan {
    param([string]$Path, [string]$Server, [string]$Destination, [scriptblock]$Activity)
    if (-not [IO.Path]::IsPathFullyQualified($Destination)) { throw 'The export destination must be an absolute folder path.' }
    $loaded = Read-TransferPlan -Path $Path -Server ''
    if ((Get-ServerUrl ([string]$loaded.plan.sourceServer)) -ine $Server) { throw 'The export plan does not match the connected source server.' }
    $destinationRoot = [IO.Path]::GetFullPath($Destination).TrimEnd('\')
    $staging = [IO.Path]::GetFullPath($loaded.operation).TrimEnd('\')
    if (($destinationRoot + '\').StartsWith($staging + '\', [StringComparison]::OrdinalIgnoreCase)) {
        throw 'The export destination cannot be inside the staging operation.'
    }
    Assert-TransferNoLinks $destinationRoot
    New-Item -ItemType Directory -Path $destinationRoot -Force -ErrorAction Stop | Out-Null
    Assert-TransferNoLinks $destinationRoot
    $folder = Join-Path $destinationRoot ("DeployR-Export-{0}-{1}" -f (Get-Date -Format 'yyyyMMdd-HHmmss'), [guid]::NewGuid().ToString('N'))
    try {
        New-Item -ItemType Directory -Path $folder -ErrorAction Stop | Out-Null
        Protect-TransferOperation $folder
        & $Activity "Copying verified exports to $folder."
        foreach ($entry in Get-ChildItem -LiteralPath $loaded.operation -Force -ErrorAction Stop) {
            Copy-Item -LiteralPath $entry.FullName -Destination $folder -Recurse -ErrorAction Stop
        }
        if ((Get-TransferObjectHash @($loaded.plan.files)) -cne (Get-TransferObjectHash @(Get-TransferFiles $folder))) {
            throw 'The exported files do not match the staged manifest.'
        }
        $copiedPlan = Get-Content -LiteralPath (Join-Path $folder 'plan.json') -Raw | ConvertFrom-Json
        if ((Get-TransferObjectHash $copiedPlan) -cne $loaded.planHash) { throw 'The exported manifest does not match the staged plan.' }
        return @{ folder = $folder; sourceServer = $Server; items = @($loaded.plan.items) }
    }
    catch { throw "Export failed. Partial files may remain at '$folder'; staging retained at '$Path'. $($_.Exception.Message)" }
}

function Get-TransferPreflight {
    param([hashtable]$Loaded, [string]$Server, [scriptblock]$Activity)
    $inventory = Get-TransferInventory -Activity $Activity
    # Items with the same type and name inside this plan cannot all be created: the first import makes the rest conflict.
    $planNames = @{}
    foreach ($candidate in @($Loaded.plan.items | Where-Object { -not $_.builtIn })) {
        $nameKey = "$($candidate.type)/$(([string]$candidate.name).Trim().ToLowerInvariant())"
        if (-not $planNames.ContainsKey($nameKey)) { $planNames[$nameKey] = [System.Collections.Generic.List[object]]::new() }
        $planNames[$nameKey].Add($candidate)
    }
    $items = @(
        foreach ($item in $Loaded.plan.items) {
            if (Test-TransferEnrollmentToken $item.type $item.id) {
                $reason = 'Enrollment tokens are not exported or transferred. Configure the destination token separately if needed.'
                $token = Get-TransferObjectHash ([ordered]@{
                    plan = $Loaded.planHash; server = $Server; key = $item.key; reason = $reason
                })
                [pscustomobject]@{
                    key = $item.key; type = $item.type; id = $item.id; name = $item.name
                    isDependency = $true; builtIn = $true; readOnly = $true
                    action = 'Omit'; conflict = 'EnrollmentTokenExcluded'; reason = $reason
                    nameConflicts = @(); existingName = ''; stateToken = $token
                }
                continue
            }
            $existing = @($inventory[$item.type] | Where-Object { $_.id -eq $item.id })
            $names = @($inventory[$item.type] | Where-Object { $_.id -ne $item.id -and $_.name.Trim() -ieq $item.name.Trim() } | Sort-Object id)
            $detail = if ($existing.Count) { Get-TransferDetail $item.type $item.id } else { $null }
            if ($item.builtIn) {
                $reason = ''
                if (-not $detail) { $reason = 'The built-in item is missing on the destination.' }
                elseif ($detail.readOnly -ne $true) { $reason = 'The matching destination item is not marked as built-in.' }
                else {
                    foreach ($parent in $Loaded.plan.items) {
                        foreach ($ref in @($parent.references | Where-Object { $_.type -eq $item.type -and $_.id -eq $item.id })) {
                            if (-not $ref.version -and -not $ref.versionId) { continue }
                            $matching = @($detail.versions | Where-Object {
                                [string]$_.versionNo -eq [string]$ref.version -and
                                (-not $ref.versionId -or [string]$_.id -ieq [string]$ref.versionId)
                            })
                            if ($matching.Count -ne 1) { $reason = "Required built-in version $($ref.version) ($($ref.versionId)) is missing on the destination."; break }
                        }
                        if ($reason) { break }
                    }
                }
                $token = Get-TransferObjectHash ([ordered]@{
                    plan = $Loaded.planHash; server = $Server; key = $item.key; detail = $detail; reason = $reason
                })
                [pscustomobject]@{
                    key = $item.key; type = $item.type; id = $item.id; name = $item.name
                    isDependency = $true; builtIn = $true; readOnly = $true
                    action = if ($reason) { 'Skip' } else { 'Reuse' }
                    conflict = if ($reason) { 'BuiltInUnavailable' } else { 'BuiltInAvailable' }
                    reason = $reason; nameConflicts = @(); existingName = if ($detail) { [string]$detail.name } else { '' }
                    stateToken = $token
                }
                continue
            }
            $same = $false
            $targetExport = $null
            if ($detail) {
                $targetExport = Get-DeployRMetadata -Type $item.type -Id $item.id -Export -ErrorAction Stop | ConvertFrom-Json
                $sourceExport = Get-Content -LiteralPath (Join-Path $Loaded.operation $item.exportPath) -Raw | ConvertFrom-Json
                $same = (Get-TransferObjectHash (ConvertTo-TransferComparison $targetExport $item.type)) -ceq (Get-TransferObjectHash (ConvertTo-TransferComparison $sourceExport $item.type))
                if ($same -and $item.type -eq 'ContentItem') {
                    foreach ($version in @($sourceExport.versions)) {
                        if (-not $version.hash -or [long]$version.contentSize -le 0) { $same = $false; break }
                    }
                }
            }
            $reason = ''
            if (-not $detail -and -not $names.Count) {
                $duplicates = @($planNames["$($item.type)/$(([string]$item.name).Trim().ToLowerInvariant())"] | Where-Object { $_.id -ne $item.id } |
                    Sort-Object id | ForEach-Object { [pscustomobject]@{ id = $_.id; name = $_.name } })
                if ($duplicates.Count) {
                    $names = $duplicates
                    $reason = 'Another selected item has the same name; only one can be created on the destination.'
                }
            }
            $conflict = if ($names.Count) { 'SameNameDifferentId' } elseif ($detail) { 'SameId' } elseif ($item.readOnly) { 'ReadOnlyMissing' } else { 'None' }
            $action = if ($names.Count) { 'Review' } elseif (-not $detail -and $item.readOnly) { 'Review' } elseif (-not $detail) { 'Create' } elseif ($same) { 'Reuse' } else { 'Review' }
            $token = Get-TransferObjectHash ([ordered]@{
                plan = $Loaded.planHash; server = $Server; key = $item.key
                detail = $detail; export = $targetExport; names = $names; identical = $same
            })
            [pscustomobject]@{
                key = $item.key; type = $item.type; id = $item.id; name = $item.name
                isDependency = [bool]$item.isDependency; action = $action; conflict = $conflict
                readOnly = [bool]($item.readOnly -or ($detail -and $detail.readOnly)); builtIn = $false
                nameConflicts = $names; existingName = if ($detail) { [string]$detail.name } else { '' }
                reason = $reason; stateToken = $token
            }
        }
    )
    return @{ planPath = $Loaded.path; sourceServer = $Loaded.plan.sourceServer; destinationServer = $Server; items = $items }
}

function Get-TransferOrderedItems {
    param([object[]]$Items)
    $remaining = @{}
    foreach ($item in $Items) { $remaining[$item.key] = $item }
    $done = @{}
    $ordered = [System.Collections.Generic.List[object]]::new()
    while ($remaining.Count) {
        $progress = $false
        foreach ($item in @($remaining.Values | Sort-Object @{ Expression = { switch ($_.type) { 'ContentItem' { 0 } 'StepDefinition' { 1 } default { 2 } } } }, key)) {
            $pending = @($item.references | Where-Object { -not $done.ContainsKey("$($_.type)/$($_.id)") })
            if ($pending.Count) { continue }
            $ordered.Add($item)
            $done[$item.key] = $true
            $remaining.Remove($item.key)
            $progress = $true
        }
        if (-not $progress) { throw 'The transfer contains circular or unresolved dependencies; no destination changes were made.' }
    }
    return @($ordered)
}

function Assert-TransferImported {
    param([object]$Item, [string]$File)
    $expected = Get-Content -LiteralPath $File -Raw | ConvertFrom-Json
    $actual = Get-TransferDetail $Item.type $Item.id
    $verifiedHashes = @{}
    if ([string]$actual.name -cne [string]$expected.name) { throw "Destination returned an unexpected name for $($Item.key)." }
    foreach ($version in @($expected.versions)) {
        $matches = @($actual.versions | Where-Object { [string]$_.versionNo -eq [string]$version.versionNo })
        if ($matches.Count -ne 1) { throw "Destination is missing version $($version.versionNo) of $($Item.key)." }
        if ($version.id -and [string]$matches[0].id -ine [string]$version.id) { throw "Destination version $($version.versionNo) of $($Item.key) has a different GUID." }
        if ($Item.type -eq 'ContentItem') {
            if ([long]$matches[0].contentSize -le 0) { throw "Destination content version $($version.versionNo) of $($Item.key) has no content." }
            if ($version.hash -and [string]$matches[0].hash -cne [string]$version.hash) { throw "Destination content hash differs for $($Item.key) version $($version.versionNo)." }
            if (-not $version.hash -and $matches[0].hash -and $expected.contentItemType -eq 'SingleFile') {
                $folder = Join-Path (Join-Path (Split-Path -Parent $File) $Item.id) ([string]$version.versionNo)
                $files = @(Get-ChildItem -LiteralPath $folder -File -Force -ErrorAction Stop)
                if ($files.Count -ne 1) { throw "Missing staged content for $($Item.key) version $($version.versionNo)." }
                $hash = (Get-FileHash -LiteralPath $files[0].FullName -Algorithm SHA256 -ErrorAction Stop).Hash
                if ($hash -ine [string]$matches[0].hash) { throw "Destination content hash differs for $($Item.key) version $($version.versionNo)." }
                $verifiedHashes[[string]$version.versionNo] = $hash
            }
        }
    }
    $export = Get-DeployRMetadata -Type $Item.type -Id $Item.id -Export -ErrorAction Stop | ConvertFrom-Json
    foreach ($version in @($expected.versions)) {
        $number = [string]$version.versionNo
        if ($verifiedHashes.ContainsKey($number)) {
            $exportVersions = @($export.versions | Where-Object { [string]$_.versionNo -eq $number })
            if ($exportVersions.Count -ne 1 -or [string]$exportVersions[0].hash -ine $verifiedHashes[$number]) {
                throw "Destination export hash differs for $($Item.key) version $number."
            }
            $exportVersions[0].hash = $version.hash
        }
    }
    if ((Get-TransferObjectHash (ConvertTo-TransferComparison $export $Item.type)) -cne (Get-TransferObjectHash (ConvertTo-TransferComparison $expected $Item.type))) {
        throw "Destination metadata does not match the reviewed export for $($Item.key)."
    }
}

function Invoke-TransferImport {
    param([object]$Item, [string]$File, [string]$Action)
    if ((Test-TransferEnrollmentToken $Item.type $Item.id) -or $Item.builtIn -or ($Item.type -in @('ContentItem', 'StepDefinition') -and $Item.readOnly)) {
        throw "Built-in $($Item.key) cannot be transferred."
    }
    if ($Item.type -eq 'ContentItem') {
        # Match DeployR.Utility's explicit precompressed upload contract. This
        # avoids older import helpers silently capturing an already-compressed WIM.
        $json = Get-Content -LiteralPath $File -Raw
        $content = $json | ConvertFrom-Json
        $uri = if ($Action -eq 'Create') { '/v1/ContentItem' } else { "/v1/ContentItem/$($Item.id)" }
        $method = if ($Action -eq 'Create') { 'POST' } else { 'PUT' }
        Write-CommandTrace -Command 'Invoke-DeployRRestMethod' -Parameters ([ordered]@{ RelativeUri = $uri; Method = $method; Body = (New-CommandTraceRaw "(Get-Content -LiteralPath $(ConvertTo-CommandTraceValue $File) -Raw)") }) -Why "$(if ($Action -eq 'Create') { 'Creates' } else { 'Updates' }) the metadata of '$($Item.key)' on the target server."
        Invoke-DeployRRestMethod -RelativeUri $uri -Method $method -Body $json -ErrorAction Stop | Out-Null
        foreach ($version in @($content.versions)) {
            $folder = Join-Path (Join-Path (Split-Path -Parent $File) $Item.id) ([string]$version.versionNo)
            $fileObject = @(Get-ChildItem -LiteralPath $folder -File -Force)
            if ($fileObject.Count -ne 1) { throw "Missing staged content for $($Item.key) version $($version.versionNo)." }
            $uri = "/v1/ContentItem/$($Item.id)/Versions/$($version.versionNo)/Upload"
            if ($content.contentItemType -eq 'Folder') { $uri += '?precompressed=true' }
            Write-CommandTrace -Command 'Invoke-DeployRRestMethod' -Parameters ([ordered]@{ RelativeUri = $uri; Method = 'POST'; Form = (New-CommandTraceRaw "@{ files = Get-ChildItem -LiteralPath $(ConvertTo-CommandTraceValue $folder) -File }") }) -Why "Uploads the content of version $($version.versionNo) to the target server."
            Invoke-DeployRRestMethod -RelativeUri $uri -Method POST -Form @{ files = $fileObject } -ErrorAction Stop | Out-Null
        }
        Assert-TransferImported $Item $File
        return
    }
    if ($Action -eq 'Create') {
        switch ($Item.type) {
            'StepDefinition' {
                Write-CommandTrace -Command 'Import-DeployRStepDefinition' -Parameters ([ordered]@{ SourceFile = $File }) -Why "Creates '$($Item.key)' on the target server."
                Import-DeployRStepDefinition -SourceFile $File -ErrorAction Stop | Out-Null
            }
            'TaskSequence' {
                Write-CommandTrace -Command 'Import-DeployRTaskSequence' -Parameters ([ordered]@{ SourceFile = $File }) -Why "Creates '$($Item.key)' on the target server."
                Import-DeployRTaskSequence -SourceFile $File -ErrorAction Stop | Out-Null
            }
        }
    }
    else {
        # A direct PUT avoids the helper's POST-then-PUT fallback and touches only the reviewed GUID.
        $json = Get-Content -LiteralPath $File -Raw
        Write-CommandTrace -Command 'Invoke-DeployRRestMethod' -Parameters ([ordered]@{ RelativeUri = "/v1/$($Item.type)/$($Item.id)"; Method = 'PUT'; Body = (New-CommandTraceRaw "(Get-Content -LiteralPath $(ConvertTo-CommandTraceValue $File) -Raw)") }) -Why "Updates '$($Item.key)' on the target server with a direct PUT so only that GUID changes."
        Invoke-DeployRRestMethod -RelativeUri "/v1/$($Item.type)/$($Item.id)" -Method PUT -Body $json -ErrorAction Stop | Out-Null
    }
    Assert-TransferImported $Item $File
}

function Invoke-TransferApply {
    param([hashtable]$Loaded, [string]$Server, [object[]]$Decisions, [object]$Confirmed)
    if ($Confirmed -isnot [bool] -or -not $Confirmed) { throw 'Transfer requires explicit final confirmation (confirmed=true).' }
    $ordered = @(Get-TransferOrderedItems @($Loaded.plan.items))
    $preflight = Get-TransferPreflight $Loaded $Server
    $choices = @{}
    foreach ($decision in @($Decisions)) {
        $key = [string]$decision.key
        if (-not $key -or $choices.ContainsKey($key)) { throw "Duplicate or invalid transfer decision '$key'." }
        $choices[$key] = $decision
    }
    if ($choices.Count -ne $ordered.Count) { throw 'Provide exactly one decision and stateToken for every reviewed item.' }
    foreach ($current in $preflight.items) {
        if (-not $choices.ContainsKey($current.key)) { throw "Missing decision for $($current.key)." }
        $choice = $choices[$current.key]
        if ([string]$choice.stateToken -cne $current.stateToken) { throw "Destination state changed for $($current.key). Run preflight again." }
        $valid = switch ($current.action) {
            'Create' { @('Create', 'Skip') }
            'Reuse' { if ($current.readOnly) { @('Reuse', 'Skip') } else { @('Reuse', 'Skip', 'Overwrite') } }
            'Omit' { if ($current.conflict -eq 'EnrollmentTokenExcluded') { @('Omit') } }
            'Skip' { if ($current.builtIn -and $current.conflict -eq 'BuiltInUnavailable') { @('Skip') } }
            'Review' { if ($current.conflict -eq 'SameId' -and -not $current.readOnly) { @('Skip', 'Overwrite') } else { @('Skip') } }
        }
        if ([string]$choice.action -cnotin $valid) { throw "Decision '$($choice.action)' is not safe for $($current.key) ($($current.conflict)). Resolve name conflicts on the destination before transferring." }
    }
    $results = [System.Collections.Generic.List[object]]::new()
    $usable = @{}
    foreach ($item in $ordered) {
        $choice = $choices[$item.key]
        $action = [string]$choice.action
        $failedDependencies = @($item.references | Where-Object { -not $usable["$($_.type)/$($_.id)"] })
        if ($action -eq 'Skip') {
            $usable[$item.key] = $false
            $reason = if ($item.builtIn) { [string](@($preflight.items | Where-Object { $_.key -eq $item.key })[0].reason) } else { '' }
            $results.Add(@{ key = $item.key; type = $item.type; id = $item.id; action = $action; status = 'Skipped'; error = $reason })
            continue
        }
        if ($failedDependencies.Count) {
            $usable[$item.key] = $false
            $names = @($failedDependencies | ForEach-Object { "$($_.type)/$($_.id)" }) -join ', '
            $results.Add(@{ key = $item.key; type = $item.type; id = $item.id; action = $action; status = 'Blocked'; error = "Required dependencies were skipped or failed: $names." })
            continue
        }
        $writeStarted = $false
        try {
            # Recheck the item immediately before a write, not just at initial preflight.
            Assert-TransferItemStaged $Loaded $item
            $latestItems = @((Get-TransferPreflight $Loaded $Server).items)
            $latest = @($latestItems | Where-Object { $_.key -eq $item.key })[0]
            if ($latest.stateToken -cne [string]$choice.stateToken) { throw 'Destination changed since review; rerun preflight.' }
            foreach ($builtIn in @($latestItems | Where-Object { $_.builtIn -and $usable[$_.key] })) {
                if ($builtIn.stateToken -cne [string]$choices[$builtIn.key].stateToken) {
                    throw "Built-in dependency $($builtIn.key) changed since review; rerun preflight."
                }
            }
            if ($action -notin @('Reuse', 'Omit')) {
                $writeStarted = $true
                Invoke-TransferImport $item (Join-Path $Loaded.operation $item.exportPath) $action
            }
            $usable[$item.key] = $true
            $results.Add(@{
                key = $item.key; type = $item.type; id = $item.id; action = $action
                status = if ($action -eq 'Omit') { 'NotTransferred' } elseif ($action -eq 'Reuse') { 'Reused' } else { 'Applied' }
                error = ''; note = if ($action -eq 'Omit') { [string]$latest.reason } else { '' }
            })
        }
        catch {
            $usable[$item.key] = $false
            # Failures before the import starts (stale staging or destination state) leave the destination untouched.
            $effect = if ($writeStarted) { 'The destination may be partially changed.' } else { 'Nothing was written to the destination for this item.' }
            $results.Add(@{ key = $item.key; type = $item.type; id = $item.id; action = $action; status = 'Failed'; error = "$effect Inspect $($item.key), rerun preflight, and retry. $($_.Exception.Message)" })
        }
    }
    $complete = @($results | Where-Object { $_.status -notin @('Applied', 'Reused', 'NotTransferred') }).Count -eq 0
    if ($complete) {
        # Revalidate ownership and links immediately before removing this operation only.
        $null = Resolve-TransferPlanPath $Loaded.path
        $null = Get-TransferFiles $Loaded.operation
        try { Remove-Item -LiteralPath $Loaded.operation -Recurse -Force -ErrorAction Stop }
        catch { return @{ success = $true; stagingRetained = $true; cleanupWarning = "Transfer succeeded but staging could not be removed: $($Loaded.operation). $($_.Exception.Message)"; planPath = $Loaded.path; results = @($results) } }
    }
    return @{ success = $complete; planPath = $Loaded.path; stagingRetained = -not $complete; results = @($results) }
}
