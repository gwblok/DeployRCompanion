#Requires -Version 7.0

<#
.SYNOPSIS
    Publishes the portable x64 WinUI 3 edition of DeployR Companion.
.DESCRIPTION
    Requires Windows x64 and a .NET 10 SDK. Normally restores build packages from
    NuGet and publishes the .NET and Windows App SDK runtimes beside the executable.
    Includes dependency license/notice files and creates a versioned ZIP under
    WinUI\releases. The version uses local time and permits one release per hour.
    Use SkipRelease for repeatable test builds in the same publish folder.
    Use Publish to also publish the release ZIP as a GitHub release, which the app
    checks for on every launch.
    Does not install the application or modify the PowerShell/WPF edition.
.PARAMETER OutputDirectory
    Absolute destination for the complete portable publish folder. It must not
    overlap the WinUI\releases directory.
.PARAMETER DotNetPath
    Optional dotnet executable. Otherwise prefers the user-local DeployR Companion
    build tools SDK, then dotnet on PATH.
.PARAMETER SkipRelease
    Publish the complete test build without creating a release ZIP. Allows repeated
    builds within the same hour while preserving existing release archives.
.PARAMETER SkipRestore
    Use existing restore assets for both projects instead of contacting NuGet.
    Requires a successful restore for the current SDK, dependencies, and win-x64.
.PARAMETER Publish
    After creating the release ZIP, create the GitHub release v<version> in
    gwblok/DeployRCompanion on the current commit and attach the ZIP. The release
    notes are the newest CHANGELOG.md section. Requires the GitHub CLI (gh) signed in
    with permission to create releases, no uncommitted changes, and the current
    commit pushed to GitHub. These are checked before building. Cannot be combined
    with SkipRelease. When GH_TOKEN is set, as in the GitHub Actions release
    workflow, gh uses that token and the sign-in check is skipped.
.EXAMPLE
    .\Build-WinUI.ps1
.EXAMPLE
    .\Build-WinUI.ps1 -SkipRelease
.EXAMPLE
    .\Build-WinUI.ps1 -SkipRelease -SkipRestore
.EXAMPLE
    .\Build-WinUI.ps1 -Publish
.NOTES
    Author: Copilot
    Created: 2026-12-11
    Change History:
    2026-12-19 - Verify the WinUI troubleshooting worker ships in the publish output.
    2026-12-18 - Allow an explicit offline publish using previously restored project assets.
    2026-12-17 - Build the runner as DeployRCompanion.Runner and remove DeployRMarket.Runner files left by older builds.
    2026-12-17 - Support -Publish from the GitHub Actions release workflow (GH_TOKEN and job summary).
    2026-12-17 - Add -Publish to release the ZIP on GitHub, where the app checks for updates.
    2026-12-17 - Verify the client helper that the worker dot-sources is included in the runner payload.
    2026-12-15 - Verify the database backup helper is included in portable worker payloads.
    2026-12-15 - Verify the server transfer helper is included in both portable worker payloads.
    2026-12-15 - Verify the WinPE driver-pack helper is included in both portable worker payloads.
    2026-12-11 - Build the self-contained unpackaged WinUI 3 application.
    2026-12-12 - Version builds and archive them in per-release folders.
    2026-12-13 - Publish Companion-branded executables, worker scripts, migration tool, and releases.
    2026-12-14 - Bundle the headless DeployRMarket runner for server-local scheduled updates.
    2026-12-14 - Require the product-update helper in the portable UI and runner payloads.
    2026-12-14 - Bundle the StifleR client content helper with both worker payloads.
    2026-12-14 - Support repeatable test builds in the stable output folder without replacing release ZIPs.
#>

[CmdletBinding()]
param(
    [string]$OutputDirectory = (Join-Path $PSScriptRoot 'WinUI\artifacts\win-x64'),
    [string]$DotNetPath,
    [switch]$SkipRelease,
    [switch]$SkipRestore,
    [switch]$Publish
)

