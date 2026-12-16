#Requires -Version 7.0

<#
.SYNOPSIS
    Provides server-local 2Pint release discovery and confirmed upgrade operations.
.DESCRIPTION
    Dot-sourced by CompanionWorker.ps1 for ProductStatus and ProductUpgrade only.
    Reads both uninstall registry views, queries official release metadata, and upgrades
    installed components only. Stable releases are the default. Downloads are checked
    against the release SHA256SUMS and selected MSI signatures/publishers before execution.
    StifleR precedes DeployR. Errors stop the sequence; reboot-required results stop
    remaining installs. No automatic reboot, missing-product install, or downgrade.
    The caller must obtain explicit confirmation and provide a writable staging folder.
.EXAMPLE
    # Launched through the native Companion Product updates page, not directly.
    . .\CompanionProductUpdates.ps1
.NOTES
    Author: Copilot
    Created: 2026-12-14
    Change History:
    2026-12-14 - Adapt release discovery and StifleR-first upgrades from Update-2PintSoftware.ps1.
    2026-12-15 - Use operation-neutral local-server and administrator errors.
#>

function Get-TwoPintDefinitions {
    @(
        @{
            Id = 'StifleRServer'; Name = 'StifleR Server'; Feed = 'stifler'
            Components = @(
                @{ Name = 'StifleR Server'; Pattern = '(?i)StifleR Server' }
                @{ Name = 'StifleR Dashboards'; Pattern = '(?i)StifleR Dashboards' }
                @{ Name = 'StifleR WmiAgent'; Pattern = '(?i)StifleR WmiAgent' }
                @{ Name = 'StifleR ActionHub'; Pattern = '(?i)StifleR ActionHub' }
                @{ Name = 'StifleR Beacon'; Pattern = '(?i)StifleR Beacon' }
            )
        }
        @{
            Id = 'DeployR'; Name = 'DeployR'; Feed = 'deployr'
            Components = @(@{ Name = 'DeployR'; Pattern = '(?i)^(?:2Pint Software )?DeployR(?:\s+\d[\d.]*)?$' })
        }
    )
}

function Get-TwoPintLocalServerUrl {
    $machine = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', 'Registry64')
    try {
        $key = $machine.OpenSubKey('SOFTWARE\2Pint Software\DeployR\GeneralSettings')
        try {
            if ($null -ne $key -and (Test-Path -LiteralPath (Join-Path $env:ProgramFiles '2Pint Software\DeployR') -PathType Container)) {
                return [string]$key.GetValue('ClientURL')
            }
        }
        finally { if ($null -ne $key) { $key.Dispose() } }
    }
    finally { $machine.Dispose() }
    return ''
}

function Assert-TwoPintLocalServer {
    param([string]$Server, [switch]$Administrator)
    $local = Get-TwoPintLocalServerUrl
    if ([string]::IsNullOrWhiteSpace($local) -or
        -not [string]::Equals($local.Trim().TrimEnd('/'), $Server.Trim().TrimEnd('/'), [StringComparison]::OrdinalIgnoreCase)) {
        throw 'This operation is available only on the selected DeployR server itself.'
    }
    if ($Administrator -and -not (Test-TwoPintAdministrator)) {
        throw 'Run Companion as administrator for this operation.'
    }
}

