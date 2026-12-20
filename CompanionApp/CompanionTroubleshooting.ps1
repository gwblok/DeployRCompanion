<#
.SYNOPSIS
    Runs read-only diagnostics on the selected local DeployR server.
.DESCRIPTION
    Dot-sourced by the elevated Companion worker. Returns structured check results,
    not registry dumps, connection strings, credentials, or raw probe exceptions.
.EXAMPLE
    . .\CompanionTroubleshooting.ps1
.NOTES
    Author: Copilot
    Created: 2026-12-19
    Change History:
    2026-12-19 - Summarize recent 2Pint, .NET, application crash, and service-control events with known-issue guidance.
    2026-12-19 - Offer an authenticated StifleR API retry and clarify the StifleR Client prerequisite.
    2026-12-19 - Add PlatformR Status checks for licenses, online heartbeat, and every infrastructure service.
    2026-12-19 - Run diagnostics by page scope: prerequisites, databases and certificates, or boot images and content.
    2026-12-19 - Probe the exact iPXE Web Service database from registry settings or product defaults.
    2026-12-19 - Add local server health and x64 boot image checks.
#>


function New-DiagnosticResult {
    param(
        [ValidateSet('Pass', 'Warning', 'Info', 'Fail', 'Skipped')][string]$Status,
        [string]$Detail
    )
    @{ status = $Status; detail = $Detail }
}

function Invoke-DiagnosticCheck {
    param([string]$Category, [string]$Name, [scriptblock]$Check)
    try { $result = & $Check }
    catch {
        $result = New-DiagnosticResult Warning "Could not complete this check ($($_.Exception.GetType().Name)). Review the corresponding service, configuration, or event log."
    }
    $checkResult = @{ category = $Category; name = $Name; status = $result.status; detail = $result.detail }
    if ($result.authTestUri) { $checkResult.authTestUri = $result.authTestUri }
    $checkResult
}

function Get-DiagnosticHttpUri {
    param([string]$Value)
    $uri = $null
    if ([uri]::TryCreate($Value, [UriKind]::Absolute, [ref]$uri) -and
        $uri.Scheme -in @('http', 'https') -and $uri.Host -and -not ($uri.UserInfo -or $uri.Query -or $uri.Fragment)) {
        return $uri
    }
}

function Test-DiagnosticEndpoint {
    param([string]$Url, [bool]$Optional = $false, [switch]$OfferStifleRAuth)
    if (-not $Url -and $Optional) { return New-DiagnosticResult Skipped 'No endpoint configured.' }
    $uri = Get-DiagnosticHttpUri $Url
    if (-not $uri) { return New-DiagnosticResult Fail 'No valid HTTP(S) endpoint is configured.' }
    try {
        $response = Invoke-WebRequest -Uri $uri -Method Head -SkipHttpErrorCheck -MaximumRedirection 0 -TimeoutSec 8
        $code = [int]$response.StatusCode
    }
    catch {
        return New-DiagnosticResult Fail "No HTTP response from $($uri.Authority). Check DNS, the listener, and TLS trust."
    }
    $status = if ($code -ge 500) { 'Fail' } elseif ($code -in 401, 403 -or $code -ge 400 -and $code -notin 404, 405) { 'Warning' } else { 'Pass' }
    $detail = "$($uri.Authority) responded with HTTP $code. This tests listener reachability, not sign-in or API health."
    $result = New-DiagnosticResult $status $detail
    if ($OfferStifleRAuth -and $code -in 401, 403) {
        if ($uri.Scheme -eq 'https') { $result.authTestUri = $uri.AbsoluteUri.TrimEnd('/') + '/api/license/' }
        else { $result.detail += ' Configure an HTTPS StifleR API URL to test with credentials.' }
    }
    $result
}

function Test-DiagnosticCertificate {
    param([string]$Thumbprint)
    if (-not $Thumbprint) { return New-DiagnosticResult Warning 'No certificate thumbprint is configured.' }
    $thumb = $Thumbprint -replace '[\s\p{Cf}]', ''
    if ($thumb -notmatch '^[0-9a-f]{40}$') { return New-DiagnosticResult Fail 'The configured thumbprint is not valid.' }
    $certificate = Get-ChildItem Cert:\LocalMachine\My -ErrorAction Stop | Where-Object Thumbprint -EQ $thumb
    if (-not $certificate) { return New-DiagnosticResult Fail "Certificate $thumb is missing from Local Computer\Personal." }
    if (-not $certificate.HasPrivateKey) { return New-DiagnosticResult Fail "Certificate $thumb has no private key in Local Computer\Personal." }
    $now = Get-Date
    $status = if ($certificate.NotAfter -le $now -or $certificate.NotBefore -gt $now) { 'Fail' }
        elseif ($certificate.NotAfter -le $now.AddDays(30)) { 'Warning' } else { 'Pass' }
    New-DiagnosticResult $status "Certificate $thumb expires $($certificate.NotAfter.ToString('yyyy-MM-dd')). This checks the store entry, not the live binding."
}

function Test-DiagnosticTlsBinding {
    param([string]$Url, [string]$Thumbprint)
    $uri = Get-DiagnosticHttpUri $Url
    if (-not $uri -or $uri.Scheme -ne 'https' -or -not $Thumbprint) {
        return New-DiagnosticResult Skipped 'A configured HTTPS endpoint and certificate thumbprint are required.'
    }
    $timeout = [Threading.CancellationTokenSource]::new([TimeSpan]::FromSeconds(8))
    $tcp = [Net.Sockets.TcpClient]::new()
    try {
        $null = $tcp.ConnectAsync($uri.DnsSafeHost, $uri.Port, $timeout.Token).GetAwaiter().GetResult()
        $tls = [Net.Security.SslStream]::new($tcp.GetStream())
        try {
            $options = [Net.Security.SslClientAuthenticationOptions]::new()
            $options.TargetHost = $uri.IdnHost
            $null = $tls.AuthenticateAsClientAsync($options, $timeout.Token).GetAwaiter().GetResult()
            $actual = $tls.RemoteCertificate.GetCertHashString()
            if ($actual -ne ($Thumbprint -replace '[\s\p{Cf}]', '')) {
                return New-DiagnosticResult Warning "$($uri.Authority) presents a different certificate ($actual). Verify the binding or reverse proxy."
            }
            New-DiagnosticResult Pass "$($uri.Authority) presents the configured certificate and passed TLS validation."
        }
        finally { $tls.Dispose() }
    }
    catch { New-DiagnosticResult Warning "Could not verify the TLS certificate presented by $($uri.Authority). Check the listener, hostname, and certificate trust." }
    finally { $tcp.Dispose(); $timeout.Dispose() }
}

