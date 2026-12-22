Write-Host "Remove startup entries"

Import-Module DeployR.Utility

$ErrorActionPreference = "Stop"

# Drive letters.  Change them here; everything below is built from these.
$osDrive = "S:"   # Applied OS in Windows PE, when DeployR's OSDTargetSystemDrive variable isn't set

# Hives this step loads go below HKEY_LOCAL_MACHINE under this prefix, and are unloaded before it ends
$mountPrefix = "DeployR_Startup_"
$unloadTries = 3

# The Run keys, below SOFTWARE for all users and below Software for each user, with the list Task Manager and
# Settings > Apps > Startup keep each one's on/off switches in (StartupApproved), where there is one
$machineRunKeys = New-Object -TypeName 'System.Collections.Generic.List[System.Object]'
	$machineRunKeys.Add([pscustomobject]@{ Label = "Run"; Path = "Microsoft\Windows\CurrentVersion\Run"; Approved = "Run" })
	$machineRunKeys.Add([pscustomobject]@{ Label = "Run (32-bit)"; Path = "WOW6432Node\Microsoft\Windows\CurrentVersion\Run"; Approved = "Run32" })
	$machineRunKeys.Add([pscustomobject]@{ Label = "RunOnce"; Path = "Microsoft\Windows\CurrentVersion\RunOnce"; Approved = $null })
	$machineRunKeys.Add([pscustomobject]@{ Label = "RunOnce (32-bit)"; Path = "WOW6432Node\Microsoft\Windows\CurrentVersion\RunOnce"; Approved = $null })
	$machineRunKeys.Add([pscustomobject]@{ Label = "Policy Run"; Path = "Microsoft\Windows\CurrentVersion\Policies\Explorer\Run"; Approved = $null })
$userRunKeys = New-Object -TypeName 'System.Collections.Generic.List[System.Object]'
	$userRunKeys.Add([pscustomobject]@{ Label = "Run"; Path = "Microsoft\Windows\CurrentVersion\Run"; Approved = "Run" })
	$userRunKeys.Add([pscustomobject]@{ Label = "RunOnce"; Path = "Microsoft\Windows\CurrentVersion\RunOnce"; Approved = $null })
	$userRunKeys.Add([pscustomobject]@{ Label = "Policy Run"; Path = "Microsoft\Windows\CurrentVersion\Policies\Explorer\Run"; Approved = $null })
$approvedPath = "Microsoft\Windows\CurrentVersion\Explorer\StartupApproved"

# One regular expression per line, case-insensitive; blank lines and lines starting with # are ignored
function Get-Patterns($text, $label) {
	$patterns = New-Object -TypeName 'System.Collections.Generic.List[System.Text.RegularExpressions.Regex]'
	foreach ($line in "$text" -split "\r?\n") {
		$pattern = $line.Trim()
		if ($pattern -eq "" -or $pattern.StartsWith("#")) {
			continue
		}
		try {
			$patterns.Add((New-Object -TypeName 'System.Text.RegularExpressions.Regex' -ArgumentList $pattern, ([System.Text.RegularExpressions.RegexOptions]::IgnoreCase)))
		} catch {
			throw "$label pattern '$pattern' is not a valid regular expression: $($_.Exception.InnerException.Message)"
		}
	}
	return , $patterns
}

