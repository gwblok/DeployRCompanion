Write-Host "Partition secondary disks"

Import-Module DeployR.Utility

$ErrorActionPreference = "Stop"

$previewOnly = ${TSEnv:SecondaryPreviewOnly} -ieq "true"
$inWinPE = Test-Path "HKLM:\System\CurrentControlSet\Control\MiniNT"
if (-not $inWinPE -and -not $previewOnly) {
	throw "This step only runs in Windows PE."
}

# Drive letters.  Change them here; everything below is built from these.
$osDrive = "S:"                  # OS partition, used to find the OS disk when OSDDiskIndex isn't set
$peDrive = "X:"                  # Windows PE
$peRoot = "$peDrive\_2P"         # DeployR's working folder in Windows PE
$osLetter = $osDrive.TrimEnd(":")

# Names for the numeric MediaType and BusType values (MSFT_PhysicalDisk)
$mediaTypeNames = @{ "0" = "Unspecified"; "3" = "HDD"; "4" = "SSD"; "5" = "SCM" }
$busTypeNames = @{
	"0" = "Unknown"; "1" = "SCSI"; "2" = "ATAPI"; "3" = "ATA"; "4" = "1394"; "5" = "SSA"; "6" = "Fibre Channel"
	"7" = "USB"; "8" = "RAID"; "9" = "iSCSI"; "10" = "SAS"; "11" = "SATA"; "12" = "SD"; "13" = "MMC"; "14" = "MAX"
	"15" = "File Backed Virtual"; "16" = "Storage Spaces"; "17" = "NVMe"; "18" = "Microsoft Reserved"
}

function Get-TypeName($names, $value) {
	$text = [string]$value
	if ($names.ContainsKey($text)) {
		return $names[$text]
	}
	return $text
}

# Environment variables first, then DeployR variables (which would blank unknown names)
function Resolve-Option($value) {
	if ([string]::IsNullOrWhiteSpace($value)) {
		return ""
	}
	return Resolve-DeployRVariables ([System.Environment]::ExpandEnvironmentVariables($value.Trim()))
}

#
# The OS disk, which is never touched
#

$osDisk = Resolve-Option ${TSEnv:SecondaryOSDisk}
$osDiskSource = "the step's OS disk option"
if ([string]::IsNullOrWhiteSpace($osDisk)) {
	$osDisk = ${TSEnv:OSDDiskIndex}
	$osDiskSource = "OSDDiskIndex (set by Partition OS disk)"
}
if ([string]::IsNullOrWhiteSpace($osDisk)) {
	$osPartition = Get-Partition -DriveLetter $osLetter -ErrorAction SilentlyContinue
	if ($null -ne $osPartition) {
		$osDisk = $osPartition.DiskNumber
		$osDiskSource = "the disk holding $osDrive"
	}
}
if ([string]::IsNullOrWhiteSpace("$osDisk")) {
	throw "Unable to tell which disk is the OS disk: run Partition OS disk first, or set the OS disk option."
}
$osDisk = [int]$osDisk
Write-Host "OS disk: $osDisk, from $osDiskSource; it is left alone"

#
# The other disks
#

$selection = Resolve-Option ${TSEnv:SecondaryDisks}
$chosenNumbers = New-Object -TypeName 'System.Collections.Generic.List[System.Int32]'
if (-not [string]::IsNullOrWhiteSpace($selection) -and $selection -ine "All") {
	foreach ($part in $selection -split "[,; ]+") {
		if ($part -notmatch "^\d+$") {
			throw "Disks must be All or disk numbers such as 1,2 (got '$selection')."
		}
		$chosenNumbers.Add([int]$part)
	}
}
$exclusion = ${TSEnv:SecondaryBusTypeExclusion}
$minimumGB = [uint64]"0${TSEnv:SecondaryMinimumDiskSizeGB}"
$forceAll = ${TSEnv:SecondaryForceAll} -ieq "true"
if ($forceAll) {
	Write-Warning "Partition all disks is on: every disk below except the OS disk is wiped, whatever is on it"
}

# Why a disk may be wiped without forcing: it is blank, or a volume on it holds a Windows installation (an old OS
# disk); $null when neither, so it may hold data that matters
function Get-WipeReason($number) {
	$disk = Get-Disk -Number $number
	if ($disk.PartitionStyle -eq "RAW") {
		return "blank"
	}
	foreach ($partition in Get-Partition -DiskNumber $number -ErrorAction SilentlyContinue) {
		if (-not $partition.DriveLetter -or $partition.DriveLetter -eq [char]0) {
			continue
		}
		$drive = New-Object -TypeName 'System.IO.DriveInfo' -ArgumentList "$($partition.DriveLetter):\"
		if ($drive.IsReady -and [System.IO.Path]::IsPathRooted($drive.RootDirectory.FullName) -and
			[System.IO.Directory]::Exists([System.IO.Path]::Combine($drive.RootDirectory.FullName, "Windows", "System32"))) {
			return "holds Windows on $($partition.DriveLetter):"
		}
	}
	return $null
}