function Test-DiagnosticSql {
    param([string]$ConnectionString, [switch]$CheckSystemRoles, [switch]$ShowDatabase)
    if (-not $ConnectionString) { return New-DiagnosticResult Warning 'No SQL Server connection is configured.' }
    $connection = $null
    $target = 'the configured SQL database'
    try {
        $builder = [System.Data.SqlClient.SqlConnectionStringBuilder]::new($ConnectionString)
        $builder['Connect Timeout'] = 5
        if (-not $builder['Data Source'] -or -not $builder['Initial Catalog'] -or $builder['AttachDbFilename']) {
            return New-DiagnosticResult Warning 'A configured SQL Server and database name are required; attaching a database file is not supported.'
        }
        if ($ShowDatabase) { $target = "SQL database '$($builder['Initial Catalog'])'" }
        $connection = [System.Data.SqlClient.SqlConnection]::new($builder.ConnectionString)
        $connection.Open()
        if (-not $CheckSystemRoles) {
            return New-DiagnosticResult Pass "Connected to $target."
        }
        $serverHost = ([string]$builder['Data Source'] -split '\\', 2)[0]
        $local = [Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties()
        $localFqdn = "$($local.HostName).$($local.DomainName)".TrimEnd('.')
        if ($serverHost -notin '.', '(local)', 'localhost', $local.HostName, $localFqdn) {
            return New-DiagnosticResult Pass 'Connected to the configured SQL database. SYSTEM role verification applies only to known local instances.'
        }
        $command = $connection.CreateCommand()
        try {
            $command.CommandTimeout = 5
            # IS_ROLEMEMBER defaults to the current user when the principal is NULL; guard it in SQL.
            $command.CommandText = @'
SELECT IS_SRVROLEMEMBER('sysadmin', 'NT AUTHORITY\SYSTEM'),
       IS_SRVROLEMEMBER('dbcreator', 'NT AUTHORITY\SYSTEM'),
       (SELECT IS_ROLEMEMBER('db_owner', name) FROM sys.database_principals
        WHERE sid = SUSER_SID('NT AUTHORITY\SYSTEM') AND type = 'U')
'@
            $reader = $command.ExecuteReader()
            try {
                if (-not $reader.Read()) { return New-DiagnosticResult Warning 'Connected, but no SYSTEM role results were returned.' }
                $roles = @('sysadmin', 'dbcreator', 'db_owner')
                $summaries = for ($i = 0; $i -lt $roles.Count; $i++) {
                    $value = if ($reader.IsDBNull($i)) { 'not verified' } elseif ($reader.GetInt32($i) -eq 1) { 'yes' } else { 'no' }
                    "$($roles[$i]): $value"
                }
                $status = if (-not $reader.IsDBNull(0) -and $reader.GetInt32(0) -eq 1) { 'Pass' }
                    elseif (-not $reader.IsDBNull(1) -and $reader.GetInt32(1) -eq 1 -and
                        -not $reader.IsDBNull(2) -and $reader.GetInt32(2) -eq 1) { 'Pass' } else { 'Warning' }
                New-DiagnosticResult $status "Connected. Local SQL SYSTEM roles: $($summaries -join '; '). Windows group membership and service-account access are not verified."
            }
            finally { $reader.Dispose() }
        }
        finally { $command.Dispose() }
    }
    catch [System.Data.SqlClient.SqlException] {
        $detail = if ($connection -and $connection.State -eq 'Open') { 'Connected, but could not verify SYSTEM roles' } else { "Could not open $target" }
        New-DiagnosticResult Warning "$detail (SQL error $($_.Exception.Number)). Integrated authentication runs as the current Windows user, not the service account."
    }
    catch [System.ArgumentException] {
        New-DiagnosticResult Warning 'The configured SQL connection string is invalid or uses settings unsupported by this probe.'
    }
    finally { if ($connection) { $connection.Dispose() } }
}

function New-DiagnosticIntegratedSqlBuilder {
    param([string]$Instance, [string]$Database)
    $builder = [System.Data.SqlClient.SqlConnectionStringBuilder]::new()
    $builder['Data Source'] = $Instance
    $builder['Initial Catalog'] = $Database
    $builder['Integrated Security'] = $true
    $builder['TrustServerCertificate'] = $true
    return ,$builder
}

function Test-DiagnosticIpxeDatabase {
    param($Settings, $LegacySettings)
    $mode = [string]$Settings.SqlConnectionBy
    if ($mode -in '1', 'Advanced') {
        if ($Settings.AdvancedConnectionString) { return Test-DiagnosticSql $Settings.AdvancedConnectionString -ShowDatabase }
        return New-DiagnosticResult Warning 'iPXE Web Service is configured for advanced SQL mode, but its advanced connection string is missing.'
    }
    if ($mode -notin '', '0', 'ServerInstanceAndDB') {
        return New-DiagnosticResult Warning 'The iPXE Web Service SQL connection mode is not recognized.'
    }
    if (-not $mode -and $Settings.AdvancedConnectionString) {
        return Test-DiagnosticSql $Settings.AdvancedConnectionString -ShowDatabase
    }
    if (-not $mode -and $Settings.ConnectionString) {
        return Test-DiagnosticSql $Settings.ConnectionString -ShowDatabase
    }
    if (-not $mode -and -not $Settings.ConnectionInstance -and -not $Settings.ConnectionDB) {
        $legacyString = if ($LegacySettings.AdvancedConnectionString) { $LegacySettings.AdvancedConnectionString } else { $LegacySettings.ConnectionString }
        if ($legacyString) { return Test-DiagnosticSql $legacyString -ShowDatabase }
    }
    $instance = if ($Settings.ConnectionInstance) { $Settings.ConnectionInstance } else { '.' }
    $database = if ($Settings.ConnectionDB) { $Settings.ConnectionDB } else { 'iPXEAnywhere' }
    $builder = New-DiagnosticIntegratedSqlBuilder $instance $database
    Test-DiagnosticSql $builder.ConnectionString -ShowDatabase
}

function Get-DiagnosticHealth {
    param(
        [ValidateSet('All', 'Prerequisites', 'Databases', 'Boot', 'PlatformR', 'Events')][string]$Scope = 'All',
        [ValidateSet(1, 3, 7, 30)][int]$EventDays = 3
    )
    $key = 'HKLM:\SOFTWARE\2Pint Software\DeployR\GeneralSettings'
    $settings = Get-ItemProperty -LiteralPath $key -ErrorAction Stop
    $stifleKey = 'HKLM:\SOFTWARE\2Pint Software\StifleR\Server\GeneralSettings'
    $stifleSettings = if (Test-Path -LiteralPath $stifleKey) { Get-ItemProperty -LiteralPath $stifleKey }
    $services = @(Get-Service -ErrorAction Stop)
    if ($Scope -in 'All', 'Prerequisites') { Get-DiagnosticPrerequisiteHealth $settings $stifleSettings $services }
    if ($Scope -in 'All', 'Databases') { Get-DiagnosticDatabaseHealth $settings $stifleSettings $services }
    if ($Scope -in 'All', 'Boot') { Get-DiagnosticContentHealth $settings }
    if ($Scope -in 'All', 'PlatformR') { Get-DiagnosticPlatformRHealth $settings $services }
    if ($Scope -in 'All', 'Events') { Get-DiagnosticEventHealth $services $EventDays }
}

function Get-DiagnosticPrerequisiteHealth {
    param($settings, $stifleSettings, $services)
    foreach ($service in @(
        @{ id = 'DeployRService'; name = 'DeployR'; required = $true }
        @{ id = 'StifleRServer'; name = 'StifleR Server'; required = [bool]$stifleSettings }
        @{ id = '2PXE'; name = '2PXE'; required = $false }
        @{ id = 'iPXEWS'; name = 'iPXE Web Service'; required = $false }
    )) {
        Invoke-DiagnosticCheck Services $service.name {
            $match = $services | Where-Object Name -EQ $service.id
            if (-not $match) {
                if ($service.required) { return New-DiagnosticResult Fail 'Service not installed.' }
                return New-DiagnosticResult Skipped 'Optional service not installed locally.'
            }
            $status = if ($match.Status -eq 'Running') { 'Pass' } else { 'Fail' }
            New-DiagnosticResult $status "Service is $($match.Status); startup type: $($match.StartType)."
        }
    }

    Invoke-DiagnosticCheck Prerequisites 'Installed runtimes and tools' {
        $apps = @(Get-ItemProperty -Path @(
            'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
            'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
        ) -ErrorAction Stop)
        $required = @(
            '^Microsoft \.NET Runtime.*\(x64\)', '^Microsoft Windows Desktop Runtime.*\(x64\)',
            '^Microsoft ASP\.NET Core.*(x64)', '^PowerShell 7.*x64',
            '^Windows Assessment and Deployment Kit(?!.*Preinstallation)', '^Windows Assessment and Deployment Kit.*Preinstallation',
            '^Microsoft Visual C\+\+.*Redistributable.*\(x64\)'
        )
        $labels = @('.NET Runtime x64', 'Desktop Runtime x64', 'ASP.NET Core x64', 'PowerShell 7 x64', 'Windows ADK', 'Windows PE add-on', 'Visual C++ Redistributable x64')
        $missing = @()
        $installed = for ($i = 0; $i -lt $required.Count; $i++) {
            $matchesFound = @($apps | Where-Object DisplayName -Match $required[$i] | ForEach-Object DisplayVersion | Sort-Object -Unique)
            if ($matchesFound.Count) { "$($labels[$i]): $($matchesFound -join ', ')" }
            else { $missing += $labels[$i] }
        }
        if ($missing.Count) { return New-DiagnosticResult Warning "Not detected in installed-app inventory: $($missing -join ', '). Detected: $($installed -join '; ')." }
        New-DiagnosticResult Pass "Detected: $($installed -join '; '). Compare versions with the requirements for your DeployR release."
    }
    $products = @(Get-TwoPintInstalledApps)
    Invoke-DiagnosticCheck Prerequisites 'StifleR Client on the server' {
        if ($products.Name -match 'StifleR Client') { return New-DiagnosticResult Warning 'StifleR Client is installed locally and should not be installed on the DeployR server. Review the server prerequisite guidance before removing it.' }
        New-DiagnosticResult Pass 'StifleR Client was not detected locally. It should not be installed on the DeployR server.'
    }
    foreach ($product in Get-TwoPintDefinitions) {
        Invoke-DiagnosticCheck Prerequisites "$($product.Name) release" {
            $installed = @($products | Where-Object Name -Match $product.Components[0].Pattern | ForEach-Object {
                ConvertTo-TwoPintVersion $_.Version
            } | Sort-Object -Descending)
            if (-not $installed.Count) { return New-DiagnosticResult Skipped 'No comparable local product version was detected.' }
            if ("$($settings.DisconnectedMode)" -match '^(true|1)$') { return New-DiagnosticResult Skipped "Installed: $($installed[0]). Online lookup skipped in disconnected mode." }
            $latest = Get-TwoPintRelease $product $false
            $status = if ($installed[0] -lt (ConvertTo-TwoPintVersion $latest.Version)) { 'Warning' } else { 'Pass' }
            New-DiagnosticResult $status "Installed: $($installed[0]); latest non-preview release: $($latest.Version). Review Product updates before upgrading."
        }
    }

    Invoke-DiagnosticCheck Network 'DeployR endpoint' { Test-DiagnosticEndpoint $settings.ClientURL }
    Invoke-DiagnosticCheck Network 'StifleR API endpoint' { Test-DiagnosticEndpoint $settings.StifleRServerApiUrl $true -OfferStifleRAuth }
    Invoke-DiagnosticCheck Network '2Pint API endpoint' {
        if ("$($settings.DisconnectedMode)" -match '^(true|1)$') { return New-DiagnosticResult Skipped 'Online probe skipped in disconnected mode.' }
        Test-DiagnosticEndpoint 'https://api.service.2pintsoftware.com'
    }
    Invoke-DiagnosticCheck Network 'Windows Firewall profiles' {
        $profiles = @(Get-NetFirewallProfile -PolicyStore ActiveStore -ErrorAction Stop)
        if (-not $profiles.Count) { return New-DiagnosticResult Warning 'No effective Windows Firewall profiles were returned.' }
        $status = if ($profiles.Enabled -contains 'False') { 'Warning' } else { 'Pass' }
        New-DiagnosticResult $status (($profiles | ForEach-Object { "$($_.Name): enabled=$($_.Enabled)" }) -join '; ')
    }
    Invoke-DiagnosticCheck Network 'DeployR inbound firewall rule' {
        $uri = Get-DiagnosticHttpUri $settings.ClientURL
        if (-not $uri) { return New-DiagnosticResult Skipped 'A valid DeployR endpoint is required.' }
        $rules = @(Get-NetFirewallRule -PolicyStore ActiveStore -Enabled True -Direction Inbound -Action Allow -ErrorAction Stop)
        $match = $rules | Get-NetFirewallPortFilter -ErrorAction Stop | Where-Object {
            $_.Protocol -in 'TCP', '6', 'Any' -and @($_.LocalPort | Where-Object {
                $_ -in 'Any', $uri.Port -or ($_ -match '^(\d+)-(\d+)$' -and $uri.Port -ge [int]$Matches[1] -and $uri.Port -le [int]$Matches[2])
            }).Count
        } | Select-Object -First 1
        if (-not $match) { return New-DiagnosticResult Warning "No enabled inbound allow rule covers TCP $($uri.Port)." }
        New-DiagnosticResult Pass "An enabled inbound allow rule covers TCP $($uri.Port). Profile, address, program, and blocking rules can still restrict access."
    }
    Get-DiagnosticStifleRHealth $settings
}

function Get-DiagnosticDatabaseHealth {
    param($settings, $stifleSettings, $services)
    Invoke-DiagnosticCheck Certificates 'DeployR certificate' { Test-DiagnosticCertificate $settings.CertificateThumbprint }
    Invoke-DiagnosticCheck Certificates 'StifleR certificate' {
        if (-not $stifleSettings) { return New-DiagnosticResult Skipped 'Local StifleR configuration not detected.' }
        Test-DiagnosticCertificate $stifleSettings.WSCertificateThumbprint
    }
    Invoke-DiagnosticCheck Certificates 'DeployR live TLS binding' { Test-DiagnosticTlsBinding $settings.ClientURL $settings.CertificateThumbprint }
    Invoke-DiagnosticCheck Certificates 'StifleR live TLS binding' { Test-DiagnosticTlsBinding $settings.StifleRServerApiUrl $stifleSettings.WSCertificateThumbprint }
    Invoke-DiagnosticCheck Database 'DeployR database' {
        $mode = [string]$settings.SqlConnectionBy
        if ($mode -in '1', 'SQLite') {
            $found = Test-Path -LiteralPath (Join-Path (Get-BackupContentLocation) 'DeployR.db') -PathType Leaf
            if ($found) { return New-DiagnosticResult Pass 'The configured SQLite database file exists. SQL Server checks do not apply.' }
            return New-DiagnosticResult Fail 'DeployR.db was not found under the configured content root.'
        }
        $connectionString = [string]$settings.ConnectionString
        if ($mode -in '3', 'Advanced' -and $settings.AdvancedConnectionString) { $connectionString = [string]$settings.AdvancedConnectionString }
        if (-not $connectionString -and $mode -in '2', 'ServerInstanceAndDB') {
            $instance = if ($settings.ConnectionInstance) { $settings.ConnectionInstance } else { '.\SQLExpress' }
            $database = if ($settings.ConnectionDB) { $settings.ConnectionDB } else { 'DeployR' }
            $builder = New-DiagnosticIntegratedSqlBuilder $instance $database
            $connectionString = $builder.ConnectionString
        }
        Test-DiagnosticSql $connectionString -CheckSystemRoles
    }
    Invoke-DiagnosticCheck Database 'iPXE Web Service database' {
        if ($services.Name -notcontains 'iPXEWS') { return New-DiagnosticResult Skipped 'iPXE Web Service is not installed locally.' }
        $parent = 'HKLM:\SOFTWARE\2Pint Software\iPXE Anywhere Web Service'
        if (-not (Test-Path -LiteralPath $parent)) {
            return New-DiagnosticResult Warning 'The iPXE Web Service registry configuration was not found.'
        }
        $legacy = Get-ItemProperty -LiteralPath $parent
        $ws = if (Test-Path -LiteralPath "$parent\GeneralSettings") { Get-ItemProperty -LiteralPath "$parent\GeneralSettings" } else { $legacy }
        Test-DiagnosticIpxeDatabase $ws $legacy
    }
}

function Get-DiagnosticContentHealth {
    param($Settings)
    Invoke-DiagnosticCheck Content 'Content root and disk space' {
        $root = Get-BackupContentLocation
        if (-not (Test-Path -LiteralPath $root -PathType Container)) { return New-DiagnosticResult Fail 'The configured content root does not exist.' }
        $volume = Get-Volume -FilePath $root -ErrorAction Stop
        $status = if ($volume.SizeRemaining -lt 10GB) { 'Warning' } else { 'Pass' }
        New-DiagnosticResult $status ('{0:N1} GiB free on the content volume. Below 10 GiB is flagged for review.' -f ($volume.SizeRemaining / 1GB))
    }
    Invoke-DiagnosticCheck Content 'Downloaded deployment runtimes' {
        $disconnected = "$($Settings.DisconnectedMode)" -match '^(true|1)$'
        $mode = if ($disconnected) { 'Disconnected mode is on; refresh downloads manually after upgrades.' } else { 'Disconnected mode is off.' }
        $infoPath = Join-Path (Get-BackupContentLocation) 'Downloads\DownloadInfo.json'
        if (-not (Test-Path -LiteralPath $infoPath -PathType Leaf)) { return New-DiagnosticResult Fail "$mode No DownloadInfo.json was found." }
        $downloadPath = Join-Path $env:ProgramFiles '2Pint Software\DeployR\WebServer\Scripts\Download.ps1'
        if (-not (Test-Path -LiteralPath $downloadPath -PathType Leaf)) { return New-DiagnosticResult Warning "$mode Could not locate the installed runtime version definitions." }
        $script = Get-Content -LiteralPath $downloadPath -Raw
        $info = Get-Content -LiteralPath $infoPath -Raw | ConvertFrom-Json
        $dotNet = [regex]::Match($script, '(?m)^\s*\$DotNetVersion\s*=\s*"([\d.]+)"').Groups[1].Value
        $pwsh = [regex]::Match($script, '(?m)^\s*\$PwshVersion\s*=\s*"([\d.]+)"').Groups[1].Value
        if (-not $dotNet -or -not $pwsh) { return New-DiagnosticResult Warning "$mode Could not determine the runtime versions expected by this DeployR build." }
        $status = if ($info.DotNetVersion -eq $dotNet -and $info.PowerShellVersion -eq $pwsh) { 'Pass' } else { 'Fail' }
        $result = if ($status -eq 'Pass') { 'Download metadata matches' } else { 'Download metadata does not match' }
        New-DiagnosticResult $status "$mode $result expected .NET $dotNet and PowerShell $pwsh."
    }
    Invoke-DiagnosticCheck Content 'Content sync' {
        $path = Join-Path (Get-BackupContentLocation) 'Logs\Sync.log'
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return New-DiagnosticResult Warning 'Sync.log has not been created.' }
        $log = Get-Item -LiteralPath $path
        $completed = @(Get-Content -LiteralPath $path -Tail 100 | Where-Object { $_ -match 'All sync scripts completed' }).Count -gt 0
        $status = if ($completed) { 'Pass' } else { 'Warning' }
        $state = if ($completed) { 'Completion marker found near the end of the log.' } else { 'No completion marker in the last 100 lines; sync may still be running. Review Sync.log.' }
        New-DiagnosticResult $status "$state Log last modified $($log.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss'))."
    }
    Invoke-DiagnosticCheck Content 'ADK boot-image tools' {
        $keys = @('HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows Kits\Installed Roots', 'HKLM:\SOFTWARE\Microsoft\Windows Kits\Installed Roots')
        $kit = $keys | Where-Object { Test-Path -LiteralPath $_ } | ForEach-Object {
            (Get-ItemProperty -LiteralPath $_).KitsRoot10
        } | Where-Object { $_ } | Select-Object -First 1
        if (-not $kit) { return New-DiagnosticResult Fail 'No ADK KitsRoot10 location was detected.' }
        $path = Join-Path $kit 'Assessment and Deployment Kit'
        $missing = @('Windows Preinstallation Environment\amd64\en-us\winpe.wim', 'Deployment Tools\amd64\Oscdimg',
            'Deployment Tools\amd64\DISM', 'User State Migration Tool\amd64' | Where-Object { -not (Test-Path -LiteralPath (Join-Path $path $_)) })
        if ($missing.Count) { return New-DiagnosticResult Warning "Missing expected ADK paths: $($missing -join '; ')." }
        New-DiagnosticResult Pass 'The expected x64 WinPE, Oscdimg, DISM, and USMT paths exist.'
    }
}

