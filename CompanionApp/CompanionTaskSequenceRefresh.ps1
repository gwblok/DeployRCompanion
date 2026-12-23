#Requires -Version 7.0

<#
.SYNOPSIS
    Refreshes task-sequence steps made from Companion catalog step definitions.
.DESCRIPTION
    DeployR task sequences keep their own copy of each step's settings, including the script
    held in a hidden Script option. After a catalog step definition is updated on the server,
    existing task-sequence steps still run the old script until they are refreshed.

    The scan is read-only. For every task-sequence step whose type is one of the selected
    step definitions, it compares the step with the same version of the definition on the
    server and reports:
    - hidden Script options whose value differs from the definition (the script is replaced);
    - options the step does not have yet that have a default (the default is added).
    Values the user set are never changed.

    Applying the refresh backs up each task sequence before its first change, saves each changed
    version, reads it back, and puts the original version back if the saved copy differs.
.EXAMPLE
    . .\CompanionTaskSequenceRefresh.ps1
.NOTES
    Created: 2026-12-22
    Change History:
    2026-12-22 - Add read-only refresh scan and verified apply with backups and rollback.
#>

$script:TaskSequenceRefreshVolatile = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
foreach ($field in 'createdDate', 'lastModifiedDate', 'taskSequenceId', 'taskSequenceVersionId', 'stepDefinitionVersionId', 'groupId', 'type', 'typeVersion', 'orderNum') {
    $null = $script:TaskSequenceRefreshVolatile.Add($field)
}

function Get-TaskSequenceRefreshText($Node, [string]$Name) {
    $value = $Node[$Name]
    if ($null -eq $value -or $value.GetValueKind() -ne [System.Text.Json.JsonValueKind]::String) { return '' }
    return $value.ToString()
}

function Get-TaskSequenceRefreshNumber($Node, [string]$Name) {
    $value = $Node[$Name]
    if ($null -eq $value -or $value.GetValueKind() -ne [System.Text.Json.JsonValueKind]::Number) { return 0 }
    return [long]$value.ToJsonString()
}

function Test-TaskSequenceRefreshTrue($Node, [string]$Name) {
    $value = $Node[$Name]
    return $null -ne $value -and $value.GetValueKind() -eq [System.Text.Json.JsonValueKind]::True
}

function ConvertFrom-TaskSequenceRefreshJson([string]$Text, [string]$Context) {
    try { Write-Output -NoEnumerate ([System.Text.Json.Nodes.JsonNode]::Parse($Text)) }
    catch { throw "DeployR returned invalid JSON for ${Context}: $($_.Exception.Message)" }
}

function Get-TaskSequenceRefreshHash([string[]]$Values) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [Text.Encoding]::UTF8.GetBytes(($Values -join "`n"))
        return [Convert]::ToHexString($sha.ComputeHash($bytes))
    }
    finally { $sha.Dispose() }
}

# Sorted, case-insensitive JSON without what DeployR sets on save, to check a saved version matches what was sent.
function Get-TaskSequenceRefreshCanonical($Node) {
    if ($null -eq $Node) { return 'null' }
    switch ($Node.GetValueKind()) {
        'Object' {
            $parts = foreach ($property in $Node.AsObject() | Sort-Object -Property Key) {
                $value = $property.Value
                if ($script:TaskSequenceRefreshVolatile.Contains($property.Key) -or $null -eq $value -or
                    $value.GetValueKind() -eq 'Null' -or ($value.GetValueKind() -eq 'Array' -and $value.AsArray().Count -eq 0)) { continue }
                "$($property.Key.ToLowerInvariant()):$(Get-TaskSequenceRefreshCanonical $value)"
            }
            return "{$(@($parts) -join ',')}"
        }
        'Array' {
            $parts = foreach ($element in $Node.AsArray()) { Get-TaskSequenceRefreshCanonical $element }
            return "[$(@($parts) -join ',')]"
        }
        default { return $Node.ToJsonString() }
    }
}