$disks = New-Object -TypeName 'System.Collections.Generic.List[System.Object]'
foreach ($physicalDisk in Get-PhysicalDisk | Sort-Object -Property { [int]$_.DeviceId }) {
	$number = [int]$physicalDisk.DeviceId
	$mediaType = Get-TypeName $mediaTypeNames $physicalDisk.MediaType
	$busType = Get-TypeName $busTypeNames $physicalDisk.BusType
	$sizeGB = [Math]::Round($physicalDisk.Size / 1GB, 2)
	$description = "Disk ${number}: $($physicalDisk.FriendlyName), $mediaType, $busType, $sizeGB GB"

	$reason = $null
	if ($number -eq $osDisk) {
		$reason = "the OS disk"
	} elseif ($chosenNumbers.Count -gt 0 -and -not $chosenNumbers.Contains($number)) {
		$reason = "not in the chosen disks"
	} elseif (-not [string]::IsNullOrWhiteSpace($exclusion) -and $busType -match $exclusion) {
		$reason = "bus type excluded"
	} elseif ($physicalDisk.Size -lt ($minimumGB * 1GB)) {
		$reason = "smaller than $minimumGB GB"
	}
	if ($null -ne $reason) {
		Write-Host "$description - skipped, $reason"
		continue
	}
	$wipeReason = Get-WipeReason $number
	if ($null -eq $wipeReason) {
		if (-not $forceAll) {
			Write-Host "$description - skipped, it has partitions and no Windows installation, so it may hold data (Partition all disks overrides this)"
			continue
		}
		$wipeReason = "Partition all disks is on"
	}
	Write-Host "$description - will be partitioned ($wipeReason)"
	$disks.Add([pscustomobject]@{ Number = $number; Description = $description })
}
if ($disks.Count -eq 0) {
	Write-Host "No other disks to format"
	$global:LASTEXITCODE = 0
	return
}

#
# Labels: DATA-##### gives DATA-00001, DATA-00002...; a mask without # gets the number added
#

$mask = Resolve-Option ${TSEnv:SecondaryLabelMask}
if ([string]::IsNullOrWhiteSpace($mask)) {
	$mask = "DATA-#####"
}
$counter = [int]"0${TSEnv:SecondaryLabelStart}"
if ($counter -lt 1) {
	$counter = 1
}
$fileSystem = ${TSEnv:SecondaryFileSystem}
if ([string]::IsNullOrWhiteSpace($fileSystem)) {
	$fileSystem = "NTFS"
}
$maxLabel = if ($fileSystem -ieq "exFAT") { 11 } else { 32 }
$style = if (${TSEnv:SecondaryPartitionStyle} -ieq "MBR") { "mbr" } else { "gpt" }

function Get-Label($number) {
	$match = [regex]::Match($mask, "#+")
	if ($match.Success) {
		return $mask.Substring(0, $match.Index) + $number.ToString().PadLeft($match.Length, "0") + $mask.Substring($match.Index + $match.Length)
	}
	return "$mask$number"
}

# Diskpart scripts and output are kept beside Partition OS disk's, in DeployR's working folder
$workingFolder = ${TSEnv:DeployRRoot}
if ([string]::IsNullOrWhiteSpace($workingFolder)) {
	$workingFolder = $peRoot
}
$diskpartFolder = [System.IO.Path]::Combine($workingFolder, "PartitionDisks")
$diskpartEncoding = [System.Text.Encoding]::GetEncoding([System.Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage)

function Save-DiskpartFile($builder, $fileName) {
	if (-not [System.IO.Directory]::Exists($diskpartFolder)) {
		$null = [System.IO.Directory]::CreateDirectory($diskpartFolder)
	}
	$path = Join-Path -Path $diskpartFolder -ChildPath $fileName
	[System.IO.File]::WriteAllText($path, $builder.ToString(), $diskpartEncoding)
	return $path
}

$formatted = New-Object -TypeName 'System.Collections.Generic.List[System.String]'
foreach ($disk in $disks) {
	$label = Get-Label $counter
	if ($label.Length -gt $maxLabel) {
		throw "Label '$label' is longer than the $maxLabel characters $fileSystem allows."
	}
	$counter++

	$diskpart = New-Object -TypeName 'System.Text.StringBuilder'
		$null = $diskpart.AppendLine("select disk $($disk.Number)")
		$null = $diskpart.AppendLine("online disk noerr")
		$null = $diskpart.AppendLine("attributes disk clear readonly noerr")
		$null = $diskpart.AppendLine("clean")
		$null = $diskpart.AppendLine("convert $style")
		$null = $diskpart.AppendLine("create partition primary")
		$null = $diskpart.AppendLine("format quick fs=$($fileSystem.ToLower()) label=""$label""")
		$null = $diskpart.AppendLine("exit")

	Write-Host "Disk $($disk.Number): whole disk, $style, $fileSystem, label '$label'"
	if ($previewOnly) {
		foreach ($line in $diskpart.ToString().TrimEnd() -split "\r?\n") {
			Write-Host "  $line"
		}
		continue
	}

	$scriptPath = Save-DiskpartFile $diskpart "PartitionSecondaryDisk-$($disk.Number).txt"
	Write-Host "Running diskpart ($scriptPath)"
	$output = & diskpart.exe /s $scriptPath
	$exitCode = $LASTEXITCODE

	# Leave diskpart's repeated "N percent completed" and blank lines out of the step log
	$log = New-Object -TypeName 'System.Text.StringBuilder'
	foreach ($line in $output) {
		foreach ($part in "$line" -split "`r") {
			if ($part.Trim() -eq "" -or $part -match "^\s*\d+\s+percent completed") {
				continue
			}
			Write-Host $part
			$null = $log.AppendLine($part)
		}
	}
	$null = $log.AppendLine("Exit code: $exitCode")
	$null = Save-DiskpartFile $log "PartitionSecondaryDisk-$($disk.Number).log"
	if ($exitCode -ne 0) {
		throw "Diskpart failed on disk $($disk.Number), rc = $exitCode (see $diskpartFolder\PartitionSecondaryDisk-$($disk.Number).log)"
	}
	$formatted.Add("$($disk.Number)=$label")
}

if ($previewOnly) {
	Write-Host "Preview only, no disk was changed"
} else {
	$tsenv:SecondaryDisksFormatted = $formatted -join ","
	Write-Host "Formatted: $($formatted -join ', ')"
}
$global:LASTEXITCODE = 0
