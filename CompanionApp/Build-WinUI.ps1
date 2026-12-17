#Requires -Version 7.0

<#
.SYNOPSIS
    Publishes the portable x64 WinUI 3 edition of DeployR Companion.
.DESCRIPTION
    Requires Windows x64, a .NET 10 SDK, and NuGet access. Restores build packages
    and publishes the .NET and Windows App SDK runtimes beside the executable.
    Includes dependency license/notice files and creates a versioned ZIP under
    WinUI\releases. The version uses local time and permits one release per hour.
    Use SkipRelease for repeatable test builds in the same publish folder.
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
.EXAMPLE
    .\Build-WinUI.ps1
.EXAMPLE
    .\Build-WinUI.ps1 -SkipRelease
.NOTES
    Author: Copilot
    Created: 2026-12-11
    Change History:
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
    [switch]$SkipRelease
)

$ErrorActionPreference = 'Stop'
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
if (-not $DotNetPath) {
    $localSdk = Join-Path $env:LOCALAPPDATA 'DeployRCompanion\BuildTools\dotnet\dotnet.exe'
    $DotNetPath = if (Test-Path -LiteralPath $localSdk) { $localSdk } else { (Get-Command dotnet.exe -ErrorAction Stop).Source }
}
if (-not (Test-Path -LiteralPath $DotNetPath -PathType Leaf)) { throw "dotnet was not found at '$DotNetPath'." }
$sdks = & $DotNetPath --list-sdks
if ($LASTEXITCODE -ne 0 -or -not ($sdks -match '^10\.')) { throw 'Install a .NET 10 SDK before building the WinUI app.' }

# Bundle the native and managed runtimes; keep the worker scripts alongside the EXE.
& $DotNetPath publish (Join-Path $PSScriptRoot 'WinUI\DeployRCompanion.WinUI.csproj') -c Release -p:Platform=x64 "-p:Version=$buildVersion" -r win-x64 --self-contained true -o $OutputDirectory --nologo
if ($LASTEXITCODE -ne 0) { throw 'The WinUI publish failed. Review the build output above.' }
& $DotNetPath publish (Join-Path $PSScriptRoot 'AutomationRunner\DeployRMarket.Runner.csproj') -c Release "-p:Version=$buildVersion" -r win-x64 --self-contained true -o (Join-Path $OutputDirectory 'Runner') --nologo
if ($LASTEXITCODE -ne 0) { throw 'The automation runner publish failed. Review the build output above.' }
foreach ($file in @('DeployRCompanion.exe', 'DeployRCompanion.pri', 'Worker\CompanionWorker.ps1', 'Worker\CompanionTransfer.ps1', 'Worker\CompanionBackup.ps1', 'Worker\CompanionClient.ps1', 'Worker\CompanionCommandTrace.ps1', 'Worker\CompanionProductUpdates.ps1', 'Worker\CompanionStifleRClient.ps1', 'Worker\CompanionWinPEDrivers.ps1', 'Migrate-CompanionData.ps1', 'Runner\DeployRMarket.Runner.exe', 'Runner\Worker\CompanionWorker.ps1', 'Runner\Worker\CompanionCommandTrace.ps1', 'Runner\Worker\CompanionTransfer.ps1', 'Runner\Worker\CompanionBackup.ps1', 'Runner\Worker\CompanionProductUpdates.ps1', 'Runner\Worker\CompanionStifleRClient.ps1', 'Runner\Worker\CompanionWinPEDrivers.ps1')) {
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