function Test-TwoPintAdministrator {
    ([Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-TwoPintInstalledApps {
    foreach ($view in @('Registry64', 'Registry32')) {
        $machine = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', $view)
        try {
            $uninstall = $machine.OpenSubKey('SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall')
            try {
                if ($null -eq $uninstall) { continue }
                foreach ($name in $uninstall.GetSubKeyNames()) {
                    $key = $uninstall.OpenSubKey($name)
                    try {
                        if ($null -eq $key) { continue }
                        $display = [string]$key.GetValue('DisplayName')
                        if ($display -match '(?i)StifleR|DeployR') {
                            [pscustomobject]@{ Name = $display; Version = [string]$key.GetValue('DisplayVersion') }
                        }
                    }
                    finally { if ($null -ne $key) { $key.Dispose() } }
                }
            }
            finally { if ($null -ne $uninstall) { $uninstall.Dispose() } }
        }
        finally { $machine.Dispose() }
    }
}

function Get-TwoPintReleaseUri {
    param([string]$Path, [string]$Feed)
    $uri = [uri]::new([uri]'https://releases.2pintsoftware.com/', $Path)
    if ($uri.Scheme -ne 'https' -or $uri.Host -ne 'releases.2pintsoftware.com' -or
        $uri.Port -ne 443 -or $uri.UserInfo -or $uri.Query -or $uri.Fragment -or
        -not $uri.AbsolutePath.StartsWith("/$Feed/", [StringComparison]::Ordinal)) {
        throw "Untrusted 2Pint release URL: $uri"
    }
    return $uri.AbsoluteUri
}

function Get-TwoPintRelease {
    param($Definition, [bool]$IncludePreview)
    $feed = Invoke-RestMethod -Uri "https://releases.2pintsoftware.com/$($Definition.Feed)/release.json" `
        -TimeoutSec 60 -MaximumRedirection 0
    if ($feed.product -ne $Definition.Feed -or $null -eq $feed.channels) { throw 'Invalid release feed.' }
    $channels = @(
        foreach ($channel in $feed.channels.PSObject.Properties) {
            $preview = $channel.Name -match '(?i)preview'
            if ($preview -and -not $IncludePreview) { continue }
            $version = $null
            if (-not [version]::TryParse([string]$channel.Value.version, [ref]$version)) {
                throw "Invalid release version in channel '$($channel.Name)'."
            }
            [pscustomobject]@{ Channel = $channel.Name; Version = $version; Value = $channel.Value }
        }
    )
    $latest = $channels | Sort-Object Version -Descending | Select-Object -First 1
    if ($null -eq $latest) { throw 'No releases are available for the selected channel policy.' }
    $prefix = if ($Definition.Id -eq 'DeployR') { 'DeployR' } else { '(?:StifleR|StifleRServer)' }
    $artifacts = @($latest.Value.artifacts.PSObject.Properties |
        Where-Object { $_.Name -match "^$prefix-$([regex]::Escape([string]$latest.Version))\.zip$" })
    if ($artifacts.Count -ne 1 -or [string]::IsNullOrWhiteSpace($latest.Value.checksums)) {
        throw 'Release must identify exactly one product ZIP and its checksum file.'
    }
    [pscustomobject]@{
        Version = [string]$latest.Version; Channel = $latest.Channel; FileName = $artifacts[0].Name
        DownloadUrl = Get-TwoPintReleaseUri ([string]$artifacts[0].Value) $Definition.Feed
        ChecksumsUrl = Get-TwoPintReleaseUri ([string]$latest.Value.checksums) $Definition.Feed
    }
}

function Get-TwoPintProductStatus {
    param([string]$Server, [bool]$IncludePreview)
    Assert-TwoPintLocalServer $Server
    $installed = @(Get-TwoPintInstalledApps)
    foreach ($definition in Get-TwoPintDefinitions) {
        $components = @(
            foreach ($component in $definition.Components) {
                $matches = @($installed | Where-Object { $_.Name -match $component.Pattern })
                foreach ($match in $matches) {
                    $parsed = $null
                    if (-not [version]::TryParse($match.Version, [ref]$parsed)) {
                        throw "Cannot determine installed version for '$($match.Name)'."
                    }
                }
                $current = $matches | Sort-Object { [version]$_.Version } -Descending | Select-Object -First 1
                if ($null -ne $current) {
                    [pscustomobject]@{ Name = $component.Name; Version = $current.Version; Pattern = $component.Pattern }
                }
            }
        )
        $primary = $components | Where-Object Name -EQ $definition.Name | Select-Object -First 1
        $row = [ordered]@{
            Id = $definition.Id; Name = $definition.Name; Components = $components
            InstalledVersion = if ($null -ne $primary) { $primary.Version } else { 'Not installed' }
            InstalledState = ($components | ForEach-Object { "$($_.Name)=$($_.Version)" }) -join ';'
            AvailableVersion = ''; Channel = ''; CanUpgrade = $false; Status = ''; Error = ''; Release = $null
        }
        try {
            $release = Get-TwoPintRelease $definition $IncludePreview
            $row.Release = $release
            $row.AvailableVersion = $release.Version
            $row.Channel = $release.Channel
            # Release versions describe the bundle; auxiliary components can have independent versions.
            $row.CanUpgrade = $null -ne $primary -and [version]$primary.Version -lt [version]$release.Version
            $row.Status = if ($null -eq $primary) { 'Base product not installed - component versions listed for reference' }
                elseif ($row.CanUpgrade) { 'Update available' } else { 'Up to date (or newer)' }
        }
        catch {
            $row.Status = 'Check failed'
            $row.Error = $_.Exception.Message
            Write-Activity "$($definition.Name) release check failed: $($_.Exception.Message)"
        }
        [pscustomobject]$row
    }
}

function Get-TwoPintMsiInfo {
    param([string]$Path)
    $installer = $database = $view = $record = $null
    try {
        $installer = New-Object -ComObject WindowsInstaller.Installer
        $database = $installer.OpenDatabase($Path, 0)
        $values = @{}
        foreach ($property in @('ProductName', 'ProductVersion', 'Manufacturer')) {
            $view = $database.OpenView("SELECT ``Value`` FROM ``Property`` WHERE ``Property`` = '$property'")
            $view.Execute()
            $record = $view.Fetch()
            if ($null -eq $record) { throw "MSI is missing $property`: $Path" }
            $values[$property] = $record.StringData(1)
            [Runtime.InteropServices.Marshal]::FinalReleaseComObject($record) | Out-Null
            $record = $null
            $view.Close()
            [Runtime.InteropServices.Marshal]::FinalReleaseComObject($view) | Out-Null
            $view = $null
        }
        [pscustomobject]$values
    }
    finally {
        foreach ($com in @($record, $view, $database, $installer)) {
            if ($null -ne $com) { [Runtime.InteropServices.Marshal]::FinalReleaseComObject($com) | Out-Null }
        }
    }
}

function Assert-TwoPintInstaller {
    param([string]$Path)
    $signature = Get-AuthenticodeSignature -LiteralPath $Path
    if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch '(?i)(?:^|,\s*)O="?2Pint Software(?: AB)?"?(?:,|$)') {
        throw "Installer does not have a valid 2Pint Software publisher signature: $Path"
    }
}

