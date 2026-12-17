#Requires -Version 7.0
<#
.SYNOPSIS
    Verifies the command trace that feeds the app's PowerShell console.
.DESCRIPTION
    Dot-sources CompanionCommandTrace.ps1 and checks command formatting, secret redaction,
    de-duplication and that tracing never throws. No server or DeployR module is used.
.EXAMPLE
    pwsh -NoProfile -File .\Tests\CommandTrace.Tests.ps1
.NOTES
    Author: Not specified
    Created: 2026-12-16
    Change History:
    2026-12-16 - Cover trace formatting, redaction, de-duplication and failure tolerance.
#>
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
. (Join-Path (Split-Path $PSScriptRoot) 'CompanionCommandTrace.ps1')

function Assert-True([bool]$Condition, [string]$Message) { if (-not $Condition) { throw "Assertion failed: $Message" } }

$folder = Join-Path ([IO.Path]::GetTempPath()) ("CommandTrace-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $folder | Out-Null
try {
    $commandLogPath = Join-Path $folder 'commands.log'
    Write-CommandTrace -Command 'Connect-DeployR' -Parameters ([ordered]@{ Url = 'https://deployr.example:7281'; Passcode = 'TopSecret-123' }) -Why 'Signs in.'
    Write-CommandTrace -Command 'Connect-DeployR' -Parameters ([ordered]@{ Url = 'https://deployr.example:7281'; Token = 'abc.def'; Password = 'p@ss'; Credential = 'user' })
    Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters ([ordered]@{ Type = 'ContentItem'; Id = 'abc' }) -Assign '$item' -Once 'item-abc'
    Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters ([ordered]@{ Type = 'ContentItem'; Id = 'abc' }) -Assign '$item' -Once 'item-abc'
    Write-CommandTrace -Command 'New-DeployRContentItem' -Parameters ([ordered]@{ Name = "Bob's `u{2019}App"; Tags = @('Windows', 'x64'); Type = 'Folder'; Force = [switch]$true; Skip = [switch]$false })
    Write-CommandTrace -Command 'Set-DeployRMetadata' -Parameters ([ordered]@{ Type = 'ContentItem'; Object = (New-CommandTraceRaw '$item') })
    Write-CommandTrace -Note 'Plain explanation.'

    $raw = Get-Content -LiteralPath $commandLogPath -Raw
    Assert-True ($raw -notmatch 'TopSecret-123' -and $raw -notmatch 'abc\.def' -and $raw -notmatch 'p@ss') 'secrets never reach the trace'
    $lines = @(Get-Content -LiteralPath $commandLogPath | ForEach-Object { $_ | ConvertFrom-Json })
    Assert-True ($lines.Count -eq 6) 'a repeated -Once command is written only once'
    Assert-True ($lines[0].text -eq "Connect-DeployR -Url 'https://deployr.example:7281' -Passcode (Read-Host 'DeployR passcode' -MaskInput)") 'passcode becomes a masked prompt'
    Assert-True ($lines[1].text -match '-Token <redacted>' -and $lines[1].text -match '-Password <redacted>') 'other secrets are redacted'
    Assert-True ($lines[2].text -eq '$item = Get-DeployRMetadata -Type ContentItem -Id ''abc''') 'assignment and bare enumerated values'
    Assert-True ($lines[3].text -eq "New-DeployRContentItem -Name 'Bob''s `u{2019}`u{2019}App' -Tags @('Windows', 'x64') -Type Folder -Force") 'quotes are doubled, arrays and switches formatted'
    Assert-True ($lines[4].text -eq 'Set-DeployRMetadata -Type ContentItem -Object $item') 'raw text is written as is'
    Assert-True ($lines[5].kind -eq 'Note' -and $lines[0].why -eq 'Signs in.') 'notes and explanations are kept'

    $commandLogPath = Join-Path $folder 'missing\commands.log'
    Write-CommandTrace -Command 'Get-Date'
    $commandLogPath = ''
    Write-CommandTrace -Command 'Get-Date'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $folder 'missing'))) 'tracing failures and an empty path do nothing and do not throw'
}
finally {
    Remove-Item -LiteralPath $folder -Recurse -Force -ErrorAction SilentlyContinue
}
'PASS: command trace formatting, redaction, de-duplication and failure tolerance'
