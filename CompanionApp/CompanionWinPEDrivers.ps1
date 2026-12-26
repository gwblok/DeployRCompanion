#Requires -Version 7.0

<#
.SYNOPSIS
    Prepares and publishes official x64 WinPE driver packs for DeployR Companion.
.DESCRIPTION
    Discovers current HP, Dell, or Panasonic driver packs from vendor-owned HTTPS
    sources, or combines a reviewed list of Lenovo packs, validates and extracts them into unique staging locations, then moves
    the unchanged drivers into a version/fingerprint-named durable folder. Publish
    helpers capture a precompressed WIM and write to the selected DeployR server.
    Run through the elevated Windows Companion worker with the Windows image
    servicing cmdlet available. Preparation writes beneath storageRoot and its sibling
    Temp directory; publishing updates content metadata only and does not rebuild boot
    images. HP SoftPaqs are signature-checked and run with extraction-only switches.
.EXAMPLE
    . .\CompanionWinPEDrivers.ps1
    Get-WinPEDriverVendorSource -Make HP -TemporaryDirectory C:\SourceRepo\Temp\<guid>
.NOTES
    Author: Copilot
    Created: 2026-12-15
    Change History:
    2026-12-26 - Describe and tag published packs by manufacturer.
    2026-12-26 - Add Lenovo: combine a built-in list of its per-platform WinPE packs into one driver pack.
    2026-12-17 - Parse HP release dates without leading zeros and take the Panasonic version from the selected ZIP link.
    2026-12-17 - Report which HP, Dell and Panasonic WinPE driver packs and versions are already on the server, without changing it.
    2026-12-16 - Record the driver-pack publish commands for the app's PowerShell console.
    2026-12-16 - Accept HP extraction exit code 1168 after validating the extracted driver tree.
    2026-12-16 - Tolerate ZIP files listed before their folders, reject encoded path separators in Panasonic file names, and keep a locked temporary folder from failing a staged pack.
    2026-12-16 - Support remote publishing using locally staged WinPE driver content.
    2026-12-15 - Add safe vendor discovery, local staging, and guarded DeployR publishing for WinPE driver packs.
#>

# Loaded here so the script also works when dot-sourced on its own; the trace is skipped when no log path is set.
if (-not (Get-Command Write-CommandTrace -ErrorAction SilentlyContinue)) { . (Join-Path $PSScriptRoot 'CompanionCommandTrace.ps1') }


function Get-WinPEDriverContentName {
    param([Parameter(Mandatory)][ValidateSet('HP', 'Dell', 'Panasonic', 'Lenovo')][string]$Make)
    $canonical = @('HP', 'Dell', 'Panasonic', 'Lenovo') | Where-Object { $_ -ieq $Make } | Select-Object -First 1
    return "Driver Pack - $canonical - WinPE"
}

function Get-WinPEDriverStateToken {
    param([Parameter(Mandatory)][string]$Name, [AllowNull()][object]$Item)
    $snapshot = [ordered]@{
        name = $Name
        exists = ($null -ne $Item)
        item = $null
        versions = @()
    }
    if ($null -ne $Item) {
        $snapshot.item = [ordered]@{
            id = [string]$Item.id
            name = [string]$Item.name
            contentItemType = [string]$Item.contentItemType
            contentItemPurpose = [string]$Item.contentItemPurpose
            description = [string]$Item.description
            tags = @($Item.tags | ForEach-Object { [string]$_ } | Sort-Object -Unique)
            lastModifiedDate = [string]$Item.lastModifiedDate
        }
        $snapshot.versions = @($Item.versions | Sort-Object { [int]$_.versionNo } | ForEach-Object {
            [ordered]@{
                id = [string]$_.id
                versionNo = [int]$_.versionNo
                hash = [string]$_.hash
                contentSize = [string]$_.contentSize
                lastModifiedDate = [string]$_.lastModifiedDate
                status = [string]$_.status
                description = [string]$_.description
                driverManufacturer = [string]$_.driverManufacturer
                driverModel = [string]$_.driverModel
                installationCommandLine = [string]$_.installationCommandLine
                tags = @($_.tags | ForEach-Object { [string]$_ } | Sort-Object -Unique)
            }
        })
    }
    $json = ConvertTo-Json -InputObject $snapshot -Depth 20 -Compress
    return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($json))).ToLowerInvariant()
}

function Get-WinPEDriverAllowedHosts {
    param([Parameter(Mandatory)][ValidateSet('HP', 'Dell', 'Panasonic', 'Lenovo')][string]$Make)
    switch ($Make) {
        'HP' { return @('ftp.ext.hp.com', 'ftp.hp.com') }
        'Dell' { return @('downloads.dell.com', 'dl.dell.com') }
        'Lenovo' { return @('download.lenovo.com') }
        'Panasonic' {
            return @(
                'global-pc-support.connect.panasonic.com'
                'pc-dl.panasonic.co.jp'
                'dl-pc-support.connect.panasonic.com'
            )
        }
    }
}

function Assert-WinPEDriverVendorUri {
    param(
        [Parameter(Mandatory)][string]$Uri,
        [Parameter(Mandatory)][ValidateSet('HP', 'Dell', 'Panasonic', 'Lenovo')][string]$Make
    )
    $parsed = $null
    if (-not [uri]::TryCreate($Uri, [UriKind]::Absolute, [ref]$parsed) -or
        $parsed.Scheme -cne 'https' -or $parsed.UserInfo -or $parsed.Fragment) {
        throw "The $Make vendor URL must be an absolute HTTPS URL without credentials or a fragment."
    }
    $hostName = $parsed.DnsSafeHost.TrimEnd('.')
    $allowed = @(Get-WinPEDriverAllowedHosts -Make $Make |
        Where-Object { $hostName.Equals($_, [StringComparison]::OrdinalIgnoreCase) })
    if ($allowed.Count -eq 0) { throw "The $Make driver-pack URL redirected to an unapproved host: $hostName." }
    return $parsed
}

