#Requires -Version 7.0

<#
.SYNOPSIS
    Prepares verified StifleR Client application content for DeployR Companion.
.DESCRIPTION
    Dot-sourced by CompanionWorker.ps1. Reads MSI metadata without running installers.
    Reuses clients retained by product upgrades or the legacy StifleR extraction script.
    When no cached client exists, downloads the latest stable official bundle using
    the shared checksum verification and extraction helpers. Settings are supplied
    by the user; no machine-specific settings, IIS updates, or boot rebuilds are embedded.
.EXAMPLE
    . .\CompanionStifleRClient.ps1
.NOTES
    Author: Copilot
    Created: 2026-12-14
    Change History:
    2026-12-14 - Add cached/downloaded client discovery and validated settings-based content.
    2026-12-16 - Sort installed StifleR Server versions safely when a registry version is unparseable.
#>

function Assert-StifleRClientSettings {
    param([string]$Content)
    if ([string]::IsNullOrWhiteSpace($Content)) { throw 'Provide a StifleR .2psImport settings file or paste its JSON.' }
    $document = [System.Text.Json.JsonDocument]::Parse($Content)
    try {
        $options = [System.Text.Json.JsonElement]::new()
        if ($document.RootElement.ValueKind -ne 'Object' -or
            -not $document.RootElement.TryGetProperty('SettingsOptions', [ref]$options) -or $options.ValueKind -ne 'Object') {
            throw 'Settings JSON must contain a SettingsOptions object.'
        }
        $properties = @($options.EnumerateObject())
        if ($properties.Count -eq 0 -or @($properties | Where-Object { $_.Value.ValueKind -ne 'String' }).Count) {
            throw 'SettingsOptions must contain one or more text-valued settings, as exported in a .2psImport file.'
        }
    }
    finally { $document.Dispose() }
}

function Get-StifleRClientMsi {
    param([string]$Path, [switch]$VerifySignature)
    $info = Get-TwoPintMsiInfo $Path
    $version = $null
    if ([IO.Path]::GetFileName($Path) -ine 'StifleR-ClientApp-x64.msi' -or
        $info.ProductName -notmatch '(?i)StifleR.*Client' -or
        $info.Manufacturer -notmatch '(?i)^2Pint Software(?: AB)?$' -or
        -not [version]::TryParse([string]$info.ProductVersion, [ref]$version)) {
        throw "Not a valid x64 StifleR Client MSI: $Path"
    }
    if ($VerifySignature) { Assert-TwoPintInstaller $Path }
    [pscustomobject]@{ Path = $Path; Version = [string]$info.ProductVersion; BundleVersion = '' }
}

function Get-StifleRClientCache {
    param([string[]]$Roots)
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($root in $Roots) {
        if (-not [IO.Path]::IsPathFullyQualified($root)) { throw 'Client cache roots must be absolute paths.' }
        if (-not (Test-Path -LiteralPath $root -PathType Container)) { continue }
        foreach ($file in Get-ChildItem -LiteralPath $root -Filter 'StifleR-ClientApp-x64.msi' -File -Recurse -ErrorAction Stop) {
            if (-not $seen.Add($file.FullName)) { continue }
            $client = Get-StifleRClientMsi $file.FullName
            $relative = [IO.Path]::GetRelativePath($root, $file.FullName)
            if ($relative -match '^(?<version>\d+\.\d+(?:\.\d+){0,2})\\') {
                $client.BundleVersion = $Matches.version
            }
            $client
        }
    }
}

function Get-StifleRClientStatus {
    param($Request)
    Assert-TwoPintLocalServer ([string]$Request.server)
    $installed = @(Get-TwoPintInstalledApps | Where-Object { $_.Name -match '(?i)StifleR Server' })
    $serverVersion = ($installed | Sort-Object { ConvertTo-TwoPintVersion $_.Version } -Descending | Select-Object -First 1).Version
    $cached = @(Get-StifleRClientCache @($Request.cacheRoots))
    $release = $null
    $releaseError = ''
    try { $release = Get-TwoPintRelease (Get-TwoPintDefinitions | Where-Object Id -EQ 'StifleRServer') $false }
    catch {
        $releaseError = $_.Exception.Message
        Write-Activity "StifleR release check failed: $releaseError"
    }
    $onlineClient = $cached | Where-Object { $release -and $_.BundleVersion -eq $release.Version } |
        Sort-Object { [version]$_.Version } -Descending | Select-Object -First 1
    if ($Request.inspectOnline -eq $true -and $release -and -not $onlineClient) {
        $onlineClient = Save-StifleRReleaseClient $release ([string]$Request.downloadPath)
    }
    @{
        serverVersion = if ($serverVersion) { [string]$serverVersion } else { '' }
        bundleVersion = if ($release) { $release.Version } else { '' }
        onlineClientVersion = if ($onlineClient) { $onlineClient.Version } else { '' }
        releaseError = $releaseError
        cachedClient = $cached | Sort-Object { [version]$_.Version } -Descending | Select-Object -First 1
    }
}