$ErrorActionPreference = 'Stop'
if ($Publish -and $SkipRelease) { throw 'Publish needs a release ZIP. Remove -SkipRelease.' }
if (-not [IO.Path]::IsPathFullyQualified($OutputDirectory)) { throw 'OutputDirectory must be an absolute path.' }
$OutputDirectory = [IO.Path]::GetFullPath($OutputDirectory)
$releasesDirectory = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot 'WinUI\releases'))
$releaseRelativeToOutput = [IO.Path]::GetRelativePath($OutputDirectory, $releasesDirectory)
$outputRelativeToReleases = [IO.Path]::GetRelativePath($releasesDirectory, $OutputDirectory)
$isWithin = { param($Path) $Path -eq '.' -or ($Path -ne '..' -and -not $Path.StartsWith("..$([IO.Path]::DirectorySeparatorChar)") -and -not [IO.Path]::IsPathRooted($Path)) }
if ((& $isWithin $releaseRelativeToOutput) -or (& $isWithin $outputRelativeToReleases)) {
    throw 'OutputDirectory must not overlap the WinUI releases directory.'
}
$executable = Join-Path $OutputDirectory 'DeployRCompanion.exe'
$runningApp = @(Get-Process -Name DeployRCompanion -ErrorAction SilentlyContinue |
    Where-Object { $_.Path -eq $executable })
if ($runningApp.Count -gt 0) {
    throw "Close DeployR Companion running from '$executable', then retry the build. Its files have not been overwritten."
}
$buildVersion = '1.0.' + (Get-Date -Format 'yyMM.ddHH')
$releaseDirectory = Join-Path $releasesDirectory $buildVersion
$releaseZip = Join-Path $releaseDirectory "DeployRCompanion-$buildVersion-win-x64.zip"
if (-not $SkipRelease -and (Test-Path -LiteralPath $releaseZip)) {
    throw "Release '$buildVersion' already exists at '$releaseZip'. Use -SkipRelease to update the test build, or create a new release in a later hour."
}
$repository = 'gwblok/DeployRCompanion'
if ($Publish) {
    # Check everything GitHub needs before the long build, so a failed check leaves no unpublished release ZIP.
    $gh = Get-Command gh.exe -ErrorAction SilentlyContinue
    if (-not $gh) { throw 'Publish needs the GitHub CLI. Install it with "winget install --id GitHub.cli", then run "gh auth login".' }
    # The release workflow passes its token in GH_TOKEN, which gh uses directly without a sign-in.
    if (-not $env:GH_TOKEN) {
        & $gh.Source auth status --hostname github.com *> $null
        if ($LASTEXITCODE -ne 0) { throw 'The GitHub CLI is not signed in to github.com. Run "gh auth login".' }
    }
    $repositoryRoot = Split-Path $PSScriptRoot
    $changes = git -C $repositoryRoot status --porcelain
    if ($LASTEXITCODE -ne 0) { throw 'Could not read the Git status of the repository.' }
    if ($changes) { throw 'Commit or stash your changes first. A published release must match a commit on GitHub.' }
    $commit = (git -C $repositoryRoot rev-parse HEAD).Trim()
    git -C $repositoryRoot fetch --quiet origin
    if ($LASTEXITCODE -ne 0) { throw 'Could not fetch from origin to confirm the current commit is on GitHub.' }
    if (-not (git -C $repositoryRoot branch --remotes --contains $commit)) {
        throw "Push commit $commit to GitHub first. The release tag is created on that commit."
    }
    & $gh.Source release view "v$buildVersion" --repo $repository *> $null
    if ($LASTEXITCODE -eq 0) { throw "GitHub release v$buildVersion already exists in $repository." }
}
if (-not $DotNetPath) {
    $localSdk = Join-Path $env:LOCALAPPDATA 'DeployRCompanion\BuildTools\dotnet\dotnet.exe'
    $DotNetPath = if (Test-Path -LiteralPath $localSdk) { $localSdk } else { (Get-Command dotnet.exe -ErrorAction Stop).Source }
}
if (-not (Test-Path -LiteralPath $DotNetPath -PathType Leaf)) { throw "dotnet was not found at '$DotNetPath'." }
$sdks = & $DotNetPath --list-sdks
if ($LASTEXITCODE -ne 0 -or -not ($sdks -match '^10\.')) { throw 'Install a .NET 10 SDK before building the WinUI app.' }

