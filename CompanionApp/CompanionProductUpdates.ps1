#Requires -Version 7.0

<#
.SYNOPSIS
    Provides server-local 2Pint release discovery and confirmed upgrade operations.
.DESCRIPTION
    Dot-sourced by CompanionWorker.ps1 for ProductStatus, ProductUpgrade, and ProductCleanup
    (and for the StifleR Client package helpers).
    Reads both uninstall registry views, queries official release metadata, and upgrades
    installed components only. Stable releases are the default. Downloads are checked
    against the release SHA256SUMS and selected MSI signatures/publishers before execution.
    Product ZIPs named like the official artifacts (StifleR-<version>.zip, DeployR-<version>.zip)
    in the Companion ZIP folder are offered as an alternative to the online release when they
    are newer than the installed product, and win ties because nothing has to be downloaded.
    Status first copies newer ZIPs from the user's Downloads folder into the ZIP folder; files in
    Downloads are only read. ZIP packages get the same MSI metadata, version and Authenticode
    checks as downloaded packages; there is no published checksum for a local ZIP, so its SHA-256
    is written to the activity log instead.
    ProductCleanup keeps the two newest versions and the installed version of each product and
    removes older ZIPs and extracted staging folders that Companion manages, after the caller
    confirms a preview. A staging run whose install plan or first installer fails is removed.
    StifleR precedes DeployR. Errors stop the sequence; reboot-required results stop
    remaining installs. No automatic reboot, missing-product install, or downgrade.
    Successfully upgraded services are set to Automatic and checked for running status.
    The caller must obtain explicit confirmation and provide a writable staging folder.
.EXAMPLE
    # Launched through the native Companion Product updates page, not directly.
    . .\CompanionProductUpdates.ps1
.NOTES
    Author: Copilot
    Created: 2026-12-14
    Change History:
    2026-12-17 - Start upgraded product services and restore their automatic startup setting.
    2026-12-17 - Accept UTF-8 byte-order marks in published checksum files.
    2026-12-17 - Skip unreadable local ZIPs, keep the installed version during cleanup, and remove a staging run when nothing from it was installed.
    2026-12-14 - Adapt release discovery and StifleR-first upgrades from Update-2PintSoftware.ps1.
    2026-12-15 - Use operation-neutral local-server and administrator errors.
    2026-12-16 - Upgrade from product ZIPs in the ZIP folder, copy newer ZIPs from Downloads, and clean up installers older than the two newest versions.
    2026-12-16 - Compare release, ZIP, MSI and installed versions as four-part versions so 3.1.2642 equals 3.1.2642.0.
    2026-12-16 - Verify installs against four-part versions, tolerate unparseable installed versions, and remove a failed online extraction so it never counts as a staged version.
    2026-12-22 - Report Up to date and Newer than available as separate statuses.
#>