function Save-StifleRReleaseClient {
    param($Release, [string]$Root)
    if (-not [IO.Path]::IsPathFullyQualified($Root)) { throw 'An absolute download folder is required.' }
    $product = [pscustomobject]@{ Id = 'StifleRServer'; Name = 'StifleR'; AvailableVersion = $Release.Version; Release = $Release }
    $folder = Save-TwoPintPackage $product $Root
    $clients = @(Get-StifleRClientCache @($folder))
    if ($clients.Count -ne 1) { throw "Expected one x64 StifleR Client MSI in the release bundle, found $($clients.Count)." }
    $client = $clients[0]
    $null = Get-StifleRClientMsi $client.Path -VerifySignature
    $client.BundleVersion = $Release.Version
    return $client
}

function Save-StifleRClient {
    param($Request)
    Assert-TwoPintLocalServer ([string]$Request.server)
    $client = Get-StifleRClientCache @($Request.cacheRoots) |
        Sort-Object { [version]$_.Version }, Path -Descending | Select-Object -First 1
    $source = 'Cached upgrade download'
    if ($null -eq $client) {
        $release = Get-TwoPintRelease (Get-TwoPintDefinitions | Where-Object Id -EQ 'StifleRServer') $false
        $client = Save-StifleRReleaseClient $release ([string]$Request.downloadPath)
        $source = 'Official release download'
    }
    $null = Get-StifleRClientMsi $client.Path -VerifySignature
    Write-Activity "Using $source`: StifleR Client $($client.Version). The installer will not be run."
    @{
        path = $client.Path; version = $client.Version; bundleVersion = $client.BundleVersion
        source = $source; sha256 = (Get-FileHash -LiteralPath $client.Path -Algorithm SHA256).Hash
    }
}

function Get-StifleRContentState {
    param($Item)
    $latest = $Item.versions | Sort-Object { [int]$_.versionNo } -Descending | Select-Object -First 1
    $build = ''
    if ($latest.contentSize -gt 0) {
        if ([string]$latest.description -match '^\d+\.\d+(?:\.\d+){0,2}$') { $build = [string]$latest.description }
        elseif ([string]$Item.description -match '^\d+\.\d+(?:\.\d+){0,2}$') { $build = [string]$Item.description }
    }
    @{
        id = if ($Item) { [string]$Item.id } else { '' }
        uploadedBuild = $build
        latestVersion = if ($latest) { [int]$latest.versionNo } else { 0 }
    }
}

function Get-StifleRClientInstallCommand {
    'msiexec.exe /i "StifleR-ClientApp-x64.msi" AUTOSTART=1 REBOOT=ReallySuppress OPTIONS="%WorkingDir%\StifleRClient.2psImport" /qn /l*v "C:\Windows\Temp\StifleRClientInstall.log"'
}

function Assert-StifleRPreparedContent {
    param($Request)
    Assert-TwoPintLocalServer ([string]$Request.server) -Administrator
    $folder = [string]$Request.contentFolder
    if (-not [IO.Path]::IsPathFullyQualified($folder)) { throw 'The client content folder must be an absolute path.' }
    $files = @(Get-ChildItem -LiteralPath $folder -Force -ErrorAction Stop)
    if ($files.Count -ne 2 -or @($files | Where-Object { $_.PSIsContainer -or $_.Name -notin @('StifleR-ClientApp-x64.msi', 'StifleRClient.2psImport') }).Count) {
        throw 'StifleR content must contain only the x64 client MSI and StifleRClient.2psImport.'
    }
    $msi = Join-Path $folder 'StifleR-ClientApp-x64.msi'
    $settingsFile = Join-Path $folder 'StifleRClient.2psImport'
    Assert-StifleRClientSettings ([IO.File]::ReadAllText($settingsFile))
    $metadata = Get-StifleRClientMsi $msi -VerifySignature
    if ($Request.installerFile -cne 'StifleR-ClientApp-x64.msi' -or $Request.architecture -cne 'x64' -or
        [string]$Request.language -ne '' -or $Request.applicationVersion -ne $metadata.Version -or
        $Request.installationCommand -cne (Get-StifleRClientInstallCommand) -or
        (Get-FileHash -LiteralPath $msi -Algorithm SHA256).Hash -ne $Request.installerSha256 -or
        (Get-FileHash -LiteralPath $settingsFile -Algorithm SHA256).Hash -ne $Request.settingsSha256) {
        throw 'The prepared client package changed. Prepare it again before publishing.'
    }
}