# Bundle the native and managed runtimes; keep the worker scripts alongside the EXE.
[string[]]$restoreArguments = if ($SkipRestore) { '--no-restore' }
& $DotNetPath publish (Join-Path $PSScriptRoot 'WinUI\DeployRCompanion.WinUI.csproj') -c Release -p:Platform=x64 "-p:Version=$buildVersion" -r win-x64 --self-contained true -o $OutputDirectory --nologo @restoreArguments
if ($LASTEXITCODE -ne 0) { throw 'The WinUI publish failed. Review the build output above.' }
# Builds before 2026-12-17 named the runner DeployRMarket.Runner. Publishing does not clear the output folder,
# so remove those files to keep them out of the release ZIP.
$runnerOutput = Join-Path $OutputDirectory 'Runner'
if (Test-Path -LiteralPath $runnerOutput -PathType Container) {
    Get-ChildItem -LiteralPath $runnerOutput -Filter 'DeployRMarket.Runner.*' -File | Remove-Item -Force
}
& $DotNetPath publish (Join-Path $PSScriptRoot 'AutomationRunner\DeployRCompanion.Runner.csproj') -c Release "-p:Version=$buildVersion" -r win-x64 --self-contained true -o $runnerOutput --nologo @restoreArguments
if ($LASTEXITCODE -ne 0) { throw 'The automation runner publish failed. Review the build output above.' }
foreach ($file in @('DeployRCompanion.exe', 'DeployRCompanion.pri', 'Worker\CompanionWorker.ps1', 'Worker\CompanionTransfer.ps1', 'Worker\CompanionBackup.ps1', 'Worker\CompanionTroubleshooting.ps1', 'Worker\CompanionClient.ps1', 'Worker\CompanionCommandTrace.ps1', 'Worker\CompanionProductUpdates.ps1', 'Worker\CompanionStifleRClient.ps1', 'Worker\CompanionWinPEDrivers.ps1', 'Migrate-CompanionData.ps1', 'Runner\DeployRCompanion.Runner.exe', 'Runner\Worker\CompanionWorker.ps1', 'Runner\Worker\CompanionClient.ps1', 'Runner\Worker\CompanionCommandTrace.ps1', 'Runner\Worker\CompanionTransfer.ps1', 'Runner\Worker\CompanionBackup.ps1', 'Runner\Worker\CompanionProductUpdates.ps1', 'Runner\Worker\CompanionStifleRClient.ps1', 'Runner\Worker\CompanionWinPEDrivers.ps1')) {
    if (-not (Test-Path -LiteralPath (Join-Path $OutputDirectory $file) -PathType Leaf)) { throw "Publish is missing '$file'." }
}