function Get-TwoPintInstallPlan {
    param($Product, [string]$Folder)
    $installers = @(Get-ChildItem -LiteralPath $Folder -Filter '*.msi' -File -Recurse | ForEach-Object {
        [pscustomobject]@{ Path = $_.FullName; Info = Get-TwoPintMsiInfo $_.FullName }
    })
    foreach ($component in $Product.Components) {
        $candidates = @($installers | Where-Object { $_.Info.ProductName -match $component.Pattern })
        if ($candidates.Count -ne 1) { throw "Expected one MSI for installed component '$($component.Name)', found $($candidates.Count)." }
        $candidate = $candidates[0]
        $version = $null
        if ($candidate.Info.Manufacturer -notmatch '(?i)^2Pint Software(?: AB)?$' -or
            -not [version]::TryParse($candidate.Info.ProductVersion, [ref]$version)) {
            throw "Invalid manufacturer/version for '$($component.Name)'."
        }
        if ($version -le [version]$component.Version) {
            Write-Activity "Skipping $($component.Name): MSI $version is not newer than $($component.Version)."
            continue
        }
        if ($component.Name -eq $Product.Name -and $version -ne [version]$Product.AvailableVersion) {
            throw "The $($Product.Name) MSI version does not match the confirmed release."
        }
        Assert-TwoPintInstaller $candidate.Path
        [pscustomobject]@{ Path = $candidate.Path; Name = $component.Name; Pattern = $component.Pattern;
            Version = [string]$version; InstalledVersion = $component.Version }
    }
}

function Save-TwoPintPackage {
    param($Product, [string]$Root)
    $folder = Join-Path $Root "$($Product.Id)\$($Product.AvailableVersion)\$([guid]::NewGuid().ToString('N'))"
    New-Item -ItemType Directory -Path $folder -Force | Out-Null
    $zip = Join-Path $folder $Product.Release.FileName
    Write-Activity "Downloading $($Product.Name) $($Product.AvailableVersion) to $zip"
    $content = (Invoke-WebRequest -Uri $Product.Release.ChecksumsUrl -TimeoutSec 60 -MaximumRedirection 0).Content
    $checksums = if ($content -is [byte[]]) { [Text.Encoding]::UTF8.GetString($content) } else { [string]$content }
    $hashes = @($checksums -split '\r?\n' | Where-Object {
        $_ -match "^([a-fA-F0-9]{64})\s+\*?$([regex]::Escape($Product.Release.FileName))\s*$"
    } | ForEach-Object { ($_ -split '\s+')[0] })
    if ($hashes.Count -ne 1) { throw 'No unique SHA256 checksum exists for the selected release ZIP.' }
    Invoke-WebRequest -Uri $Product.Release.DownloadUrl -OutFile "$zip.partial" -TimeoutSec 3600 -MaximumRedirection 0 | Out-Null
    if ((Get-FileHash -LiteralPath "$zip.partial" -Algorithm SHA256).Hash -ne $hashes[0]) { throw 'Downloaded release ZIP failed SHA256 validation.' }
    Move-Item -LiteralPath "$zip.partial" -Destination $zip
    $extract = Join-Path $folder 'Extracted'
    [IO.Compression.ZipFile]::ExtractToDirectory($zip, $extract)
    $expanded = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    for ($depth = 0; $depth -lt 4; $depth++) {
        $nested = @(Get-ChildItem -LiteralPath $extract -Filter '*.zip' -File -Recurse | Where-Object { -not $expanded.Contains($_.FullName) })
        if (-not $nested.Count) { return $extract }
        foreach ($item in $nested) {
            [void]$expanded.Add($item.FullName)
            [IO.Compression.ZipFile]::ExtractToDirectory($item.FullName, ($item.FullName + '.extracted'))
        }
    }
    throw 'The product bundle exceeded the supported nested ZIP depth.'
}

