#Requires -Version 7.0

<#
.SYNOPSIS
    Prepares a branch to record first-publication dates for new definitions.

.DESCRIPTION
    Finds definitions first added to main by a push, or all undated definitions when
    run manually. It commits only verified first-main-commit timestamps to a separate
    branch. The repository owner opens and reviews the resulting pull request; this
    script never pushes directly to main or bypasses branch protection.

.PARAMETER RepositoryRoot
    Root of the full DeployR Companion Git checkout.

.PARAMETER Before
    Previous main commit from the GitHub push event.

.PARAMETER After
    New main commit from the GitHub push event.

.PARAMETER AllUndated
    Date every undated manifest entry. Intended for manual recovery runs.

.NOTES
    Created: 2026-12-20
    Change History:
    2026-12-20 - Prepare reviewed date-only branches without bypassing main protection.
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$RepositoryRoot,
    [string]$Before,
    [string]$After,
    [switch]$AllUndated
)

$ErrorActionPreference = 'Stop'
$manifestPath = 'StepDefinitions/StepDefinitions.json'

function Invoke-Git {
    param([Parameter(Mandatory)][string[]]$Arguments)
    $output = & git --no-pager -C $RepositoryRoot @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "git $($Arguments -join ' ') failed with exit code $LASTEXITCODE."
    }
    $output
}

function Read-ManifestAtCommit([string]$Commit) {
    if ([string]::IsNullOrWhiteSpace($Commit) -or $Commit -match '^0+$') {
        return @{}
    }
    $json = Invoke-Git @('show', "${Commit}:$manifestPath")
    $entries = @{}
    foreach ($entry in (($json -join "`n") | ConvertFrom-Json).stepDefinitions) {
        $entries[([guid]$entry.id).ToString()] = $entry
    }
    $entries
}

if (-not (Test-Path -LiteralPath (Join-Path $RepositoryRoot '.git'))) {
    throw "A full Git checkout is required: $RepositoryRoot"
}
$manifestFile = Join-Path (Join-Path $RepositoryRoot 'StepDefinitions') 'StepDefinitions.json'
$current = Get-Content -LiteralPath $manifestFile -Raw | ConvertFrom-Json
$previous = if ($AllUndated) { @{} } else { Read-ManifestAtCommit $Before }
$targetIds = @(
    foreach ($entry in $current.stepDefinitions) {
        $id = ([guid]$entry.id).ToString()
        if (-not $entry.addedAt -and ($AllUndated -or -not $previous.ContainsKey($id))) {
            $id
        }
    }
)
if ($targetIds.Count -eq 0) {
    Write-Host 'No newly published undated definitions were found.'
    return
}

$updated = 0
foreach ($entry in $current.stepDefinitions) {
    $id = ([guid]$entry.id).ToString()
    if ($id -notin $targetIds) {
        continue
    }
    $commits = Invoke-Git @('log', '--first-parent', '--reverse', "-S`"$id`"", '--format=%H', 'main', '--', $manifestPath)
    if (-not $commits) {
        throw "Could not find the first main-branch commit containing '$id'."
    }
    $firstCommit = @($commits)[0]
    $timestamp = Invoke-Git @('show', '-s', '--format=%cI', $firstCommit)
    $entry.addedAt = [datetimeoffset]::Parse([string]$timestamp).UtcDateTime.ToString('o')
    $updated++
}

$runSuffix = $env:GITHUB_RUN_ID
if ($env:GITHUB_RUN_ATTEMPT) {
    $runSuffix += "-$env:GITHUB_RUN_ATTEMPT"
}
if ([string]::IsNullOrWhiteSpace($runSuffix)) {
    $runSuffix = [guid]::NewGuid().ToString('N')
}
$branch = "catalog/publication-dates-$runSuffix"
Invoke-Git @('switch', '--create', $branch)
$current | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath $manifestFile -Encoding utf8
Invoke-Git @('add', '--', $manifestPath)
Invoke-Git @('config', 'user.name', 'github-actions[bot]')
Invoke-Git @('config', 'user.email', '41898282+github-actions[bot]@users.noreply.github.com')
Invoke-Git @('commit', '-m', 'Record first-publication dates for step definitions')
Invoke-Git @('push', 'origin', "HEAD:refs/heads/$branch")

$compareUrl = "https://github.com/gwblok/DeployRCompanion/compare/main...$($branch)?expand=1"
$message = "Prepared $updated first-publication date(s) on branch ``$branch``. Review the date-only diff and open a pull request: $compareUrl"
Write-Host $message
if ($env:GITHUB_STEP_SUMMARY) {
    Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Value $message -Encoding utf8
}