function Get-TwoPintDefinitions {
    @(
        @{
            Id = 'StifleRServer'; Name = 'StifleR Server'; Feed = 'stifler'
            Components = @(
                @{ Name = 'StifleR Server'; Pattern = '(?i)StifleR Server'; ServiceName = 'StifleRServer' }
                @{ Name = 'StifleR Dashboards'; Pattern = '(?i)StifleR Dashboards' }
                @{ Name = 'StifleR WmiAgent'; Pattern = '(?i)StifleR WmiAgent'; ServiceName = 'StifleRWmiAgent' }
                @{ Name = 'StifleR ActionHub'; Pattern = '(?i)StifleR ActionHub'; ServiceName = 'StifleRActionHub' }
                @{ Name = 'StifleR Beacon'; Pattern = '(?i)StifleR Beacon'; ServiceName = 'StifleRBeacon' }
            )
        }
        @{
            Id = 'DeployR'; Name = 'DeployR'; Feed = 'deployr'
            Components = @(@{ Name = 'DeployR'; Pattern = '(?i)^(?:2Pint Software )?DeployR(?:\s+\d[\d.]*)?$'; ServiceName = 'DeployRService' })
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

function ConvertTo-TwoPintVersion {
    param([string]$Value)
    $parsed = $null
    if (-not [version]::TryParse($Value, [ref]$parsed)) { return $null }
    # 3.1.2642 and 3.1.2642.0 are the same build, but System.Version orders them differently.
    return [version]::new($parsed.Major, $parsed.Minor, [Math]::Max($parsed.Build, 0), [Math]::Max($parsed.Revision, 0))
}

function Get-TwoPintZipFingerprint {
    param([IO.FileInfo]$File)
    # A review is only valid for the exact file that was scanned; any rename, rewrite or replacement changes this.
    '{0}|{1}|{2}' -f $File.Name, $File.Length, $File.LastWriteTimeUtc.Ticks
}

function Get-TwoPintLocalZips {
    param([string]$Folder)
    if ([string]::IsNullOrWhiteSpace($Folder) -or -not (Test-Path -LiteralPath $Folder -PathType Container)) { return }
    try { $files = @(Get-ChildItem -LiteralPath $Folder -Filter '*.zip' -File -ErrorAction Stop) }
    catch {
        Write-Activity "WARNING: Could not scan $Folder for product ZIPs: $($_.Exception.Message)"
        return
    }
    foreach ($file in $files) {
        # Only official artifact names are trusted as a version source; browsers append " (n)" to repeated downloads.
        $match = [regex]::Match($file.Name, '^(?<product>StifleRServer|StifleR|DeployR)-(?<version>\d+(?:\.\d+){1,3})(?: \(\d+\))?\.zip$', 'IgnoreCase')
        $version = if ($match.Success) { ConvertTo-TwoPintVersion $match.Groups['version'].Value }
        # Links could redirect later reads or deletes outside the folder that was scanned.
        if ($null -eq $version -or $file.Attributes.HasFlag([IO.FileAttributes]::ReparsePoint)) { continue }
        $prefix = switch -Regex ($match.Groups['product'].Value) {
            '^DeployR$' { 'DeployR' }
            '^StifleRServer$' { 'StifleRServer' }
            default { 'StifleR' }
        }
        [pscustomobject]@{
            ProductId = if ($prefix -eq 'DeployR') { 'DeployR' } else { 'StifleRServer' }
            Prefix = $prefix; Version = $version; VersionText = $match.Groups['version'].Value
            Name = $file.Name; Path = $file.FullName; Length = $file.Length
            LastWriteTimeUtc = $file.LastWriteTimeUtc; Fingerprint = Get-TwoPintZipFingerprint $file
        }
    }
}

function Select-TwoPintNewestZip {
    param($Zips, [string]$ProductId, [version]$NewerThan, [switch]$ReadableOnly, [switch]$AllowCurrent)
    # Newest version first; the most recently written file and then the name settle duplicates of one version.
    # With -ReadableOnly a truncated or corrupt ZIP is passed over so it can neither be offered nor win a tie against the online release.
    @($Zips) | Where-Object { $_.ProductId -eq $ProductId -and ($_.Version -gt $NewerThan -or ($AllowCurrent -and $_.Version -eq $NewerThan)) } |
        Sort-Object @{ Expression = 'Version'; Descending = $true }, @{ Expression = 'LastWriteTimeUtc'; Descending = $true }, Name |
        Where-Object { -not $ReadableOnly -or (Test-TwoPintZipReadable $_.Path) } | Select-Object -First 1
}

function Import-TwoPintDownloadedZips {
    param([string]$DownloadsFolder, [string]$ZipFolder, $Targets)
    $sameFolder = [string]::Equals([IO.Path]::GetFullPath($DownloadsFolder).TrimEnd('\'),
        [IO.Path]::GetFullPath($ZipFolder).TrimEnd('\'), [StringComparison]::OrdinalIgnoreCase)
    if ($sameFolder) { return }
    $downloads = @(Get-TwoPintLocalZips $DownloadsFolder)
    foreach ($target in $Targets) {
        $best = Select-TwoPintNewestZip $downloads $target.ProductId $target.Installed
        if ($null -eq $best) { continue }
        $present = @(Get-TwoPintLocalZips $ZipFolder | Where-Object { $_.ProductId -eq $best.ProductId -and $_.Version -eq $best.Version })
        if ($present.Count) {
            if ($present[0].Length -ne $best.Length) {
                $message = "$($present[0].Name) in the ZIP folder differs in size from $($best.Name) in Downloads. The ZIP folder copy was kept; delete it to import the Downloads copy."
                Write-Activity "WARNING: $message"
                [pscustomobject]@{ ProductId = $best.ProductId; Message = $message }
            }
            continue
        }
        # The canonical name drops the browser's " (n)" suffix; the .partial name is never mistaken for a ready ZIP.
        $destination = Join-Path $ZipFolder "$($best.Prefix)-$($best.VersionText).zip"
        $partial = "$destination.partial"
        try {
            New-Item -ItemType Directory -Path $ZipFolder -Force | Out-Null
            # Sharing only read access fails while a browser is still writing, so unfinished downloads wait for the next scan.
            $source = [IO.FileStream]::new($best.Path, 'Open', 'Read', 'Read')
            try {
                if ($source.Length -ne $best.Length -or [IO.File]::GetLastWriteTimeUtc($best.Path) -ne $best.LastWriteTimeUtc) {
                    throw 'The file changed while it was being scanned.'
                }
                [IO.File]::Copy($best.Path, $partial, $true)
            }
            finally { $source.Dispose() }
            if (([IO.FileInfo]::new($partial)).Length -ne $best.Length) { throw 'The copy is incomplete.' }
            # Opening the archive reads its central directory, which rejects truncated or non-ZIP files before they are offered.
            $archive = [IO.Compression.ZipFile]::OpenRead($partial)
            try { if (-not $archive.Entries.Count) { throw 'The ZIP contains no files.' } }
            finally { $archive.Dispose() }
            [IO.File]::SetLastWriteTimeUtc($partial, $best.LastWriteTimeUtc)
            [IO.File]::Move($partial, $destination)
            $message = "Copied $($best.Name) from Downloads to the ZIP folder."
            Write-Activity "$message Destination: $destination"
        }
        catch {
            Remove-Item -LiteralPath $partial -Force -ErrorAction SilentlyContinue
            $message = "Could not copy $($best.Name) from Downloads: $($_.Exception.Message)"
            Write-Activity "WARNING: $message"
        }
        [pscustomobject]@{ ProductId = $best.ProductId; Message = $message }
    }
}

function Get-TwoPintProductStatus {
    param([string]$Server, [bool]$IncludePreview, [string]$ZipFolder = '', [string]$DownloadsFolder = '', [string[]]$ResumeIds = @())
    # A resumed product is still offered when its base product is already current: an earlier attempt can have
    # stopped at another component of the same bundle, such as StifleR Dashboards.
    Assert-TwoPintLocalServer $Server
    foreach ($folder in @($ZipFolder, $DownloadsFolder)) {
        if ($folder -and -not [IO.Path]::IsPathFullyQualified($folder)) { throw 'The ZIP and Downloads folders must be absolute paths.' }
    }
    $installed = @(Get-TwoPintInstalledApps)
    $entries = @(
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
                        [pscustomobject]@{ Name = $component.Name; Version = $current.Version; Pattern = $component.Pattern; ServiceName = $component.ServiceName }
                    }
                }
            )
            $primary = $components | Where-Object Name -EQ $definition.Name | Select-Object -First 1
            [pscustomobject]@{
                Definition = $definition; Primary = $primary
                Row = [ordered]@{
                    Id = $definition.Id; Name = $definition.Name; Components = $components
                    InstalledVersion = if ($null -ne $primary) { $primary.Version } else { 'Not installed' }
                    InstalledState = ($components | ForEach-Object { "$($_.Name)=$($_.Version)" }) -join ';'
                    AvailableVersion = ''; Channel = ''; CanUpgrade = $false; Status = ''; Error = ''; Release = $null
                    Source = ''; OnlineVersion = ''; OnlineError = ''; LocalZip = $null; ZipNote = ''
                }
            }
        }
    )
    # Import before the ZIP folder is scanned so a file copied from Downloads is offered by this same check.
    $notes = @()
    if ($ZipFolder -and $DownloadsFolder -and (Test-Path -LiteralPath $DownloadsFolder -PathType Container)) {
        $targets = @($entries | Where-Object { $null -ne $_.Primary } | ForEach-Object {
            [pscustomobject]@{ ProductId = $_.Definition.Id; Installed = ConvertTo-TwoPintVersion $_.Primary.Version }
        })
        $notes = @(Import-TwoPintDownloadedZips $DownloadsFolder $ZipFolder $targets)
    }
    $zips = @(Get-TwoPintLocalZips $ZipFolder)
    foreach ($entry in $entries) {
        $definition = $entry.Definition
        $primary = $entry.Primary
        $row = $entry.Row
        $row.ZipNote = (@($notes | Where-Object ProductId -EQ $definition.Id | ForEach-Object Message)) -join ' '
        $installedVersion = if ($null -ne $primary) { ConvertTo-TwoPintVersion $primary.Version }
        # A ZIP is only an upgrade for an installed base product, and never a downgrade or reinstall.
        $resume = $definition.Id -in $ResumeIds
        $local = if ($null -ne $installedVersion) { Select-TwoPintNewestZip $zips $definition.Id $installedVersion -ReadableOnly -AllowCurrent:$resume }
        $release = $null
        try {
            $release = Get-TwoPintRelease $definition $IncludePreview
            $row.Release = $release
            $row.OnlineVersion = $release.Version
        }
        catch {
            $row.OnlineError = $_.Exception.Message
            Write-Activity "$($definition.Name) release check failed: $($_.Exception.Message)"
        }
        $onlineVersion = if ($null -ne $release) { ConvertTo-TwoPintVersion $release.Version }
        if ($null -ne $local -and ($null -eq $onlineVersion -or $local.Version -ge $onlineVersion)) {
            # The highest version wins; on a tie the ZIP is used because nothing has to be downloaded.
            $row.Source = 'Local ZIP'
            $row.AvailableVersion = [string]$local.Version
            $row.Channel = 'Local ZIP'
            $row.CanUpgrade = $true
            $row.LocalZip = [pscustomobject]@{
                FileName = $local.Name; Path = $local.Path; Version = [string]$local.Version; Length = $local.Length
                LastWriteTimeUtc = $local.LastWriteTimeUtc.ToString('o'); Fingerprint = $local.Fingerprint
            }
            $row.Status = if ($row.OnlineError) { 'Update available from local ZIP (online check failed)' } else { 'Update available from local ZIP' }
        }
        elseif ($null -ne $release) {
            $row.Source = 'Online release'
            $row.AvailableVersion = $release.Version
            $row.Channel = $release.Channel
            # Release versions describe the bundle; auxiliary components can have independent versions.
            $row.CanUpgrade = $null -ne $primary -and ($installedVersion -lt $onlineVersion -or ($resume -and $installedVersion -eq $onlineVersion))
            $row.Status = if ($null -eq $primary) { 'Base product not installed - component versions listed for reference' }
                elseif ($row.CanUpgrade) { 'Update available' }
                elseif ($installedVersion -gt $onlineVersion) { 'Newer than available' }
                else { 'Up to date' }
        }
        else {
            $row.Status = 'Check failed'
            $row.Error = $row.OnlineError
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
        $comparable = ConvertTo-TwoPintVersion $candidate.Info.ProductVersion
        if ($comparable -le (ConvertTo-TwoPintVersion $component.Version)) {
            Write-Activity "Skipping $($component.Name): MSI $version is not newer than $($component.Version)."
            continue
        }
        if ($component.Name -eq $Product.Name -and $comparable -ne (ConvertTo-TwoPintVersion $Product.AvailableVersion)) {
            throw "The $($Product.Name) MSI version $version does not match the confirmed version $($Product.AvailableVersion) ($($Product.Source))."
        }
        Assert-TwoPintInstaller $candidate.Path
        [pscustomobject]@{ Path = $candidate.Path; Name = $component.Name; Pattern = $component.Pattern; ServiceName = $component.ServiceName;
            Version = [string]$version; InstalledVersion = $component.Version }
    }
}

function Save-TwoPintPackage {
    param($Product, [string]$Root)
    $folder = Join-Path $Root "$($Product.Id)\$($Product.AvailableVersion)\$([guid]::NewGuid().ToString('N'))"
    New-Item -ItemType Directory -Path $folder -Force | Out-Null
    try {
        $zip = Join-Path $folder $Product.Release.FileName
        Write-Activity "Downloading $($Product.Name) $($Product.AvailableVersion) to $zip"
        $content = (Invoke-WebRequest -Uri $Product.Release.ChecksumsUrl -TimeoutSec 60 -MaximumRedirection 0).Content
        $checksums = if ($content -is [byte[]]) { [Text.Encoding]::UTF8.GetString($content) } else { [string]$content }
        $checksums = $checksums.TrimStart([char]0xFEFF)
        $hashes = @($checksums -split '\r?\n' | Where-Object {
            $_ -match "^([a-fA-F0-9]{64})\s+\*?$([regex]::Escape($Product.Release.FileName))\s*$"
        } | ForEach-Object { ($_ -split '\s+')[0] })
        if ($hashes.Count -ne 1) { throw 'No unique SHA256 checksum exists for the selected release ZIP.' }
        Invoke-WebRequest -Uri $Product.Release.DownloadUrl -OutFile "$zip.partial" -TimeoutSec 3600 -MaximumRedirection 0 | Out-Null
        if ((Get-FileHash -LiteralPath "$zip.partial" -Algorithm SHA256).Hash -ne $hashes[0]) { throw 'Downloaded release ZIP failed SHA256 validation.' }
        Move-Item -LiteralPath "$zip.partial" -Destination $zip
        $extract = Join-Path $folder 'Extracted'
        [IO.Compression.ZipFile]::ExtractToDirectory($zip, $extract)
        return Expand-TwoPintNestedZips $extract
    }
    catch {
        # A half-extracted run folder would otherwise look like a finished version to cleanup and the StifleR Client cache.
        Remove-TwoPintStagingRun $folder
        throw
    }
}

function Remove-TwoPintStagingRun {
    param([string]$RunFolder)
    # Removes one unique <root>\<product>\<version>\<run> folder, and the version folder only when nothing else is left in it.
    Remove-Item -LiteralPath $RunFolder -Recurse -Force -ErrorAction SilentlyContinue
    $versionFolder = Split-Path -Parent $RunFolder
    if (-not (Get-ChildItem -LiteralPath $versionFolder -Force -ErrorAction SilentlyContinue)) {
        Remove-Item -LiteralPath $versionFolder -Force -ErrorAction SilentlyContinue
    }
}

function Expand-TwoPintNestedZips {
    param([string]$Extract)
    $expanded = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    for ($depth = 0; $depth -lt 4; $depth++) {
        $nested = @(Get-ChildItem -LiteralPath $Extract -Filter '*.zip' -File -Recurse | Where-Object { -not $expanded.Contains($_.FullName) })
        if (-not $nested.Count) { return $Extract }
        foreach ($item in $nested) {
            [void]$expanded.Add($item.FullName)
            [IO.Compression.ZipFile]::ExtractToDirectory($item.FullName, ($item.FullName + '.extracted'))
        }
    }
    throw 'The product bundle exceeded the supported nested ZIP depth.'
}

function Save-TwoPintLocalPackage {
    param($Product, [string]$Root)
    $local = $Product.LocalZip
    if ($null -eq $local) { throw "No local ZIP was selected for $($Product.Name)." }
    # Same staging layout as downloaded packages so cleanup and the StifleR Client cache treat both alike.
    $folder = Join-Path $Root "$($Product.Id)\$($Product.AvailableVersion)\$([guid]::NewGuid().ToString('N'))"
    $extract = Join-Path $folder 'Extracted'
    New-Item -ItemType Directory -Path $folder -Force | Out-Null
    Write-Activity "Using local ZIP $($local.Path) for $($Product.Name) $($Product.AvailableVersion)."
    try {
        # Hashing and extracting through one read-locked handle means the ZIP that was reviewed cannot change in between.
        $stream = [IO.FileStream]::new([string]$local.Path, 'Open', 'Read', 'Read')
        try {
            $item = [IO.FileInfo]::new([string]$local.Path)
            if ($item.Attributes.HasFlag([IO.FileAttributes]::ReparsePoint) -or (Get-TwoPintZipFingerprint $item) -ne [string]$local.Fingerprint) {
                throw "The local ZIP changed after it was reviewed: $($local.Path). Refresh versions and review again."
            }
            # No published checksum exists for a manually supplied ZIP; record the hash so it can be compared with the one 2Pint published.
            Write-Activity "Local ZIP SHA-256: $((Get-FileHash -InputStream $stream -Algorithm SHA256).Hash)"
            $stream.Position = 0
            $archive = [IO.Compression.ZipArchive]::new($stream, [IO.Compression.ZipArchiveMode]::Read, $true)
            try { [IO.Compression.ZipFileExtensions]::ExtractToDirectory($archive, $extract) }
            finally { $archive.Dispose() }
        }
        finally { if ($null -ne $stream) { $stream.Dispose() } }
        return Expand-TwoPintNestedZips $extract
    }
    catch {
        # The staging folder is new and unique, so a failed extraction can be discarded without touching anything else.
        Remove-TwoPintStagingRun $folder
        throw
    }
}

function Invoke-TwoPintMsi {
    param([string]$Path, [string]$LogPath)
    $process = Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\msiexec.exe') `
        -ArgumentList "/i `"$Path`" /qb! /norestart /l*v `"$LogPath`"" -Wait -PassThru
    return $process.ExitCode
}

function Get-TwoPintFilesInUse {
    param([string]$LogPath)
    # Windows Installer names the programs that hold its files, in the language-neutral Restart Manager entries or as message 1603.
    if (-not (Test-Path -LiteralPath $LogPath -PathType Leaf)) { return }
    $names = foreach ($line in Get-Content -LiteralPath $LogPath -ErrorAction SilentlyContinue) {
        if ($line -match "RESTART MANAGER: .*friendly name '([^']+)'.*holds file") { $Matches[1] }
        elseif ($line -match 'held in use by the following process:? Name: ([^,]+),') { $Matches[1].Trim() }
    }
    return @($names | Sort-Object -Unique)
}

function Start-TwoPintUpgradedService {
    param([string]$Name)
    try {
        $service = Get-Service -Name $Name -ErrorAction Stop
        if ($service.StartType -ne 'Automatic') {
            Write-Activity "Setting $Name startup type to Automatic."
            Set-Service -Name $Name -StartupType Automatic -ErrorAction Stop
        }
        if ($service.Status -ne 'Running') {
            Write-Activity "Starting $Name after upgrade."
            Start-Service -Name $Name -ErrorAction Stop
        }
        (Get-Service -Name $Name -ErrorAction Stop).WaitForStatus('Running', [TimeSpan]::FromMinutes(5))
        Write-Activity "$Name is running."
    }
    catch {
        throw "The upgrade installed its MSI, but service $Name could not be configured or started. Check the service and start it manually. $($_.Exception.Message)"
    }
}

function Save-TwoPintUpgradeProgress {
    param($Products, $Services)
    # Read by the app when a later installer fails, so a retry continues from here.
    @{ products = @($Products); services = @($Services) } | ConvertTo-Json |
        Set-Content -LiteralPath (Join-Path $WorkDirectory 'upgrade-progress.json') -Encoding utf8
}

function Invoke-TwoPintUpgrade {
    param($Request)
    Assert-TwoPintLocalServer ([string]$Request.server) -Administrator
    if (-not $Request.expected -or -not [IO.Path]::IsPathFullyQualified([string]$Request.downloadPath) -or
        -not [IO.Path]::IsPathFullyQualified([string]$Request.lockPath)) { throw 'Missing upgrade selection or absolute staging/lock path.' }
    $zipFolder = [string]$Request.zipFolder
    if ($zipFolder -and -not [IO.Path]::IsPathFullyQualified($zipFolder)) { throw 'The ZIP folder must be an absolute path.' }
    $lease = [IO.FileStream]::new([string]$Request.lockPath, 'OpenOrCreate', 'ReadWrite', 'None')
    try {
        # The review is re-run here without a Downloads import so the confirmed ZIP cannot be swapped for a newly copied one.
        $selected = @($Request.expected)
        $resume = [bool]$Request.resume
        $resumeIds = if ($resume) { @($selected.id) } else { @() }
        $status = @(Get-TwoPintProductStatus ([string]$Request.server) ([bool]$Request.includePreview) $zipFolder -ResumeIds $resumeIds)
        if (($selected.id | Sort-Object -Unique).Count -ne $selected.Count -or
            @($selected | Where-Object { $_.id -notin $status.Id }).Count) { throw 'Invalid or duplicate product selection.' }
        foreach ($product in $status | Where-Object { $_.Id -in $selected.id }) {
            $expected = $selected | Where-Object id -EQ $product.Id
            $expectedSource = if ($expected.source) { [string]$expected.source } else { 'Online release' }
            if (-not $product.CanUpgrade -or $product.AvailableVersion -ne $expected.version -or
                $product.InstalledState -ne $expected.installedState -or $product.Channel -ne $expected.channel -or
                $product.Source -ne $expectedSource -or
                ($product.Source -eq 'Local ZIP' -and $product.LocalZip.Fingerprint -ne [string]$expected.zipFingerprint)) {
                throw "The release or installation changed for $($product.Name). Refresh versions and review again."
            }
        }
        $completed = [Collections.Generic.List[string]]::new()
        $finished = [Collections.Generic.List[string]]::new()
        $upgradedServices = [Collections.Generic.List[string]]::new()
        # A retry also rechecks the services upgraded by earlier attempts; its installers can stop them again.
        $knownServices = @((Get-TwoPintDefinitions).Components.ServiceName | Where-Object { $_ })
        foreach ($serviceName in @($Request.upgradedServices | Where-Object { $_ })) {
            if ($serviceName -notin $knownServices) { throw 'Invalid service in the upgrade request.' }
            $upgradedServices.Add($serviceName)
        }
        foreach ($product in $status | Where-Object { $_.Id -in $selected.id }) {
            $folder = if ($product.Source -eq 'Local ZIP') { Save-TwoPintLocalPackage $product ([string]$Request.downloadPath) }
                else { Save-TwoPintPackage $product ([string]$Request.downloadPath) }
            # Set once an MSI from this run exits successfully; from then on the run folder may hold the installed version's installer.
            $installedFromRun = $false
            try {
                $plan = @(Get-TwoPintInstallPlan $product $folder)
                if (-not $plan.Count) {
                    if (-not $resume) { throw "No newer installed components were found in the $($product.Name) bundle." }
                    Write-Activity "Every installed component of $($product.Name) is already current."
                    if ((Split-Path -Leaf $folder) -eq 'Extracted') { Remove-TwoPintStagingRun (Split-Path -Parent $folder) }
                }
                foreach ($step in $plan) {
                    Assert-TwoPintLocalServer ([string]$Request.server) -Administrator
                    $current = Get-TwoPintInstalledApps | Where-Object { $_.Name -match $step.Pattern } |
                        Sort-Object { ConvertTo-TwoPintVersion $_.Version } -Descending | Select-Object -First 1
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
                    if ($code -ne 0) {
                        $inUse = @(Get-TwoPintFilesInUse $log)
                        $cause = if ($inUse.Count) { " These programs were using its files: $($inUse -join ', ')." }
                            elseif ($code -eq 1618) { ' Another installation is already running.' }
                            else { '' }
                        $failure = [InvalidOperationException]::new("$($step.Name) failed with installer exit code $code.$cause Remaining upgrades were stopped. Log: $log")
                        $failure.Data['CompanionErrorKind'] = 'InstallerFailed'
                        throw $failure
                    }
                    $installedFromRun = $true
                    if ($step.ServiceName) {
                        if ($step.ServiceName -notin $upgradedServices) { $upgradedServices.Add($step.ServiceName) }
                        Save-TwoPintUpgradeProgress $finished $upgradedServices
                        Start-TwoPintUpgradedService $step.ServiceName
                    }
                    # Compare four-part versions so a registry 3.1.2642 matches an MSI 3.1.2642.0, and ignore entries with no usable version.
                    $expectedVersion = ConvertTo-TwoPintVersion $step.Version
                    $updated = @(Get-TwoPintInstalledApps | Where-Object {
                        $installedVersion = ConvertTo-TwoPintVersion $_.Version
                        $_.Name -match $step.Pattern -and $null -ne $installedVersion -and $installedVersion -ge $expectedVersion
                    })
                    if (-not $updated.Count) { throw "Installer exited successfully but $($step.Name) $($step.Version) could not be verified in the registry. Log: $log" }
                    $completed.Add("$($step.Name) $($step.Version)")
                }
                $finished.Add([string]$product.Id)
                Save-TwoPintUpgradeProgress $finished $upgradedServices
            }
            catch {
                # Nothing from this run was installed, so its staging folder would only be mistaken for a usable installer set later.
                # MSI logs are written to the work directory and are kept.
                if (-not $installedFromRun -and (Split-Path -Leaf $folder) -eq 'Extracted') { Remove-TwoPintStagingRun (Split-Path -Parent $folder) }
                throw
            }
        }
        # A later installer can stop a service that was already started by an earlier component.
        foreach ($serviceName in $upgradedServices) { Start-TwoPintUpgradedService $serviceName }
        return @{ rebootRequired = $false; completed = @($completed); message = 'Selected installed components were upgraded and verified.'; logs = $WorkDirectory }
    }
    finally { $lease.Dispose() }
}

function Get-TwoPintDirectoryBytes {
    param([string]$Path)
    $total = [long]0
    foreach ($file in Get-ChildItem -LiteralPath $Path -File -Recurse -Force -ErrorAction SilentlyContinue) { $total += $file.Length }
    return $total
}

function Test-TwoPintZipReadable {
    param([string]$Path)
    # Reading only the central directory is quick and rejects truncated or non-ZIP files.
    try {
        $archive = [IO.Compression.ZipFile]::OpenRead($Path)
        try { return $archive.Entries.Count -gt 0 }
        finally { $archive.Dispose() }
    }
    catch { return $false }
}

function Test-TwoPintStagedVersion {
    param([string]$VersionFolder)
    # A run folder is a finished installer set only when its Extracted payload holds files; failed downloads leave other debris.
    foreach ($run in Get-ChildItem -LiteralPath $VersionFolder -Directory -Force -ErrorAction SilentlyContinue) {
        $payload = Join-Path $run.FullName 'Extracted'
        if (-not (Test-Path -LiteralPath $payload -PathType Container)) { continue }
        if (Get-ChildItem -LiteralPath $payload -File -Recurse -Force -ErrorAction SilentlyContinue | Select-Object -First 1) { return $true }
    }
    return $false
}

function Get-TwoPintCleanupPlan {
    param([string]$ZipFolder, [string]$StagingRoot, [int]$Keep = 2)
    $names = @{ StifleRServer = 'StifleR Server'; DeployR = 'DeployR' }
    $entries = [Collections.Generic.List[object]]::new()
    foreach ($zip in Get-TwoPintLocalZips $ZipFolder) {
        $entries.Add([pscustomobject]@{
            Kind = 'ZIP'; ProductId = $zip.ProductId; Version = $zip.Version; Path = $zip.Path
            Bytes = [long]$zip.Length; Usable = (Test-TwoPintZipReadable $zip.Path)
        })
    }
    # Staging holds <product>\<version>\<run> folders written by both downloaded and local-ZIP upgrades.
    foreach ($id in 'StifleRServer', 'DeployR') {
        $productRoot = Join-Path $StagingRoot $id
        if (-not (Test-Path -LiteralPath $productRoot -PathType Container)) { continue }
        foreach ($directory in Get-ChildItem -LiteralPath $productRoot -Directory) {
            $version = if ($directory.Name -match '^\d+(?:\.\d+){1,3}$') { ConvertTo-TwoPintVersion $directory.Name }
            if ($null -eq $version -or $directory.Attributes.HasFlag([IO.FileAttributes]::ReparsePoint)) { continue }
            $entries.Add([pscustomobject]@{
                Kind = 'Extracted'; ProductId = $id; Version = $version; Path = $directory.FullName
                Bytes = [long]0; Usable = (Test-TwoPintStagedVersion $directory.FullName)
            })
        }
    }
    $items = [Collections.Generic.List[object]]::new()
    $kept = [Collections.Generic.List[object]]::new()
    # The installed version's installer is always kept so a repair or reinstall stays possible; an inventory failure stops cleanup.
    $installedApps = @(Get-TwoPintInstalledApps)
    $installed = @{}
    foreach ($definition in Get-TwoPintDefinitions) {
        $pattern = ($definition.Components | Where-Object { $_.Name -eq $definition.Name } | Select-Object -First 1).Pattern
        $installed[$definition.Id] = @($installedApps | Where-Object { $_.Name -match $pattern } |
            ForEach-Object { ConvertTo-TwoPintVersion $_.Version } | Where-Object { $null -ne $_ })
    }
    foreach ($id in 'StifleRServer', 'DeployR') {
        $group = @($entries | Where-Object ProductId -EQ $id)
        # Only readable ZIPs and finished extractions count as versions, so an empty or failed download cannot push a real installer out of the kept set.
        $counted = @($group | Where-Object Usable | ForEach-Object { [string]$_.Version } | Select-Object -Unique | Sort-Object { [version]$_ } -Descending)
        if (-not $counted.Count) { continue }
        $keptVersions = @(@($counted | Select-Object -First $Keep) + @($group | Where-Object { $_.Version -in $installed[$id] } | ForEach-Object { [string]$_.Version }) |
            Select-Object -Unique | Sort-Object { [version]$_ } -Descending)
        $kept.Add([pscustomobject]@{ ProductId = $id; Name = $names[$id]; Versions = $keptVersions })
        if ($counted.Count -le $Keep) { continue }
        # N and N-1 stay; everything below the second-newest version, in either location and including leftovers, is removable.
        $cutoff = [version]$counted[$Keep - 1]
        foreach ($entry in $group | Where-Object { $_.Version -lt $cutoff -and $_.Version -notin $installed[$id] }) {
            $bytes = if ($entry.Kind -eq 'ZIP') { $entry.Bytes } else { Get-TwoPintDirectoryBytes $entry.Path }
            $items.Add([pscustomobject]@{
                Kind = $entry.Kind; ProductId = $id; Name = $names[$id]; Version = [string]$entry.Version
                Path = $entry.Path; Bytes = [long]$bytes
            })
        }
    }
    [pscustomobject]@{ Items = $items; Kept = $kept; TotalBytes = [long]($items | Measure-Object Bytes -Sum).Sum }
}

function Invoke-TwoPintCleanup {
    param($Request)
    Assert-TwoPintLocalServer ([string]$Request.server)
    $zipFolder = [string]$Request.zipFolder
    $staging = [string]$Request.downloadPath
    foreach ($path in @($zipFolder, $staging)) {
        # A drive root or relative path would turn a cleanup mistake into a much larger deletion.
        if (-not [IO.Path]::IsPathFullyQualified($path) -or [IO.Path]::GetFullPath($path).TrimEnd('\').Length -le 2) {
            throw 'Cleanup requires absolute ZIP and staging folders that are not drive roots.'
        }
    }
    $mode = [string]$Request.mode
    if ($mode -eq 'Preview') {
        $plan = Get-TwoPintCleanupPlan $zipFolder $staging
        $message = if ($plan.Items.Count) { "$($plan.Items.Count) item(s) older than the two newest versions can be removed." }
            else { 'Nothing to remove. The two newest versions and the installed version of each product are kept.' }
        return @{ mode = 'Preview'; keep = 2; items = @($plan.Items); kept = @($plan.Kept); totalBytes = $plan.TotalBytes; message = $message }
    }
    if ($mode -ne 'Apply') { throw 'Cleanup mode must be Preview or Apply.' }
    if (-not [IO.Path]::IsPathFullyQualified([string]$Request.lockPath)) { throw 'Cleanup requires an absolute lock path.' }
    $confirmed = @($Request.confirmedPaths | ForEach-Object { [string]$_ })
    if (-not $confirmed.Count) { throw 'No cleanup items were confirmed.' }
    # Share the upgrade lock so cleanup can never remove files while an upgrade is staging or installing them.
    $lease = [IO.FileStream]::new([string]$Request.lockPath, 'OpenOrCreate', 'ReadWrite', 'None')
    try {
        # The plan is rebuilt now; only items that are still eligible and were confirmed in the preview are deleted.
        $plan = Get-TwoPintCleanupPlan $zipFolder $staging
        $eligible = @($plan.Items | ForEach-Object Path)
        $skipped = @($confirmed | Where-Object { $_ -notin $eligible })
        $deleted = [Collections.Generic.List[string]]::new()
        $failed = [Collections.Generic.List[object]]::new()
        $freed = [long]0
        foreach ($item in $plan.Items | Where-Object { $_.Path -in $confirmed }) {
            try {
                if ($item.Kind -eq 'ZIP') { [IO.File]::Delete($item.Path) } else { [IO.Directory]::Delete($item.Path, $true) }
                $deleted.Add($item.Path)
                $freed += $item.Bytes
                Write-Activity "Removed old $($item.Name) $($item.Version) installer: $($item.Path)"
            }
            catch {
                $failed.Add(@{ path = $item.Path; error = $_.Exception.Message })
                Write-Activity "WARNING: Could not remove $($item.Path): $($_.Exception.Message)"
            }
        }
        $message = "Removed $($deleted.Count) item(s), freeing $([Math]::Round($freed / 1MB)) MB."
        if ($failed.Count) { $message += " $($failed.Count) item(s) could not be removed and were left in place." }
        if ($skipped.Count) { $message += " $($skipped.Count) confirmed item(s) were no longer eligible and were not touched." }
        Write-Activity $message
        return @{ mode = 'Apply'; deleted = @($deleted); failed = @($failed); skipped = @($skipped); bytesFreed = $freed; message = $message }
    }
    finally { $lease.Dispose() }
}
