#Requires -Version 7.0

<#
.SYNOPSIS
    Checks and imports a custom step definition created in the Companion step builder.
.DESCRIPTION
    Reads the import file saved by the app, validates its structure, and parses its script
    without running it. The server is changed only after the reviewed file, the planned
    action, and any same-name definitions are confirmed to be unchanged.
.EXAMPLE
    . .\CompanionStepBuilder.ps1
.NOTES
    Created: 2026-12-24
    Change History:
    2026-12-24 - Add step builder review and import.
#>

function Read-StepBuilderFile([string]$Path) {
    if (-not [IO.Path]::IsPathFullyQualified($Path) -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw 'The saved step definition was not found. Save it again.'
    }
    $definition = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop | ConvertFrom-Json
    $id = [guid]::Empty
    if (-not [guid]::TryParseExact([string]$definition.id, 'D', [ref]$id) -or $id -eq [guid]::Empty -or
        ([string]$definition.id).StartsWith('0000') -or $definition.readOnly -eq $true -or
        [string]::IsNullOrWhiteSpace([string]$definition.name)) { throw 'The step definition needs a name and a custom step GUID.' }
    $versions = @($definition.versions)
    if ($versions.Count -ne 1 -or [string]$versions[0].stepDefinitionId -ne [string]$definition.id) {
        throw 'The step definition must have one version that belongs to it.'
    }
    $scripts = @($versions[0].options | Where-Object { $_.type -eq 'Script' })
    if ($scripts.Count -ne 1 -or [string]::IsNullOrWhiteSpace([string]$scripts[0].defaultValue)) { throw 'The step definition must contain one script.' }
    $tokens = $null
    $parseErrors = $null
    $null = [Management.Automation.Language.Parser]::ParseInput([string]$scripts[0].defaultValue, [ref]$tokens, [ref]$parseErrors)
    if ($parseErrors.Count) {
        $lines = $parseErrors | Select-Object -First 5 | ForEach-Object { "Line $($_.Extent.StartLineNumber): $($_.Message)" }
        throw "The script has PowerShell syntax errors. Nothing was imported.`n$($lines -join "`n")"
    }
    @{ definition = $definition; hash = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash }
}

function Get-StepBuilderPlan([string]$Path, [object[]]$Inventory) {
    $file = Read-StepBuilderFile $Path
    $item = New-ImportPlanItem -Type StepDefinition -Expected $file.definition -SourceFile $Path -Inventory $Inventory
    if (@($Inventory | Where-Object { [string]$_.id -eq $item.id -and $_.readOnly -eq $true }).Count) { throw 'A built-in step definition cannot be replaced.' }
    # An update replaces the whole definition, so any change made on the server must be noticed, not only a new name.
    $serverHash = ''
    if ($item.action -eq 'Update') {
        Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters ([ordered]@{ Type = 'StepDefinition'; Id = $item.id; Export = [switch]$true }) -Why 'Reads the current definition to detect changes made after your review.'
        $current = (Get-DeployRMetadata -Type StepDefinition -Id $item.id -Export -ErrorAction Stop) -join "`n"
        if ([string]::IsNullOrWhiteSpace($current)) { throw "The server did not return the current definition of '$($item.existingName)'." }
        $serverHash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($current)))
    }
    @{ item = $item; hash = $file.hash; serverHash = $serverHash }
}

function Import-StepBuilderDefinition($Request, [object[]]$Inventory) {
    if ($Request.confirmed -isnot [bool] -or -not $Request.confirmed) { throw 'Confirm the step definition before importing it.' }
    $plan = Get-StepBuilderPlan ([string]$Request.sourceFile) $Inventory
    $item = $plan.item
    if ($plan.hash -cne [string]$Request.hash -or $item.action -cne [string]$Request.expectedAction -or
        $item.existingName -cne [string]$Request.existingName -or $plan.serverHash -cne [string]$Request.serverHash -or
        (@($item.nameMatches.id) -join ',') -cne (@($Request.nameMatchIds | Where-Object { $_ }) -join ',')) {
        throw 'The saved file or the server step definitions changed since review. Nothing was imported; review the step again.'
    }
    if ($item.action -eq 'Update') {
        Write-Activity "Updating step definition $($item.name) ($($item.id))."
        Write-CommandTrace -Command 'Set-DeployRMetadata' -Parameters ([ordered]@{ Type = 'StepDefinition'; Object = (New-CommandTraceRaw "(Get-Content -LiteralPath $(ConvertTo-CommandTraceValue $item.sourceFile) -Raw | ConvertFrom-Json)") }) -Why "Replaces the step definition '$($item.name)' with your saved file."
        Set-DeployRMetadata -Type StepDefinition -Object $item.expected -ErrorAction Stop | Out-Null
    }
    else {
        Write-Activity "Creating step definition $($item.name) ($($item.id))."
        Write-CommandTrace -Command 'Import-DeployRStepDefinition' -Parameters ([ordered]@{ SourceFile = $item.sourceFile }) -Why "Creates the step definition '$($item.name)' from your saved file."
        Import-DeployRStepDefinition -SourceFile $item.sourceFile -ErrorAction Stop | Out-Null
    }
    Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters ([ordered]@{ Type = 'StepDefinition' }) -Why 'Checks that the server now lists the step definition.'
    try { $saved = @(Get-DeployRMetadata -Type StepDefinition -ErrorAction Stop | Where-Object { [string]$_.id -eq $item.id }) }
    catch { throw "The import was sent, but the result could not be checked. Refresh Custom step definitions before retrying. $($_.Exception.Message)" }
    if ($saved.Count -ne 1 -or [string]$saved[0].name -cne $item.name) {
        throw 'The import was sent, but the server does not list the step as expected. Refresh Custom step definitions before retrying.'
    }
    Write-Activity "The server lists $($item.name) ($($item.id))."
    @{ id = $item.id; name = $item.name; action = $item.action }
}
