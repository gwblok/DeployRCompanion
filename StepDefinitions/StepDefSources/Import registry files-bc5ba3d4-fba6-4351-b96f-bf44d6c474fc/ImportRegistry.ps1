Write-Host "Import registry files"

Import-Module DeployR.Utility

$ErrorActionPreference = "Stop"

# Drive letters.  Change them here; everything below is built from these.
$osDrive = "S:"   # Applied OS in Windows PE, when DeployR's OSDTargetSystemDrive variable isn't set
$peRoot = "X:\_2P"

# Hives this step loads, by short name: where the file is (relative to the OS's Windows folder or the OS drive)
# and the name it is loaded under, below HKEY_LOCAL_MACHINE
$hiveFiles = @{
	SOFTWARE    = "Windows\System32\config\SOFTWARE"
	SYSTEM      = "Windows\System32\config\SYSTEM"
	DEFAULT     = "Windows\System32\config\DEFAULT"
	DEFAULTUSER = "Users\Default\NTUSER.DAT"
}
$mountPrefix = "DeployR_"

# Environment variables first, then DeployR variables (which would blank unknown names)
function Resolve-Option($value) {
	if ([string]::IsNullOrWhiteSpace($value)) {
		return ""
	}
	return Resolve-DeployRVariables ([System.Environment]::ExpandEnvironmentVariables($value.Trim()))
}

function Invoke-Reg {
	param([string[]] $Arguments)
	# reg.exe's messages on stderr are its answer (reg import even reports success there); Windows PowerShell would
	# otherwise stop on them
	$ErrorActionPreference = "Continue"
	$output = & reg.exe @Arguments 2>&1 | ForEach-Object { if ($_ -is [System.Management.Automation.ErrorRecord]) { $_.Exception.Message } else { "$_" } } | Out-String
	return [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $output.Trim() }
}

#
# Where the changes go
#

$offline = Test-Path "HKLM:\System\CurrentControlSet\Control\MiniNT"
if ($offline) {
	$targetDrive = ${TSEnv:OSDTargetSystemDrive}
	if ([string]::IsNullOrWhiteSpace($targetDrive)) {
		$targetDrive = $osDrive
	}
	$targetDrive = $targetDrive.Trim().TrimEnd("\").TrimEnd(":") + ":"
	if (-not (Test-Path -Path "$targetDrive\Windows\System32\config\SOFTWARE" -PathType Leaf)) {
		throw "No applied OS found at $targetDrive. Put this step after Apply OS."
	}
	Write-Host "Windows PE detected, importing into the applied OS at $targetDrive"
} else {
	$targetDrive = $env:SystemDrive
	Write-Host "Full OS detected, importing into this Windows (HKEY_CURRENT_USER goes to the Default user)"
}

#
# The .reg files: one per line, a name or mask in the content item, or a full path; in the order given
#

$contentFolder = ${TSEnv:_Content-RegistryContent}
$files = New-Object -TypeName 'System.Collections.Generic.List[System.IO.FileInfo]'
foreach ($line in "$(${TSEnv:RegistryFiles})" -split "\r?\n") {
	$entry = Resolve-Option $line
	if ($entry -eq "" -or $entry.StartsWith("#")) {
		continue
	}
	$path = if ([System.IO.Path]::IsPathRooted($entry) -or [string]::IsNullOrWhiteSpace($contentFolder)) { $entry } else { Join-Path -Path $contentFolder -ChildPath $entry }
	$folder = Split-Path -Path $path -Parent
	$pattern = Split-Path -Path $path -Leaf
	$found = Get-ChildItem -Path $folder -Filter $pattern -File -ErrorAction SilentlyContinue | Sort-Object -Property Name
	if ($null -eq $found) {
		Write-Warning "No .reg file matches $path"
		continue
	}
	foreach ($file in $found) {
		if (-not ($files | Where-Object { $_.FullName -eq $file.FullName })) {
			$files.Add($file)
		}
	}
}
if ($files.Count -eq 0) {
	throw "No .reg files to import."
}

# Read a .reg file whatever its encoding: UTF-16 or UTF-8 with a byte order mark, otherwise the ANSI code page
function Read-RegFile($path) {
	$bytes = [System.IO.File]::ReadAllBytes($path)
	if ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) {
		return [System.Text.Encoding]::Unicode.GetString($bytes, 2, $bytes.Length - 2)
	}
	if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
		return [System.Text.Encoding]::UTF8.GetString($bytes, 3, $bytes.Length - 3)
	}
	$ansi = [System.Text.Encoding]::GetEncoding([System.Globalization.CultureInfo]::CurrentCulture.TextInfo.ANSICodePage)
	return $ansi.GetString($bytes)
}

