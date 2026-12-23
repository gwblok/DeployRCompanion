Write-Host "Copy files (Robocopy)"

Import-Module DeployR.Utility

$ErrorActionPreference = "Stop"

# Robocopy exit codes: 0-7 mean success, 8 and above mean something failed
$exitCodes = @{
	0  = "Nothing to copy, destination already matches"
	1  = "Files copied"
	2  = "Nothing copied, destination has extra files (left alone)"
	3  = "Files copied, destination has extra files (left alone)"
	4  = "Nothing copied, mismatched files or folders found"
	5  = "Files copied, mismatched files or folders found"
	6  = "Nothing copied, extra and mismatched files found"
	7  = "Files copied, extra and mismatched files found"
	8  = "Some files or folders could not be copied"
	16 = "Fatal error, nothing copied (bad path or access denied)"
}

# Environment variables (%ProgramData%) first, then DeployR variables, which would blank names they don't know;
# Resolve-DeployRVariables won't take an empty string, and blank options are allowed
function Resolve-Option($value) {
	if ([string]::IsNullOrWhiteSpace($value)) {
		return ""
	}
	$value = [System.Environment]::ExpandEnvironmentVariables($value)
	return Resolve-DeployRVariables $value
}

# Split a list on spaces, keeping "quoted values" together
function Split-Arguments($text) {
	$items = New-Object -TypeName 'System.Collections.Generic.List[System.String]'
	foreach ($match in [regex]::Matches($text, '"[^"]*"|\S+')) {
		$items.Add($match.Value.Trim('"'))
	}
	return ,$items
}