function Find-TaskSequenceRefreshKey($Object, [string]$Name) {
    foreach ($property in $Object.AsObject()) {
        if ($property.Key -ieq $Name) { return $property.Key }
    }
    return $null
}

function Find-TaskSequenceRefreshVersion($Export, [long]$VersionNo) {
    foreach ($version in $Export['versions'].AsArray()) {
        if ((Get-TaskSequenceRefreshNumber $version 'versionNo') -eq $VersionNo) { return , $version }
    }
    return $null
}

# Reads the selected step definitions from the server: id -> name, raw JSON, and options by version number.
function Get-TaskSequenceRefreshDefinitions([string[]]$Ids) {
    $wanted = @{}
    foreach ($value in $Ids) {
        $id = [guid]::Empty
        if (-not [guid]::TryParse($value, [ref]$id) -or $id -eq [guid]::Empty) { throw "Invalid step-definition ID: $value." }
        $wanted[$id.ToString()] = $true
    }
    if ($wanted.Count -eq 0) { throw 'No catalog step definitions were provided.' }
    Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters ([ordered]@{ Type = 'StepDefinition' }) -Why 'Lists step definitions to find which catalog steps are on the server.'
    $present = @(Get-DeployRMetadata -Type StepDefinition -ErrorAction Stop | Where-Object { $_ -and $wanted.ContainsKey(([string]$_.id).ToLowerInvariant()) })
    $definitions = @{}
    foreach ($summary in $present | Sort-Object { [string]$_.id }) {
        $id = ([string]$summary.id).ToLowerInvariant()
        Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters ([ordered]@{ Type = 'StepDefinition'; Id = $id; Export = [switch]$true }) -Why 'Reads the current options and scripts of each catalog step definition.' -Once 'step-definition-export'
        $text = [string]((Get-DeployRMetadata -Type StepDefinition -Id $id -Export -ErrorAction Stop) -join "`n")
        $node = ConvertFrom-TaskSequenceRefreshJson $text "step definition $id"
        $versions = @{}
        foreach ($version in $node['versions'].AsArray()) {
            $versions[[long](Get-TaskSequenceRefreshNumber $version 'versionNo')] = $version['options']
        }
        $definitions[$id] = [pscustomobject]@{ Name = Get-TaskSequenceRefreshText $node 'name'; Text = $text; Versions = $versions }
    }
    return $definitions
}

# Brings the steps of one task-sequence version up to date in place, groups included.
function Update-TaskSequenceRefreshSteps($Steps, [hashtable]$Definitions, $Changes, $Warnings) {
    if ($null -eq $Steps -or $Steps.GetValueKind() -ne 'Array') { return }
    foreach ($step in $Steps.AsArray()) {
        if (Test-TaskSequenceRefreshTrue $step 'isGroup') {
            Update-TaskSequenceRefreshSteps $step['groupMembers'] $Definitions $Changes $Warnings
            continue
        }
        $definition = $Definitions[(Get-TaskSequenceRefreshText $step 'typeId').ToLowerInvariant()]
        if ($null -eq $definition) { continue }
        $stepName = Get-TaskSequenceRefreshText $step 'name'
        $versionNo = Get-TaskSequenceRefreshNumber $step 'stepDefinitionVersionNo'
        $options = $definition.Versions[[long]$versionNo]
        if ($null -eq $options) {
            $Warnings.Add("Step '$stepName' uses version $versionNo of '$($definition.Name)', which the server no longer has; it was left as it is.")
            continue
        }
        foreach ($name in 'settings', 'contentItems') {
            if ($null -eq $step[$name] -or $step[$name].GetValueKind() -ne 'Object') {
                $step[$name] = [System.Text.Json.Nodes.JsonObject]::new()
            }
        }
        $what = [Collections.Generic.List[string]]::new()
        foreach ($option in $options.AsArray()) {
            $name = Get-TaskSequenceRefreshText $option 'name'
            $type = Get-TaskSequenceRefreshText $option 'type'
            $default = Get-TaskSequenceRefreshText $option 'defaultValue'
            # Assigned in branches: a JSON object returned from an if expression would be enumerated.
            if ($type -eq 'Content') { $target = $step['contentItems'] } else { $target = $step['settings'] }
            $key = Find-TaskSequenceRefreshKey $target $name
            if ($type -eq 'Script' -and (Test-TaskSequenceRefreshTrue $option 'hidden')) {
                if ($null -eq $key -or (Get-TaskSequenceRefreshText $target $key) -cne $default) {
                    $target[$(if ($null -eq $key) { $name } else { $key })] = $default
                    $what.Add("script '$name' updated")
                }
            }
            elseif ($null -eq $key -and $default -ne '') {
                $target[$name] = $default
                $what.Add("'$name' added with its default")
            }
        }
        if ($what.Count -gt 0) { $Changes.Add("'$stepName' ($($what -join ', '))") }
    }
}