$keyPattern = '^\s*\[(-?)(HKEY_LOCAL_MACHINE|HKLM|HKEY_CURRENT_USER|HKCU|HKEY_CLASSES_ROOT|HKCR|HKEY_USERS|HKU|HKEY_CURRENT_CONFIG|HKCC)(\\[^\]]*)?\]\s*$'

# First pass: which hives are needed
$needed = New-Object -TypeName 'System.Collections.Generic.HashSet[System.String]'
foreach ($file in $files) {
	foreach ($line in (Read-RegFile $file.FullName) -split "\r?\n") {
		if ($line -notmatch $keyPattern) {
			continue
		}
		$root = $Matches[2].ToUpper()
		$sub = "$($Matches[3])".ToUpper()
		if ($root -in "HKEY_CURRENT_USER", "HKCU") {
			$null = $needed.Add("DEFAULTUSER")
		} elseif ($offline -and $root -in "HKEY_LOCAL_MACHINE", "HKLM" -and $sub -match '^\\(SOFTWARE|SYSTEM)(\\|$)') {
			$null = $needed.Add($Matches[1])
		} elseif ($offline -and $root -in "HKEY_CLASSES_ROOT", "HKCR") {
			$null = $needed.Add("SOFTWARE")
		} elseif ($offline -and $root -in "HKEY_USERS", "HKU" -and $sub -match '^\\\.DEFAULT(\\|$)') {
			$null = $needed.Add("DEFAULT")
		}
	}
}

#
# Load the hives, rewrite and import each file, unload
#

$loaded = New-Object -TypeName 'System.Collections.Generic.List[System.String]'
$copyFolder = [System.IO.Path]::Combine($(if (${TSEnv:DeployRRoot}) { ${TSEnv:DeployRRoot} } else { $peRoot }), "ImportRegistry")
$null = New-Item -ItemType Directory -Path $copyFolder -Force
$imported = 0
$skippedKeys = 0
$failed = New-Object -TypeName 'System.Collections.Generic.List[System.String]'
$copyNames = New-Object -TypeName 'System.Collections.Generic.HashSet[System.String]' -ArgumentList ([System.StringComparer]::OrdinalIgnoreCase)

