#Requires -Version 7.0

<#
.SYNOPSIS
    Discovers and backs up local DeployR, StifleR and iPXE Anywhere databases.
.DESCRIPTION
    Creates an access-restricted, uniquely named backup folder. DeployR SQLite is
    backed up online through the installed SQLite library. Local SQL Server
    databases use copy-only, checksummed backups and RESTORE VERIFYONLY. Optional
    StifleR ESE databases are copied only after the service has stopped; a service
    that was running is restarted in a finally block. The caller must confirm the
    interruption and must not terminate the worker while a backup is running.
    No retention or automatic installation is performed.
.EXAMPLE
    # Called by CompanionWorker.ps1 after confirmation in the backup page.
    . .\CompanionBackup.ps1
.NOTES
    Author: Copilot
    Created: 2026-12-15
    Change History:
    2026-12-18 - Discover optional StifleR SQL History candidates before enabling their backup.
    2026-12-18 - Add optional DeployR content and StifleR and iPXE registry and database full backups.
    2026-12-18 - Include the DeployR registry subtree in full server backups.
    2026-12-17 - Exclude enrollment-token content even when it is marked editable.
    2026-12-17 - Expand StifleR database paths, map built-in SQL service accounts and remove a failed run's pending database copy.
    2026-12-16 - Record the backup commands for the app's PowerShell console.
    2026-12-15 - Add local database discovery and confirmed backups.
    2026-12-15 - Add offline DeployR database and incremental content backup.
#>

# Loaded here so the script also works when dot-sourced on its own; the trace is skipped when no log path is set.
if (-not (Get-Command Write-CommandTrace -ErrorAction SilentlyContinue)) { . (Join-Path $PSScriptRoot 'CompanionCommandTrace.ps1') }