# Robocopy reads a trailing \ before a closing quote as an escaped quote, so drop it ("C:\" becomes "C:\.")
function Get-RobocopyPath($path) {
	$path = $path.Trim().Trim('"').TrimEnd("\")
	if ($path -match "^[A-Za-z]:$") {
		$path = "$path\."
	}
	return $path
}

# Source: the source folder when one is set, otherwise the folder DeployR downloaded the attached content item to
$source = Get-RobocopyPath (Resolve-Option ${TSEnv:RobocopySource})
$contentFolder = ${TSEnv:_Content-RobocopyContent}
$contentName = ""
if (-not [string]::IsNullOrWhiteSpace(${TSEnv:_ContentMetadata-RobocopyContent})) {
	$contentName = (${TSEnv:_ContentMetadata-RobocopyContent} | ConvertFrom-Json).name
}
if ([string]::IsNullOrWhiteSpace($source)) {
	if ([string]::IsNullOrWhiteSpace($contentFolder)) {
		throw "Set a source folder or attach a content item."
	}
	$source = Get-RobocopyPath $contentFolder
	Write-Host "Copying the content item '$contentName'"
} elseif (-not [string]::IsNullOrWhiteSpace($contentFolder)) {
	Write-Warning "Both a source folder and a content item are set, copying from the source folder"
	$contentName = ""
}

$destinationOption = ${TSEnv:RobocopyDestination}
$destination = Get-RobocopyPath (Resolve-Option $destinationOption)
if ([string]::IsNullOrWhiteSpace($destination)) {
	if ([string]::IsNullOrWhiteSpace($destinationOption)) {
		throw "No destination folder set."
	}
	throw "Destination folder '$destinationOption' resolved to nothing."
}

# In Windows PE, %SystemDrive% is the RAM disk (X:), which is gone after the reboot
if ((Test-Path -Path "HKLM:\SYSTEM\CurrentControlSet\Control\MiniNT") -and $destination -like "$env:SystemDrive*") {
	Write-Warning "Destination $destination is on the Windows PE drive, which is gone after the reboot. Use %OSDTargetSystemDrive% for the OS drive."
}
if (-not (Test-Path -Path $source -PathType Container)) {
	throw "Source folder '$source' does not exist."
}

$masks = Split-Arguments (Resolve-Option ${TSEnv:RobocopyMasks})
if ($masks.Count -eq 0) {
	$masks.Add("*.*")
}
$extraOptions = Split-Arguments (Resolve-Option ${TSEnv:RobocopyOptions})

# Log to DeployR's log folder as Robocopy_<name>_<timestamp>.log
$logFolder = ${TSEnv:_DeployRLogPath}
if ([string]::IsNullOrWhiteSpace($logFolder)) {
	$logFolder = $env:TEMP
}
$logName = Resolve-Option ${TSEnv:RobocopyLogName}
if ([string]::IsNullOrWhiteSpace($logName)) {
	# The content item's name, or the source folder's name
	$logName = if ($contentName) { $contentName } else { Split-Path -Path $source -Leaf }
}
$logName = ($logName -replace "[^\w\.-]", "-").Trim("-")
if ($logName -eq "" -or $logName -eq ".") {
	$logName = "Copy"
}
$logFile = Join-Path -Path $logFolder -ChildPath "Robocopy_$($logName)_$(Get-Date -Format 'yyyyMMdd-HHmmss').log"

if (-not (Test-Path -Path $destination -PathType Container)) {
	Write-Host "Creating destination folder $destination"
	$null = New-Item -Path $destination -ItemType Directory -Force
}

# Copy everything under the source (keeping the folder structure), overwrite every matching file, never delete
# anything in the destination, skip junctions, and don't copy security (the destination keeps its own).
# The log lists only what was copied, each file with its full path: no extra destination files (/XX) and no
# folder lines (/NDL)
$arguments = New-Object -TypeName 'System.Collections.Generic.List[System.String]'
	$arguments.Add($source)
	$arguments.Add($destination)
	$arguments.AddRange($masks)
	$arguments.AddRange([string[]]("/E", "/IS", "/IT", "/COPY:DAT", "/DCOPY:DAT", "/XJ", "/XX", "/NDL", "/FP", "/R:2", "/W:5", "/NP", "/TEE", "/UNILOG:$logFile"))
	$arguments.AddRange($extraOptions)

Write-Host "Source:      $source"
if ($destinationOption.Trim() -ne $destination) {
	Write-Host "Destination: $destination (from $destinationOption)"
} else {
	Write-Host "Destination: $destination"
}
Write-Host "Masks:       $($masks -join ' ')"
Write-Host "Options:     $(($arguments | Select-Object -Skip (2 + $masks.Count)) -join ' ')"
Write-Host "Log:         $logFile"

$output = & robocopy.exe @arguments
$exitCode = $LASTEXITCODE

# Show the files copied (the first 100; the log has them all), robocopy's summary table, and any errors
$copied = $output | Where-Object { $_ -match "^\s*(New File|Newer|Older|Changed|Same|Tweaked|Modified)\s" }
foreach ($line in ($copied | Select-Object -First 100)) {
	Write-Host $line.Trim()
}
if ($copied.Count -gt 100) {
	Write-Host "... and $($copied.Count - 100) more, see the log"
}

$summaryStart = -1
for ($index = 0; $index -lt $output.Count; $index++) {
	if ($output[$index] -match "^\s*Total\s+Copied") {
		$summaryStart = $index
	}
}
if ($summaryStart -ge 0) {
	$output | Select-Object -Skip $summaryStart | Where-Object { $_.Trim() -ne "" } | ForEach-Object { Write-Host $_ }
}
$output | Where-Object { $_ -match "\bERROR \d+" } | Select-Object -First 20 | ForEach-Object { Write-Host $_ }

if ($exitCodes.ContainsKey($exitCode)) {
	$meaning = $exitCodes[$exitCode]
} elseif ($exitCode -gt 8 -and $exitCode -lt 16) {
	$meaning = "$($exitCodes[8]); $($exitCodes[$exitCode - 8])"
} else {
	$meaning = $exitCodes[16]
}
$result = "Robocopy exit code ${exitCode}: $meaning"
Add-Content -Path $logFile -Value "`r`n$result" -Encoding Unicode

if ($exitCode -ge 8) {
	throw "$result. See $logFile"
}
Write-Host $result
$global:LASTEXITCODE = 0