# Retain the licenses and third-party notices that accompany redistributed runtimes.
$assets = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'WinUI\obj\project.assets.json') -Raw | ConvertFrom-Json
$packagePaths = @($assets.libraries.PSObject.Properties | Where-Object { $_.Value.type -eq 'package' } | ForEach-Object { $_.Value.path })
foreach ($dependency in $assets.project.frameworks.PSObject.Properties.Value.downloadDependencies) {
    $version = $dependency.version.Trim([char[]]'[]').Split(',')[0].Trim()
    $packagePaths += "$($dependency.name.ToLowerInvariant())/$version"
}
foreach ($relative in ($packagePaths | Sort-Object -Unique)) {
    $relative = $relative.Replace('/', '\')
    $package = $assets.packageFolders.PSObject.Properties.Name |
        ForEach-Object { Join-Path $_ $relative } |
        Where-Object { Test-Path -LiteralPath $_ -PathType Container } | Select-Object -First 1
    if (-not $package) { throw "Cannot find restored package '$relative' to collect its license notices." }
    $notices = @(Get-ChildItem -LiteralPath $package -File | Where-Object { $_.Name -match '^(LICENSE|NOTICE|THIRD[-_. ]PARTY[-_. ]NOTICES)' })
    if ($notices.Count) {
        $destination = Join-Path $OutputDirectory "ThirdPartyNotices\$relative"
        New-Item -ItemType Directory -Path $destination -Force | Out-Null
        $notices | Copy-Item -Destination $destination -Force
    }
}
Copy-Item -LiteralPath (Join-Path (Split-Path $PSScriptRoot) 'LICENSE') -Destination (Join-Path $OutputDirectory 'LICENSE.txt') -Force
Copy-Item -LiteralPath (Join-Path $OutputDirectory 'LICENSE.txt') -Destination (Join-Path $OutputDirectory 'Runner\LICENSE.txt') -Force
$runnerNotices = Join-Path $OutputDirectory 'Runner\ThirdPartyNotices'
New-Item -ItemType Directory -Path $runnerNotices -Force | Out-Null
Get-ChildItem -LiteralPath (Join-Path $OutputDirectory 'ThirdPartyNotices') |
    Copy-Item -Destination $runnerNotices -Recurse -Force

if ($SkipRelease) {
    Write-Host "Portable WinUI app: $executable"
    Write-Host "Test build $buildVersion refreshed in the same output folder. No release ZIP was created."
    return
}

# Stage the ZIP separately so an interrupted archive is never mistaken for a release.
New-Item -ItemType Directory -Path $releaseDirectory -Force | Out-Null
$temporaryZip = Join-Path $releaseDirectory ".$([guid]::NewGuid().ToString('N')).tmp"
try {
    [IO.Compression.ZipFile]::CreateFromDirectory($OutputDirectory, $temporaryZip, [IO.Compression.CompressionLevel]::Optimal, $false)
    [IO.File]::Move($temporaryZip, $releaseZip)
}
finally {
    if (Test-Path -LiteralPath $temporaryZip) { Remove-Item -LiteralPath $temporaryZip -Force }
}
Write-Host "Portable WinUI app: $(Join-Path $OutputDirectory 'DeployRCompanion.exe')"
Write-Host "Release $($buildVersion): $releaseZip"
if (-not $Publish) { return }

# Publish the ZIP as a GitHub release. Companion compares this tag with its own version on every launch.
$changelog = Get-Content -LiteralPath (Join-Path $repositoryRoot 'CHANGELOG.md') -Raw
$section = [regex]::Match($changelog, '(?ms)^## .+?(?=^## |\z)')
# CHANGELOG links are relative to the repository root, which a release page does not resolve.
$releaseChanges = if ($section.Success) { $section.Value.Trim() -replace '\]\(\./', "](https://github.com/$repository/blob/$commit/" } else { 'See CHANGELOG.md.' }
$notes = @"
Portable x64 build of DeployR Companion. To update, close Companion, extract
``DeployRCompanion-$buildVersion-win-x64.zip`` over the existing folder, and start ``DeployRCompanion.exe``.
Settings and ProgramData are kept. Afterwards, save each scheduled task again so it uses the new runner.

$releaseChanges
"@
$notesFile = Join-Path ([IO.Path]::GetTempPath()) "DeployRCompanion-$buildVersion-notes.md"
try {
    Set-Content -LiteralPath $notesFile -Value $notes -Encoding utf8NoBOM
    & $gh.Source release create "v$buildVersion" $releaseZip --repo $repository --target $commit --title "DeployR Companion $buildVersion" --notes-file $notesFile
    if ($LASTEXITCODE -ne 0) {
        throw "GitHub release v$buildVersion was not created. The ZIP is at '$releaseZip'. Publish it manually with: gh release create v$buildVersion `"$releaseZip`" --repo $repository --target $commit"
    }
}
finally {
    Remove-Item -LiteralPath $notesFile -Force -ErrorAction SilentlyContinue
}
$releaseHash = (Get-FileHash -LiteralPath $releaseZip -Algorithm SHA256).Hash
$releaseUrl = "https://github.com/$repository/releases/tag/v$buildVersion"
Write-Host "SHA-256: $releaseHash"
Write-Host "Published: $releaseUrl"
if ($env:GITHUB_STEP_SUMMARY) {
    Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Value "Published [DeployR Companion $buildVersion]($releaseUrl)`n`nZIP SHA-256: ``$releaseHash``"
}
