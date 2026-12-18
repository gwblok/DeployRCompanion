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
    $fullArgs = @{
        Root = $global:fullRoot; Server = 'https://local.example'; ExpectedType = 'SQLite'
        ExpectedDetails = (Join-Path $global:fullSource 'DeployR.db'); ExpectedContentRoot = $global:fullSource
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
    Assert-True ($global:mockDeployRStops -eq 1 -and $global:mockDeployRStarts -eq 1 -and $global:mockDeployRState -eq 'Running') 'full backup restarts DeployR'
    [IO.File]::WriteAllText((Join-Path $global:fullSource "Content\$custom\payload.txt"), 'updated custom content')
    $full = New-CompanionFullBackup @fullArgs
    Assert-True ([IO.File]::ReadAllText((Join-Path $full.folder "ContentRoot\Content\$custom\payload.txt")) -eq 'updated custom content') 'subsequent Robocopy updates changed content'
    $oldTokenFolder = Join-Path $full.folder "ContentRoot\Content\$enrollmentToken"
    New-Item -ItemType Directory -Path $oldTokenFolder -Force | Out-Null
    Assert-Throws { New-CompanionFullBackup @fullArgs } 'already exists in the backup'
    Remove-Item -LiteralPath $oldTokenFolder -Force
    $logFailureArgs = $fullArgs.Clone()
    $logFailureArgs.Activity = { param($message) if ($message -like 'Restarting*') { throw 'Mock log failure' } }
    Assert-Throws { New-CompanionFullBackup @logFailureArgs } 'Mock log failure'
    Assert-True ($global:mockDeployRState -eq 'Running' -and $global:mockDeployRStarts -eq 3) 'DeployR is restarted even if activity logging fails'
    function Invoke-FullBackupRobocopy { param($Source, $Destination, $ExcludedDirectories, $ExcludedFiles, $Activity) throw 'Mock Robocopy failure.' }
    Assert-Throws { New-CompanionFullBackup @fullArgs } 'Mock Robocopy failure'
    $status = Get-Content -LiteralPath (Join-Path $full.folder 'backup-status.json') -Raw | ConvertFrom-Json
    Assert-True ($status.state -eq 'Incomplete' -and $global:mockDeployRState -eq 'Running' -and $global:mockDeployRStarts -eq 4) 'failed copy is marked incomplete and restarts DeployR'
    Assert-True (@(Get-ChildItem -LiteralPath (Join-Path $full.folder 'Database') -Filter 'DeployR-*').Count -eq 0 -and
        (Test-Path -LiteralPath (Join-Path $full.folder 'Database\DeployR.db'))) 'failed backup removes its pending database copy and keeps the last good copy'
    Write-Host 'PASS: a failed full backup removes its pending database copy'
    Write-Output 'Database backup isolated tests passed.'
}
finally {
    if (Test-Path -LiteralPath $fixture) { Remove-Item -LiteralPath $fixture -Recurse -Force }
}