function Invoke-WinPEDriverHttpGet {
    param(
        [Parameter(Mandatory)][string]$Uri,
        [Parameter(Mandatory)][ValidateSet('HP', 'Dell', 'Panasonic', 'Lenovo')][string]$Make,
        [string]$DestinationPath
    )
    $handler = [Net.Http.HttpClientHandler]::new()
    $handler.AllowAutoRedirect = $false
    $client = [Net.Http.HttpClient]::new($handler)
    $client.Timeout = [TimeSpan]::FromMinutes(30)
    $currentUri = $Uri
    try {
        for ($redirect = 0; $redirect -le 8; $redirect++) {
            $parsed = Assert-WinPEDriverVendorUri -Uri $currentUri -Make $Make
            $response = $client.GetAsync($parsed, [Net.Http.HttpCompletionOption]::ResponseHeadersRead).GetAwaiter().GetResult()
            try {
                $statusCode = [int]$response.StatusCode
                if ($statusCode -in @(301, 302, 303, 307, 308)) {
                    if ($redirect -eq 8 -or $null -eq $response.Headers.Location) {
                        throw "The $Make vendor response exceeded the safe redirect limit or omitted its redirect target."
                    }
                    $currentUri = ([uri]::new($parsed, $response.Headers.Location)).AbsoluteUri
                    continue
                }
                if (-not $response.IsSuccessStatusCode) {
                    throw "The $Make vendor request failed with HTTP $statusCode."
                }
                if ($DestinationPath) {
                    if (Test-Path -LiteralPath $DestinationPath) {
                        throw "Refusing to overwrite downloaded vendor file '$DestinationPath'."
                    }
                    $inputStream = $response.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
                    try {
                        $outputStream = [IO.File]::Open($DestinationPath, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
                        try { $inputStream.CopyTo($outputStream) }
                        finally { $outputStream.Dispose() }
                    }
                    finally { $inputStream.Dispose() }
                    if ((Get-Item -LiteralPath $DestinationPath).Length -le 0) {
                        throw "The $Make vendor returned an empty driver-pack file."
                    }
                    return $currentUri
                }
                return $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
            }
            finally { $response.Dispose() }
        }
    }
    finally {
        $client.Dispose()
        $handler.Dispose()
    }
    throw "The $Make vendor request did not complete."
}

function ConvertFrom-WinPEDriverHtml {
    param([Parameter(Mandatory)][string]$Html)
    $text = [regex]::Replace($Html, '(?is)<script\b[^>]*>.*?</script>|<style\b[^>]*>.*?</style>', ' ')
    $text = [regex]::Replace($text, '(?s)<[^>]+>', ' ')
    return [Net.WebUtility]::HtmlDecode(($text -replace '\s+', ' ').Trim())
}

function Get-WinPEDriverHpSourceFromHtml {
    param([Parameter(Mandatory)][string]$Html)
    $sources = @(
    foreach ($row in [regex]::Matches($Html, '(?is)<tr\b[^>]*>.*?</tr>')) {
        $rowText = ConvertFrom-WinPEDriverHtml $row.Value
        if ($rowText -notmatch '(?i)\bWinPE\s*10\s*/\s*11\b') { continue }
        $link = [regex]::Match($row.Value, '(?is)<a\b[^>]*href\s*=\s*["''](?<url>[^"'']+\.exe(?:\?[^"'']*)?)["''][^>]*>(?<text>.*?)</a>')
        if (-not $link.Success) { continue }
        $url = [Net.WebUtility]::HtmlDecode($link.Groups['url'].Value)
        $leaf = [uri]::UnescapeDataString([IO.Path]::GetFileName(([uri]$url).AbsolutePath))
        if ($leaf -notmatch '^sp\d+\.exe$') { continue }
        $version = [regex]::Match($rowText, '(?<!\d)(?<version>\d+\.\d+)(?!\d)')
        if (-not $version.Success) { continue }
        $dateMatch = [regex]::Match($rowText, '\b\d{1,2}/\d{1,2}/\d{4}\b')
        $releaseDate = [DateTime]::MinValue
        # 'M/d/yyyy' accepts both 6/2/2026 and 06/02/2026; a matched date that does not parse must not silently sort last.
        if ($dateMatch.Success -and -not [DateTime]::TryParseExact($dateMatch.Value, 'M/d/yyyy',
            [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$releaseDate)) {
            throw "HP published a WinPE driver-pack row with an unrecognized release date '$($dateMatch.Value)'."
        }
        $null = Assert-WinPEDriverVendorUri -Uri $url -Make HP
        [pscustomobject]@{
            make = 'HP'; version = $version.Groups['version'].Value; versionSort = [version]$version.Groups['version'].Value
            releaseDate = $releaseDate; sourceUrl = $url; fileName = $leaf; format = 'SoftPaq'
        }
    }
    )
    if ($sources.Count) {
        return $sources | Sort-Object @{ Expression = { $_.releaseDate }; Descending = $true },
            @{ Expression = { $_.versionSort }; Descending = $true } | Select-Object -First 1 |
            Select-Object make, version, sourceUrl, fileName, format
    }
    throw 'HP did not publish a current WinPE 10/11 driver-pack row with a valid SoftPaq link.'
}

function Get-WinPEDriverDellSourceFromXml {
    param([Parameter(Mandatory)][string]$CatalogXml)
    $settings = [Xml.XmlReaderSettings]::new()
    $settings.DtdProcessing = [Xml.DtdProcessing]::Prohibit
    $settings.XmlResolver = $null
    $reader = [Xml.XmlReader]::Create([IO.StringReader]::new($CatalogXml), $settings)
    try {
        $document = [Xml.XmlDocument]::new()
        $document.XmlResolver = $null
        $document.Load($reader)
    }
    finally { $reader.Dispose() }
    $packages = @(
        foreach ($package in $document.SelectNodes("//*[local-name()='DriverPackage']")) {
            if (-not [string]::Equals($package.GetAttribute('type'), 'winpe', [StringComparison]::OrdinalIgnoreCase)) { continue }
            $operatingSystem = $package.SelectSingleNode(".//*[local-name()='OperatingSystem' and translate(@osCode,'ABCDEFGHIJKLMNOPQRSTUVWXYZ','abcdefghijklmnopqrstuvwxyz')='winpe11x' and translate(@osArch,'ABCDEFGHIJKLMNOPQRSTUVWXYZ','abcdefghijklmnopqrstuvwxyz')='x64']")
            if ($null -eq $operatingSystem) { continue }
            $releaseId = $package.GetAttribute('releaseID')
            $path = $package.GetAttribute('path')
            if ($releaseId -notmatch '^[A-Za-z0-9._-]{1,64}$' -or
                $path -notmatch '^[A-Za-z0-9._/-]+\.cab$' -or $path.Contains('..') -or $path.StartsWith('/')) {
                throw 'Dell published a WinPE catalog entry with an unsafe release ID or CAB path.'
            }
            $dateText = $package.GetAttribute('dateTime')
            $date = [DateTimeOffset]::MinValue
            if (-not [DateTimeOffset]::TryParse($dateText, [Globalization.CultureInfo]::InvariantCulture,
                [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$date)) {
                $date = [DateTimeOffset]::MinValue
            }
            $releaseSort = [regex]::Replace($releaseId, '\d+', { param($match) $match.Value.PadLeft(12, '0') })
            [pscustomobject]@{ releaseId = $releaseId; releaseSort = $releaseSort; path = $path; date = $date; dateText = $dateText }
        }
    )
    if ($packages.Count -eq 0) { throw "Dell's official catalog has no WinPE 11 x64 driver package." }
    $selected = $packages | Sort-Object @{ Expression = { $_.date }; Descending = $true }, @{ Expression = { $_.releaseSort }; Descending = $true } |
        Select-Object -First 1
    $url = 'https://downloads.dell.com/' + $selected.path.TrimStart('/')
    $null = Assert-WinPEDriverVendorUri -Uri $url -Make Dell
    $leaf = [IO.Path]::GetFileName($selected.path)
    return [pscustomobject]@{ make = 'Dell'; version = $selected.releaseId; sourceUrl = $url; fileName = $leaf; format = 'CAB' }
}

function Get-WinPEDriverPanasonicSourceFromHtml {
    param([Parameter(Mandatory)][string]$Html)
    $link = [regex]::Match($Html, '(?is)<a\b[^>]*href\s*=\s*["''](?<url>[^"'']*WinPE_DriverPack_[A-Za-z0-9._-]+\.zip(?:\?[^"'']*)?)["''][^>]*>')
    if (-not $link.Success) { throw 'Panasonic did not publish a WinPE driver-pack ZIP link on the official page.' }
    $url = [Net.WebUtility]::HtmlDecode($link.Groups['url'].Value)
    # The selected link's file name identifies the pack; other page text (for example "BIOS V1.00 or later") can carry unrelated versions.
    # A page version equal to the file version (V6.00 for _V6.zip) is kept for its fuller label.
    $pageVersions = @([regex]::Matches((ConvertFrom-WinPEDriverHtml $Html), '(?i)\bV(?<version>\d+(?:\.\d+)+)\b') | ForEach-Object { $_.Groups['version'].Value })
    $fileVersion = [regex]::Match([IO.Path]::GetFileName(([uri]$url).AbsolutePath), '(?i)_V(?<version>\d+(?:\.\d+)*)\.zip$')
    if ($fileVersion.Success) {
        $normalize = { param([string]$Value) (@($Value.Split('.') | ForEach-Object { $part = $_.TrimStart('0'); if ($part) { $part } else { '0' } }) -join '.') -replace '(\.0)+$', '' }
        $fileKey = & $normalize $fileVersion.Groups['version'].Value
        $pageMatch = @($pageVersions | Where-Object { (& $normalize $_) -eq $fileKey } | Select-Object -First 1)
        $version = 'V' + $(if ($pageMatch.Count) { $pageMatch[0] } else { $fileVersion.Groups['version'].Value })
    }
    elseif ($pageVersions.Count) { $version = 'V' + $pageVersions[0] }
    else { throw 'Panasonic published a WinPE ZIP without a recognizable live version.' }
    $null = Assert-WinPEDriverVendorUri -Uri $url -Make Panasonic
    $leaf = [uri]::UnescapeDataString([IO.Path]::GetFileName(([uri]$url).AbsolutePath))
    # The name becomes a local file name, so reject anything (such as an escaped path separator) that is not a plain ZIP name.
    if ($leaf -notmatch '^[A-Za-z0-9._-]+\.zip$') { throw "Panasonic published an unexpected WinPE ZIP file name '$leaf'." }
    return [pscustomobject]@{ make = 'Panasonic'; version = $version; sourceUrl = $url; fileName = $leaf; format = 'ZIP' }
}

# Lenovo publishes one small WinPE pack per platform and no machine-readable list of them, so the packs are listed here.
# To add one: use the direct link from its support page, add its SHA-256, and raise the list version.
$script:WinPEDriverLenovoListVersion = '2026.12.26'

function Get-WinPEDriverLenovoPackages {
    @(
        [pscustomobject]@{ models = 'ThinkPad P1 Gen 9, T1g Gen 9, X1 2-in-1 Gen 11, X1 Carbon Gen 14'; path = 'mobiles/tp_ptl_pe11_202606.exe'
            sha256 = '09c2949f0fe24736870af949943ab0bb21c4b22cf1fcc1e13b3b84ba42a45f5b' }
        [pscustomobject]@{ models = 'ThinkPad P1 Gen 7, X1 2-in-1 Gen 9, X1 Carbon Gen 12, X12 Detachable Gen 2'; path = 'mobiles/tp_mtl_pe11_202405.exe'
            sha256 = '4b039e3f06214e30cc8508d9357fda4b1f01db9c8199299880a7097dc580118b' }
        [pscustomobject]@{ models = 'ThinkPad P1 Gen 6, X1 Carbon Gen 11, X1 Nano Gen 3, X1 Yoga Gen 8'; path = 'mobiles/tp_rpl_pe11_202312.exe'
            sha256 = 'f5086ecf4a4adf3ee47723ea933faa70af22ca1dc28fbd80602f3ae59a0f654f' }
        [pscustomobject]@{ models = 'ThinkPad L14 Gen 7 (21X6, 21X7), L16 Gen 3 (21XC, 21XD)'; path = 'mobiles/tp_gpt_pe11_202604.exe'
            sha256 = '77c2812b35569838f9ba70953b40f7185464114f214fe2b20744b40a440f2cc2' }
        [pscustomobject]@{ models = 'ThinkPad L14 Gen 6 (21SE, 21SF), L16 Gen 2 (21RH, 21RJ)'; path = 'mobiles/tp_krk_pe11_202507.exe'
            sha256 = 'b00419054f24f5c3f0d93c86fc17596348566b9994e7beb0e034553f5992f709' }
        [pscustomobject]@{ models = 'ThinkPad L14 Gen 6 (21S8, 21S9), L16 Gen 2 (21SC, 21SD)'; path = 'mobiles/tp_hpt_pe11_202505.exe'
            sha256 = '21004b378c0f2a38045014689d81823f3c854d43872f7a8100de45de1298b59c' }
        [pscustomobject]@{ models = 'ThinkPad P16s Gen 5 (21XG, 21XH)'; path = 'mobiles/tp_p16sg5_amd_pe1164_202605.exe'
            sha256 = '08c67b1b16c8f81100a33b0dfb3dbbdce9fb3809a76062867787c50efcbd8e4c' }
        [pscustomobject]@{ models = 'ThinkPad P16v Gen 2 (21KX, 21KY)'; path = 'mobiles/tp_p16vg2_mt21kx_21kxy_winpe.exe'
            sha256 = 'c7211d4f30f3b8245492c7faeb5eeb0f1bfb425e547cf55581e0797d59d2223c' }
        [pscustomobject]@{ models = 'ThinkPad P14s Gen 5 (21ME, 21MF), T14 Gen 5 (21MC, 21MD)'; path = 'mobiles/tp_t14gen5_p14sgen5_mt21mc_21md_21me_21mf_pe11_202404.exe'
            sha256 = '4d93f5de474f850448d3ec68d0e7479ad1a7715515a75c2a88e84c757346bf00' }
        [pscustomobject]@{ models = 'ThinkPad P14s Gen 3 (21J5, 21J6), P16s Gen 1 (21CK, 21CL), T14 Gen 3 (21CF, 21CG), T16 Gen 1 (21CH, 21CJ)'; path = 'mobiles/tp_t14-p14s_g3-t16-p16s_g1_mt21cf-21cg-21j5-21j6-21ch-21cj-21ck-21cl_winpe_202209.exe'
            sha256 = 'f49877e485a0b949414be314713950aeccd6c01db08725b24519529a2b51be24' }
        [pscustomobject]@{ models = 'ThinkCentre M70 and M90 t/s/q Gen 5, Neo 50t Gen 5, Neo Ultra'; path = 'thinkcentre_drivers/tc_m70tsq_gen5-m90tsq_gen5-n50t_gen5-n_ultra_pe11_202404.exe'
            sha256 = '182f2143443ecf6c09d3c49e2514d884ad62cefe39142fb0790b907a8bf23bc8' }
        [pscustomobject]@{ models = 'ThinkCentre M70, M80, and M90 t/s/q Gen 4, Neo 50t Gen 4'; path = 'thinkcentre_drivers/tc_m70tsq_gen4-m80tsq_gen4-m90tsq_gen4-n50t_gen4_pe11_202305.exe'
            sha256 = '93a1ed3c6721913dfa6fea091a689fccfe1727d9fbb84b4c7fc7c6269b9958df' }
        [pscustomobject]@{ models = 'ThinkCentre M70, M80, and M90 t/s/q Gen 3, ThinkStation P360 Tiny'; path = 'thinkcentre_drivers/tc_m70tsq_gen3-m80tsq_gen3-m90tsq_gen3-p360tiny_pe1064_pe11_202204.exe'
            sha256 = 'f61b92a5d106b432a31556a32bdaead50cd6072ed6a02ff65f8dbe7057122546' }
    )
}

function Test-WinPEDriverLenovoPackage {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Sha256)
    $name = [IO.Path]::GetFileName($Path)
    if ((Get-FileHash -LiteralPath $Path -Algorithm SHA256 -ErrorAction Stop).Hash -ne $Sha256) {
        throw "The Lenovo package $name is not the file that was reviewed for Companion's list. It was not run."
    }
    $signature = Get-AuthenticodeSignature -LiteralPath $Path -ErrorAction Stop
    $publisher = if ($signature.SignerCertificate) {
        $signature.SignerCertificate.GetNameInfo([Security.Cryptography.X509Certificates.X509NameType]::SimpleName, $false)
    } else { '' }
    if ($signature.Status -ne [Management.Automation.SignatureStatus]::Valid -or $publisher -cne 'Lenovo') {
        throw "The Lenovo package $name is not validly signed by Lenovo. Publisher: '$publisher'; status: $($signature.Status)."
    }
}

function Expand-WinPEDriverLenovoPackage {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Sha256, [Parameter(Mandatory)][string]$DestinationPath)
    Test-WinPEDriverLenovoPackage -Path $Path -Sha256 $Sha256
    # EXTRACT=YES only unpacks the drivers. The time limit keeps an unexpected window from blocking the worker.
    $exitCode = Invoke-WinPEDriverExtractionProcess -Path $Path -TimeoutSeconds 180 `
        -Arguments @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', "/DIR=$DestinationPath", '/EXTRACT=YES')
    if ($exitCode -ne 0) { throw "The Lenovo package $([IO.Path]::GetFileName($Path)) could not be extracted (exit code $exitCode)." }
    Assert-WinPEDriverTree -Folder $DestinationPath | Out-Null
}

function Save-WinPEDriverLenovoPackages {
    param([Parameter(Mandatory)][string]$TemporaryDirectory, [Parameter(Mandatory)][string]$DestinationPath)
    $packages = @(Get-WinPEDriverLenovoPackages)
    $null = New-Item -ItemType Directory -Path $DestinationPath -ErrorAction Stop
    for ($index = 0; $index -lt $packages.Count; $index++) {
        $package = $packages[$index]
        Write-Activity "Lenovo pack $($index + 1) of $($packages.Count): $($package.models)"
        # Short names keep the driver paths well below the Windows path limit.
        $name = 'pack{0:d2}' -f ($index + 1)
        $download = Join-Path $TemporaryDirectory "$name.exe"
        $null = Invoke-WinPEDriverHttpGet -Uri "https://download.lenovo.com/pccbbs/$($package.path)" -Make Lenovo -DestinationPath $download
        Expand-WinPEDriverLenovoPackage -Path $download -Sha256 $package.sha256 -DestinationPath (Join-Path $DestinationPath $name)
    }
}

function Get-WinPEDriverItemMetadata {
    # Description and tags of the content item. DeployR's Inject drivers step can choose a driver pack by a tag that
    # equals the computer's SYSTEMALIAS, so machine types and system IDs must not be tags of a pack made for Windows PE.
    param([Parameter(Mandatory)][ValidateSet('HP', 'Dell', 'Panasonic', 'Lenovo')][string]$Make)
    $models = switch ($Make) {
        'HP' { 'HP computers' }
        'Dell' { 'Dell computers' }
        'Panasonic' { 'Panasonic computers' }
        'Lenovo' { 'Lenovo ThinkPad (L14, L16, P1, P14s, P16s, P16v, T1g, T14, T16, X1, X12), ThinkCentre (M70, M80, M90, Neo 50t, Neo Ultra), and ThinkStation (P360 Tiny)' }
    }
    return @{ description = "Windows PE x64 drivers for $models. Generated by DeployR Companion."; tags = @($Make, 'WinPE', 'x64') }
}

function Get-WinPEDriverVendorSource {
    param(
        [Parameter(Mandatory)][ValidateSet('HP', 'Dell', 'Panasonic', 'Lenovo')][string]$Make,
        [Parameter(Mandatory)][string]$TemporaryDirectory
    )
    switch ($Make) {
        'Lenovo' {
            return [pscustomobject]@{ make = 'Lenovo'; version = $script:WinPEDriverLenovoListVersion; format = 'LenovoList'
                sourceUrl = 'https://download.lenovo.com/pccbbs/'; fileName = '' }
        }
        'HP' {
            $page = Invoke-WinPEDriverHttpGet -Uri 'https://ftp.ext.hp.com/pub/caps-softpaq/cmit/HP_WinPE_DriverPack.html' -Make HP
            return Get-WinPEDriverHpSourceFromHtml -Html $page
        }
        'Panasonic' {
            $page = Invoke-WinPEDriverHttpGet -Uri 'https://global-pc-support.connect.panasonic.com/dldocs/085604' -Make Panasonic
            return Get-WinPEDriverPanasonicSourceFromHtml -Html $page
        }
        'Dell' {
            $catalogCab = Join-Path $TemporaryDirectory 'DriverPackCatalog.cab'
            $catalogRoot = Join-Path $TemporaryDirectory 'catalog'
            $null = Invoke-WinPEDriverHttpGet -Uri 'https://downloads.dell.com/catalog/DriverPackCatalog.cab' -Make Dell -DestinationPath $catalogCab
            $xmlPath = Expand-WinPEDriverCab -CabPath $catalogCab -DestinationPath $catalogRoot -CatalogOnly
            return Get-WinPEDriverDellSourceFromXml -CatalogXml (Get-Content -LiteralPath $xmlPath -Raw -ErrorAction Stop)
        }
    }
}

function Test-WinPEDriverArchivePath {
    param([Parameter(Mandatory)][string]$Path, [switch]$Directory)
    if ($Directory) { $Path = $Path.TrimEnd('/', '\') }
    if ([string]::IsNullOrWhiteSpace($Path) -or $Path.StartsWith('/') -or $Path.StartsWith('\') -or
        $Path -match '^[A-Za-z]:' -or $Path.Contains(':')) { throw "Unsafe archive entry path: '$Path'." }
    $segments = $Path.Replace('\', '/') -split '/'
    foreach ($segment in $segments) {
        if ($segment -in @('', '.', '..') -or $segment.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0 -or
            $segment.EndsWith('.') -or $segment.EndsWith(' ') -or
            $segment -match '^(?i:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\.|$)') {
            throw "Unsafe archive entry path: '$Path'."
        }
    }
    return ($segments -join '\')
}

function Invoke-WinPEDriverExpandProcess {
    param([Parameter(Mandatory)][string]$Executable, [Parameter(Mandatory)][string[]]$Arguments)
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = $Executable
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    foreach ($argument in $Arguments) { $start.ArgumentList.Add($argument) }
    $process = [Diagnostics.Process]::new()
    $process.StartInfo = $start
    if (-not $process.Start()) { throw "Could not start $Executable." }
    $stdoutTask = $process.StandardOutput.ReadToEndAsync()
    $stderrTask = $process.StandardError.ReadToEndAsync()
    $process.WaitForExit()
    $stdout = $stdoutTask.GetAwaiter().GetResult()
    $stderr = $stderrTask.GetAwaiter().GetResult()
    $exitCode = $process.ExitCode
    $process.Dispose()
    if ($exitCode -ne 0) { throw "$([IO.Path]::GetFileName($Executable)) failed with exit code $exitCode. $stderr" }
    return $stdout
}

function Get-WinPEDriverCabEntries {
    param([Parameter(Mandatory)][string]$Listing)
    $entries = @(
        foreach ($line in ($Listing -split "`r?`n")) {
            if (-not $line) { continue }
            Test-WinPEDriverArchivePath -Path $line -Directory:($line.EndsWith('/') -or $line.EndsWith('\'))
        }
    )
    if ($entries.Count -eq 0) { throw 'Dell CAB contents could not be enumerated safely.' }
    return $entries
}

function Expand-WinPEDriverCab {
    param(
        [Parameter(Mandatory)][string]$CabPath,
        [Parameter(Mandatory)][string]$DestinationPath,
        [switch]$CatalogOnly
    )
    $expand = Join-Path $env:SystemRoot 'System32\expand.exe'
    $tar = Join-Path $env:SystemRoot 'System32\tar.exe'
    if (-not (Test-Path -LiteralPath $CabPath -PathType Leaf) -or
        -not (Test-Path -LiteralPath $expand -PathType Leaf) -or -not (Test-Path -LiteralPath $tar -PathType Leaf)) {
        throw 'Dell CAB extraction requires the downloaded archive and Windows tar.exe and expand.exe.'
    }
    # expand -D omits directory prefixes, so validate the full paths reported by tar before extracting.
    $listing = Invoke-WinPEDriverExpandProcess -Executable $tar -Arguments @('-tf', $CabPath)
    $entries = @(Get-WinPEDriverCabEntries -Listing $listing)
    if ($CatalogOnly -and 'DriverPackCatalog.xml' -notin $entries) { throw 'Dell CAB does not contain DriverPackCatalog.xml.' }
    $null = New-Item -ItemType Directory -Path $DestinationPath -ErrorAction Stop
    $null = Invoke-WinPEDriverExpandProcess -Executable $expand -Arguments @('-R', '-F:*', $CabPath, $DestinationPath)
    if ($CatalogOnly) {
        $xml = Join-Path $DestinationPath 'DriverPackCatalog.xml'
        if (-not (Test-Path -LiteralPath $xml -PathType Leaf)) { throw 'DriverPackCatalog.xml was not extracted from Dell CAB.' }
        return $xml
    }
    Assert-WinPEDriverTree -Folder $DestinationPath | Out-Null
}

function Expand-WinPEDriverZip {
    param([Parameter(Mandatory)][string]$ZipPath, [Parameter(Mandatory)][string]$DestinationPath)
    Add-Type -AssemblyName System.IO.Compression -ErrorAction Stop
    Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop
    $archive = [IO.Compression.ZipFile]::OpenRead($ZipPath)
    try {
        $entries = @(
            foreach ($entry in $archive.Entries) {
                $directory = $entry.FullName.EndsWith('/') -or $entry.FullName.EndsWith('\')
                $relative = Test-WinPEDriverArchivePath -Path $entry.FullName -Directory:$directory
                $unixMode = ($entry.ExternalAttributes -shr 16) -band 0xF000
                if ($unixMode -eq 0xA000) { throw "ZIP symbolic links are not allowed: '$($entry.FullName)'." }
                [pscustomobject]@{ entry = $entry; relative = $relative; directory = $directory }
            }
        )
        $root = [IO.Path]::GetFullPath($DestinationPath).TrimEnd('\') + '\'
        $null = New-Item -ItemType Directory -Path $DestinationPath -ErrorAction Stop
        foreach ($item in $entries) {
            $destination = [IO.Path]::GetFullPath((Join-Path $DestinationPath $item.relative))
            if (-not $destination.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)) {
                throw "ZIP entry escaped its extraction root: '$($item.entry.FullName)'."
            }
            if ($item.directory) {
                # -Force: a file entry listed earlier may already have created this folder.
                $null = New-Item -ItemType Directory -Path $destination -Force -ErrorAction Stop
                continue
            }
            $null = New-Item -ItemType Directory -Path (Split-Path -Parent $destination) -Force -ErrorAction Stop
            $inputStream = $item.entry.Open()
            try {
                $outputStream = [IO.File]::Open($destination, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
                try { $inputStream.CopyTo($outputStream) }
                finally { $outputStream.Dispose() }
            }
            finally { $inputStream.Dispose() }
        }
    }
    finally { $archive.Dispose() }
    Assert-WinPEDriverTree -Folder $DestinationPath | Out-Null
}

function Test-WinPEDriverHpSignature {
    param([Parameter(Mandatory)][string]$SoftPaqPath)
    $signature = Get-AuthenticodeSignature -LiteralPath $SoftPaqPath -ErrorAction Stop
    $publisher = if ($signature.SignerCertificate) {
        $signature.SignerCertificate.GetNameInfo([Security.Cryptography.X509Certificates.X509NameType]::SimpleName, $false)
    } else { '' }
    if ($signature.Status -ne [Management.Automation.SignatureStatus]::Valid -or
        $publisher -notin @('HP Inc.', 'HP Inc', 'HP Development Company, L.P.', 'Hewlett-Packard Company')) {
        throw "HP SoftPaq signature is not valid and signed by HP. Publisher: '$publisher'; status: $($signature.Status)."
    }
}

function Initialize-WinPEDriverProcessJobType {
    if ('CompanionWinPEDriverProcessJob' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

public static class CompanionWinPEDriverProcessJob
{
    [StructLayout(LayoutKind.Sequential)]
    private struct BasicLimitInformation
    {
        public long PerProcessUserTimeLimit;
        public long PerJobUserTimeLimit;
        public uint LimitFlags;
        public UIntPtr MinimumWorkingSetSize;
        public UIntPtr MaximumWorkingSetSize;
        public uint ActiveProcessLimit;
        public UIntPtr Affinity;
        public uint PriorityClass;
        public uint SchedulingClass;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct IoCounters
    {
        public ulong ReadOperationCount;
        public ulong WriteOperationCount;
        public ulong OtherOperationCount;
        public ulong ReadTransferCount;
        public ulong WriteTransferCount;
        public ulong OtherTransferCount;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct ExtendedLimitInformation
    {
        public BasicLimitInformation BasicLimitInformation;
        public IoCounters IoInfo;
        public UIntPtr ProcessMemoryLimit;
        public UIntPtr JobMemoryLimit;
        public UIntPtr PeakProcessMemoryUsed;
        public UIntPtr PeakJobMemoryUsed;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern SafeFileHandle CreateJobObject(IntPtr attributes, string name);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool SetInformationJobObject(SafeFileHandle job, int informationClass,
        ref ExtendedLimitInformation information, uint length);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool AssignProcessToJobObject(SafeFileHandle job, IntPtr process);

    public static SafeFileHandle CreateKillOnCloseJob()
    {
        SafeFileHandle job = CreateJobObject(IntPtr.Zero, null);
        if (job.IsInvalid) throw new Win32Exception(Marshal.GetLastWin32Error());
        ExtendedLimitInformation information = new ExtendedLimitInformation();
        information.BasicLimitInformation.LimitFlags = 0x00002000;
        if (!SetInformationJobObject(job, 9, ref information,
            (uint)Marshal.SizeOf(typeof(ExtendedLimitInformation))))
        {
            int error = Marshal.GetLastWin32Error();
            job.Dispose();
            throw new Win32Exception(error);
        }
        return job;
    }

    public static void Assign(SafeFileHandle job, Process process)
    {
        if (!AssignProcessToJobObject(job, process.Handle))
            throw new Win32Exception(Marshal.GetLastWin32Error());
    }
}
'@ -ErrorAction Stop | Out-Null
}

function Complete-WinPEDriverHpExtraction {
    param([Parameter(Mandatory)][int]$ExitCode, [Parameter(Mandatory)][string]$DestinationPath)
    if ($ExitCode -notin @(0, 1168)) {
        throw "HP SoftPaq extraction-only operation failed with exit code $ExitCode."
    }
    Assert-WinPEDriverTree -Folder $DestinationPath | Out-Null
    if ($ExitCode -eq 1168) {
        Write-Activity 'HP SoftPaq returned exit code 1168; accepting it after validating the extracted driver tree.'
    }
}

function Invoke-WinPEDriverExtractionProcess {
    # Runs a package whose signature was already verified. TimeoutSeconds 0 waits until it ends.
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string[]]$Arguments, [int]$TimeoutSeconds = 0)
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = $Path
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    foreach ($argument in $Arguments) { $start.ArgumentList.Add($argument) }
    $process = [Diagnostics.Process]::new()
    $process.StartInfo = $start
    # KILL_ON_JOB_CLOSE also terminates the package's child processes if the worker is cancelled.
    Initialize-WinPEDriverProcessJobType
    $job = [CompanionWinPEDriverProcessJob]::CreateKillOnCloseJob()
    try {
        if (-not $process.Start()) { throw "The verified package $([IO.Path]::GetFileName($Path)) could not be started in extraction-only mode." }
        try {
            [CompanionWinPEDriverProcessJob]::Assign($job, $process)
            if ($TimeoutSeconds -le 0) { $process.WaitForExit() }
            elseif (-not $process.WaitForExit($TimeoutSeconds * 1000)) {
                throw "The package $([IO.Path]::GetFileName($Path)) did not finish extracting within $TimeoutSeconds seconds."
            }
            return $process.ExitCode
        }
        catch {
            if (-not $process.HasExited) { $process.Kill($true); $process.WaitForExit() }
            throw
        }
    }
    finally {
        $job.Dispose()
        $process.Dispose()
    }
}

function Expand-WinPEDriverHpSoftPaq {
    param([Parameter(Mandatory)][string]$SoftPaqPath, [Parameter(Mandatory)][string]$DestinationPath)
    Test-WinPEDriverHpSignature -SoftPaqPath $SoftPaqPath
    $null = New-Item -ItemType Directory -Path $DestinationPath -ErrorAction Stop
    $exitCode = Invoke-WinPEDriverExtractionProcess -Path $SoftPaqPath -Arguments @('/s', '/e', '/f', $DestinationPath)
    Complete-WinPEDriverHpExtraction -ExitCode $exitCode -DestinationPath $DestinationPath
}

function Assert-WinPEDriverTree {
    param([Parameter(Mandatory)][string]$Folder)
    if (-not [IO.Path]::IsPathFullyQualified($Folder) -or -not (Test-Path -LiteralPath $Folder -PathType Container)) {
        throw 'The prepared WinPE driver-pack folder is missing or not an absolute directory.'
    }
    $entries = @((Get-Item -LiteralPath $Folder -Force -ErrorAction Stop)) +
        @(Get-ChildItem -LiteralPath $Folder -Recurse -Force -ErrorAction Stop)
    foreach ($entry in $entries) {
        if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw "WinPE driver content cannot include a symbolic link or junction: $($entry.FullName)"
        }
    }
    $files = @($entries | Where-Object { -not $_.PSIsContainer })
    if ($files.Count -eq 0 -or @($files | Where-Object { $_.Extension -ieq '.inf' }).Count -eq 0) {
        throw 'The extracted WinPE pack must contain at least one INF driver file.'
    }
    return $files
}

function Get-WinPEDriverFingerprint {
    param([Parameter(Mandatory)][string]$Folder)
    $files = @(Assert-WinPEDriverTree -Folder $Folder | Sort-Object {
        [IO.Path]::GetRelativePath($Folder, $_.FullName).Replace('\', '/').ToLowerInvariant()
    })
    $aggregate = [Security.Cryptography.IncrementalHash]::CreateHash([Security.Cryptography.HashAlgorithmName]::SHA256)
    try {
        foreach ($file in $files) {
            $relative = [IO.Path]::GetRelativePath($Folder, $file.FullName).Replace('\', '/')
            $nameBytes = [Text.Encoding]::UTF8.GetBytes($relative.ToLowerInvariant() + "`0")
            $aggregate.AppendData($nameBytes)
            $stream = [IO.File]::Open($file.FullName, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
            try {
                $fileHash = [Security.Cryptography.SHA256]::HashData($stream)
                $aggregate.AppendData($fileHash)
            }
            finally { $stream.Dispose() }
        }
        return [Convert]::ToHexString($aggregate.GetHashAndReset()).ToLowerInvariant()
    }
    finally { $aggregate.Dispose() }
}