function Get-BackupContentLocation {
    $settings = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\2Pint Software\DeployR\GeneralSettings' -ErrorAction Stop
    $configured = [string]$settings.ContentLocation
    $path = if ([string]::IsNullOrWhiteSpace($configured)) {
        Join-Path $env:ProgramData '2Pint Software\DeployR'
    } else { [Environment]::ExpandEnvironmentVariables($configured) }
    if (-not [IO.Path]::IsPathFullyQualified($path)) { throw "DeployR ContentLocation is not an absolute path: $path" }
    $full = [IO.Path]::GetFullPath($path)
    if ($full.Length -gt [IO.Path]::GetPathRoot($full).Length) { $full = $full.TrimEnd('\') }
    return $full
}

function Get-BackupLocalSqlInstance {
    param([string]$Instance)
    if ([string]::IsNullOrWhiteSpace($Instance)) { throw 'The SQL Server instance is not configured.' }
    $parts = $Instance.Trim() -split '\\', 2
    $hostName = $parts[0]
    $localNames = @('.', '(local)', 'localhost', $env:COMPUTERNAME)
    $fqdn = [Net.Dns]::GetHostName()
    if ($fqdn) { $localNames += $fqdn }
    if ($hostName -notin $localNames -or $parts.Count -gt 2 -or ($parts.Count -eq 2 -and $parts[1] -notmatch '^[A-Za-z0-9_]+$')) {
        throw "Only local SQL Server instances are supported; '$Instance' is not a supported local instance."
    }
    $serviceName = if ($parts.Count -eq 2) { 'MSSQL$' + $parts[1] } else { 'MSSQLSERVER' }
    $service = Get-CimInstance Win32_Service -Filter "Name='$serviceName'" -ErrorAction Stop
    if ($null -eq $service) { throw "Local SQL Server service '$serviceName' was not found." }
    if ($service.State -ne 'Running') { throw "Local SQL Server service '$serviceName' is not running." }
    return @{ instance = $Instance; account = [string]$service.StartName }
}

function Get-BackupDeployRSettings {
    $key = 'HKLM:\SOFTWARE\2Pint Software\DeployR\GeneralSettings'
    $settings = Get-ItemProperty -LiteralPath $key -ErrorAction Stop
    switch ([string]$settings.SqlConnectionBy) {
        'SQLite' {
            return @{ type = 'SQLite'; databasePath = Join-Path (Get-BackupContentLocation) 'DeployR.db' }
        }
        'ServerInstanceAndDB' {
            $connection = [string]$settings.ConnectionString
            if (-not $connection) {
                $instance = if (Get-Service -Name 'MSSQL$SQLEXPRESS' -ErrorAction SilentlyContinue) { '.\SQLEXPRESS' } else { '.' }
                $connection = "Server=$instance;Database=DeployR;Integrated Security=true;TrustServerCertificate=true"
            }
            try { $builder = [System.Data.SqlClient.SqlConnectionStringBuilder]::new($connection) }
            catch { throw 'The DeployR SQL connection string is invalid.' }
            $instance = [string]$builder['Data Source']
            $database = [string]$builder['Initial Catalog']
            if (-not $instance -or -not $database) { throw 'The DeployR SQL connection must specify its server and database.' }
            $credential = $null
            if (-not $builder.IntegratedSecurity) {
                if (-not $builder.UserID -or -not $builder.Password) { throw 'The DeployR SQL connection does not contain usable credentials.' }
                $credential = [pscredential]::new($builder.UserID, (ConvertTo-SecureString $builder.Password -AsPlainText -Force))
            }
            return @{ type = 'SQL Server'; instance = $instance; database = $database; credential = $credential }
        }
        default { throw "Unknown DeployR database type '$($settings.SqlConnectionBy)' in the registry." }
    }
}

function Get-BackupInventory {
    $deployr = Get-BackupDeployRSettings
    $stifler = Get-Service -Name 'StifleRServer' -ErrorAction SilentlyContinue
    $stiflerRegistry = Test-Path -LiteralPath 'HKLM:\SOFTWARE\2Pint Software\StifleR'
    $stiflerSqlHistory = @()
    $stiflerSqlHistoryError = ''
    if ($stifler) {
        try {
            $historyDiscovery = Get-BackupStifleRSqlHistory
            $stiflerSqlHistory = @($historyDiscovery.candidates)
            $stiflerSqlHistoryError = [string]$historyDiscovery.error
        }
        catch { $stiflerSqlHistoryError = $_.Exception.Message }
    }
    $ipxe = Get-Service -Name 'iPXEWS' -ErrorAction SilentlyContinue
    $ipxeComponentError = ''
    try { $ipxeComponents = Get-BackupIpxeComponents }
    catch {
        $ipxeComponentError = $_.Exception.Message
        $ipxeComponents = @{ twoPxeInstalled = $false; twoPxeRegistry = $false; wsRegistry = $false }
    }
    $ipxeInstance = ''
    $ipxeDatabases = @()
    $ipxeError = ''
    if ($ipxe) {
        try {
            $key = 'HKLM:\SOFTWARE\2Pint Software\iPXE Anywhere Web Service\GeneralSettings'
            if (Test-Path -LiteralPath $key) { $ipxeInstance = [string](Get-ItemProperty -LiteralPath $key -ErrorAction Stop).ConnectionInstance }
            $null = Get-BackupLocalSqlInstance $ipxeInstance
            $ipxeDatabases = @(Get-BackupIpxeDatabases $ipxeInstance)
        }
        catch { $ipxeError = $_.Exception.Message }
    }
    return @{
        deployrType = $deployr.type
        deployrDetails = if ($deployr.type -eq 'SQLite') { [string]$deployr.databasePath } else { "$($deployr.instance) | $($deployr.database)" }
        stiflerInstalled = [bool]$stifler
        stiflerRegistry = [bool]$stiflerRegistry
        stiflerSqlHistory = $stiflerSqlHistory
        stiflerSqlHistoryError = $stiflerSqlHistoryError
        ipxeInstalled = [bool]$ipxe
        ipxeRegistry = $ipxeComponents.wsRegistry
        twoPxeInstalled = $ipxeComponents.twoPxeInstalled
        twoPxeRegistry = $ipxeComponents.twoPxeRegistry
        ipxeComponentError = $ipxeComponentError
        ipxeInstance = $ipxeInstance
        ipxeDatabases = $ipxeDatabases
        ipxeError = $ipxeError
        contentRoot = Get-BackupContentLocation
    }
}

function Get-BackupStifleRSqlSettings {
    $settings = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\2Pint Software\StifleR\Server\GeneralSettings' -ErrorAction Stop
    $enabled = ([string]$settings.SqlHistory).Trim()
    if ([string]::IsNullOrWhiteSpace($enabled) -or $enabled -match '^(0|false)$') { return @{ enabled = $false } }
    if ($enabled -notmatch '^(1|true)$') { throw 'The StifleR SqlHistory registry setting is invalid.' }
    $connection = [string]$settings.SqlHistoryDatabaseConnection
    if ([string]::IsNullOrWhiteSpace($connection)) { throw 'StifleR SQL History is enabled but its connection string is missing.' }
    try { $builder = [System.Data.SqlClient.SqlConnectionStringBuilder]::new($connection) }
    catch { throw 'The StifleR SQL History connection string is invalid.' }
    $instance = [string]$builder['Data Source']
    $database = [string]$builder['Initial Catalog']
    if (-not $instance -or -not $database) { throw 'The StifleR SQL History connection must specify its SQL instance and database.' }
    $credential = $null
    if (-not $builder.IntegratedSecurity) {
        if (-not $builder.UserID -or -not $builder.Password) { throw 'The StifleR SQL History connection does not contain usable credentials.' }
        $credential = [pscredential]::new($builder.UserID, (ConvertTo-SecureString $builder.Password -AsPlainText -Force))
    }
    return @{ enabled = $true; instance = $instance; database = $database; credential = $credential }
}

function Get-BackupStifleRSqlDatabases {
    param([string]$Instance, [pscredential]$Credential)
    if (-not (Get-Module -ListAvailable -Name SqlServer)) { throw 'SQL History discovery requires the SqlServer PowerShell module.' }
    Import-Module SqlServer -ErrorAction Stop
    $parameters = @{ ServerInstance = $Instance; TrustServerCertificate = $true; ErrorAction = 'Stop' }
    if ($Credential) { $parameters.Credential = $Credential }
    return @(Get-SqlDatabase @parameters | ForEach-Object { [string]$_.Name })
}

function Get-BackupStifleRSqlHistory {
    $settings = Get-BackupStifleRSqlSettings
    if (-not $settings.enabled) { return @{ candidates = @(); error = '' } }
    $null = Get-BackupLocalSqlInstance $settings.instance
    $matches = @(Get-BackupStifleRSqlDatabases $settings.instance $settings.credential | Where-Object { $_ -ieq $settings.database })
    if ($matches.Count -ne 1) { throw 'The configured StifleR SQL History database was not found or is not accessible.' }
    return @{ candidates = @([pscustomobject]@{ instance = $settings.instance; database = $matches[0] }); error = '' }
}

function Get-BackupIpxeComponents {
    $twoPxeRegistry = Test-Path -LiteralPath 'HKLM:\SOFTWARE\2Pint Software\2PXE'
    $wsRegistry = Test-Path -LiteralPath 'HKLM:\SOFTWARE\2Pint Software\iPXE Anywhere Web Service'
    $twoPxeService = @(Get-CimInstance -ClassName Win32_Service -ErrorAction Stop | Where-Object {
        $_.PathName -match '(?i)\\(TwoPint\.TwoPxe\.Service|2Pint\.2PXE\.Service)\.exe(?:["\s]|$)'
    }).Count -gt 0
    return @{ twoPxeInstalled = [bool]($twoPxeRegistry -or $twoPxeService); twoPxeRegistry = [bool]$twoPxeRegistry; wsRegistry = [bool]$wsRegistry }
}

function Assert-FullBackupNoDirectoryLinks {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) { return }
    $entries = @(Get-Item -LiteralPath $Path -Force -ErrorAction Stop) +
        @(Get-ChildItem -LiteralPath $Path -Directory -Force -Recurse -ErrorAction Stop)
    foreach ($entry in $entries) {
        if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw "Full backup cannot traverse a directory link or junction: $($entry.FullName)"
        }
    }
}