function Invoke-TwoPintMsi {
    param([string]$Path, [string]$LogPath)
    $process = Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\msiexec.exe') `
        -ArgumentList "/i `"$Path`" /qb! /norestart /l*v `"$LogPath`"" -Wait -PassThru
    return $process.ExitCode
}

function Invoke-TwoPintUpgrade {
    param($Request)
    Assert-TwoPintLocalServer ([string]$Request.server) -Administrator
    if (-not $Request.expected -or -not [IO.Path]::IsPathFullyQualified([string]$Request.downloadPath) -or
        -not [IO.Path]::IsPathFullyQualified([string]$Request.lockPath)) { throw 'Missing upgrade selection or absolute staging/lock path.' }
    $lease = [IO.FileStream]::new([string]$Request.lockPath, 'OpenOrCreate', 'ReadWrite', 'None')
    try {
        $status = @(Get-TwoPintProductStatus ([string]$Request.server) ([bool]$Request.includePreview))
        $selected = @($Request.expected)
        if (($selected.id | Sort-Object -Unique).Count -ne $selected.Count -or
            @($selected | Where-Object { $_.id -notin $status.Id }).Count) { throw 'Invalid or duplicate product selection.' }
        foreach ($product in $status | Where-Object { $_.Id -in $selected.id }) {
            $expected = $selected | Where-Object id -EQ $product.Id
            if (-not $product.CanUpgrade -or $product.AvailableVersion -ne $expected.version -or
                $product.InstalledState -ne $expected.installedState -or $product.Channel -ne $expected.channel) {
                throw "The release or installation changed for $($product.Name). Refresh versions and review again."
            }
        }
        $completed = [Collections.Generic.List[string]]::new()
        foreach ($product in $status | Where-Object { $_.Id -in $selected.id }) {
            $folder = Save-TwoPintPackage $product ([string]$Request.downloadPath)
            $plan = @(Get-TwoPintInstallPlan $product $folder)
            if (-not $plan.Count) { throw "No newer installed components were found in the $($product.Name) bundle." }
            foreach ($step in $plan) {
                Assert-TwoPintLocalServer ([string]$Request.server) -Administrator
                $current = Get-TwoPintInstalledApps | Where-Object { $_.Name -match $step.Pattern } |
                    Sort-Object { [version]$_.Version } -Descending | Select-Object -First 1
                if ($null -eq $current -or $current.Version -ne $step.InstalledVersion) {
                    throw "The installation changed for $($step.Name). Refresh versions and review again."
                }
                $installerLease = [IO.FileStream]::new($step.Path, 'Open', 'Read', 'Read')
                try {
                    $metadata = Get-TwoPintMsiInfo $step.Path
                    if ($metadata.ProductName -notmatch $step.Pattern -or $metadata.ProductVersion -ne $step.Version) {
                        throw 'The staged installer changed after validation.'
                    }
                    Assert-TwoPintInstaller $step.Path
                    $log = Join-Path $WorkDirectory "$($product.Id)-$([guid]::NewGuid().ToString('N')).msi.log"
                    Write-Activity "Installing $($step.Name) $($step.Version). Installer log: $log"
                    $code = Invoke-TwoPintMsi $step.Path $log
                }
                finally { $installerLease.Dispose() }
                Write-Activity "$($step.Name) installer exit code: $code"
                if ($code -in @(3010, 1641)) {
                    return @{ rebootRequired = $true; completed = @($completed); message = "$($step.Name) requires a reboot. Remaining upgrades have not run. Reboot manually, then refresh versions."; logs = $WorkDirectory }
                }
                if ($code -ne 0) { throw "$($step.Name) failed with installer exit code $code. Remaining upgrades were stopped. Log: $log" }
                $updated = @(Get-TwoPintInstalledApps | Where-Object { $_.Name -match $step.Pattern -and [version]$_.Version -ge [version]$step.Version })
                if (-not $updated.Count) { throw "Installer exited successfully but $($step.Name) $($step.Version) could not be verified in the registry. Log: $log" }
                $completed.Add("$($step.Name) $($step.Version)")
            }
        }
        return @{ rebootRequired = $false; completed = @($completed); message = 'Selected installed components were upgraded and verified.'; logs = $WorkDirectory }
    }
    finally { $lease.Dispose() }
}