function New-WinPEDriverPublishTemporaryDirectory {
    param([Parameter(Mandatory)][string]$Folder)
    $durableFolder = [IO.Path]::GetFullPath($Folder)
    $makeRoot = Split-Path -Parent $durableFolder
    $winPeRoot = Split-Path -Parent $makeRoot
    $architectureRoot = Split-Path -Parent $winPeRoot
    $storageRoot = Split-Path -Parent $architectureRoot
    if ([IO.Path]::GetFileName($makeRoot) -notin @('HP', 'Dell', 'Panasonic', 'Lenovo') -or
        [IO.Path]::GetFileName($winPeRoot) -cne 'WinPE' -or
        [IO.Path]::GetFileName($architectureRoot) -cne 'X64') {
        throw 'The prepared WinPE folder is not beneath DriverPacks\X64\WinPE\<make>.'
    }
    foreach ($directory in @($architectureRoot, $winPeRoot, $makeRoot, $durableFolder)) {
        $entry = Get-Item -LiteralPath $directory -Force -ErrorAction Stop
        if (-not $entry.PSIsContainer -or ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Prepared WinPE storage cannot use a file, symbolic link, or junction: '$directory'."
        }
    }
    $storage = Assert-WinPEDriverStorageRoot -StorageRoot $storageRoot
    $null = Ensure-WinPEDriverDirectory -Path $storage
    $tempRoot = Ensure-WinPEDriverDirectory -Path (Join-Path (Split-Path -Parent $storage) 'Temp')
    $temporaryDirectory = Join-Path $tempRoot ([guid]::NewGuid().ToString('N'))
    $null = New-Item -ItemType Directory -Path $temporaryDirectory -ErrorAction Stop
    return $temporaryDirectory
}

