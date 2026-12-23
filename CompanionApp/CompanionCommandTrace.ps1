#Requires -Version 7.0

<#
.SYNOPSIS
    Records the PowerShell commands the worker runs so the app can show them in its console window.
.DESCRIPTION
    Dot-sourced by CompanionWorker.ps1 before the other worker scripts. Write-CommandTrace appends one
    JSON line per command, note or result to commands.log in the operation's work directory; the app
    reads that file while the operation runs. Commands are formatted so they can be copied into a
    script, with real names, IDs and paths. Passcodes, tokens and credentials are never written: a
    passcode is shown as a masked Read-Host prompt and any other secret as <redacted>.
    Tracing never throws. It does nothing when no work directory is available.
.EXAMPLE
    . .\CompanionCommandTrace.ps1
    $commandLogPath = Join-Path $env:TEMP 'commands.log'
    Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters ([ordered]@{ Type = 'ContentItem'; Id = $id }) -Assign '$item' -Why 'Reads one content item.'
.NOTES
    Author: Not specified
    Created: 2026-12-16
    Change History:
    2026-12-16 - Add the command trace used by the DeployR Companion PowerShell console.
#>


function New-CommandTraceRaw {
    # Marks text that must appear as written, such as a variable name, instead of being quoted as a string.
    param([Parameter(Mandatory)][string]$Text)
    [pscustomobject]@{ CompanionRaw = $Text }
}

function ConvertTo-CommandTraceValue {
    param($Value, [string]$Name = '')
    if ($Name -match '^(Passcode|Password|Token|Credential|Secret|ApiKey)') {
        if ($Name -eq 'Passcode') { return "(Read-Host 'DeployR passcode' -MaskInput)" }
        return '<redacted>'
    }
    if ($null -eq $Value) { return '$null' }
    if ($Value.PSObject.Properties['CompanionRaw']) { return [string]$Value.CompanionRaw }
    if ($Value -is [bool]) { return $(if ($Value) { '$true' } else { '$false' }) }
    if ($Value -is [int] -or $Value -is [long] -or $Value -is [double] -or $Value -is [decimal]) { return [string]$Value }
    # Enumerated parameters read better as bare words, the way people type them.
    if ($Name -in @('Type', 'Purpose', 'Method') -and $Value -is [string] -and $Value -match '^[A-Za-z][A-Za-z0-9_]*$') { return $Value }
    if ($Value -is [System.Collections.IDictionary]) {
        $pairs = foreach ($key in $Value.Keys) { "$key = $(ConvertTo-CommandTraceValue $Value[$key] ([string]$key))" }
        return '@{ ' + ($pairs -join '; ') + ' }'
    }
    if ($Value -is [System.Collections.IEnumerable] -and $Value -isnot [string]) {
        return '@(' + ((@($Value) | ForEach-Object { ConvertTo-CommandTraceValue $_ }) -join ', ') + ')'
    }
    # PowerShell also treats typographic single quotes as quotes, so each one is doubled.
    return "'" + [regex]::Replace([string]$Value, "['\u2018\u2019\u201A\u201B]", '$0$0') + "'"
}

function Format-CommandTraceLine {
    param([string]$Command, [System.Collections.IDictionary]$Parameters, [string]$Assign, [string]$PipeTo)
    $text = $Command
    if ($Parameters) {
        foreach ($name in $Parameters.Keys) {
            $value = $Parameters[$name]
            if ($value -is [switch]) { if ($value.IsPresent) { $text += " -$name" }; continue }
            $text += " -$name $(ConvertTo-CommandTraceValue $value ([string]$name))"
        }
    }
    if ($PipeTo) { $text += " | $PipeTo" }
    if ($Assign) { $text = "$Assign = $text" }
    return $text
}

function Write-CommandTrace {
    [CmdletBinding(DefaultParameterSetName = 'Command')]
    param(
        [Parameter(ParameterSetName = 'Command', Mandatory)][string]$Command,
        [Parameter(ParameterSetName = 'Command')][System.Collections.IDictionary]$Parameters,
        [Parameter(ParameterSetName = 'Command')][string]$Assign,
        [Parameter(ParameterSetName = 'Command')][string]$PipeTo,
        [Parameter(ParameterSetName = 'Command')][string]$Why,
        [Parameter(ParameterSetName = 'Note', Mandatory)][string]$Note,
        [Parameter(ParameterSetName = 'Result', Mandatory)][string]$Result,
        # Loops record the first call only; the Why or Note should say it repeats.
        [string]$Once
    )
    try {
        if ([string]::IsNullOrWhiteSpace($commandLogPath)) { return }
        if ($Once) {
            if (-not $script:CommandTraceSeen) { $script:CommandTraceSeen = @{} }
            if ($script:CommandTraceSeen.ContainsKey($Once)) { return }
            $script:CommandTraceSeen[$Once] = $true
        }
        $entry = switch ($PSCmdlet.ParameterSetName) {
            'Note' { [ordered]@{ kind = 'Note'; text = $Note; why = '' } }
            'Result' { [ordered]@{ kind = 'Result'; text = $Result; why = '' } }
            default { [ordered]@{ kind = 'Command'; text = (Format-CommandTraceLine $Command $Parameters $Assign $PipeTo); why = $Why } }
        }
        $entry['time'] = (Get-Date).ToString('o')
        Add-Content -LiteralPath $commandLogPath -Value ($entry | ConvertTo-Json -Compress) -Encoding utf8
    }
    catch { }
}