# Reads every task sequence and works out the refresh without changing anything.
function Get-TaskSequenceRefreshPlan([string[]]$Ids) {
    Write-Activity 'Reading catalog step definitions from the server.'
    $definitions = Get-TaskSequenceRefreshDefinitions $Ids
    $hashInput = [Collections.Generic.List[string]]::new()
    foreach ($id in $definitions.Keys | Sort-Object) { $hashInput.Add($definitions[$id].Text) }
    $sequences = [Collections.Generic.List[object]]::new()
    $warnings = [Collections.Generic.List[string]]::new()
    if ($definitions.Count -gt 0) {
        Write-Activity "Scanning task sequences for steps made from $($definitions.Count) catalog step definition(s)."
        Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters ([ordered]@{ Type = 'TaskSequence' }) -Why 'Lists task sequences to check their steps.'
        foreach ($summary in @(Get-DeployRMetadata -Type TaskSequence -ErrorAction Stop | Where-Object { $_ } | Sort-Object { [string]$_.id })) {
            $id = [string]$summary.id
            Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters ([ordered]@{ Type = 'TaskSequence'; Id = $id; Export = [switch]$true }) -Why 'Exports each task sequence with all versions to compare its steps.' -Once 'task-sequence-export'
            $text = [string]((Get-DeployRMetadata -Type TaskSequence -Id $id -Export -ErrorAction Stop) -join "`n")
            $hashInput.Add($text)
            $export = ConvertFrom-TaskSequenceRefreshJson $text "task sequence $id"
            $name = Get-TaskSequenceRefreshText $export 'name'
            $versions = [Collections.Generic.List[object]]::new()
            $updated = $export.DeepClone()
            foreach ($version in $updated['versions'].AsArray()) {
                $changes = [Collections.Generic.List[string]]::new()
                $stepWarnings = [Collections.Generic.List[string]]::new()
                Update-TaskSequenceRefreshSteps $version['steps'] $definitions $changes $stepWarnings
                $versionNo = Get-TaskSequenceRefreshNumber $version 'versionNo'
                foreach ($warning in $stepWarnings) { $warnings.Add("'$name' version ${versionNo}: $warning") }
                if ($changes.Count -gt 0) { $versions.Add([pscustomobject]@{ versionNo = $versionNo; changes = @($changes); node = $version }) }
            }
            if ($versions.Count -gt 0) {
                $sequences.Add([pscustomobject]@{
                    id = $id; name = $name; readOnly = (Test-TaskSequenceRefreshTrue $export 'readOnly')
                    versions = @($versions); original = $export; originalText = $text
                })
            }
        }
    }
    [pscustomobject]@{
        definitions = $definitions.Count
        sequences = @($sequences)
        warnings = @($warnings)
        fingerprint = Get-TaskSequenceRefreshHash @($hashInput)
    }
}