function Assert-WinPEDriverStorageRoot {
    param([Parameter(Mandatory)][string]$StorageRoot)
    if (-not [IO.Path]::IsPathFullyQualified($StorageRoot) -or
        -not [string]::Equals([IO.Path]::GetFileName([IO.Path]::GetFullPath($StorageRoot).TrimEnd('\')), 'DriverPacks', [StringComparison]::OrdinalIgnoreCase)) {
        throw 'storageRoot must be the resolved local DriverPacks directory. Its sibling Temp directory is used for staging.'
    }
    $fullRoot = [IO.Path]::GetFullPath($StorageRoot)
    if (Test-Path -LiteralPath $fullRoot -PathType Leaf) { throw 'storageRoot must be a directory, not a file.' }
    $currentPath = $fullRoot
    while ($currentPath) {
        if (Test-Path -LiteralPath $currentPath) {
            $entry = Get-Item -LiteralPath $currentPath -Force -ErrorAction Stop
            if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                throw "storageRoot cannot be inside a symbolic link or junction: '$currentPath'."
            }
        }
        $parentPath = Split-Path -Parent $currentPath
        if (-not $parentPath -or $parentPath -eq $currentPath) { break }
        $currentPath = $parentPath
    }
    return $fullRoot
}

function Ensure-WinPEDriverDirectory {
    param([Parameter(Mandatory)][string]$Path)
    if (Test-Path -LiteralPath $Path) {
        $directory = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
        if (-not $directory.PSIsContainer -or $directory.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw "WinPE driver storage cannot use a file, symbolic link, or junction: '$Path'."
        }
        return $directory.FullName
    }
    $null = New-Item -ItemType Directory -Path $Path -ErrorAction Stop
    $directory = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if ($directory.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        throw "WinPE driver storage cannot use a symbolic link or junction: '$Path'."
    }
    return $directory.FullName
}

function Save-WinPEDriverPack {
    param(
        [Parameter(Mandatory)][ValidateSet('HP', 'Dell', 'Panasonic', 'Lenovo')][string]$Make,
        [Parameter(Mandatory)][string]$StorageRoot
    )
    $Make = @('HP', 'Dell', 'Panasonic', 'Lenovo') | Where-Object { $_ -ieq $Make } | Select-Object -First 1
    if (-not $Make) { throw 'Supported WinPE driver-pack makes are HP, Dell, Panasonic, and Lenovo.' }
    $storage = Assert-WinPEDriverStorageRoot -StorageRoot $StorageRoot
    $null = Ensure-WinPEDriverDirectory -Path $storage
    $tempRoot = Ensure-WinPEDriverDirectory -Path (Join-Path (Split-Path -Parent $storage) 'Temp')
    $operationTemp = Join-Path $tempRoot ([guid]::NewGuid().ToString('N'))
    $null = New-Item -ItemType Directory -Path $operationTemp -ErrorAction Stop
    $preserveTemp = $true
    try {
        $source = Get-WinPEDriverVendorSource -Make $Make -TemporaryDirectory $operationTemp
        $finalUrl = $source.sourceUrl
        if ($source.format -ne 'LenovoList') {
            $downloadPath = Join-Path $operationTemp $source.fileName
            $finalUrl = Invoke-WinPEDriverHttpGet -Uri $source.sourceUrl -Make $Make -DestinationPath $downloadPath
        }
        $extractPath = Join-Path $operationTemp 'Extracted'
        switch ($source.format) {
            'LenovoList' { Save-WinPEDriverLenovoPackages -TemporaryDirectory $operationTemp -DestinationPath $extractPath }
            'SoftPaq' { Expand-WinPEDriverHpSoftPaq -SoftPaqPath $downloadPath -DestinationPath $extractPath }
            'CAB' {
                Expand-WinPEDriverCab -CabPath $downloadPath -DestinationPath $extractPath | Out-Null
            }
            'ZIP' { Expand-WinPEDriverZip -ZipPath $downloadPath -DestinationPath $extractPath }
            default { throw "Unsupported $Make driver-pack archive format '$($source.format)'." }
        }
        $fingerprint = Get-WinPEDriverFingerprint -Folder $extractPath
        $versionToken = ([string]$source.version -replace '[^A-Za-z0-9._-]', '-').Trim('-')
        if ([string]::IsNullOrWhiteSpace($versionToken)) { throw 'The vendor returned an invalid WinPE pack version.' }
        $vendorRoot = Ensure-WinPEDriverDirectory -Path (Join-Path $storage 'X64')
        $vendorRoot = Ensure-WinPEDriverDirectory -Path (Join-Path $vendorRoot 'WinPE')
        $vendorRoot = Ensure-WinPEDriverDirectory -Path (Join-Path $vendorRoot $Make)
        $folder = Join-Path $vendorRoot "WinPE-$versionToken-$fingerprint"
        if (Test-Path -LiteralPath $folder) {
            $existingFingerprint = Get-WinPEDriverFingerprint -Folder $folder
            if ($existingFingerprint -cne $fingerprint) {
                throw "The durable WinPE folder '$folder' already exists with different contents; it was not overwritten."
            }
            Write-Activity "Reusing identical durable $Make WinPE pack folder $folder."
            $preserveTemp = $false
            return @{ make = $Make; version = [string]$source.version; folder = $folder; fingerprint = $fingerprint; sourceUrl = $finalUrl }
        }
        # Directory.Move is used so an existing destination can never be merged or overwritten.
        [IO.Directory]::Move($extractPath, $folder)
        $durableFingerprint = Get-WinPEDriverFingerprint -Folder $folder
        if ($durableFingerprint -cne $fingerprint) {
            throw "The durable $Make driver folder changed while it was being staged."
        }
        $preserveTemp = $false
        return @{ make = $Make; version = [string]$source.version; folder = $folder; fingerprint = $fingerprint; sourceUrl = $finalUrl }
    }
    catch {
        Write-Activity "WinPE preparation failed. Temporary files at $operationTemp may require cleanup."
        throw
    }
    finally {
        if (-not $preserveTemp -and (Test-Path -LiteralPath $operationTemp)) {
            # A locked download (for example, antivirus) must not turn a staged pack into a reported failure.
            try { Remove-Item -LiteralPath $operationTemp -Recurse -Force -ErrorAction Stop }
            catch { Write-Activity "The $Make pack was staged, but temporary files at $operationTemp could not be removed: $($_.Exception.Message)" }
        }
    }
}

function Assert-WinPEDriverDeployRItem {
    param([Parameter(Mandatory)][object]$Item, [Parameter(Mandatory)][string]$Name)
    # DeployR.Utility's purpose enum is DriverPack (numeric value 2); older metadata fixtures also use "Drivers".
    if ([string]$Item.name -cne $Name -or [string]$Item.contentItemType -notin @('1', 'Folder') -or
        [string]$Item.contentItemPurpose -notin @('2', 'DriverPack', 'Drivers') -or
        -not [guid]::TryParse([string]$Item.id, [ref]([guid]::Empty))) {
        throw "The existing '$Name' item is not the expected folder-type DriverPack or its ID is invalid."
    }
}

function Get-WinPEDriverCurrentState {
    param(
        [Parameter(Mandatory)][ValidateSet('HP', 'Dell', 'Panasonic', 'Lenovo')][string]$Make,
        # The status scan lists content items once for all makes. Publishing omits this so it always reads the current list.
        [AllowEmptyCollection()][object[]]$Inventory
    )
    $Make = @('HP', 'Dell', 'Panasonic', 'Lenovo') | Where-Object { $_ -ieq $Make } | Select-Object -First 1
    if (-not $Make) { throw 'Supported WinPE driver-pack makes are HP, Dell, Panasonic, and Lenovo.' }
    $name = Get-WinPEDriverContentName -Make $Make
    if ($PSBoundParameters.ContainsKey('Inventory')) {
        $matches = @($Inventory | Where-Object { [string]$_.name -ieq $name })
    }
    else {
        Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters ([ordered]@{ Type = 'ContentItem' }) -PipeTo ("Where-Object name -eq " + (ConvertTo-CommandTraceValue $name)) -Assign '$matches' -Why "Looks for the existing '$name' driver-pack content item." -Once "match-$name"
        $matches = @(Get-DeployRMetadata -Type ContentItem -ErrorAction Stop |
            Where-Object { [string]$_.name -ieq $name })
    }
    if ($matches.Count -gt 1) { throw "Duplicate DeployR content items are named '$name'. Resolve the duplicates before continuing." }
    if ($matches.Count -eq 0) {
        return @{ id = ''; latestVersion = 0; versions = @(); item = $null; stateToken = (Get-WinPEDriverStateToken -Name $name -Item $null) }
    }
    Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters ([ordered]@{ Type = 'ContentItem'; Id = [string]$matches[0].id }) -Assign '$item' -Why 'Reads the item with its versions to find the latest driver-pack version.' -Once "item-$($matches[0].id)"
    $item = Get-DeployRMetadata -Type ContentItem -Id ([string]$matches[0].id) -ErrorAction Stop
    if ($null -eq $item -or [string]$item.id -cne [string]$matches[0].id) {
        throw "The matching '$name' content item could not be read."
    }
    Assert-WinPEDriverDeployRItem -Item $item -Name $name
    $versions = @($item.versions | ForEach-Object {
        if ([int]$_.versionNo -le 0) { throw "The '$name' item contains an invalid version number." }
        if ($_.PSObject.Properties['driverManufacturer'] -and $_.driverManufacturer -and [string]$_.driverManufacturer -cne $Make) {
            throw "The '$name' item contains a version for a different driver manufacturer."
        }
        if ($_.PSObject.Properties['driverModel'] -and $_.driverModel -and [string]$_.driverModel -cne 'WinPE') {
            throw "The '$name' item contains a version for a different driver model."
        }
        @{ version = [int]$_.versionNo; description = [string]$_.description; status = [string]$_.status }
    } | Sort-Object version)
    if (@($versions.version | Sort-Object -Unique).Count -ne $versions.Count) {
        throw "The '$name' item contains duplicate content version numbers."
    }
    $latest = if ($versions.Count) { [int]$versions[-1].version } else { 0 }
    return @{
        id = [string]$item.id; latestVersion = $latest; versions = $versions; item = $item
        stateToken = (Get-WinPEDriverStateToken -Name $name -Item $item)
    }
}

function Get-WinPEDriverPublishCheck {
    param([Parameter(Mandatory)][ValidateSet('HP', 'Dell', 'Panasonic', 'Lenovo')][string]$Make)
    $state = Get-WinPEDriverCurrentState -Make $Make
    return @{ make = $Make; id = $state.id; latestVersion = $state.latestVersion; versions = @($state.versions); stateToken = $state.stateToken }
}

function Get-WinPEDriverPackVersionFromDescription {
    param([AllowEmptyString()][string]$Description, [Parameter(Mandatory)][string]$Make)
    # Matches the description Invoke-WinPEDriverPublish writes; manually created versions return an empty string.
    $match = [regex]::Match($Description, "^WinPE $([regex]::Escape($Make)) driver pack (?<version>[A-Za-z0-9._ -]{1,80}?); source: ",
        [Text.RegularExpressions.RegexOptions]::IgnoreCase)
    if ($match.Success) { return $match.Groups['version'].Value.Trim() }
    return ''
}

function ConvertTo-WinPEDriverStatusName {
    param([AllowNull()][object]$Status)
    # DeployR.Utility's DeployRStatus enum: Active = 0, Deprecated = 1, In_Development = 2.
    $names = @{ '0' = 'Active'; '1' = 'Deprecated'; '2' = 'In_Development' }
    $text = [string]$Status
    if ($names.ContainsKey($text)) { return $names[$text] }
    return $text
}

function ConvertTo-WinPEDriverIsoDate {
    param([AllowNull()][object]$Value)
    if ($Value -is [datetime] -or $Value -is [DateTimeOffset]) { return $Value.ToString('o') }
    $text = [string]$Value
    $seconds = 0L
    # DeployR may return Unix seconds; other client versions return ISO dates.
    if ($text -and [long]::TryParse($text, [Globalization.NumberStyles]::Integer, [Globalization.CultureInfo]::InvariantCulture, [ref]$seconds)) {
        try { return [DateTimeOffset]::FromUnixTimeSeconds($seconds).ToString('o') }
        catch { return $text }
    }
    return $text
}

function Get-WinPEDriverServerStatus {
    # Read-only. Each make is checked separately so one bad item does not hide the others.
    Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters ([ordered]@{ Type = 'ContentItem' }) -Assign '$inventory' -Why 'Lists every content item once to look for the HP, Dell, Panasonic and Lenovo WinPE driver packs.' -Once 'list-ContentItem'
    $inventory = @(Get-DeployRMetadata -Type ContentItem -ErrorAction Stop | Where-Object { $null -ne $_ })
    $packs = foreach ($make in @('HP', 'Dell', 'Panasonic', 'Lenovo')) {
        $name = Get-WinPEDriverContentName -Make $make
        try {
            $state = Get-WinPEDriverCurrentState -Make $make -Inventory $inventory
            $versions = @(@($state.item.versions) | Where-Object { $null -ne $_ } | Sort-Object { [int]$_.versionNo } -Descending | ForEach-Object {
                [ordered]@{
                    versionNo = [int]$_.versionNo
                    status = ConvertTo-WinPEDriverStatusName $_.status
                    packVersion = Get-WinPEDriverPackVersionFromDescription -Description ([string]$_.description) -Make $make
                    description = [string]$_.description
                    lastModifiedDate = ConvertTo-WinPEDriverIsoDate $_.lastModifiedDate
                    contentSize = [long]$_.contentSize
                }
            })
            [ordered]@{
                make = $make; name = $name; exists = ($state.id.Length -gt 0); id = $state.id
                latestVersion = $state.latestVersion; versions = $versions; error = ''
            }
        }
        catch {
            [ordered]@{ make = $make; name = $name; exists = $false; id = ''; latestVersion = 0; versions = @(); error = $_.Exception.Message }
        }
    }
    return [ordered]@{ packs = @($packs) }
}

function Invoke-WinPEDriverPublish {
    param(
        [Parameter(Mandatory)][ValidateSet('HP', 'Dell', 'Panasonic', 'Lenovo')][string]$Make,
        [Parameter(Mandatory)][string]$Folder,
        [Parameter(Mandatory)][string]$Fingerprint,
        [Parameter(Mandatory)][string]$Version,
        [Parameter(Mandatory)][string]$SourceUrl,
        [AllowEmptyString()][string]$ExistingId = '',
        [Parameter(Mandatory)][ValidateRange(0, 2147483647)][int]$ExpectedVersion,
        [Parameter(Mandatory)][ValidatePattern('^[a-fA-F0-9]{64}$')][string]$ExpectedStateToken,
        [Parameter(Mandatory)][bool]$CreateNewVersion,
        [Parameter(Mandatory)][string]$ImagePath
    )
    $Make = @('HP', 'Dell', 'Panasonic', 'Lenovo') | Where-Object { $_ -ieq $Make } | Select-Object -First 1
    if (-not $Make) { throw 'Supported WinPE driver-pack makes are HP, Dell, Panasonic, and Lenovo.' }
    if ($Fingerprint -notmatch '^[a-fA-F0-9]{64}$') { throw 'The prepared WinPE fingerprint is invalid.' }
    if ($Version.Length -gt 80 -or $Version -notmatch '^[A-Za-z0-9._ -]+$') { throw 'The prepared WinPE pack version is invalid.' }
    $null = Assert-WinPEDriverVendorUri -Uri $SourceUrl -Make $Make
    $folderFingerprint = Get-WinPEDriverFingerprint -Folder $Folder
    if ($folderFingerprint -cne $Fingerprint.ToLowerInvariant()) {
        throw 'The prepared WinPE driver folder changed since preparation. Prepare the vendor pack again before publishing.'
    }
    if ([IO.Path]::IsPathFullyQualified($ImagePath) -eq $false -or
        [IO.Path]::GetFullPath($ImagePath).StartsWith([IO.Path]::GetFullPath($Folder).TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) {
        throw 'The temporary WinPE image must be an absolute path outside the prepared driver folder.'
    }
    $null = Get-Command New-WindowsImage -ErrorAction Stop
    $writeStarted = $false
    $contentId = ''
    $versionNumber = 0
    $name = Get-WinPEDriverContentName -Make $Make
    $metadata = Get-WinPEDriverItemMetadata -Make $Make
    try {
        # Capture first. A local preparation or WIM error must not create server metadata.
        Write-CommandTrace -Command 'New-WindowsImage' -Parameters ([ordered]@{ CapturePath = $Folder; ImagePath = $ImagePath; Name = 'Folder' }) -Why 'Captures the prepared driver folder into a WIM, which DeployR stores as precompressed content.'
        New-WindowsImage -CapturePath $Folder -ImagePath $ImagePath -Name 'Folder' -ErrorAction Stop | Out-Null
        if (-not (Test-Path -LiteralPath $ImagePath -PathType Leaf) -or (Get-Item -LiteralPath $ImagePath).Length -le 0) {
            throw 'The precompressed WinPE driver image was not created.'
        }
        if ((Get-WinPEDriverFingerprint -Folder $Folder) -cne $Fingerprint.ToLowerInvariant()) {
            throw 'The prepared WinPE driver folder changed during WIM capture. No DeployR writes were made.'
        }
        $state = Get-WinPEDriverCurrentState -Make $Make
        if ($state.stateToken -cne $ExpectedStateToken.ToLowerInvariant()) {
            throw 'The DeployR driver-pack state changed after preparation. Refresh the driver-pack status before publishing.'
        }
        if ($ExistingId) {
            if ($state.id -cne $ExistingId -or $state.latestVersion -ne $ExpectedVersion) {
                throw 'The DeployR item or latest version changed after preparation. Refresh the driver-pack status before publishing.'
            }
        }
        elseif ($state.id -or $ExpectedVersion -ne 0) {
            throw 'A matching DeployR driver-pack item appeared after preparation. Refresh and choose append or overwrite before publishing.'
        }
        $item = $state.item
        if (-not $item) {
            $writeStarted = $true
            Write-CommandTrace -Command 'New-DeployRContentItem' -Parameters ([ordered]@{ Name = $name; Description = $metadata.description; Type = 'Folder'; Purpose = 'DriverPack' }) -Assign '$item' -Why 'Creates the driver-pack content item the first time.'
            $item = New-DeployRContentItem -Name $name -Description $metadata.description `
                -Type Folder -Purpose DriverPack -ErrorAction Stop
            if (-not $item.id) { throw 'DeployR did not return the new driver-pack content item ID.' }
            $contentId = [string]$item.id
            Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters ([ordered]@{ Type = 'ContentItem'; Id = $contentId }) -Assign '$item' -Why 'Reads the new item back.'
            $item = Get-DeployRMetadata -Type ContentItem -Id $contentId -ErrorAction Stop
            if ($null -eq $item) { throw 'The newly created WinPE driver-pack content item could not be read back.' }
            Assert-WinPEDriverDeployRItem -Item $item -Name $name
            $createdState = Get-WinPEDriverCurrentState -Make $Make
            if ($createdState.id -cne $contentId -or $createdState.latestVersion -ne 0) {
                throw 'The new WinPE driver-pack item changed or gained a version during creation. Review it before retrying.'
            }
            $state = $createdState
        }
        else { $contentId = [string]$item.id }

        $shouldAppend = $CreateNewVersion -or $state.latestVersion -eq 0
        if ($shouldAppend) {
            $expectedNext = $state.latestVersion + 1
            $writeStarted = $true
            Write-CommandTrace -Command 'New-DeployRContentItemVersion' -Parameters ([ordered]@{ ContentItemId = $contentId; Description = "WinPE $Make driver pack $Version; source: $SourceUrl"; DriverManufacturer = $Make; DriverModel = 'WinPE' }) -Assign '$createdVersion' -Why 'Adds a new version for this driver-pack build.'
            $createdVersion = New-DeployRContentItemVersion -ContentItemId $contentId `
                -Description "WinPE $Make driver pack $Version; source: $SourceUrl" `
                -DriverManufacturer $Make -DriverModel 'WinPE' -ErrorAction Stop
            $versionNumber = [int]$createdVersion.versionNo
            if ($versionNumber -ne $expectedNext) {
                throw "DeployR returned version $versionNumber; expected $expectedNext. No content was uploaded."
            }
        }
        else {
            $versionNumber = $state.latestVersion
            if ($versionNumber -le 0) { throw 'The latest DeployR version is invalid; no content was uploaded.' }
        }

        $upload = @{ files = Get-Item -LiteralPath $ImagePath -ErrorAction Stop }
        $writeStarted = $true
        Write-CommandTrace -Command 'Invoke-DeployRRestMethod' -Parameters ([ordered]@{ RelativeUri = "/v1/ContentItem/$contentId/Versions/$versionNumber/Upload?precompressed=true"; Method = 'POST'; Form = (New-CommandTraceRaw "@{ files = Get-Item -LiteralPath $(ConvertTo-CommandTraceValue $ImagePath) }") }) -Why 'Uploads the WIM as the content of this version.'
        Invoke-DeployRRestMethod -RelativeUri "/v1/ContentItem/$contentId/Versions/$versionNumber/Upload?precompressed=true" `
            -Method POST -Form $upload -ErrorAction Stop | Out-Null
        Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters ([ordered]@{ Type = 'ContentItemVersion'; Id = $contentId; Version = $versionNumber }) -Assign '$uploaded' -Why 'Reads the version back to confirm the upload.'
        $uploaded = Get-DeployRMetadata -Type ContentItemVersion -Id $contentId -Version $versionNumber -ErrorAction Stop
        if ($null -eq $uploaded -or [int]$uploaded.versionNo -ne $versionNumber -or [long]$uploaded.contentSize -le 0) {
            throw "DeployR upload for $contentId version $versionNumber could not be confirmed; Active status was not applied."
        }

        $itemBefore = Get-DeployRMetadata -Type ContentItem -Id $contentId -ErrorAction Stop
        Assert-WinPEDriverDeployRItem -Item $itemBefore -Name $name
        # Existing tags stay. A description that someone wrote stays too; only Companion's own text is replaced.
        $itemTags = @(@($itemBefore.tags) + $metadata.tags | Where-Object { $_ } | ForEach-Object { [string]$_ } | Sort-Object -Unique)
        $versionTags = @(@($uploaded.tags) + $metadata.tags | Where-Object { $_ } | ForEach-Object { [string]$_ } | Sort-Object -Unique)
        $itemDescription = [string]$itemBefore.description
        if ([string]::IsNullOrWhiteSpace($itemDescription) -or $itemDescription -like '*Generated by DeployR Companion*') { $itemDescription = $metadata.description }
        if ($itemDescription -cne [string]$itemBefore.description -or
            @(Compare-Object -ReferenceObject $itemTags -DifferenceObject @($itemBefore.tags | Where-Object { $_ })).Count -gt 0) {
            $itemBefore.description = $itemDescription
            $itemBefore.tags = @($itemTags)
            Write-CommandTrace -Note "Set the item's description and tags ($($itemTags -join ', ')) on `$item, then save it."
            Write-CommandTrace -Command 'Set-DeployRMetadata' -Parameters ([ordered]@{ Type = 'ContentItem'; Object = (New-CommandTraceRaw '$item') }) -Why 'Describes and tags the driver pack by manufacturer.'
            Set-DeployRMetadata -Type ContentItem -Object $itemBefore -ErrorAction Stop | Out-Null
        }
        $versionDescription = "WinPE $Make driver pack $Version; source: $SourceUrl"
        $uploaded.description = $versionDescription
        $uploaded.driverManufacturer = $Make
        $uploaded.driverModel = 'WinPE'
        $uploaded.tags = @($versionTags)
        $uploaded.status = 0
        Write-CommandTrace -Note "Set `$uploaded.description, driverManufacturer ('$Make'), driverModel ('WinPE'), tags ($($versionTags -join ', ')) and status 0 (Active), then save it."
        Write-CommandTrace -Command 'Set-DeployRMetadata' -Parameters ([ordered]@{ Type = 'ContentItemVersion'; Object = (New-CommandTraceRaw '$uploaded') }) -Why 'Marks the version Active and records the driver manufacturer and model.'
        Set-DeployRMetadata -Type ContentItemVersion -Object $uploaded -ErrorAction Stop | Out-Null

        $savedItem = Get-DeployRMetadata -Type ContentItem -Id $contentId -ErrorAction Stop
        $savedVersion = Get-DeployRMetadata -Type ContentItemVersion -Id $contentId -Version $versionNumber -ErrorAction Stop
        Assert-WinPEDriverDeployRItem -Item $savedItem -Name $name
        $savedItemTags = @($savedItem.tags | ForEach-Object { [string]$_ } | Sort-Object -Unique)
        $expectedItemTags = @($itemTags | ForEach-Object { [string]$_ } | Sort-Object -Unique)
        $savedVersionTags = @($savedVersion.tags | ForEach-Object { [string]$_ } | Sort-Object -Unique)
        $expectedVersionTags = @($versionTags | ForEach-Object { [string]$_ } | Sort-Object -Unique)
        if ([string]$savedVersion.status -notin @('0', 'Active') -or
            [string]$savedVersion.driverManufacturer -cne $Make -or [string]$savedVersion.driverModel -cne 'WinPE' -or
            [int]$savedVersion.versionNo -ne $versionNumber -or [long]$savedVersion.contentSize -le 0 -or
            [string]$savedVersion.description -cne $versionDescription -or
            [string]$savedItem.description -cne $itemDescription -or
            @(Compare-Object -ReferenceObject $expectedItemTags -DifferenceObject $savedItemTags).Count -gt 0 -or
            @(Compare-Object -ReferenceObject $expectedVersionTags -DifferenceObject $savedVersionTags).Count -gt 0) {
            throw "Upload succeeded for $contentId version $versionNumber, but Active status, description, or tags could not be verified."
        }
        return @{ id = $contentId; version = $versionNumber; status = 'Active' }
    }
    catch {
        if ($writeStarted) {
            throw "WinPE driver-pack publication partially failed for '$name' (item '$contentId', version $versionNumber): $($_.Exception.Message) The item/version was not removed; inspect DeployR before retrying."
        }
        throw
    }
}