function ConvertTo-BackupAccountSid {
    param([string]$Account)
    # Win32_Service.StartName reports built-in accounts with names NTAccount cannot translate (for example LocalSystem).
    $name = $Account.Trim() -replace '^(\.|NT AUTHORITY)\\', ''
    switch -Regex ($name) {
        '^LocalSystem$' { return 'S-1-5-18' }
        '^Local ?Service$' { return 'S-1-5-19' }
        '^Network ?Service$' { return 'S-1-5-20' }
    }
    return ([Security.Principal.NTAccount]::new($Account)).Translate([Security.Principal.SecurityIdentifier]).Value
}

function Assert-FullBackupProtection {
    param([string]$Path, [string[]]$SqlAccounts)
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent().User
    $allowed = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($sid in @($identity.Value, 'S-1-5-18', 'S-1-5-32-544')) { [void]$allowed.Add($sid) }
    foreach ($account in $SqlAccounts | Where-Object { $_ }) { [void]$allowed.Add((ConvertTo-BackupAccountSid $account)) }
    $acl = Get-Acl -LiteralPath $Path -ErrorAction Stop
    if (-not $acl.AreAccessRulesProtected -or $acl.GetOwner([Security.Principal.SecurityIdentifier]) -ne $identity) {
        throw 'The existing full backup folder has unsafe ownership or inherited permissions.'
    }
    foreach ($rule in $acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])) {
        if ($rule.IsInherited -or ($rule.AccessControlType -eq [Security.AccessControl.AccessControlType]::Allow -and -not $allowed.Contains($rule.IdentityReference.Value))) {
            throw 'The existing full backup folder has unexpected access permissions.'
        }
    }
}

function Invoke-FullBackupRobocopy {
    param([string]$Source, [string]$Destination, [string[]]$ExcludedDirectories, [string[]]$ExcludedFiles, [scriptblock]$Activity)
    $arguments = @($Source, $Destination, '/E', '/COPY:DAT', '/DCOPY:DAT', '/R:2', '/W:2', '/XJ', '/SL', '/NP')
    if ($ExcludedDirectories.Count) { $arguments += @('/XD') + $ExcludedDirectories }
    if ($ExcludedFiles.Count) { $arguments += @('/XF') + $ExcludedFiles }
    & $Activity 'Copying changed content files with Robocopy. Existing files not present at the source are retained.'
    & robocopy.exe @arguments | ForEach-Object { if ($_ -match '(?i)ERROR|FAILED') { & $Activity ([string]$_) } }
    if ($LASTEXITCODE -ge 8) { throw "Robocopy reported failure (exit code $LASTEXITCODE)." }
}

function Export-BackupRegistry {
    param([string]$Key, [string]$Destination)
    $output = @(& reg.exe export $Key $Destination /y 2>&1)
    if ($LASTEXITCODE -ne 0) { throw "Registry export failed for '$Key' (exit code $LASTEXITCODE): $($output -join ' ')" }
    if (-not (Test-Path -LiteralPath $Destination -PathType Leaf)) { throw "Registry export did not create '$Destination'." }
}