function ConvertTo-TaskSequenceRefreshResult($Plan) {
    @{
        fingerprint = $Plan.fingerprint
        definitions = $Plan.definitions
        warnings = @($Plan.warnings)
        taskSequences = @($Plan.sequences | ForEach-Object {
            @{
                id = $_.id; name = $_.name; readOnly = $_.readOnly
                versions = @($_.versions | ForEach-Object { @{ versionNo = $_.versionNo; changes = @($_.changes) } })
            }
        })
    }
}

function Invoke-TaskSequenceRefresh($Plan, [string]$Fingerprint, [string]$BackupRoot) {
    if ($Fingerprint -cne $Plan.fingerprint) {
        throw 'Task sequences or step definitions changed since the scan. Scan again before refreshing.'
    }
    $backupFolder = Join-Path $BackupRoot (Get-Date -Format 'yyyyMMdd-HHmmss')
    $results = [Collections.Generic.List[object]]::new()
    $utf8 = [Text.UTF8Encoding]::new($false)
    foreach ($sequence in $Plan.sequences) {
        if ($sequence.readOnly) {
            $results.Add(@{ id = $sequence.id; name = $sequence.name; status = 'Skipped'; message = 'Read-only task sequence.'; versions = @() })
            continue
        }
        $saved = [Collections.Generic.List[long]]::new()
        try {
            New-Item -Path $backupFolder -ItemType Directory -Force | Out-Null
            $safeName = $sequence.name -replace '[\\/:*?"<>|]', '_'
            $backup = Join-Path $backupFolder "$safeName $($sequence.id).json"
            [IO.File]::WriteAllText($backup, $sequence.originalText, $utf8)
            foreach ($version in $sequence.versions) {
                $uri = "/v1/TaskSequence/$($sequence.id)/Versions/$($version.versionNo)"
                Write-Activity "Updating '$($sequence.name)' version $($version.versionNo): $($version.changes -join '; ')"
                Write-CommandTrace -Command 'Invoke-DeployRRestMethod' -Parameters ([ordered]@{ RelativeUri = $uri; Method = 'PUT'; Body = (New-CommandTraceRaw '$version.ToJsonString()') }) -Why 'Saves the task-sequence version with the refreshed step settings.' -Once 'task-sequence-put'
                Invoke-DeployRRestMethod -RelativeUri $uri -Method PUT -Body $version.node.ToJsonString() -ErrorAction Stop | Out-Null
                $readBack = ConvertFrom-TaskSequenceRefreshJson ([string]((Get-DeployRMetadata -Type TaskSequence -Id $sequence.id -Export -ErrorAction Stop) -join "`n")) "task sequence $($sequence.id)"
                $actual = Find-TaskSequenceRefreshVersion $readBack $version.versionNo
                if ($null -eq $actual -or (Get-TaskSequenceRefreshCanonical $actual) -cne (Get-TaskSequenceRefreshCanonical $version.node)) {
                    $original = Find-TaskSequenceRefreshVersion $sequence.original $version.versionNo
                    $restored = try {
                        Invoke-DeployRRestMethod -RelativeUri $uri -Method PUT -Body $original.ToJsonString() -ErrorAction Stop | Out-Null
                        'the original version was restored'
                    }
                    catch { "restoring the original also failed ($($_.Exception.Message)); the backup is $backup" }
                    throw "version $($version.versionNo) did not save as sent, so $restored"
                }
                $saved.Add($version.versionNo)
            }
            $results.Add(@{ id = $sequence.id; name = $sequence.name; status = 'Updated'; message = "Backup: $backup"; versions = @($saved) })
        }
        catch {
            $results.Add(@{ id = $sequence.id; name = $sequence.name; status = 'Failed'; message = $_.Exception.Message; versions = @($saved) })
            Write-Activity "Could not refresh '$($sequence.name)': $($_.Exception.Message)"
        }
    }
    @{
        backupFolder = if (Test-Path -LiteralPath $backupFolder) { $backupFolder } else { $null }
        updated = @($results | Where-Object status -eq 'Updated').Count
        failed = @($results | Where-Object status -eq 'Failed').Count
        skipped = @($results | Where-Object status -eq 'Skipped').Count
        results = @($results)
    }
}