function Get-DiagnosticStifleRHealth {
    param($Settings)
    Invoke-DiagnosticCheck 'StifleR integration' 'Dashboard API configuration' {
        $key = 'HKLM:\SOFTWARE\2Pint Software\StifleR\Dashboard'
        if (-not (Test-Path -LiteralPath $key)) { return New-DiagnosticResult Skipped 'No local dashboard configuration detected.' }
        $dashboard = Get-DiagnosticHttpUri (Get-ItemProperty -LiteralPath $key).ServiceUrl
        $api = Get-DiagnosticHttpUri $Settings.StifleRServerApiUrl
        if (-not $dashboard -or -not $api) { return New-DiagnosticResult Warning 'Dashboard and DeployR must both have a valid StifleR API URL to compare.' }
        if ($dashboard.AbsoluteUri.TrimEnd('/') -ine $api.AbsoluteUri.TrimEnd('/')) { return New-DiagnosticResult Warning 'Dashboard and DeployR reference different StifleR API URLs.' }
        New-DiagnosticResult Pass 'Dashboard and DeployR reference the same StifleR API URL.'
    }
}

function ConvertTo-DiagnosticDate {
    param($Value)
    if ($Value -is [DateTimeOffset]) { return $Value.ToUniversalTime() }
    if ($Value -is [datetime]) {
        if ($Value.Kind -eq [DateTimeKind]::Unspecified) { $Value = [datetime]::SpecifyKind($Value, [DateTimeKind]::Utc) }
        return ([DateTimeOffset]$Value).ToUniversalTime()
    }
    $parsed = [DateTimeOffset]::MinValue
    if ($Value -and [DateTimeOffset]::TryParse([string]$Value, [Globalization.CultureInfo]::InvariantCulture,
            [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$parsed)) { return $parsed.ToUniversalTime() }
}

function Get-DiagnosticPlatformRApi {
    param($Settings)
    # PlatformR is the upcoming name for the StifleR core services; accept either configuration.
    $api = Get-DiagnosticHttpUri $Settings.StifleRServerApiUrl
    if (-not $api) {
        foreach ($key in 'HKLM:\SOFTWARE\2Pint Software\PlatformR\Dashboard', 'HKLM:\SOFTWARE\2Pint Software\StifleR\Dashboard') {
            if (Test-Path -LiteralPath $key) { $api = Get-DiagnosticHttpUri (Get-ItemProperty -LiteralPath $key).ServiceUrl }
            if ($api) { break }
        }
    }
    if ($api) { $api.AbsoluteUri.TrimEnd('/') + '/api' }
}

function Invoke-DiagnosticPlatformRApi {
    param([string]$Api, [string]$Path)
    $response = Invoke-RestMethod -Uri ($Api + $Path) -UseDefaultCredentials -MaximumRedirection 0 -TimeoutSec 10 -ErrorAction Stop
    $response
}

function Get-DiagnosticExpiryResult {
    param($Expires, [int]$WarnDays, [datetimeoffset]$Now, [string]$Suffix = '')
    $date = ConvertTo-DiagnosticDate $Expires
    if (-not $date) { return New-DiagnosticResult Warning "No valid expiration date was reported.$Suffix" }
    $days = [Math]::Floor(($date - $Now).TotalDays)
    $when = $date.ToLocalTime().ToString('yyyy-MM-dd HH:mm')
    if ($days -lt 0) { return New-DiagnosticResult Fail "Expired on $when.$Suffix" }
    $status = if ($days -lt $WarnDays) { 'Warning' } else { 'Pass' }
    New-DiagnosticResult $status "Expires $when ($days days left; warning below $WarnDays days).$Suffix"
}

function Get-DiagnosticPlatformRHealth {
    param($Settings, $Services, [int]$LicenseWarnDays = 30, [int]$HeartbeatMinutes = 15, [datetimeoffset]$Now = [DateTimeOffset]::UtcNow)
    $licensing = 'PlatformR licensing'
    $infrastructure = 'PlatformR services'
    $api = Get-DiagnosticPlatformRApi $Settings
    if (-not $api) {
        Invoke-DiagnosticCheck $licensing 'PlatformR API' { New-DiagnosticResult Skipped 'No StifleR/PlatformR API URL is configured in DeployR or the local dashboard.' }
        return
    }
    $denied = 'Could not query the PlatformR API with the current Windows credentials. Check dashboard access for this account.'

    try { $licenses = @(Invoke-DiagnosticPlatformRApi $api '/license/') }
    catch {
        $licenses = $null
        Invoke-DiagnosticCheck $licensing 'License list' { New-DiagnosticResult Warning $denied }
    }
    if ($null -ne $licenses) {
        $products = @($licenses | Where-Object { [int]$_.licenseType -eq 1 })
        if (-not $products.Count) {
            Invoke-DiagnosticCheck $licensing 'Product license' { New-DiagnosticResult Fail 'No product license is installed.' }
        }
        foreach ($license in $products) {
            Invoke-DiagnosticCheck $licensing "Product license: $($license.name)" {
                Get-DiagnosticExpiryResult $license.expirationDate $LicenseWarnDays $Now " Type: $($license.type); licensed nodes: $($license.nodes)."
            }
        }
        $certificateNames = @{ 2 = 'Web Service certificate'; 3 = 'SignalR certificate' }
        foreach ($license in @($licenses | Where-Object { [int]$_.licenseType -in 2, 3 })) {
            Invoke-DiagnosticCheck $licensing "License $($certificateNames[[int]$license.licenseType])" {
                Get-DiagnosticExpiryResult $license.expirationDate $LicenseWarnDays $Now
            }
        }
        if ($products.Count) {
            Invoke-DiagnosticCheck $licensing 'Licensed nodes' {
                $licensed = ($products | Measure-Object -Property nodes -Maximum).Maximum
                try { $used = [int](Invoke-DiagnosticPlatformRApi $api '/serverstats/connected-clients').numberOfClients }
                catch { return New-DiagnosticResult Warning "Licensed: $licensed. Could not read the connected client count." }
                $status = if ($used -gt $licensed) { 'Fail' } elseif ($licensed -gt 0 -and $used -ge 0.9 * $licensed) { 'Warning' } else { 'Pass' }
                New-DiagnosticResult $status "Used: $used; licensed: $licensed. Usage at or above 90% is flagged for review."
            }
        }
    }
    Invoke-DiagnosticCheck $licensing 'Online services heartbeat' {
        try { $heartbeat = Invoke-DiagnosticPlatformRApi $api '/online-service/last-heartbeat' }
        catch { return New-DiagnosticResult Warning $denied }
        if ($heartbeat.error) { return New-DiagnosticResult Fail "The last heartbeat reported an error: $($heartbeat.error)" }
        $date = ConvertTo-DiagnosticDate $heartbeat.date
        if (-not $date) { return New-DiagnosticResult Warning 'No online services heartbeat has been sent.' }
        $age = $Now - $date
        $status = if ($age.TotalHours -gt 24) { 'Warning' } else { 'Pass' }
        New-DiagnosticResult $status "Last sent $($date.ToLocalTime().ToString('yyyy-MM-dd HH:mm')). Older than 24 hours is flagged for review."
    }

    $types = @{ 1 = 'Beacon'; 2 = 'Action Hub'; 5 = 'Microsoft Connected Cache'; 6 = 'CacheR Server'; 7 = 'StifleR MOM'
        8 = 'iPXE Anywhere Server'; 9 = 'iPXE 2PXE'; 10 = 'Azure Connection'; 11 = 'DeployR' }
    try { $registrations = @(Invoke-DiagnosticPlatformRApi $api '/infrastructureService') }
    catch {
        Invoke-DiagnosticCheck $infrastructure 'Infrastructure services' { New-DiagnosticResult Warning $denied }
        return
    }
    if ($registrations.Count -eq 1 -and $registrations[0] -is [string]) {
        Invoke-DiagnosticCheck $infrastructure 'Infrastructure services' { New-DiagnosticResult Warning 'The infrastructure endpoint did not return API records. Check dashboard sign-in.' }
        return
    }
    $local = [Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties()
    $localFqdn = "$($local.HostName).$($local.DomainName)".TrimEnd('.')
    $isLocal = { param($item) $item.hostname -eq $localFqdn -or ($item.hostname -eq $local.HostName -and [string]$item.domain -eq [string]$local.DomainName) }
    foreach ($expected in @(
        @{ type = 11; service = 'DeployRService' }
        @{ type = 8; service = 'iPXEWS' }
        @{ type = 9; service = '2PXE' }
    )) {
        if ($Services.Name -notcontains $expected.service) { continue }
        Invoke-DiagnosticCheck $infrastructure "$($types[$expected.type]) registration for this server" {
            $matchesFound = @($registrations | Where-Object { [int]$_.type -eq $expected.type -and (& $isLocal $_) })
            if (-not $matchesFound.Count) { return New-DiagnosticResult Fail 'The service is installed locally but is not registered in Infrastructure services.' }
            if ($matchesFound.Count -gt 1) { return New-DiagnosticResult Warning "$($matchesFound.Count) registrations match this server. Review duplicates in Infrastructure services." }
            New-DiagnosticResult Pass 'Registered in Infrastructure services.'
        }
    }
    if (-not $registrations.Count) {
        Invoke-DiagnosticCheck $infrastructure 'Infrastructure services' { New-DiagnosticResult Warning 'No infrastructure services are registered.' }
        return
    }
    foreach ($item in $registrations | Sort-Object type, hostname) {
        $typeName = if ($types.ContainsKey([int]$item.type)) { $types[[int]$item.type] } else { "Type $($item.type)" }
        $where = if (& $isLocal $item) { 'this server' } else { "$($item.hostname)" }
        Invoke-DiagnosticCheck $infrastructure "$typeName ($where)" {
            $version = if ($item.version) { " Version $($item.version)." } else { '' }
            switch ([int]$item.status) {
                50 { }
                10 { return New-DiagnosticResult Fail "Not approved. Approve it in Infrastructure services.$version" }
                20 { return New-DiagnosticResult Warning "Marked deprecated.$version" }
                default { return New-DiagnosticResult Warning "Approval status is unknown ($($item.status)).$version" }
            }
            if ($item.online -ne $true) { return New-DiagnosticResult Fail "Approved but offline.$version" }
            $heartbeat = ConvertTo-DiagnosticDate $item.heartbeatDate
            if (-not $heartbeat) { return New-DiagnosticResult Warning "Approved and online, but no heartbeat was reported.$version" }
            $age = $Now - $heartbeat
            $when = $heartbeat.ToLocalTime().ToString('yyyy-MM-dd HH:mm')
            if ($age.TotalMinutes -gt $HeartbeatMinutes) { return New-DiagnosticResult Warning "Approved and online, but the last heartbeat was $when.$version" }
            New-DiagnosticResult Pass "Approved and online; last heartbeat $when.$version"
        }
    }
}

$script:DiagnosticEventMax = 2000
$script:DiagnosticTwoPintPattern = '2Pint|TwoPint|DeployR|StifleR|PlatformR|iPXE|2PXE'

function Get-DiagnosticEventLogList {
    Get-WinEvent -ListLog 'TwoPintSoftware-*' -ErrorAction SilentlyContinue
}

function Get-DiagnosticWinEvent {
    param([hashtable]$Filter, [int]$MaxEvents = $script:DiagnosticEventMax)
    try { Get-WinEvent -FilterHashtable $Filter -MaxEvents $MaxEvents -ErrorAction Stop }
    catch { if ($_.FullyQualifiedErrorId -notlike 'NoMatchingEventsFound*') { throw } }
}

function Get-DiagnosticEventRule {
    param([string]$Message)
    foreach ($rule in @(
            @{ Pattern = 'Execution Timeout Expired|network-related or instance-specific|SqlException|Cannot open database|Login failed for user|error occurred using the connection to database'
                Guidance = 'SQL Server connection or query problem. Check that SQL Server is running and reachable, the database exists, and the service account has access. See Databases & certificates.' }
            @{ Pattern = 'Failed Windows authentication|logon failure|unknown user name or bad password'
                Guidance = 'Windows sign-in failed. Check the account password, lockout state, and the client address in the message.' }
            @{ Pattern = 'Heartbeat failure|actively refused|No such host is known|connection attempt failed'
                Guidance = 'Could not reach a server or service it depends on, such as the StifleR/PlatformR server. Check that the service is running and the port is reachable. See PlatformR Status.' }
            @{ Pattern = 'certificate|\bSSL\b|\bTLS\b'
                Guidance = 'Certificate or TLS binding problem. See Databases & certificates.' }
            @{ Pattern = 'UnauthorizedAccessException|Access (to the path .{1,260} )?is denied'
                Guidance = 'Permission denied. Check the service account rights on the path or resource in the message.' }
            @{ Pattern = 'FileNotFoundException|DirectoryNotFoundException|Could not find (file|a part of the path)'
                Guidance = 'A file or folder is missing. Check the content location and recent content changes.' }
            @{ Pattern = 'OutOfMemoryException|not enough space on the disk|disk is full'
                Guidance = 'The server ran low on memory or disk space. Check free space and memory use.' }
            @{ Pattern = 'TaskCanceledException|OperationCanceledException|A task was canceled|gave up waiting for its running jobs'
                Guidance = 'Usually logged while a service stops or restarts. Review it only if it also happens while the service runs normally.'; Noise = $true }
        )) {
        if ($Message -match $rule.Pattern) { return $rule }
    }
}

function Format-DiagnosticEventMessage {
    param([string]$Message)
    $text = ($Message -replace '\s+', ' ').Trim()
    if (-not $text) { return '(no message text)' }
    if ($text.Length -gt 300) { $text = $text.Substring(0, 300) + '...' }
    $text
}

function Get-DiagnosticServiceTransitions {
    param([datetime]$Start, [hashtable]$DisplayNames)
    $times = @{ '*' = [Collections.Generic.List[datetime]]::new() }
    foreach ($name in $DisplayNames.Keys) { $times[$name] = [Collections.Generic.List[datetime]]::new() }
    $filter = @{ LogName = 'System'; ProviderName = 'Service Control Manager'; Id = 7036; StartTime = $Start.AddMinutes(-5) }
    foreach ($event in @(Get-DiagnosticWinEvent $filter 10000)) {
        $display = [string]$event.Properties[0].Value
        foreach ($name in $DisplayNames.Keys) { if ($DisplayNames[$name] -eq $display) { $times[$name].Add($event.TimeCreated) } }
    }
    # EventLog 6005/6006 mark Windows startup and shutdown, which restart every service.
    $filter = @{ LogName = 'System'; ProviderName = 'EventLog'; Id = 6005, 6006; StartTime = $Start.AddMinutes(-5) }
    foreach ($event in @(Get-DiagnosticWinEvent $filter 500)) { $times['*'].Add($event.TimeCreated) }
    $times
}

function ConvertTo-DiagnosticEventCheck {
    param([string]$Category, [string]$Name, [object[]]$Events, [datetime[]]$Transitions, [string]$Status, [string]$Guidance)
    $sorted = @($Events | Sort-Object TimeCreated)
    $latest = $sorted[-1]
    $message = [string]$latest.Message
    $rule = Get-DiagnosticEventRule $message
    $count = $sorted.Count
    $nearRestart = @($sorted | Where-Object {
            $time = $_.TimeCreated
            @($Transitions | Where-Object { [Math]::Abs(($_ - $time).TotalMinutes) -le 2 }).Count
        }).Count
    if (-not $Status) {
        $Status = if ($rule.Noise -or $nearRestart -eq $count) { 'Info' }
        elseif (@($sorted | Where-Object Level -le 2).Count) { 'Fail' }
        else { 'Warning' }
    }
    if (-not $Guidance) { $Guidance = if ($rule) { $rule.Guidance } else { 'No known pattern matched. Review the full event in Event Viewer.' } }
    $errors = @($sorted | Where-Object Level -le 2).Count
    $levels = "$errors error$(if ($errors -ne 1) { 's' }), $($count - $errors) warning$(if ($count - $errors -ne 1) { 's' })"
    $when = if ($count -eq 1) { "Once at $($latest.TimeCreated.ToString('g')) ($levels)." }
    else { "$count times between $($sorted[0].TimeCreated.ToString('g')) and $($latest.TimeCreated.ToString('g')) ($levels)." }
    $restart = if ($nearRestart -eq $count) { ' All occurrences were within 2 minutes of a service stop, start, or Windows restart.' }
    elseif ($nearRestart) { " $nearRestart occurred within 2 minutes of a service stop, start, or Windows restart." }
    @{ category = $Category; name = $Name; status = $Status
        detail = "$when$restart $Guidance Source: $($latest.ProviderName). Latest: $(Format-DiagnosticEventMessage $message)" }
}

function Get-DiagnosticEventHealth {
    param($Services, [ValidateSet(1, 3, 7, 30)][int]$Days = 3, [datetime]$Now = (Get-Date))
    $start = $Now.AddDays(-$Days)
    $window = if ($Days -eq 1) { 'the last 24 hours' } else { "the last $Days days" }
    $max = $script:DiagnosticEventMax
    $sources = @(
        @{ Product = 'DeployR'; Pattern = '^TwoPintSoftware-DeployR-(?<part>Main|Logger|Audit)/'; Service = 'DeployRService' }
        @{ Product = 'iPXE Web Service'; Pattern = '^TwoPintSoftware-iPXEAnywhere\.WS-(?<part>Main|Logger|Audit)/'; Service = 'iPXEWS' }
        @{ Product = '2PXE'; Pattern = '^TwoPintSoftware-iPXEAnywhere\.2PXE-(?<part>Main|Logger|Audit)/'; Service = '2PXE' }
        # PlatformR is the upcoming name for the StifleR core services.
        @{ Product = 'StifleR'; Pattern = '^TwoPintSoftware-(StifleR|PlatformR)\.Service-(?<part>WinService|WebApi|SignalR)/'; Service = 'StifleRServer' }
    )
    $twoPintServices = @{}
    foreach ($service in $Services) {
        if ($service.Name -in $sources.Service -or $service.DisplayName -match '^2Pint') { $twoPintServices[$service.Name] = $service.DisplayName }
    }
    $transitions = Get-DiagnosticServiceTransitions $start $twoPintServices
    $allTransitions = @($transitions.Values | ForEach-Object { $_ })
    $logs = @(Get-DiagnosticEventLogList)

    foreach ($source in $sources) {
        $category = "$($source.Product) events"
        $matched = @($logs | Where-Object LogName -match $source.Pattern)
        if (-not $matched.Count) {
            @{ category = $category; name = 'Event logs'; status = 'Skipped'; detail = 'No event logs were found for this product. It may not be installed on this server.' }
            continue
        }
        $serviceTimes = @($transitions['*']) + @($transitions[$source.Service] | Where-Object { $_ })
        $issues = 0
        foreach ($log in $matched | Sort-Object LogName) {
            $null = $log.LogName -match $source.Pattern
            $part = $Matches.part
            if (-not $log.IsEnabled) {
                $issues++
                @{ category = $category; name = "$part log"; status = 'Warning'; detail = "$($log.LogName) is disabled, so these events are not recorded. Enable it in Event Viewer." }
                continue
            }
            try { $events = @(Get-DiagnosticWinEvent @{ LogName = $log.LogName; Level = 1, 2, 3; StartTime = $start } $max) }
            catch {
                $issues++
                @{ category = $category; name = "$part log"; status = 'Warning'; detail = "Could not read $($log.LogName). Review it in Event Viewer." }
                continue
            }
            if ($events.Count -ge $max) {
                @{ category = $category; name = "$part log"; status = 'Info'; detail = "Only the newest $max warnings and errors from $window were analyzed." }
            }
            foreach ($group in $events | Group-Object Id) {
                $issues++
                ConvertTo-DiagnosticEventCheck $category "$part event $($group.Name)" $group.Group $serviceTimes
            }
        }
        $display = $twoPintServices[$source.Service]
        $changes = @($transitions[$source.Service] | Where-Object { $_ -ge $start }).Count
        if ($display -and $changes) {
            $times = if ($changes -eq 1) { 'once' } else { "$changes times" }
            @{ category = $category; name = 'Service state changes'; status = 'Info'
                    detail = "$display stopped or started $times in $window. Events within 2 minutes of a state change or Windows restart are marked Info." }
        }
        if (-not $issues) {
            @{ category = $category; name = 'Recent warnings and errors'; status = 'Pass'; detail = "No warnings or errors in $($matched.Count) event logs in $window." }
        }
    }

    $category = 'Windows events'
    $groups = @{}
    $guidance = @{}
    $statuses = @{}
    try {
        $filter = @{ LogName = 'Application'; ProviderName = '.NET Runtime', 'Application Error', 'Application Hang'; Level = 1, 2, 3; StartTime = $start }
        $appEvents = @(Get-DiagnosticWinEvent $filter $max)
    }
    catch {
        $appEvents = @()
        @{ category = $category; name = 'Application log'; status = 'Warning'; detail = 'Could not read the Application log. Review it in Event Viewer.' }
    }
    foreach ($event in $appEvents) {
        $message = [string]$event.Message
        $process = if ($message -match '(?:Application:|Faulting application name:|The program)\s*(?<p>[^\s,]+?\.exe)') { $Matches.p }
        # Classify by the process or install path, not by incidental product names elsewhere in the message.
        $is2Pint = if ($process) {
            $process -match '^(TwoPint|StifleR|PlatformR|DeployR|iPXE|2PXE)' -or $message -match 'application path:[^\r\n]*\\2Pint Software\\'
        }
        else { $message -match $script:DiagnosticTwoPintPattern }
        $label = if ($process) { $process } elseif ($is2Pint) { '2Pint component' } else { 'other process' }
        $key = "$($event.ProviderName) $($event.Id) - $label"
        if (-not $groups[$key]) {
            $groups[$key] = [Collections.Generic.List[object]]::new()
            $dotNet = $event.ProviderName -eq '.NET Runtime'
            if ($is2Pint) {
                $rule = Get-DiagnosticEventRule $message
                $guidance[$key] = if ($rule) { $rule.Guidance }
                elseif ($dotNet) { '.NET error from a 2Pint component. Review the exception and the matching product log at the same time.' }
                else { 'A 2Pint process crashed or stopped responding. Review the matching product log and .NET Runtime events at the same time.' }
                if (-not $dotNet) { $statuses[$key] = 'Fail' }
            }
            else {
                $statuses[$key] = if ($dotNet) { 'Warning' } else { 'Info' }
                $guidance[$key] = if ($dotNet) { '.NET error from a process that is not part of 2Pint. Review it if that process runs on or supports this server.' }
                else { 'A process that is not part of 2Pint crashed or stopped responding.' }
            }
        }
        $groups[$key].Add($event)
    }
    $scmIds = 7000, 7001, 7009, 7011, 7022, 7023, 7024, 7031, 7032, 7034, 7043
    try { $scmEvents = @(Get-DiagnosticWinEvent @{ LogName = 'System'; ProviderName = 'Service Control Manager'; Id = $scmIds; StartTime = $start } $max) }
    catch {
        $scmEvents = @()
        @{ category = $category; name = 'System log'; status = 'Warning'; detail = 'Could not read the System log. Review it in Event Viewer.' }
    }
    foreach ($event in $scmEvents) {
        $display = [string]$event.Properties[0].Value
        if ($display -notin $twoPintServices.Values) { continue }
        $key = "Service Control Manager $($event.Id) - $display"
        if (-not $groups[$key]) {
            $groups[$key] = [Collections.Generic.List[object]]::new()
            $statuses[$key] = 'Fail'
            $guidance[$key] = switch ($event.Id) {
                { $_ -in 7031, 7034 } { 'The service stopped unexpectedly. Review the product log and .NET Runtime events at the same time.' }
                { $_ -in 7000, 7001, 7009, 7011, 7022 } { 'The service failed to start or respond in time. Check the service account, dependencies, and SQL Server availability.' }
                default { 'The service reported a service-control error. Review the product log at the same time.' }
            }
        }
        $groups[$key].Add($event)
    }
    foreach ($key in $groups.Keys) {
        ConvertTo-DiagnosticEventCheck $category $key $groups[$key] $allTransitions $statuses[$key] $guidance[$key]
    }
    if (-not $groups.Count) {
        @{ category = $category; name = '.NET, crashes, and service failures'; status = 'Pass'
            detail = "No .NET errors, application crashes or hangs, or 2Pint service failures in $window." }
    }
}

function Get-DiagnosticBootHealth {
    $category = 'x64 boot images'
    try {
        Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters ([ordered]@{ Type = 'BootImage' }) -Why 'Reads x64 Windows boot-image status and content assignments.'
        $images = @(Get-DeployRMetadata -Type BootImage -ErrorAction Stop |
            Where-Object { $_.platform -eq 'Windows' -and $_.architecture -eq 'x64' } | Sort-Object name)
    }
    catch {
        Invoke-DiagnosticCheck $category 'Boot image inventory' { New-DiagnosticResult Warning 'Boot image metadata could not be read. Reconnect to DeployR and retry.' }
        return
    }
    if (-not $images.Count) {
        Invoke-DiagnosticCheck $category 'Boot image inventory' { New-DiagnosticResult Warning 'No Windows x64 boot images were found.' }
        return
    }
    $fields = Get-CompanionBootReferenceFields
    $contentCache = @{}
    foreach ($image in $images) {
        Invoke-DiagnosticCheck $category "$($image.name): generation" {
            if ($image.status -eq 'Generated' -and $image.lastGeneratedStatus -in '', $null, 'Generated', 'Completed', 'Success', 'Succeeded') {
                return New-DiagnosticResult Pass 'DeployR reports a generated image.'
            }
            New-DiagnosticResult Warning "Image status: $($image.status); last generation: $($image.lastGeneratedStatus). Review x64 boot images and the DeployR logs."
        }
        Invoke-DiagnosticCheck $category "$($image.name): local image file" {
            $relative = [string]$image.relativePath
            if (-not $relative) { return New-DiagnosticResult Skipped 'DeployR did not report a relative image path.' }
            $root = Get-BackupContentLocation
            $path = [IO.Path]::GetFullPath((Join-Path $root $relative))
            if ([IO.Path]::IsPathRooted($relative) -or -not $path.StartsWith($root.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) {
                return New-DiagnosticResult Warning 'The reported image path is not inside the content root.'
            }
            if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return New-DiagnosticResult Fail 'The reported image file does not exist under the local content root.' }
            New-DiagnosticResult Pass ('Local image exists ({0:N1} MiB).' -f ((Get-Item -LiteralPath $path).Length / 1MB))
        }
        foreach ($field in $fields.Keys) {
            Invoke-DiagnosticCheck $category "$($image.name): $($fields[$field])" {
                $reference = [string]$image.$field
                if (-not $reference) {
                    if ($field -eq 'certificateContentItem') { return New-DiagnosticResult Warning 'No certificate content is assigned. Verify that WinPE trusts the server certificate.' }
                    return New-DiagnosticResult Skipped 'No optional content is assigned.'
                }
                $parts = $reference -split ':', 2
                $id = [guid]::Empty
                $version = 0
                if ($parts.Count -ne 2 -or -not [guid]::TryParse($parts[0], [ref]$id) -or $id -eq [guid]::Empty -or
                    -not [int]::TryParse($parts[1], [ref]$version) -or $version -lt 1) {
                    return New-DiagnosticResult Fail 'The content assignment is not a valid item and version reference.'
                }
                if (-not $contentCache.ContainsKey($id)) {
                    Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters ([ordered]@{ Type = 'ContentItem'; Id = $id.ToString() }) -Why 'Verifies the item and version assigned to a boot image.'
                    try { $contentCache[$id] = Get-DeployRMetadata -Type ContentItem -Id $id.ToString() -ErrorAction Stop }
                    catch {
                        if ((Get-HttpStatusCode $_.Exception) -ne 404) { throw }
                        $contentCache[$id] = $null
                    }
                }
                $item = $contentCache[$id]
                if (-not $item -or [string]$item.id -ne $id.ToString()) { return New-DiagnosticResult Fail 'The assigned content item was not found.' }
                if (-not $item.PSObject.Properties['versions']) { return New-DiagnosticResult Warning 'DeployR did not return versions for the assigned item.' }
                if ($item.versions.versionNo -notcontains $version) { return New-DiagnosticResult Fail "Assigned version $version was not found on '$($item.name)'." }
                New-DiagnosticResult Pass "'$($item.name)', version $version, exists."
            }
        }
    }
}