function New-CompanionFullBackup {
    param([string]$Root, [string]$Server, [string]$ExpectedType, [string]$ExpectedDetails,
        [string]$ExpectedContentRoot, [bool]$IncludeContent = $false, [bool]$IncludeStifleR, [bool]$ExpectedStifleRServer,
        [bool]$IncludeStifleRSqlHistory, [string]$StifleRSqlInstance, [string]$StifleRSqlDatabase, [bool]$IncludeIpxe,
        [bool]$ExpectedIpxeWs, [bool]$ExpectedTwoPxe, [string]$IpxeInstance, [string]$IpxeDatabase,
        [scriptblock]$Activity)
    if (-not [IO.Path]::IsPathFullyQualified($Root)) { throw 'The backup folder must be an absolute path.' }
    $contentRoot = Get-BackupContentLocation
    if ($contentRoot -ine $ExpectedContentRoot) { throw 'DeployR ContentLocation changed since detection. Refresh and review again.' }
    if ($IncludeContent -and -not (Test-Path -LiteralPath $contentRoot -PathType Container)) { throw "DeployR content root does not exist: $contentRoot" }
    $deployr = Get-BackupDeployRSettings
    $details = if ($deployr.type -eq 'SQLite') { [string]$deployr.databasePath } else { "$($deployr.instance) | $($deployr.database)" }
    if ($deployr.type -ne $ExpectedType -or $details -ine $ExpectedDetails) { throw 'DeployR database configuration changed since detection. Refresh and review again.' }
    $sqlAccounts = @()
    if ($deployr.type -eq 'SQL Server') {
        if (-not (Get-Module -ListAvailable -Name SqlServer)) { throw 'SQL backup requires the SqlServer PowerShell module. Install it separately, then retry.' }
        $sqlAccounts += (Get-BackupLocalSqlInstance $deployr.instance).account
    }
    $stiflerDatabases = @()
    $stiflerSqlAccount = ''
    $stiflerSqlCredential = $null
    if ($IncludeStifleR) {
        if (-not (Test-Path -LiteralPath 'HKLM:\SOFTWARE\2Pint Software\StifleR')) { throw 'The StifleR registry key is missing. Refresh detection.' }
        $stiflerServer = [bool](Get-Service -Name 'StifleRServer' -ErrorAction SilentlyContinue)
        if ($stiflerServer -ne $ExpectedStifleRServer) { throw 'StifleR Server installation changed since detection. Refresh and review again.' }
        if ($stiflerServer) {
            $stiflerDatabases = @(Get-BackupStifleRDatabases)
            if ($IncludeStifleRSqlHistory) {
                if ([string]::IsNullOrWhiteSpace($StifleRSqlDatabase)) { throw 'Select a detected StifleR SQL History database.' }
                $historySettings = Get-BackupStifleRSqlSettings
                if (-not $historySettings.enabled -or $historySettings.instance -ine $StifleRSqlInstance -or $historySettings.database -ine $StifleRSqlDatabase) {
                    throw 'StifleR SQL History configuration changed since detection. Refresh and review again.'
                }
                $stiflerSqlAccount = (Get-BackupLocalSqlInstance $StifleRSqlInstance).account
                $stiflerSqlCredential = $historySettings.credential
                $matches = @(Get-BackupStifleRSqlDatabases $StifleRSqlInstance $stiflerSqlCredential | Where-Object { $_ -ieq $StifleRSqlDatabase })
                if ($matches.Count -ne 1) { throw 'The selected StifleR SQL History database is no longer available. Refresh detection.' }
                $StifleRSqlDatabase = $matches[0]
            }
        }
        elseif ($IncludeStifleRSqlHistory) { throw 'StifleR SQL History cannot be selected without StifleR Server.' }
    }
    elseif ($IncludeStifleRSqlHistory) { throw 'Select StifleR before including its SQL History database.' }
    $ipxeSqlAccount = ''
    $ipxeComponents = $null
    if ($IncludeIpxe) {
        $ipxeWs = [bool](Get-Service -Name 'iPXEWS' -ErrorAction SilentlyContinue)
        $ipxeComponents = Get-BackupIpxeComponents
        if ($ipxeWs -ne $ExpectedIpxeWs -or $ipxeComponents.twoPxeInstalled -ne $ExpectedTwoPxe) { throw 'iPXE installation changed since detection. Refresh and review again.' }
        if (-not $ipxeWs -and -not $ipxeComponents.wsRegistry -and -not $ipxeComponents.twoPxeInstalled) { throw 'No iPXE component was found. Refresh detection.' }
        if (($ipxeWs -and -not $ipxeComponents.wsRegistry) -or ($ipxeComponents.twoPxeInstalled -and -not $ipxeComponents.twoPxeRegistry)) {
            throw 'An installed iPXE component has no registry configuration. Legacy file-based configuration is not supported by this backup.'
        }
        if ($ipxeWs) {
            $currentInstance = [string](Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\2Pint Software\iPXE Anywhere Web Service\GeneralSettings' -ErrorAction Stop).ConnectionInstance
            if ($currentInstance -ine $IpxeInstance) { throw 'The iPXE SQL instance changed since detection. Refresh and review again.' }
            $ipxeSqlAccount = (Get-BackupLocalSqlInstance $IpxeInstance).account
            $matches = @(Get-BackupIpxeDatabases $IpxeInstance | Where-Object { $_ -ieq $IpxeDatabase })
            if ($matches.Count -ne 1) { throw 'Select an available iPXE database and refresh detection if it has changed.' }
            $IpxeDatabase = $matches[0]
        }
    }
    $service = Get-Service -Name 'DeployRService' -ErrorAction Stop
    Write-CommandTrace -Command 'Get-Service' -Parameters ([ordered]@{ Name = 'DeployRService' }) -Assign '$service' -Why 'Checks DeployRService before the backup.'
    if ($service.Status -ne 'Running') { throw 'DeployRService must be running before the backup.' }
    $dependents = @($service.DependentServices | Where-Object Status -ne 'Stopped')
    if ($dependents.Count) { throw "Stop dependent services first: $($dependents.Name -join ', '). Companion will not force-stop them." }
    if ($IncludeContent) {
        Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters ([ordered]@{ Type = 'ContentItem' }) -Assign '$items' -Why 'Lists content so built-in (read-only) items can be left out of the content backup.'
        $items = @(Get-DeployRMetadata -Type ContentItem -ErrorAction Stop)
    }
    $known = @{}
    $builtIn = [System.Collections.Generic.List[string]]::new()
    $content = Join-Path $contentRoot 'Content'
    if ($IncludeContent) {
        foreach ($item in $items) {
            $id = [guid]::Empty
            if (-not [guid]::TryParse([string]$item.id, [ref]$id) -or $id -eq [guid]::Empty -or
                -not $item.PSObject.Properties['readOnly'] -or $item.readOnly -isnot [bool] -or $known.ContainsKey($id.ToString())) {
                throw 'DeployR returned incomplete or duplicate content metadata; built-in content cannot be identified safely.'
            }
            $known[$id.ToString()] = $true
            if ($item.readOnly -or (Test-TransferEnrollmentToken 'ContentItem' $id.ToString())) { $builtIn.Add($id.ToString()) }
        }
        if ($known.Count -eq 0) { throw 'DeployR returned no content metadata; built-in content cannot be identified safely.' }
        if (-not (Test-Path -LiteralPath $content -PathType Container)) { throw "DeployR Content folder does not exist: $content" }
        foreach ($entry in Get-ChildItem -LiteralPath $content -Directory -Force -ErrorAction Stop) {
            $id = [guid]::Empty
            if ([guid]::TryParse($entry.Name, [ref]$id) -and -not $known.ContainsKey($id.ToString())) {
                throw "Content directory $($entry.Name) is not in DeployR metadata. Resolve it before backup so built-in content is not copied."
            }
        }
    }
    $destination = Join-Path ([IO.Path]::GetFullPath($Root)) 'DeployR-Full-Backup'
    $sourcePrefix = $contentRoot.TrimEnd('\') + '\'
    $destinationPrefix = $destination.TrimEnd('\') + '\'
    if ($sourcePrefix.StartsWith($destinationPrefix, [StringComparison]::OrdinalIgnoreCase) -or
        $destinationPrefix.StartsWith($sourcePrefix, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'The full backup destination cannot be inside or contain the DeployR content root.'
    }
    if ($IncludeContent) {
        Assert-TransferNoLinks $contentRoot
        Assert-FullBackupNoDirectoryLinks $contentRoot
    }
    Assert-TransferNoLinks $destination
    $manifestPath = Join-Path $destination 'backup-status.json'
    if (Test-Path -LiteralPath $destination) {
        Assert-FullBackupProtection $destination $sqlAccounts
        if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) { throw "The destination already exists and is not a Companion full backup: $destination" }
        $previous = Get-Content -LiteralPath $manifestPath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
        if ($previous.schema -ne 1 -or $previous.server -ine $Server -or $previous.contentRoot -ine $contentRoot) {
            throw 'The existing full backup belongs to a different source. Choose another backup folder.'
        }
        Assert-FullBackupNoDirectoryLinks $destination
        foreach ($id in $builtIn) {
            if (Test-Path -LiteralPath (Join-Path $destination "ContentRoot\Content\$id")) {
                throw "A now-built-in content folder already exists in the backup: $id. Choose a clean backup folder."
            }
        }
    }
    else {
        New-Item -ItemType Directory -Path $Root -Force -ErrorAction Stop | Out-Null
        Assert-TransferNoLinks $destination
        Protect-BackupFolder $destination $sqlAccounts
    }
    $productsFolderName = if ($IncludeStifleR -or $IncludeIpxe) { 'AdditionalProducts-' + [guid]::NewGuid().ToString('N') } else { '' }
    $status = [ordered]@{
        schema = 1; server = $Server; contentRoot = $contentRoot; state = 'Incomplete'
        contentIncluded = $IncludeContent; stifler = $IncludeStifleR; stiflerSqlHistory = $IncludeStifleRSqlHistory
        ipxe = $IncludeIpxe; additionalProductsFolder = $productsFolderName
        updatedAt = [DateTimeOffset]::UtcNow.ToString('o')
    }
    $status | ConvertTo-Json | Set-Content -LiteralPath $manifestPath -Encoding utf8 -ErrorAction Stop
    $databaseFolder = Join-Path $destination 'Database'
    New-Item -ItemType Directory -Path $databaseFolder -Force -ErrorAction Stop | Out-Null
    $extension = if ($deployr.type -eq 'SQLite') { 'db' } else { 'bak' }
    $pendingDatabase = Join-Path $databaseFolder ("DeployR-{0}.{1}" -f [guid]::NewGuid().ToString('N'), $extension)
    $pendingRegistry = Join-Path $destination ("DeployR-Registry-{0}.reg" -f [guid]::NewGuid().ToString('N'))
    $excludedDirectories = @($builtIn | ForEach-Object { Join-Path $content $_ })
    $excludedFiles = if ($deployr.type -eq 'SQLite') { @($deployr.databasePath, "$($deployr.databasePath)-wal", "$($deployr.databasePath)-shm") } else { @() }
    try {
        try {
            & $Activity 'Stopping DeployRService for the full backup.'
            Stop-Service -Name 'DeployRService' -ErrorAction Stop
            (Get-Service -Name 'DeployRService' -ErrorAction Stop).WaitForStatus('Stopped', [TimeSpan]::FromMinutes(5))
            if ($IncludeContent) {
                foreach ($entry in Get-ChildItem -LiteralPath $content -Directory -Force -ErrorAction Stop) {
                    $id = [guid]::Empty
                    if ([guid]::TryParse($entry.Name, [ref]$id) -and -not $known.ContainsKey($id.ToString())) {
                        throw "Content directory $($entry.Name) appeared after metadata discovery. Refresh and retry."
                    }
                }
            }
            & $Activity "Backing up the DeployR $($deployr.type) database."
            if ($deployr.type -eq 'SQLite') { Invoke-BackupSQLite $deployr.databasePath $pendingDatabase }
            else { Invoke-BackupSqlDatabase $deployr.instance $deployr.database $pendingDatabase $deployr.credential }
            & $Activity 'Exporting the DeployR registry settings.'
            Export-BackupRegistry 'HKEY_LOCAL_MACHINE\SOFTWARE\2Pint Software\DeployR' $pendingRegistry
            if ($IncludeContent) { Invoke-FullBackupRobocopy $contentRoot (Join-Path $destination 'ContentRoot') $excludedDirectories $excludedFiles $Activity }
            if ($productsFolderName) {
                $productsFolder = Join-Path $destination $productsFolderName
                New-Item -ItemType Directory -Path $productsFolder -ErrorAction Stop | Out-Null
                if ($IncludeStifleR) {
                    $stiflerFolder = Join-Path $productsFolder 'StifleR'
                    New-Item -ItemType Directory -Path $stiflerFolder -ErrorAction Stop | Out-Null
                    & $Activity 'Exporting the StifleR registry, including subcomponents.'
                    Export-BackupRegistry 'HKEY_LOCAL_MACHINE\SOFTWARE\2Pint Software\StifleR' (Join-Path $stiflerFolder 'StifleR.reg')
                    if ($ExpectedStifleRServer) {
                        $stiflerDatabaseFolder = Join-Path $stiflerFolder 'Databases'
                        New-Item -ItemType Directory -Path $stiflerDatabaseFolder -ErrorAction Stop | Out-Null
                        Invoke-BackupStifleR $stiflerDatabases $stiflerDatabaseFolder $Activity
                        if ($IncludeStifleRSqlHistory) {
                            $stiflerSqlFolder = Join-Path $stiflerFolder 'SQLHistory'
                            Protect-BackupFolder $stiflerSqlFolder @($stiflerSqlAccount)
                            & $Activity "Backing up StifleR SQL History database $StifleRSqlDatabase."
                            Invoke-BackupSqlDatabase $StifleRSqlInstance $StifleRSqlDatabase (Join-Path $stiflerSqlFolder 'StifleR.bak') $stiflerSqlCredential
                        }
                    }
                }
                if ($IncludeIpxe) {
                    $ipxeFolder = Join-Path $productsFolder 'iPXE'
                    New-Item -ItemType Directory -Path $ipxeFolder -ErrorAction Stop | Out-Null
                    if ($ipxeComponents.twoPxeRegistry) {
                        & $Activity 'Exporting the 2PXE registry.'
                        Export-BackupRegistry 'HKEY_LOCAL_MACHINE\SOFTWARE\2Pint Software\2PXE' (Join-Path $ipxeFolder '2PXE.reg')
                    }
                    if ($ipxeComponents.wsRegistry) {
                        & $Activity 'Exporting the iPXE Anywhere Web Service registry.'
                        Export-BackupRegistry 'HKEY_LOCAL_MACHINE\SOFTWARE\2Pint Software\iPXE Anywhere Web Service' (Join-Path $ipxeFolder 'iPXEAnywhereWS.reg')
                    }
                    if ($ExpectedIpxeWs) {
                        $ipxeSqlFolder = Join-Path $ipxeFolder 'Database'
                        Protect-BackupFolder $ipxeSqlFolder @($ipxeSqlAccount)
                        & $Activity "Backing up iPXE Anywhere database $IpxeDatabase."
                        Invoke-BackupSqlDatabase $IpxeInstance $IpxeDatabase (Join-Path $ipxeSqlFolder 'iPXEAnywhere.bak') $null
                    }
                }
            }
            Move-Item -LiteralPath $pendingDatabase -Destination (Join-Path $databaseFolder "DeployR.$extension") -Force -ErrorAction Stop
            Move-Item -LiteralPath $pendingRegistry -Destination (Join-Path $destination 'DeployR-Registry.reg') -Force -ErrorAction Stop
        }
        finally {
            try {
                & $Activity 'Restarting DeployRService.'
            }
            finally {
                try {
                    $service = Get-Service -Name 'DeployRService' -ErrorAction Stop
                    if ($service.Status -ne 'Running') {
                        if ($service.Status -eq 'StopPending') { $service.WaitForStatus('Stopped', [TimeSpan]::FromMinutes(5)) }
                        Start-Service -Name 'DeployRService' -ErrorAction Stop
                        (Get-Service -Name 'DeployRService' -ErrorAction Stop).WaitForStatus('Running', [TimeSpan]::FromMinutes(5))
                    }
                }
                catch { throw "DeployRService could not be restarted; start it manually. $($_.Exception.Message)" }
            }
        }
        $status.state = 'Complete'
        $status.updatedAt = [DateTimeOffset]::UtcNow.ToString('o')
        $status | ConvertTo-Json | Set-Content -LiteralPath $manifestPath -Encoding utf8 -ErrorAction Stop
        return @{ folder = $destination; deployrType = $deployr.type; contentRoot = $contentRoot; builtInCount = $builtIn.Count }
    }
    catch {
        $message = $_.Exception.Message
        # Remove only this run's uniquely named pending files.
        if (Test-Path -LiteralPath $pendingDatabase) { Remove-Item -LiteralPath $pendingDatabase -Force -ErrorAction SilentlyContinue }
        if (Test-Path -LiteralPath $pendingRegistry) { Remove-Item -LiteralPath $pendingRegistry -Force -ErrorAction SilentlyContinue }
        throw "Full backup incomplete at '$destination'. Check backup-status.json and restart DeployRService if needed. $message"
    }
}

function Get-BackupStifleRDatabases {
    $settingsKey = 'HKLM:\SOFTWARE\2Pint Software\StifleR\Server\GeneralSettings'
    $settings = if (Test-Path -LiteralPath $settingsKey) { Get-ItemProperty -LiteralPath $settingsKey -ErrorAction Stop } else { [pscustomobject]@{} }
    $root = Join-Path $env:ProgramData '2Pint Software\StifleR\Server\Databases'
    foreach ($definition in @(
        @{ name = 'History'; property = 'HistoryDatabasePath'; required = $true }
        @{ name = 'Main'; property = 'MainDatabasePath'; required = $true }
        @{ name = 'NewLocations'; property = 'NewLocationDatabasePath'; required = $true }
        @{ name = 'Locations'; property = 'LocationDatabasePath'; required = $false }
    )) {
        $folder = [string]$settings.($definition.property)
        if (-not $folder) { $folder = Join-Path $root $definition.name }
        else {
            # Default installs store REG_SZ values such as %programdata%\2Pint Software\...
            $folder = [Environment]::ExpandEnvironmentVariables($folder)
            if (-not [IO.Path]::IsPathFullyQualified($folder)) { throw "StifleR $($definition.name) database path is not an absolute path: $folder" }
        }
        $file = Join-Path $folder "$($definition.name).edb"
        if (-not (Test-Path -LiteralPath $file -PathType Leaf)) {
            if ($definition.required) { throw "StifleR database not found: $file" }
            continue
        }
        [pscustomobject]@{ name = $definition.name; folder = $folder; file = $file }
    }
}

function Protect-BackupFolder {
    param([string]$Path, [string[]]$SqlAccounts)
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent().User
    $acl = [Security.AccessControl.DirectorySecurity]::new()
    $acl.SetAccessRuleProtection($true, $false)
    $acl.SetOwner($identity)
    $inheritance = [Security.AccessControl.InheritanceFlags]'ContainerInherit, ObjectInherit'
    $sids = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($sid in @($identity.Value, 'S-1-5-18', 'S-1-5-32-544')) { [void]$sids.Add($sid) }
    foreach ($account in $SqlAccounts | Where-Object { $_ }) { [void]$sids.Add((ConvertTo-BackupAccountSid $account)) }
    foreach ($sid in $sids) {
        $rule = [Security.AccessControl.FileSystemAccessRule]::new(
            [Security.Principal.SecurityIdentifier]::new($sid), [Security.AccessControl.FileSystemRights]::FullControl,
            $inheritance, [Security.AccessControl.PropagationFlags]::None, [Security.AccessControl.AccessControlType]::Allow)
        $acl.AddAccessRule($rule)
    }
    [IO.FileSystemAclExtensions]::CreateDirectory($acl, $Path) | Out-Null
}

function Invoke-BackupSQLite {
    param([string]$Source, [string]$Destination)
    if (-not (Test-Path -LiteralPath $Source -PathType Leaf)) { throw "DeployR SQLite database not found: $Source" }
    $library = Join-Path $env:ProgramFiles '2Pint Software\DeployR\WebServer'
    $native = Join-Path $library 'runtimes\win-x64\native'
    if (-not (Test-Path -LiteralPath (Join-Path $native 'e_sqlite3.dll') -PathType Leaf)) { throw 'The installed DeployR SQLite library was not found.' }
    Write-CommandTrace -Note 'DeployR SQLite is backed up online with the SQLite library installed beside DeployR (Microsoft.Data.Sqlite BackupDatabase), then checked with PRAGMA integrity_check. This step has no cmdlet; to repeat it by hand, stop DeployRService and copy the .db file instead.'
    $oldPath = $env:PATH
    try {
        $env:PATH = "$native;$oldPath"
        foreach ($file in @('SQLitePCLRaw.core.dll', 'SQLitePCLRaw.provider.e_sqlite3.dll', 'SQLitePCLRaw.batteries_v2.dll', 'Microsoft.Data.Sqlite.dll')) {
            Add-Type -Path (Join-Path $library $file) -ErrorAction Stop
        }
        [SQLitePCL.Batteries_V2]::Init()
        $sourceBuilder = [Microsoft.Data.Sqlite.SqliteConnectionStringBuilder]::new()
        $sourceBuilder.DataSource = $Source
        $sourceBuilder.Mode = [Microsoft.Data.Sqlite.SqliteOpenMode]::ReadOnly
        $sourceBuilder.Pooling = $false
        $destinationBuilder = [Microsoft.Data.Sqlite.SqliteConnectionStringBuilder]::new()
        $destinationBuilder.DataSource = $Destination
        $destinationBuilder.Pooling = $false
        $sourceDb = [Microsoft.Data.Sqlite.SqliteConnection]::new($sourceBuilder.ToString())
        $destinationDb = [Microsoft.Data.Sqlite.SqliteConnection]::new($destinationBuilder.ToString())
        try {
            $sourceDb.Open()
            $destinationDb.Open()
            $sourceDb.BackupDatabase($destinationDb)
            $command = $destinationDb.CreateCommand()
            try {
                $command.CommandText = 'PRAGMA integrity_check;'
                if ([string]$command.ExecuteScalar() -ne 'ok') { throw 'SQLite backup integrity check failed.' }
            }
            finally { $command.Dispose() }
        }
        finally { $sourceDb.Dispose(); $destinationDb.Dispose() }
    }
    finally { $env:PATH = $oldPath }
    if (-not (Test-Path -LiteralPath $Destination -PathType Leaf) -or (Get-Item -LiteralPath $Destination).Length -eq 0) { throw 'SQLite backup did not produce a database file.' }
}

function Invoke-BackupSqlDatabase {
    param([string]$Instance, [string]$Database, [string]$Destination, [pscredential]$Credential)
    if (-not (Get-Module -ListAvailable -Name SqlServer)) { throw 'SQL backup requires the SqlServer PowerShell module. Install it separately, then retry.' }
    Import-Module SqlServer -ErrorAction Stop
    $parameters = @{ ServerInstance = $Instance; TrustServerCertificate = $true; ErrorAction = 'Stop' }
    if ($Credential) { $parameters.Credential = $Credential }
    Write-CommandTrace -Command 'Backup-SqlDatabase' -Parameters ([ordered]@{ ServerInstance = $Instance; TrustServerCertificate = [switch]$true; Database = $Database; BackupFile = $Destination; CopyOnly = [switch]$true; Checksum = [switch]$true; StatementTimeout = 0 }) -Why 'Takes a copy-only, checksummed backup that does not disturb the normal backup chain. Add -Credential if the database needs SQL authentication.'
    Backup-SqlDatabase @parameters -Database $Database -BackupFile $Destination -CopyOnly -Checksum -StatementTimeout 0 | Out-Null
    $escaped = $Destination.Replace("'", "''")
    Write-CommandTrace -Command 'Invoke-Sqlcmd' -Parameters ([ordered]@{ ServerInstance = $Instance; TrustServerCertificate = [switch]$true; Database = 'master'; Query = "RESTORE VERIFYONLY FROM DISK = N'$escaped' WITH CHECKSUM;"; QueryTimeout = 0; AbortOnError = [switch]$true }) -Why 'Verifies the backup file can be restored without actually restoring it.'
    Invoke-Sqlcmd @parameters -Database 'master' -Query "RESTORE VERIFYONLY FROM DISK = N'$escaped' WITH CHECKSUM;" -QueryTimeout 0 -AbortOnError | Out-Null
    if (-not (Test-Path -LiteralPath $Destination -PathType Leaf) -or (Get-Item -LiteralPath $Destination).Length -eq 0) { throw "SQL backup did not produce a file accessible to Companion: $Destination" }
}

function Get-BackupIpxeDatabases {
    param([string]$Instance)
    if (-not (Get-Module -ListAvailable -Name SqlServer)) { throw 'iPXE database discovery requires the SqlServer PowerShell module.' }
    Import-Module SqlServer -ErrorAction Stop
    $databases = @(Get-SqlDatabase -ServerInstance $Instance -TrustServerCertificate -ErrorAction Stop | Where-Object { $_.Name -like 'iPXEAnywhere*' })
    if ($databases.Count -eq 0) { throw "No iPXEAnywhere database was found on $Instance." }
    return @($databases | ForEach-Object { [string]$_.Name } | Sort-Object)
}

function Invoke-BackupStifleR {
    param([object[]]$Databases, [string]$Destination, [scriptblock]$Activity)
    $service = Get-Service -Name 'StifleRServer' -ErrorAction Stop
    if ($service.Status -notin @('Running', 'Stopped')) { throw "StifleR service is $($service.Status); wait until it is running or stopped." }
    $runningDependents = @($service.DependentServices | Where-Object Status -eq 'Running')
    if ($runningDependents.Count) { throw "Stop dependent services first: $($runningDependents.Name -join ', '). Companion will not force-stop them." }
    foreach ($database in $Databases) {
        $folder = [IO.Path]::GetFullPath([string]$database.folder).TrimEnd('\') + '\'
        $target = [IO.Path]::GetFullPath($Destination).TrimEnd('\') + '\'
        if ($target.StartsWith($folder, [StringComparison]::OrdinalIgnoreCase)) { throw 'The backup destination cannot be inside a StifleR database folder.' }
        foreach ($entry in @(Get-Item -LiteralPath $database.folder -Force) + @(Get-ChildItem -LiteralPath $database.folder -Force -Recurse)) {
            if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "StifleR database folders cannot contain links: $($entry.FullName)" }
        }
    }
    $wasRunning = $service.Status -eq 'Running'
    try {
        if ($wasRunning) {
            & $Activity 'Stopping StifleR Server for its offline database backup.'
            Write-CommandTrace -Command 'Stop-Service' -Parameters ([ordered]@{ Name = 'StifleRServer' }) -Why 'The StifleR database files are only safe to copy while the service is stopped.'
            Stop-Service -Name 'StifleRServer' -ErrorAction Stop
            (Get-Service -Name 'StifleRServer' -ErrorAction Stop).WaitForStatus('Stopped', [TimeSpan]::FromMinutes(5))
        }
        foreach ($database in $Databases) {
            $target = Join-Path $Destination $database.name
            & $Activity "Copying StifleR $($database.name) database."
            Write-CommandTrace -Command 'Copy-Item' -Parameters ([ordered]@{ LiteralPath = $database.folder; Destination = $target; Recurse = [switch]$true }) -Why "Copies the $($database.name) database folder into the backup."
            Copy-Item -LiteralPath $database.folder -Destination $target -Recurse -ErrorAction Stop
            $copy = Join-Path $target "$($database.name).edb"
            if (-not (Test-Path -LiteralPath $copy -PathType Leaf) -or (Get-Item -LiteralPath $copy).Length -eq 0 -or
                (Get-Item -LiteralPath $copy).Length -ne (Get-Item -LiteralPath $database.file).Length) {
                throw "StifleR $($database.name) database copy is missing or incomplete."
            }
        }
    }
    catch {
        & $Activity "StifleR offline backup failed: $($_.Exception.Message)"
        throw
    }
    finally {
        if ($wasRunning) {
            try {
                & $Activity 'Restarting StifleR Server.'
            }
            finally {
                try {
                    $service = Get-Service -Name 'StifleRServer' -ErrorAction Stop
                    if ($service.Status -ne 'Running') {
                        if ($service.Status -eq 'StopPending') { $service.WaitForStatus('Stopped', [TimeSpan]::FromMinutes(5)) }
                        Write-CommandTrace -Command 'Start-Service' -Parameters ([ordered]@{ Name = 'StifleRServer' }) -Why 'Starts StifleR Server again after its offline backup.'
                        Start-Service -Name 'StifleRServer' -ErrorAction Stop
                        (Get-Service -Name 'StifleRServer' -ErrorAction Stop).WaitForStatus('Running', [TimeSpan]::FromMinutes(5))
                    }
                }
                catch { throw "StifleR Server could not be restarted; start it manually. $($_.Exception.Message)" }
            }
        }
    }
}

function New-CompanionDatabaseBackup {
    param([string]$Root, [string]$ExpectedType, [string]$ExpectedDetails, [bool]$IncludeStifleR, [bool]$IncludeIpxe, [string]$IpxeInstance, [string]$IpxeDatabase, [scriptblock]$Activity)
    if (-not [IO.Path]::IsPathFullyQualified($Root)) { throw 'The backup folder must be an absolute path.' }
    $deployr = Get-BackupDeployRSettings
    if ($ExpectedType -ne $deployr.type) { throw 'The DeployR database type changed since detection. Refresh the backup page and review again.' }
    $currentDetails = if ($deployr.type -eq 'SQLite') { [string]$deployr.databasePath } else { "$($deployr.instance) | $($deployr.database)" }
    if ($ExpectedDetails -ine $currentDetails) { throw 'The DeployR database location changed since detection. Refresh the backup page and review again.' }
    $sqlAccounts = @()
    if ($deployr.type -eq 'SQL Server') { $sqlAccounts += (Get-BackupLocalSqlInstance $deployr.instance).account }
    $stiflerDatabases = @()
    if ($IncludeStifleR) {
        if (-not (Get-Service -Name 'StifleRServer' -ErrorAction SilentlyContinue)) { throw 'StifleR Server is not installed.' }
        $stiflerDatabases = @(Get-BackupStifleRDatabases)
    }
    if ($IncludeIpxe) {
        if (-not (Get-Service -Name 'iPXEWS' -ErrorAction SilentlyContinue)) { throw 'iPXE Anywhere Web Service is not installed.' }
        $currentInstance = [string](Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\2Pint Software\iPXE Anywhere Web Service\GeneralSettings' -ErrorAction Stop).ConnectionInstance
        if ($currentInstance -ine $IpxeInstance) { throw 'The iPXE SQL instance changed since detection. Refresh the backup page and review again.' }
        $sqlAccounts += (Get-BackupLocalSqlInstance $IpxeInstance).account
        $matches = @(Get-BackupIpxeDatabases $IpxeInstance | Where-Object { $_ -ieq $IpxeDatabase })
        if ($matches.Count -ne 1) { throw 'Select an available iPXE database and refresh detection if it has changed.' }
        $IpxeDatabase = $matches[0]
    }
    New-Item -ItemType Directory -Path $Root -Force -ErrorAction Stop | Out-Null
    $folder = Join-Path $Root ("Backup-{0}-{1}" -f (Get-Date -Format 'yyyyMMdd-HHmmss'), [guid]::NewGuid().ToString('N'))
    try {
        Protect-BackupFolder $folder $sqlAccounts
        & $Activity "Backing up DeployR $($deployr.type) database."
        if ($deployr.type -eq 'SQLite') {
            Invoke-BackupSQLite $deployr.databasePath (Join-Path $folder 'DeployR.db')
        }
        else {
            Invoke-BackupSqlDatabase $deployr.instance $deployr.database (Join-Path $folder 'DeployR.bak') $deployr.credential
        }
        if ($IncludeIpxe) {
            & $Activity "Backing up iPXE Anywhere database $IpxeDatabase."
            Invoke-BackupSqlDatabase $IpxeInstance $IpxeDatabase (Join-Path $folder 'iPXEAnywhere.bak') $null
        }
        if ($IncludeStifleR) {
            $destination = Join-Path $folder 'StifleR'
            New-Item -ItemType Directory -Path $destination -ErrorAction Stop | Out-Null
            Invoke-BackupStifleR $stiflerDatabases $destination $Activity
        }
        & $Activity "Database backup completed at $folder."
        return @{ folder = $folder; deployrType = $deployr.type; stifler = $IncludeStifleR; ipxe = $IncludeIpxe }
    }
    catch { throw "Database backup failed. Partial files retained at $folder. $($_.Exception.Message)" }
}