# The first pattern matching any of the texts, described for the log ("'OneDrive' on its name"), or $null
function Find-Match($patterns, $texts) {
	foreach ($pattern in $patterns) {
		foreach ($label in $texts.Keys) {
			$text = $texts[$label]
			if (-not [string]::IsNullOrEmpty($text) -and $pattern.IsMatch($text)) {
				return "'$pattern' on its $label"
			}
		}
	}
	return $null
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
# The options
#

$includePatterns = Get-Patterns ${TSEnv:StartupEntriesInclude} "Include"
$excludePatterns = Get-Patterns ${TSEnv:StartupEntriesExclude} "Exclude"
if ($includePatterns.Count -eq 0) {
	throw "No include patterns: put one regular expression per line."
}
$previewOnly = ${TSEnv:StartupEntriesPreviewOnly} -ieq "true"
$continueOnError = ${TSEnv:StartupEntriesContinueOnError} -ieq "true"
$allUsersRunOn = ${TSEnv:StartupEntriesAllUsersRun} -ine "false"
$userRunOn = ${TSEnv:StartupEntriesUserRun} -ine "false"
$allUsersFolderOn = ${TSEnv:StartupEntriesAllUsersFolder} -ine "false"
$userFoldersOn = ${TSEnv:StartupEntriesUserFolders} -ine "false"
if (-not ($allUsersRunOn -or $userRunOn -or $allUsersFolderOn -or $userFoldersOn)) {
	throw "Nowhere chosen: turn on at least one of the Run keys or Startup folders."
}
Write-Host "Include patterns: $($includePatterns.Count), exclude patterns: $($excludePatterns.Count)"

#
# Where: the applied OS in Windows PE, otherwise the running OS
#

$offline = Test-Path "HKLM:\System\CurrentControlSet\Control\MiniNT"
if ($offline) {
	$targetDrive = ${TSEnv:OSDTargetSystemDrive}
	if ([string]::IsNullOrWhiteSpace($targetDrive)) {
		$targetDrive = $osDrive
	}
	# Accept S, S: or S:\ and use S:
	$targetDrive = $targetDrive.Trim().TrimEnd("\").TrimEnd(":") + ":"
	if (-not (Test-Path -Path "$targetDrive\Windows\System32\config\SOFTWARE" -PathType Leaf)) {
		throw "No applied OS found at $targetDrive. Put this step after Apply OS."
	}
	$commonStartup = "$targetDrive\ProgramData\Microsoft\Windows\Start Menu\Programs\Startup"
	Write-Host "Windows PE detected, removing startup entries from the applied OS at $targetDrive"
} else {
	$commonStartup = [System.Environment]::GetFolderPath("CommonStartup")
}
if ($previewOnly) {
	Write-Host "Preview only, nothing will be removed"
}

# Each user profile, and Default (which new users are copied from): its name, folder, and SID when Windows has one
function Get-UserProfiles {
	$profiles = New-Object -TypeName 'System.Collections.Generic.List[System.Object]'
	if ($offline) {
		# An applied image: the profile folders it has (Default, and any captured with it)
		foreach ($folder in Get-ChildItem -Path "$targetDrive\Users" -Directory -Force -ErrorAction SilentlyContinue | Sort-Object -Property Name) {
			if (Test-Path -LiteralPath (Join-Path -Path $folder.FullName -ChildPath "NTUSER.DAT") -PathType Leaf) {
				$profiles.Add([pscustomobject]@{ Name = $folder.Name; Path = $folder.FullName; Sid = $null })
			}
		}
		return , $profiles
	}
	$profileList = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList"
	$defaultProfile = [System.Environment]::ExpandEnvironmentVariables((Get-ItemProperty -Path $profileList -Name Default).Default)
	$profiles.Add([pscustomobject]@{ Name = "Default"; Path = $defaultProfile; Sid = $null })
	foreach ($key in Get-ChildItem -Path $profileList) {
		# Accounts people sign in with: local and domain (S-1-5-21-...) and Microsoft Entra ID (S-1-12-1-...)
		if ($key.PSChildName -notmatch '^S-1-(5-21|12-1)-[\d-]+$') {
			continue
		}
		$path = [System.Environment]::ExpandEnvironmentVariables("$($key.GetValue("ProfileImagePath"))")
		if ($path -ne "" -and (Test-Path -LiteralPath $path -PathType Container)) {
			$profiles.Add([pscustomobject]@{ Name = Split-Path -Path $path -Leaf; Path = $path; Sid = $key.PSChildName })
		}
	}
	return , $profiles
}

#
# Shortcut targets: what a .lnk starts (with its arguments), or the address in a .url
#

$shell = $null
try {
	$shell = New-Object -ComObject WScript.Shell
} catch {
	Write-Host "Shortcut targets can't be read here (no Windows Script Host), so Startup folder items are matched on their names"
}

function Get-ShortcutTarget($file) {
	try {
		if ($file.Extension -ieq ".url") {
			foreach ($line in [System.IO.File]::ReadAllLines($file.FullName)) {
				if ($line -match '^\s*URL\s*=\s*(.+)$') {
					return $Matches[1].Trim()
				}
			}
			return ""
		}
		if ($null -eq $shell) {
			return ""
		}
		$link = $shell.CreateShortcut($file.FullName)
		try {
			return "$($link.TargetPath) $($link.Arguments)".Trim()
		} finally {
			$null = [System.Runtime.InteropServices.Marshal]::ReleaseComObject($link)
		}
	} catch {
		return ""
	}
}

#
# Removing
#

$removed = 0
$matched = 0
$failures = New-Object -TypeName 'System.Collections.Generic.List[System.String]'

function Register-Failure($message, $item) {
	if (-not $continueOnError) {
		throw $message
	}
	Write-Warning $message
	$failures.Add($item)
}

# The matching values of one Run key; returns the names removed
function Invoke-RunKey($software, $runKey, $label) {
	$names = New-Object -TypeName 'System.Collections.Generic.List[System.String]'
	try {
		$key = $software.OpenSubKey($runKey.Path, -not $previewOnly)
	} catch {
		Register-Failure "$label`: unable to open it: $($_.Exception.Message)" $label
		return , $names
	}
	if ($null -eq $key) {
		return , $names
	}
	try {
		foreach ($name in $key.GetValueNames() | Sort-Object) {
			if ($name -eq "") {
				continue
			}
			$data = $key.GetValue($name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
			$command = if ($data -is [array]) { $data -join " " } else { "$data" }
			$texts = [ordered]@{ name = $name; command = $command }
			$included = Find-Match $includePatterns $texts
			if ($null -eq $included) {
				continue
			}
			$excluded = Find-Match $excludePatterns $texts
			if ($null -ne $excluded) {
				Write-Host "$label`: keeping $name = $command (excluded by $excluded)"
				continue
			}
			$script:matched++
			if ($previewOnly) {
				Write-Host "$label`: would remove $name = $command (matched $included)"
				continue
			}
			try {
				$key.DeleteValue($name)
				Write-Host "$label`: removed $name = $command (matched $included)"
				$script:removed++
				$names.Add($name)
			} catch {
				Register-Failure "$label`: unable to remove $name`: $($_.Exception.Message)" "$label\$name"
			}
		}
	} finally {
		$key.Close()
	}
	return , $names
}

# The matching items in a Startup folder (shortcuts, scripts, programs); returns the file names removed
function Invoke-StartupFolder($folder, $label) {
	$names = New-Object -TypeName 'System.Collections.Generic.List[System.String]'
	if (-not (Test-Path -LiteralPath $folder -PathType Container)) {
		return , $names
	}
	try {
		$files = Get-ChildItem -LiteralPath $folder -File -Force | Where-Object { $_.Name -ine "desktop.ini" } | Sort-Object -Property Name
	} catch {
		Register-Failure "$label`: unable to read $folder`: $($_.Exception.Message)" $label
		return , $names
	}
	foreach ($file in $files) {
		$command = if ($file.Extension -in ".lnk", ".url") { Get-ShortcutTarget $file } else { $file.Name }
		$texts = [ordered]@{ name = $file.BaseName; command = $command }
		$included = Find-Match $includePatterns $texts
		if ($null -eq $included) {
			continue
		}
		$excluded = Find-Match $excludePatterns $texts
		if ($null -ne $excluded) {
			Write-Host "$label`: keeping $($file.Name) (excluded by $excluded)"
			continue
		}
		$script:matched++
		if ($previewOnly) {
			Write-Host "$label`: would remove $($file.Name)$(if ($command -ne $file.Name -and $command -ne '') { " = $command" }) (matched $included)"
			continue
		}
		try {
			Remove-Item -LiteralPath $file.FullName -Force
			Write-Host "$label`: removed $($file.Name)$(if ($command -ne $file.Name -and $command -ne '') { " = $command" }) (matched $included)"
			$script:removed++
			$names.Add($file.Name)
		} catch {
			Register-Failure "$label`: unable to remove $($file.Name): $($_.Exception.Message)" "$label\$($file.Name)"
		}
	}
	return , $names
}

# Removed entries' switches in StartupApproved, so Settings and Task Manager don't list them
function Remove-Approved($software, $list, $names, $label) {
	if ($null -eq $list -or $names.Count -eq 0) {
		return
	}
	try {
		$key = $software.OpenSubKey("$approvedPath\$list", $true)
		if ($null -eq $key) {
			return
		}
		try {
			foreach ($name in $names) {
				if ($null -ne $key.GetValue($name)) {
					$key.DeleteValue($name, $false)
					Write-Host "$label`: removed $name from the startup apps list"
				}
			}
		} finally {
			$key.Close()
		}
	} catch {
		Write-Warning "$label`: unable to clear the startup apps list ($list): $($_.Exception.Message)"
	}
}

# Registry hives: the running Windows' own, or files loaded below HKEY_LOCAL_MACHINE
$localMachine = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, [Microsoft.Win32.RegistryView]::Registry64)
$users = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::Users, [Microsoft.Win32.RegistryView]::Registry64)
$mounted = New-Object -TypeName 'System.Collections.Generic.List[System.String]'

function Mount-Hive($file, $name) {
	$result = Invoke-Reg "load", "HKLM\$mountPrefix$name", $file
	if ($result.ExitCode -ne 0) {
		throw "unable to load $file`: $($result.Output)"
	}
	$mounted.Add("$mountPrefix$name")
	return $localMachine.OpenSubKey("$mountPrefix$name")
}

function Dismount-Hive($mount) {
	# Release any handles first, or the unload fails and the hive stays loaded
	[GC]::Collect()
	[GC]::WaitForPendingFinalizers()
	for ($attempt = 1; $attempt -le $unloadTries; $attempt++) {
		$result = Invoke-Reg "unload", "HKLM\$mount"
		if ($result.ExitCode -eq 0) {
			$null = $mounted.Remove($mount)
			return
		}
		if ($attempt -lt $unloadTries) {
			Start-Sleep -Seconds 1
		}
	}
	Write-Warning "Unable to unload HKEY_LOCAL_MACHINE\$($mount): $($result.Output)"
	$null = $mounted.Remove($mount)
}

try {
	#
	# All users: the machine's Run keys and the shared Startup folder
	#

	if ($allUsersRunOn -or $allUsersFolderOn) {
		$hive = $null
		try {
			if ($offline) {
				$hive = Mount-Hive "$targetDrive\Windows\System32\config\SOFTWARE" "SOFTWARE"
			} else {
				$hive = $localMachine.OpenSubKey("SOFTWARE")
			}
		} catch {
			Register-Failure "All users: $($_.Exception.Message)" "All users registry"
		}
		try {
			if ($allUsersRunOn -and $null -ne $hive) {
				foreach ($runKey in $machineRunKeys) {
					$names = Invoke-RunKey $hive $runKey "All Users $($runKey.Label)"
					Remove-Approved $hive $runKey.Approved $names "All Users $($runKey.Label)"
				}
			}
			if ($allUsersFolderOn) {
				$names = Invoke-StartupFolder $commonStartup "All Users Startup Folder"
				if ($null -ne $hive) {
					Remove-Approved $hive "StartupFolder" $names "All Users Startup Folder"
				}
			}
		} finally {
			if ($null -ne $hive) {
				$hive.Close()
			}
			if ($mounted.Contains("$($mountPrefix)SOFTWARE")) {
				Dismount-Hive "$($mountPrefix)SOFTWARE"
			}
		}
	}

	#
	# Each user, Default too: their Run keys and Startup folder
	#

	if ($userRunOn -or $userFoldersOn) {
		$userProfiles = Get-UserProfiles
		$index = 0
		foreach ($userProfile in $userProfiles) {
			$index++
			$label = $userProfile.Name
			# A signed-in user's hive is already loaded; anyone else's is loaded from their NTUSER.DAT
			$hive = $null
			$mount = $null
			try {
				if ($null -ne $userProfile.Sid) {
					$hive = $users.OpenSubKey($userProfile.Sid)
				}
				if ($null -eq $hive) {
					$hiveFile = Join-Path -Path $userProfile.Path -ChildPath "NTUSER.DAT"
					if (Test-Path -LiteralPath $hiveFile -PathType Leaf) {
						$hive = Mount-Hive $hiveFile "User$index"
						$mount = "$($mountPrefix)User$index"
					}
				}
			} catch {
				Register-Failure "$label`: $($_.Exception.Message)" "$label registry"
				$hive = $null
			}
			$software = $null
			try {
				if ($null -ne $hive) {
					$software = $hive.OpenSubKey("Software")
				}
				if ($userRunOn -and $null -ne $software) {
					foreach ($runKey in $userRunKeys) {
						$names = Invoke-RunKey $software $runKey "$label`: $($runKey.Label)"
						Remove-Approved $software $runKey.Approved $names "$label`: $($runKey.Label)"
					}
				}
				if ($userFoldersOn) {
					$names = Invoke-StartupFolder "$($userProfile.Path)\AppData\Roaming\Microsoft\Windows\Start Menu\Programs\Startup" "$label`: Startup Folder"
					if ($null -ne $software) {
						Remove-Approved $software "StartupFolder" $names "$label`: Startup Folder"
					}
				}
			} finally {
				if ($null -ne $software) {
					$software.Close()
				}
				if ($null -ne $hive) {
					$hive.Close()
				}
				if ($null -ne $mount) {
					Dismount-Hive $mount
				}
			}
		}
	}
} finally {
	# Anything still loaded after a failure
	foreach ($mount in $mounted.ToArray()) {
		Dismount-Hive $mount
	}
	if ($null -ne $shell) {
		$null = [System.Runtime.InteropServices.Marshal]::ReleaseComObject($shell)
	}
}

if ($previewOnly) {
	Write-Host "Preview complete: $matched startup entr$(if ($matched -eq 1) { 'y' } else { 'ies' }) would be removed"
} elseif ($failures.Count -gt 0) {
	Write-Warning "Removed $removed startup entr$(if ($removed -eq 1) { 'y' } else { 'ies' }); $($failures.Count) could not be removed: $($failures -join ', ')"
} else {
	Write-Host "Removed $removed startup entr$(if ($removed -eq 1) { 'y' } else { 'ies' })"
}
$global:LASTEXITCODE = 0