try {
	foreach ($hive in $needed) {
		$file = Join-Path -Path "$targetDrive\" -ChildPath $hiveFiles[$hive]
		if ($hive -eq "DEFAULTUSER" -and -not $offline) {
			# The running Windows says where the Default user profile is
			$defaultProfile = (Get-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList" -Name Default).Default
			$file = Join-Path -Path ([System.Environment]::ExpandEnvironmentVariables($defaultProfile)) -ChildPath "NTUSER.DAT"
		}
		if (-not (Test-Path -Path $file -PathType Leaf)) {
			throw "Hive file $file not found."
		}
		$result = Invoke-Reg "load", "HKLM\$mountPrefix$hive", $file
		if ($result.ExitCode -ne 0) {
			throw "Unable to load $file`: $($result.Output)"
		}
		$loaded.Add($hive)
		Write-Host "Loaded $file as HKEY_LOCAL_MACHINE\$mountPrefix$hive"
	}

	# The offline SYSTEM hive has no CurrentControlSet: use the control set it boots with
	$controlSet = "CurrentControlSet"
	if ($loaded.Contains("SYSTEM")) {
		$current = (Get-ItemProperty -Path "Registry::HKEY_LOCAL_MACHINE\$($mountPrefix)SYSTEM\Select" -Name Current).Current
		$controlSet = "ControlSet{0:D3}" -f [int]$current
	}

	# Where a key from the .reg file goes, or $null when it can't safely go anywhere
	function Convert-Key($root, $sub) {
		$root = $root.ToUpper()
		switch -Regex ($root) {
			'^(HKEY_CURRENT_USER|HKCU)$' {
				return "HKEY_LOCAL_MACHINE\$($mountPrefix)DEFAULTUSER$sub"
			}
			'^(HKEY_LOCAL_MACHINE|HKLM)$' {
				if (-not $offline) {
					return "HKEY_LOCAL_MACHINE$sub"
				}
				if ($sub -match '^\\SOFTWARE(\\.*)?$') {
					return "HKEY_LOCAL_MACHINE\$($mountPrefix)SOFTWARE$($Matches[1])"
				}
				if ($sub -match '^\\SYSTEM(\\.*)?$') {
					$rest = [regex]::Replace("$($Matches[1])", '^\\CurrentControlSet(?=\\|$)', "\$controlSet", "IgnoreCase")
					return "HKEY_LOCAL_MACHINE\$($mountPrefix)SYSTEM$rest"
				}
				return $null
			}
			'^(HKEY_CLASSES_ROOT|HKCR)$' {
				if (-not $offline) {
					return "HKEY_CLASSES_ROOT$sub"
				}
				return "HKEY_LOCAL_MACHINE\$($mountPrefix)SOFTWARE\Classes$sub"
			}
			'^(HKEY_USERS|HKU)$' {
				if ($sub -match '^\\\.DEFAULT(\\.*)?$') {
					if (-not $offline) {
						return "HKEY_USERS\.DEFAULT$($Matches[1])"
					}
					return "HKEY_LOCAL_MACHINE\$($mountPrefix)DEFAULT$($Matches[1])"
				}
				return $null
			}
		}
		return $null
	}

	foreach ($file in $files) {
		$copy = New-Object -TypeName 'System.Text.StringBuilder'
		$null = $copy.AppendLine("Windows Registry Editor Version 5.00")
		$skipping = $false
		$keys = 0
		foreach ($line in (Read-RegFile $file.FullName) -split "\r?\n") {
			if ($line -match '^\s*(Windows Registry Editor Version 5\.00|REGEDIT4)\s*$') {
				continue
			}
			if ($line -match $keyPattern) {
				$delete = $Matches[1]
				$original = "$($Matches[2])$($Matches[3])"
				$target = Convert-Key $Matches[2] "$($Matches[3])"
				if ($null -eq $target) {
					Write-Warning "$($file.Name): skipping [$original], it can't be imported into the target OS safely"
					$skipping = $true
					$skippedKeys++
					continue
				}
				$skipping = $false
				$keys++
				$null = $copy.AppendLine("[$delete$target]")
				continue
			}
			if (-not $skipping) {
				$null = $copy.AppendLine($line)
			}
		}

		# Keep the copy under the file's own name (numbered only if two files share a name)
		$copyPath = Join-Path -Path $copyFolder -ChildPath $file.Name
		if ($copyNames.Contains($file.Name)) {
			$copyPath = Join-Path -Path $copyFolder -ChildPath ("{0}-{1}" -f $copyNames.Count, $file.Name)
		}
		$null = $copyNames.Add($file.Name)
		[System.IO.File]::WriteAllText($copyPath, $copy.ToString(), (New-Object -TypeName 'System.Text.UnicodeEncoding' -ArgumentList $false, $true))

		# A refused value (for example one Windows protects in the full OS) leaves the rest of the file imported
		$result = Invoke-Reg "import", $copyPath
		if ($result.ExitCode -ne 0) {
			Write-Warning "$($file.Name) was not fully imported (copy: $copyPath): $($result.Output)"
			$failed.Add($file.Name)
			continue
		}
		Write-Host "Imported $($file.Name): $keys key(s)"
		$imported++
	}
} finally {
	# Release any handles before unloading, or the unload fails and the hive stays loaded
	[GC]::Collect()
	[GC]::WaitForPendingFinalizers()
	foreach ($hive in $loaded) {
		$result = Invoke-Reg "unload", "HKLM\$mountPrefix$hive"
		if ($result.ExitCode -ne 0) {
			Write-Warning "Unable to unload HKEY_LOCAL_MACHINE\$mountPrefix$($hive): $($result.Output)"
		}
	}
}

Write-Host "Imported $imported file(s); the copies that were imported are in $copyFolder"
if ($skippedKeys -gt 0) {
	Write-Warning "$skippedKeys key(s) were skipped"
}
if ($failed.Count -gt 0) {
	Write-Warning "Not fully imported: $($failed -join ', '). Windows refuses some values in the full OS; from Windows PE they import."
}
$global:LASTEXITCODE = 0
