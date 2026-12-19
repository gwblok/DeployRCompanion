#Requires -Version 7.0

<#
.SYNOPSIS
    Exercises database backup safety with isolated files and mocked services.
.DESCRIPTION
    Uses a temporary SQLite database and mocked SQL and StifleR operations. No
    real product service is stopped and no production database is read or changed.
.EXAMPLE
    pwsh -NoProfile -File .\Tests\CompanionBackup.Tests.ps1
.NOTES
    Author: Copilot
    Created: 2026-12-15
    Change History:
    2026-12-18 - Verify registry-based SQL History discovery and optional inclusion.
    2026-12-18 - Verify optional content and product backups, registry exports, refreshes and failures.
    2026-12-17 - Verify editable enrollment-token content is excluded from full backups.
    2026-12-17 - Verify StifleR path expansion, built-in SQL account SIDs and pending database cleanup.
    2026-12-15 - Verify backup output, local SQL restrictions and StifleR restart behavior.
    2026-12-15 - Verify isolated full backups, built-in exclusions, changed files and service recovery.
#>

[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
. (Join-Path (Split-Path $PSScriptRoot) 'CompanionBackup.ps1')
. (Join-Path (Split-Path $PSScriptRoot) 'CompanionTransfer.ps1')
function Assert-True([bool]$Condition, [string]$Message) { if (-not $Condition) { throw "Assertion failed: $Message" } }
function Assert-Throws([scriptblock]$Block, [string]$Pattern) {
    try { & $Block; throw 'Expected failure did not occur.' }
    catch { if ($_.Exception.Message -notmatch $Pattern) { throw "Expected '$Pattern', got '$($_.Exception.Message)'." } }
}
$fixture = Join-Path $PSScriptRoot ("BackupFixtures-" + [guid]::NewGuid().ToString('N'))
try {
    New-Item -ItemType Directory -Path $fixture -ErrorAction Stop | Out-Null
    $registryName = 'CompanionBackupTest-' + [guid]::NewGuid().ToString('N')
    $registryPath = "HKCU:\Software\$registryName"
    try {
        New-Item -Path "$registryPath\Child" -Force -ErrorAction Stop | Out-Null
        New-ItemProperty -LiteralPath "$registryPath\Child" -Name 'Example' -Value 'test-value' -PropertyType String -ErrorAction Stop | Out-Null
        $registryFile = Join-Path $fixture 'registry.reg'
        Export-BackupRegistry "HKEY_CURRENT_USER\Software\$registryName" $registryFile
        $registryExport = Get-Content -LiteralPath $registryFile -Raw
        Assert-True ($registryExport -match '\\Child\]' -and $registryExport -match '"Example"="test-value"') 'registry export includes subkeys and their values'
        Assert-Throws { Export-BackupRegistry "HKEY_CURRENT_USER\Software\$registryName-missing" (Join-Path $fixture 'missing.reg') } 'Registry export failed'
    }
    finally {
        if (Test-Path -LiteralPath $registryPath) { Remove-Item -LiteralPath $registryPath -Recurse -Force }
    }
    $componentDetection = & {
        function Test-Path { param([string]$LiteralPath) return $LiteralPath -like '*iPXE Anywhere Web Service' }
        function Get-CimInstance {
            [CmdletBinding()] param([string]$ClassName)
            return [pscustomobject]@{ PathName = '"C:\Program Files\2Pint Software\2PXE\TwoPint.TwoPxe.Service.exe" --service' }
        }
        Get-BackupIpxeComponents
    }
    Assert-True ($componentDetection.twoPxeInstalled -and -not $componentDetection.twoPxeRegistry -and $componentDetection.wsRegistry) 'detects a 2PXE service even when its registry key is absent'
    $inventoryWithDetectionError = & {
        function Get-BackupDeployRSettings { return @{ type = 'SQLite'; databasePath = 'fixture.db' } }
        function Get-BackupContentLocation { return 'fixture-content' }
        function Get-Service { [CmdletBinding()] param([string]$Name) return $null }
        function Test-Path { param([string]$LiteralPath) return $false }
        function Get-CimInstance { [CmdletBinding()] param([string]$ClassName) throw 'Mock service inventory failure.' }
        Get-BackupInventory
    }
    Assert-True ($inventoryWithDetectionError.deployrType -eq 'SQLite' -and
        $inventoryWithDetectionError.ipxeComponentError -match 'Mock service inventory failure') 'iPXE detection errors are reported without blocking DeployR database inventory'
    & {
        $script:historySettings = [pscustomobject]@{ SqlHistory = 0 }
        function Get-ItemProperty { [CmdletBinding()] param([string]$LiteralPath) return $script:historySettings }
        function Get-BackupLocalSqlInstance {
            param([string]$Instance)
            if ($Instance -ne '.\SQLEXPRESS') { throw 'Only local SQL Server instances are supported.' }
            return @{ account = 'LocalSystem' }
        }
        function Get-BackupStifleRSqlDatabases {
            param([string]$Instance, [pscredential]$Credential)
            if ($Instance -ne '.\SQLEXPRESS') { throw 'Unexpected SQL instance.' }
            $script:historyQueryUser = if ($Credential) { $Credential.UserName } else { '' }
            return @('DeployR', 'CustomHistory')
        }
        Assert-True (@((Get-BackupStifleRSqlHistory).candidates).Count -eq 0) 'disabled SQL History does not require SQL discovery'
        $script:historySettings = [pscustomobject]@{ SqlHistory = 'True'; SqlHistoryDatabaseConnection = 'Data Source=.\SQLEXPRESS;database=CustomHistory;Trusted_Connection=True;Integrated Security=True' }
        $detected = Get-BackupStifleRSqlHistory
        Assert-True ($detected.candidates.Count -eq 1 -and $detected.candidates[0].database -eq 'CustomHistory') 'registry configuration identifies a custom SQL History database'
        $script:historySettings.SqlHistoryDatabaseConnection = 'Server=.\SQLEXPRESS;Database=CustomHistory;User ID=fixture;Password=test-only'
        $null = Get-BackupStifleRSqlHistory
        Assert-True ($script:historyQueryUser -eq 'fixture') 'SQL authentication from the registry is used for discovery'
        $script:historySettings.SqlHistoryDatabaseConnection = 'Server=.\SQLEXPRESS;Database=MissingHistory;Integrated Security=true'
        Assert-Throws { Get-BackupStifleRSqlHistory } 'not found or is not accessible'
        $script:historySettings.SqlHistoryDatabaseConnection = 'Server=remote.invalid;Database=CustomHistory;Integrated Security=true'
        Assert-Throws { Get-BackupStifleRSqlHistory } 'Only local SQL Server instances'
        $script:historySettings.SqlHistoryDatabaseConnection = 'invalid connection string'
        Assert-Throws { Get-BackupStifleRSqlHistory } 'connection string is invalid'
        $script:historySettings.SqlHistory = 'unexpected'
        Assert-Throws { Get-BackupStifleRSqlHistory } 'registry setting is invalid'
    }
    Assert-Throws { Get-BackupLocalSqlInstance 'remote.invalid\SQLEXPRESS' } 'Only local SQL Server instances'
    foreach ($case in @(@('LocalSystem', 'S-1-5-18'), @('.\localsystem', 'S-1-5-18'), @('NT AUTHORITY\LocalService', 'S-1-5-19'), @('NetworkService', 'S-1-5-20'))) {
        Assert-True ((ConvertTo-BackupAccountSid $case[0]) -eq $case[1]) "$($case[0]) maps to $($case[1])"
    }
    Write-Host 'PASS: built-in SQL service accounts such as LocalSystem map to well-known SIDs'

    $env:COMPANION_BACKUP_TEST_ROOT = Join-Path $fixture 'stifler-expanded'
    foreach ($name in @('History', 'Main', 'NewLocations')) {
        New-Item -ItemType Directory -Path (Join-Path $env:COMPANION_BACKUP_TEST_ROOT $name) -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $env:COMPANION_BACKUP_TEST_ROOT "$name\$name.edb") -Value 'test database'
    }
    $stiflerDatabases = & {
        function Test-Path { param([string]$LiteralPath, $PathType) if ($LiteralPath -like 'HKLM:*') { return $true } Microsoft.PowerShell.Management\Test-Path -LiteralPath $LiteralPath -PathType $PathType }
        function Get-ItemProperty {
            param([string]$LiteralPath)
            return [pscustomobject]@{
                HistoryDatabasePath = '%COMPANION_BACKUP_TEST_ROOT%\History'; MainDatabasePath = '%COMPANION_BACKUP_TEST_ROOT%\Main'
                NewLocationDatabasePath = '%COMPANION_BACKUP_TEST_ROOT%\NewLocations'; LocationDatabasePath = '%COMPANION_BACKUP_TEST_ROOT%\Locations'
            }
        }
        @(Get-BackupStifleRDatabases)
    }
    Assert-True ($stiflerDatabases.Count -eq 3 -and $stiflerDatabases[0].file -eq (Join-Path $env:COMPANION_BACKUP_TEST_ROOT 'History\History.edb')) 'StifleR registry paths with environment variables are expanded'
    Remove-Item Env:\COMPANION_BACKUP_TEST_ROOT
    Write-Host 'PASS: StifleR database paths such as %programdata%\... are expanded'

    $library = Join-Path $env:ProgramFiles '2Pint Software\DeployR\WebServer'
    $native = Join-Path $library 'runtimes\win-x64\native'
    $oldPath = $env:PATH
    try {
        $env:PATH = "$native;$oldPath"
        foreach ($file in @('SQLitePCLRaw.core.dll', 'SQLitePCLRaw.provider.e_sqlite3.dll', 'SQLitePCLRaw.batteries_v2.dll', 'Microsoft.Data.Sqlite.dll')) {
            Add-Type -Path (Join-Path $library $file) -ErrorAction Stop
        }
        [SQLitePCL.Batteries_V2]::Init()
        $source = Join-Path $fixture 'source.db'
        $builder = [Microsoft.Data.Sqlite.SqliteConnectionStringBuilder]::new()
        $builder.DataSource = $source
        $builder.Pooling = $false
        $db = [Microsoft.Data.Sqlite.SqliteConnection]::new($builder.ToString())
        try {
            $db.Open()
            $command = $db.CreateCommand()
            $command.CommandText = 'CREATE TABLE sample (value INTEGER); INSERT INTO sample VALUES (42);'
            [void]$command.ExecuteNonQuery()
            $command.Dispose()
            $copy = Join-Path $fixture 'online-copy.db'
            Invoke-BackupSQLite $source $copy
            $copyBuilder = [Microsoft.Data.Sqlite.SqliteConnectionStringBuilder]::new()
            $copyBuilder.DataSource = $copy
            $copyBuilder.Pooling = $false
            $copyDb = [Microsoft.Data.Sqlite.SqliteConnection]::new($copyBuilder.ToString())
            try {
                $copyDb.Open()
                $check = $copyDb.CreateCommand()
                $check.CommandText = 'SELECT value FROM sample;'
                Assert-True ($check.ExecuteScalar() -eq 42) 'online SQLite copy includes committed data while the source is open'
                $check.Dispose()
            }
            finally { $copyDb.Dispose() }
        }
        finally { $db.Dispose() }
    }
    finally { $env:PATH = $oldPath }

    if (Get-Module -ListAvailable -Name SqlServer) {
        Import-Module SqlServer -ErrorAction Stop
        $global:mockSqlBackup = $null
        $global:mockSqlVerify = $null
        $global:mockSqlNames = @('iPXEAnywhere')
        function Backup-SqlDatabase {
            [CmdletBinding()] param($ServerInstance, $Database, $BackupFile, $StatementTimeout, [switch]$CopyOnly, [switch]$Checksum, [switch]$TrustServerCertificate, $Credential)
            $global:mockSqlBackup = @{ instance = $ServerInstance; database = $Database; copyOnly = $CopyOnly; checksum = $Checksum; timeout = $StatementTimeout }
            [IO.File]::WriteAllText($BackupFile, 'mock backup')
        }
        function Invoke-Sqlcmd {
            [CmdletBinding()] param($ServerInstance, $Database, $Query, $QueryTimeout, [switch]$AbortOnError, [switch]$TrustServerCertificate, $Credential)
            $global:mockSqlVerify = @{ query = $Query; abort = $AbortOnError; database = $Database }
        }
        function Get-SqlDatabase {
            [CmdletBinding()] param($ServerInstance, [switch]$TrustServerCertificate)
            return @($global:mockSqlNames | ForEach-Object { [pscustomobject]@{ Name = $_ } })
        }
        $sqlFile = Join-Path $fixture "sql's-backup.bak"
        Invoke-BackupSqlDatabase '.\SQLEXPRESS' 'fixture' $sqlFile $null
        Assert-True ($global:mockSqlBackup.copyOnly -and $global:mockSqlBackup.checksum -and $global:mockSqlBackup.database -eq 'fixture' -and $global:mockSqlBackup.timeout -eq 0) 'SQL backups are copy-only, checksummed and do not time out'
        Assert-True ($global:mockSqlVerify.abort -and $global:mockSqlVerify.database -eq 'master' -and
            $global:mockSqlVerify.query -match 'RESTORE VERIFYONLY' -and $global:mockSqlVerify.query -match "sql''s-backup") 'SQL backup verification escapes the path and checks errors'
        Assert-True (@(Get-BackupIpxeDatabases '.\SQLEXPRESS').Count -eq 1) 'one matching iPXE database is discovered'
        $global:mockSqlNames = @('iPXEAnywhere', 'iPXEAnywhere_Second')
        Assert-True (@(Get-BackupIpxeDatabases '.\SQLEXPRESS').Count -eq 2) 'multiple iPXE databases are returned for explicit selection'
        $global:mockSqlNames = @()
        Assert-Throws { Get-BackupIpxeDatabases '.\SQLEXPRESS' } 'No iPXEAnywhere database'
    }

    $global:mockBackupState = 'Running'
    $global:mockBackupStops = 0
    $global:mockBackupStarts = 0
    $global:mockBackupFailCopy = $false
    $global:mockBackupDatabasePath = Join-Path $fixture 'stifler\Main'
    New-Item -ItemType Directory -Path $global:mockBackupDatabasePath -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $global:mockBackupDatabasePath 'Main.edb') -Value 'test database'
    function Get-Service {
        [CmdletBinding()] param([string]$Name)
        if ($Name -notin @('StifleRServer', 'iPXEWS')) { throw "Unexpected service lookup: $Name" }
        $service = [pscustomobject]@{ Status = $global:mockBackupState; DependentServices = @() }
        $service | Add-Member ScriptMethod WaitForStatus { param($Status, $Timeout) if ($global:mockBackupState -ne $Status) { throw 'Mock service state mismatch.' } }
        return $service
    }
    function Stop-Service {
        [CmdletBinding()] param([string]$Name)
        if ($Name -ne 'StifleRServer') { throw 'Unexpected service stop.' }
        $global:mockBackupStops++
        $global:mockBackupState = 'Stopped'
    }
    function Start-Service {
        [CmdletBinding()] param([string]$Name)
        if ($Name -ne 'StifleRServer') { throw 'Unexpected service start.' }
        $global:mockBackupStarts++
        $global:mockBackupState = 'Running'
    }
    function Copy-Item {
        [CmdletBinding()] param([string]$LiteralPath, [string]$Destination, [switch]$Recurse)
        if ($global:mockBackupFailCopy) { throw 'Mock copy failure.' }
        Microsoft.PowerShell.Management\Copy-Item -LiteralPath $LiteralPath -Destination $Destination -Recurse:$Recurse
    }
    $entries = @([pscustomobject]@{ name = 'Main'; folder = $global:mockBackupDatabasePath; file = (Join-Path $global:mockBackupDatabasePath 'Main.edb') })
    $destination = Join-Path $fixture 'stifler-backup'
    New-Item -ItemType Directory -Path $destination | Out-Null
    Invoke-BackupStifleR $entries $destination { param($message) }
    Assert-True ((Test-Path -LiteralPath (Join-Path $destination 'Main\Main.edb')) -and $global:mockBackupStops -eq 1 -and $global:mockBackupStarts -eq 1 -and $global:mockBackupState -eq 'Running') 'offline copy stops and restarts the originally running service'
    $global:mockBackupFailCopy = $true
    Assert-Throws { Invoke-BackupStifleR $entries $destination { param($message) } } 'Mock copy failure'
    Assert-True ($global:mockBackupStarts -eq 2 -and $global:mockBackupState -eq 'Running') 'service is restarted after a failed copy'
    $global:mockBackupFailCopy = $false
    New-Item -ItemType Directory -Path (Join-Path $fixture 'stifler-log-failure') | Out-Null
    Assert-Throws { Invoke-BackupStifleR $entries (Join-Path $fixture 'stifler-log-failure') { param($message) if ($message -like 'Restarting*') { throw 'Mock log failure' } } } 'Mock log failure'
    Assert-True ($global:mockBackupStarts -eq 3 -and $global:mockBackupState -eq 'Running') 'StifleR is restarted even if activity logging fails'
    $global:mockBackupState = 'Stopped'
    New-Item -ItemType Directory -Path (Join-Path $fixture 'stifler-second') | Out-Null
    Invoke-BackupStifleR $entries (Join-Path $fixture 'stifler-second') { param($message) }
    Assert-True ($global:mockBackupStarts -eq 3 -and $global:mockBackupState -eq 'Stopped') 'originally stopped service is not started'

    function Get-BackupDeployRSettings { return @{ type = 'SQLite'; databasePath = $source } }
    $messages = [System.Collections.Generic.List[string]]::new()
    $result = New-CompanionDatabaseBackup -Root (Join-Path $fixture 'backups') -ExpectedType 'SQLite' -ExpectedDetails $source -IncludeStifleR $false -IncludeIpxe $false -Activity { param($message) $messages.Add($message) }
    Assert-True ((Test-Path -LiteralPath (Join-Path $result.folder 'DeployR.db')) -and $result.deployrType -eq 'SQLite') 'confirmed backup includes an online DeployR copy'
    $acl = Get-Acl -LiteralPath $result.folder
    Assert-True $acl.AreAccessRulesProtected 'backup directory does not inherit broad parent permissions'
    Assert-Throws { New-CompanionDatabaseBackup -Root 'relative' -ExpectedType 'SQLite' -IncludeStifleR $false -IncludeIpxe $false -Activity { param($message) } } 'absolute path'
    Assert-Throws { New-CompanionDatabaseBackup -Root (Join-Path $fixture 'backups') -ExpectedType 'SQL Server' -IncludeStifleR $false -IncludeIpxe $false -Activity { param($message) } } 'database type changed'
    Assert-Throws { New-CompanionDatabaseBackup -Root (Join-Path $fixture 'backups') -ExpectedType 'SQLite' -ExpectedDetails 'different.db' -IncludeStifleR $false -IncludeIpxe $false -Activity { param($message) } } 'database location changed'
    function Get-ItemProperty {
        [CmdletBinding()] param([string]$LiteralPath)
        if ($LiteralPath -notlike '*iPXE Anywhere Web Service*') { throw 'Unexpected registry lookup.' }
        return [pscustomobject]@{ ConnectionInstance = '.\CURRENT' }
    }
    function Get-BackupLocalSqlInstance { param([string]$Instance) return @{ account = 'mock account' } }
    function Get-BackupIpxeDatabases { param([string]$Instance) return @('iPXEAnywhere', 'iPXEAnywhere35') }
    $backupArgs = @{
        Root = (Join-Path $fixture 'not-created'); ExpectedType = 'SQLite'; ExpectedDetails = $source
        IncludeStifleR = $false; IncludeIpxe = $true; IpxeInstance = '.\OLD'; IpxeDatabase = 'iPXEAnywhere'
        Activity = { param($message) }
    }
    Assert-Throws { New-CompanionDatabaseBackup @backupArgs } 'iPXE SQL instance changed'
    $backupArgs.IpxeInstance = '.\CURRENT'
    $backupArgs.IpxeDatabase = 'removed-database'
    Assert-Throws { New-CompanionDatabaseBackup @backupArgs } 'Select an available iPXE database'
    Assert-True (-not (Test-Path -LiteralPath $backupArgs.Root)) 'stale iPXE selections are rejected before creating backup files'
    $global:fullSource = Join-Path $fixture 'full-source'
    $global:fullRoot = Join-Path $fixture 'full-backups'
    $custom = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
    $builtIn = 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'
    $enrollmentToken = '00000000-0000-0000-0000-000000000007'
    foreach ($id in @($custom, $builtIn, $enrollmentToken)) {
        New-Item -ItemType Directory -Path (Join-Path $global:fullSource "Content\$id") -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $global:fullSource "Content\$id\payload.txt"), "payload $id")
    }
    [IO.File]::Copy($source, (Join-Path $global:fullSource 'DeployR.db'))
    function Get-BackupContentLocation { return $global:fullSource }
    function Get-BackupDeployRSettings { return @{ type = 'SQLite'; databasePath = (Join-Path $global:fullSource 'DeployR.db') } }
    function Get-DeployRMetadata {
        [CmdletBinding()] param([string]$Type)
        if ($Type -ne 'ContentItem') { throw 'Unexpected metadata request.' }
        return @([pscustomobject]@{ id = $custom; readOnly = $false }, [pscustomobject]@{ id = $builtIn; readOnly = $true },
            [pscustomobject]@{ id = $enrollmentToken; readOnly = $false })
    }
    $global:mockDeployRState = 'Running'
    $global:mockDeployRStops = 0
    $global:mockDeployRStarts = 0
    function Get-Service {
        [CmdletBinding()] param([string]$Name)
        if ($Name -ne 'DeployRService') { throw 'Unexpected service lookup.' }
        $service = [pscustomobject]@{ Status = $global:mockDeployRState; DependentServices = @() }
        $service | Add-Member ScriptMethod WaitForStatus { param($Status, $Timeout) if ($global:mockDeployRState -ne $Status) { throw 'Mock service state mismatch.' } }
        return $service
    }
    function Stop-Service {
        [CmdletBinding()] param([string]$Name)
        if ($Name -ne 'DeployRService') { throw 'Unexpected service stop.' }
        $global:mockDeployRStops++
        $global:mockDeployRState = 'Stopped'
    }
    function Start-Service {
        [CmdletBinding()] param([string]$Name)
        if ($Name -ne 'DeployRService') { throw 'Unexpected service start.' }
        $global:mockDeployRStarts++
        $global:mockDeployRState = 'Running'
    }
    $global:mockRegistryValue = 'first export'
    $global:mockRegistryFailure = $false
    function Export-BackupRegistry {
        param([string]$Key, [string]$Destination)
        if ($Key -notin @('HKEY_LOCAL_MACHINE\SOFTWARE\2Pint Software\DeployR',
            'HKEY_LOCAL_MACHINE\SOFTWARE\2Pint Software\StifleR', 'HKEY_LOCAL_MACHINE\SOFTWARE\2Pint Software\2PXE',
            'HKEY_LOCAL_MACHINE\SOFTWARE\2Pint Software\iPXE Anywhere Web Service')) { throw 'Unexpected registry key.' }
        [IO.File]::WriteAllText($Destination, $(if ($Key -like '*\DeployR') { $global:mockRegistryValue } else { $Key }))
        if ($global:mockRegistryFailure) { throw 'Mock registry export failure.' }
    }
    $fullArgs = @{
        Root = $global:fullRoot; Server = 'https://local.example'; ExpectedType = 'SQLite'
        ExpectedDetails = (Join-Path $global:fullSource 'DeployR.db'); ExpectedContentRoot = $global:fullSource; IncludeContent = $true
        Activity = { param($message) }
    }
    $unknown = Join-Path $global:fullSource 'Content\cccccccc-cccc-cccc-cccc-cccccccccccc'
    New-Item -ItemType Directory -Path $unknown | Out-Null
    Assert-Throws { New-CompanionFullBackup @fullArgs } 'not in DeployR metadata'
    Assert-True ($global:mockDeployRStops -eq 0) 'unknown content aborts before stopping DeployR'
    Remove-Item -LiteralPath $unknown -Force
    $overlapArgs = $fullArgs.Clone()
    $overlapArgs.Root = $global:fullSource
    Assert-Throws { New-CompanionFullBackup @overlapArgs } 'cannot be inside or contain'
    Assert-True ($global:mockDeployRStops -eq 0) 'an overlapping destination aborts before stopping DeployR'
    $full = New-CompanionFullBackup @fullArgs
    Assert-True (Test-Path -LiteralPath (Join-Path $full.folder "ContentRoot\Content\$custom\payload.txt")) 'full backup includes custom content'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $full.folder "ContentRoot\Content\$builtIn"))) 'full backup excludes built-in content'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $full.folder "ContentRoot\Content\$enrollmentToken"))) 'full backup excludes editable enrollment-token content'
    Assert-True ((Test-Path -LiteralPath (Join-Path $full.folder 'Database\DeployR.db')) -and
        -not (Test-Path -LiteralPath (Join-Path $full.folder 'ContentRoot\DeployR.db'))) 'database is copied separately rather than as a live content file'
    Assert-True ([IO.File]::ReadAllText((Join-Path $full.folder 'DeployR-Registry.reg')) -eq 'first export') 'full backup includes the DeployR registry export'
    Assert-True ($global:mockDeployRStops -eq 1 -and $global:mockDeployRStarts -eq 1 -and $global:mockDeployRState -eq 'Running') 'full backup restarts DeployR'
    [IO.File]::WriteAllText((Join-Path $global:fullSource "Content\$custom\payload.txt"), 'updated custom content')
    $global:mockRegistryValue = 'updated export'
    $full = New-CompanionFullBackup @fullArgs
    Assert-True ([IO.File]::ReadAllText((Join-Path $full.folder "ContentRoot\Content\$custom\payload.txt")) -eq 'updated custom content') 'subsequent Robocopy updates changed content'
    Assert-True ([IO.File]::ReadAllText((Join-Path $full.folder 'DeployR-Registry.reg')) -eq 'updated export') 'subsequent backup replaces the registry export'
    $oldTokenFolder = Join-Path $full.folder "ContentRoot\Content\$enrollmentToken"
    New-Item -ItemType Directory -Path $oldTokenFolder -Force | Out-Null
    Assert-Throws { New-CompanionFullBackup @fullArgs } 'already exists in the backup'
    Remove-Item -LiteralPath $oldTokenFolder -Force
    $logFailureArgs = $fullArgs.Clone()
    $logFailureArgs.Activity = { param($message) if ($message -like 'Restarting*') { throw 'Mock log failure' } }
    Assert-Throws { New-CompanionFullBackup @logFailureArgs } 'Mock log failure'
    Assert-True ($global:mockDeployRState -eq 'Running' -and $global:mockDeployRStarts -eq 3) 'DeployR is restarted even if activity logging fails'
    $global:mockRegistryFailure = $true
    Assert-Throws { New-CompanionFullBackup @fullArgs } 'Mock registry export failure'
    $status = Get-Content -LiteralPath (Join-Path $full.folder 'backup-status.json') -Raw | ConvertFrom-Json
    Assert-True ($status.state -eq 'Incomplete' -and $global:mockDeployRState -eq 'Running') 'failed registry export marks the backup incomplete and restarts DeployR'
    Assert-True ([IO.File]::ReadAllText((Join-Path $full.folder 'DeployR-Registry.reg')) -eq 'updated export' -and
        @(Get-ChildItem -LiteralPath $full.folder -Filter 'DeployR-Registry-*.reg').Count -eq 0) 'failed registry export preserves the previous export and removes its pending file'
    $global:mockRegistryFailure = $false
    $realRobocopy = ${function:Invoke-FullBackupRobocopy}
    function Invoke-FullBackupRobocopy { param($Source, $Destination, $ExcludedDirectories, $ExcludedFiles, $Activity) throw 'Mock Robocopy failure.' }
    Assert-Throws { New-CompanionFullBackup @fullArgs } 'Mock Robocopy failure'
    $status = Get-Content -LiteralPath (Join-Path $full.folder 'backup-status.json') -Raw | ConvertFrom-Json
    Assert-True ($status.state -eq 'Incomplete' -and $global:mockDeployRState -eq 'Running' -and $global:mockDeployRStarts -eq 5) 'failed copy is marked incomplete and restarts DeployR'
    Assert-True (@(Get-ChildItem -LiteralPath (Join-Path $full.folder 'Database') -Filter 'DeployR-*').Count -eq 0 -and
        (Test-Path -LiteralPath (Join-Path $full.folder 'Database\DeployR.db'))) 'failed backup removes its pending database copy and keeps the last good copy'
    Write-Host 'PASS: a failed full backup removes its pending database copy'

    Set-Item Function:\Invoke-FullBackupRobocopy $realRobocopy
    $noContentArgs = $fullArgs.Clone()
    [void]$noContentArgs.Remove('IncludeContent')
    $noContentArgs.Root = Join-Path $fixture 'no-content'
    function Get-DeployRMetadata { throw 'Content metadata must not be read.' }
    $noContent = New-CompanionFullBackup @noContentArgs
    $status = Get-Content -LiteralPath (Join-Path $noContent.folder 'backup-status.json') -Raw | ConvertFrom-Json
    Assert-True ($status.state -eq 'Complete' -and -not $status.contentIncluded -and
        (Test-Path -LiteralPath (Join-Path $noContent.folder 'DeployR-Registry.reg')) -and
        (Test-Path -LiteralPath (Join-Path $noContent.folder 'Database\DeployR.db')) -and
        -not (Test-Path -LiteralPath (Join-Path $noContent.folder 'ContentRoot'))) 'registry and database backup skips content and metadata'
    $noContentArgs.Root = $global:fullRoot
    [IO.File]::WriteAllText((Join-Path $global:fullSource "Content\$custom\payload.txt"), 'not copied')
    $noContent = New-CompanionFullBackup @noContentArgs
    $status = Get-Content -LiteralPath (Join-Path $noContent.folder 'backup-status.json') -Raw | ConvertFrom-Json
    Assert-True (-not $status.contentIncluded -and
        [IO.File]::ReadAllText((Join-Path $noContent.folder "ContentRoot\Content\$custom\payload.txt")) -eq 'updated custom content') 'excluding content leaves an older copy unchanged and marks it excluded'
    $noContentArgs.Root = Join-Path $fixture 'no-content'

    function Test-Path {
        [CmdletBinding()] param([string]$LiteralPath, $PathType)
        if ($LiteralPath -eq 'HKLM:\SOFTWARE\2Pint Software\StifleR') { return $true }
        if ($PSBoundParameters.ContainsKey('PathType')) { return Microsoft.PowerShell.Management\Test-Path -LiteralPath $LiteralPath -PathType $PathType }
        return Microsoft.PowerShell.Management\Test-Path -LiteralPath $LiteralPath
    }
    function Get-Service {
        [CmdletBinding()] param([string]$Name)
        if ($Name -in @('StifleRServer', 'iPXEWS')) { return [pscustomobject]@{ Status = 'Running' } }
        if ($Name -ne 'DeployRService') { throw 'Unexpected service lookup.' }
        $service = [pscustomobject]@{ Status = $global:mockDeployRState; DependentServices = @() }
        $service | Add-Member ScriptMethod WaitForStatus { param($Status, $Timeout) if ($global:mockDeployRState -ne $Status) { throw 'Mock service state mismatch.' } }
        return $service
    }
    function Get-BackupIpxeComponents { return @{ twoPxeInstalled = $true; twoPxeRegistry = $true; wsRegistry = $true } }
    function Get-BackupLocalSqlInstance { param([string]$Instance) return @{ account = 'NT AUTHORITY\LocalService' } }
    $global:mockHistoryChecks = 0
    function Get-BackupStifleRSqlSettings {
        $global:mockHistoryChecks++
        return @{ enabled = $true; instance = '.\HISTORY'; database = 'StifleRHistory'; credential = $null }
    }
    function Get-BackupStifleRSqlDatabases { param($Instance, $Credential) return @('StifleRHistory') }
    function Get-BackupStifleRDatabases { return @([pscustomobject]@{ name = 'Main' }) }
    function Get-Module { [CmdletBinding()] param([switch]$ListAvailable, [string]$Name) return [pscustomobject]@{ Name = $Name } }
    function Invoke-BackupStifleR {
        param($Databases, $Destination, $Activity)
        New-Item -ItemType Directory -Path (Join-Path $Destination 'Main') | Out-Null
        [IO.File]::WriteAllText((Join-Path $Destination 'Main\Main.edb'), 'ese')
    }
    $global:mockSqlFailure = $false
    function Invoke-BackupSqlDatabase {
        param($Instance, $Database, $Destination, $Credential)
        if ($global:mockSqlFailure) { throw 'Mock additional SQL failure.' }
        [IO.File]::WriteAllText($Destination, "$Instance|$Database")
    }
    $productArgs = $noContentArgs.Clone()
    $productArgs.IncludeStifleR = $true
    $productArgs.ExpectedStifleRServer = $true
    $productArgs.IncludeStifleRSqlHistory = $true
    $productArgs.StifleRSqlInstance = '.\HISTORY'
    $productArgs.StifleRSqlDatabase = 'StifleRHistory'
    $productArgs.IncludeIpxe = $true
    $productArgs.ExpectedIpxeWs = $true
    $productArgs.ExpectedTwoPxe = $true
    $productArgs.IpxeInstance = '.\CURRENT'
    $productArgs.IpxeDatabase = 'iPXEAnywhere35'
    $products = New-CompanionFullBackup @productArgs
    $status = Get-Content -LiteralPath (Join-Path $products.folder 'backup-status.json') -Raw | ConvertFrom-Json
    $productFolder = Join-Path $products.folder $status.additionalProductsFolder
    Assert-True ($status.state -eq 'Complete' -and $status.stifler -and $status.ipxe -and
        (Test-Path -LiteralPath (Join-Path $productFolder 'StifleR\StifleR.reg')) -and
        (Test-Path -LiteralPath (Join-Path $productFolder 'StifleR\Databases\Main\Main.edb')) -and
        ([IO.File]::ReadAllText((Join-Path $productFolder 'StifleR\SQLHistory\StifleR.bak')) -eq '.\HISTORY|StifleRHistory') -and
        (Test-Path -LiteralPath (Join-Path $productFolder 'iPXE\2PXE.reg')) -and
        (Test-Path -LiteralPath (Join-Path $productFolder 'iPXE\iPXEAnywhereWS.reg')) -and
        ([IO.File]::ReadAllText((Join-Path $productFolder 'iPXE\Database\iPXEAnywhere.bak')) -eq '.\CURRENT|iPXEAnywhere35')) 'selected StifleR and iPXE registry and databases are backed up'
    $staleArgs = $productArgs.Clone()
    $staleArgs.IpxeDatabase = 'missing'
    Assert-Throws { New-CompanionFullBackup @staleArgs } 'Select an available iPXE database'
    $staleArgs = $productArgs.Clone()
    $staleArgs.StifleRSqlDatabase = ''
    Assert-Throws { New-CompanionFullBackup @staleArgs } 'Select a detected StifleR SQL History database'
    $staleArgs = $productArgs.Clone()
    $staleArgs.StifleRSqlInstance = '.\OTHER'
    Assert-Throws { New-CompanionFullBackup @staleArgs } 'configuration changed since detection'
    $withoutHistory = $productArgs.Clone()
    $withoutHistory.IncludeStifleRSqlHistory = $false
    $checksBefore = $global:mockHistoryChecks
    $withoutHistoryResult = New-CompanionFullBackup @withoutHistory
    $withoutHistoryStatus = Get-Content -LiteralPath (Join-Path $withoutHistoryResult.folder 'backup-status.json') -Raw | ConvertFrom-Json
    Assert-True ($withoutHistoryStatus.state -eq 'Complete' -and -not $withoutHistoryStatus.stiflerSqlHistory -and
        $global:mockHistoryChecks -eq $checksBefore -and
        -not (Test-Path -LiteralPath (Join-Path $withoutHistoryResult.folder "$($withoutHistoryStatus.additionalProductsFolder)\StifleR\SQLHistory"))) 'StifleR ESE backup succeeds without SQL History or SQL discovery'
    $global:mockSqlFailure = $true
    Assert-Throws { New-CompanionFullBackup @productArgs } 'Mock additional SQL failure'
    $status = Get-Content -LiteralPath (Join-Path $products.folder 'backup-status.json') -Raw | ConvertFrom-Json
    Assert-True ($status.state -eq 'Incomplete' -and $global:mockDeployRState -eq 'Running' -and
        (Test-Path -LiteralPath (Join-Path $productFolder 'StifleR\SQLHistory\StifleR.bak'))) 'product failure marks backup incomplete, restarts DeployR and retains prior products'
    $global:mockSqlFailure = $false
    function Get-Service {
        [CmdletBinding()] param([string]$Name)
        if ($Name -eq 'iPXEWS') { return $null }
        if ($Name -ne 'DeployRService') { throw 'Unexpected service lookup.' }
        $service = [pscustomobject]@{ Status = $global:mockDeployRState; DependentServices = @() }
        $service | Add-Member ScriptMethod WaitForStatus { param($Status, $Timeout) if ($global:mockDeployRState -ne $Status) { throw 'Mock service state mismatch.' } }
        return $service
    }
    function Get-BackupIpxeComponents { return @{ twoPxeInstalled = $true; twoPxeRegistry = $true; wsRegistry = $false } }
    $twoPxeArgs = $noContentArgs.Clone()
    $twoPxeArgs.IncludeIpxe = $true
    $twoPxeArgs.ExpectedTwoPxe = $true
    $twoPxe = New-CompanionFullBackup @twoPxeArgs
    $status = Get-Content -LiteralPath (Join-Path $twoPxe.folder 'backup-status.json') -Raw | ConvertFrom-Json
    Assert-True ($status.state -eq 'Complete' -and
        (Test-Path -LiteralPath (Join-Path $twoPxe.folder "$($status.additionalProductsFolder)\iPXE\2PXE.reg")) -and
        -not (Test-Path -LiteralPath (Join-Path $twoPxe.folder "$($status.additionalProductsFolder)\iPXE\Database"))) '2PXE-only backup does not require a Web Service database'
    $stiflerOnlyArgs = $noContentArgs.Clone()
    $stiflerOnlyArgs.IncludeStifleR = $true
    function Get-Service {
        [CmdletBinding()] param([string]$Name)
        if ($Name -eq 'StifleRServer') { return $null }
        if ($Name -ne 'DeployRService') { throw 'Unexpected service lookup.' }
        $service = [pscustomobject]@{ Status = $global:mockDeployRState; DependentServices = @() }
        $service | Add-Member ScriptMethod WaitForStatus { param($Status, $Timeout) if ($global:mockDeployRState -ne $Status) { throw 'Mock service state mismatch.' } }
        return $service
    }
    $registryOnly = New-CompanionFullBackup @stiflerOnlyArgs
    $status = Get-Content -LiteralPath (Join-Path $registryOnly.folder 'backup-status.json') -Raw | ConvertFrom-Json
    Assert-True ($status.state -eq 'Complete' -and
        (Test-Path -LiteralPath (Join-Path $registryOnly.folder "$($status.additionalProductsFolder)\StifleR\StifleR.reg")) -and
        -not (Test-Path -LiteralPath (Join-Path $registryOnly.folder "$($status.additionalProductsFolder)\StifleR\SQLHistory"))) 'StifleR subcomponents without Server are backed up as registry only'
    Write-Host 'PASS: optional content and product backups'
    Write-Output 'Database backup isolated tests passed.'
}
finally {
    if (Test-Path -LiteralPath $fixture) { Remove-Item -LiteralPath $fixture -Recurse -Force }
}
