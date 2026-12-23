Write-Host "Remove shortcuts"

Import-Module DeployR.Utility

$ErrorActionPreference = "Stop"

# Drive letters.  Change them here; everything below is built from these.
$osDrive = "S:"   # Applied OS in Windows PE, when DeployR's OSDTargetSystemDrive variable isn't set

$shortcutExtensions = ".lnk", ".url"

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

# The first pattern matching any of the texts, described for the log ("'Edge' on its name"), or $null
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

#
# The options
#

$includePatterns = Get-Patterns ${TSEnv:ShortcutsInclude} "Include"
$excludePatterns = Get-Patterns ${TSEnv:ShortcutsExclude} "Exclude"
if ($includePatterns.Count -eq 0) {
	throw "No include patterns: put one regular expression per line."
}
$previewOnly = ${TSEnv:ShortcutsPreviewOnly} -ieq "true"
$continueOnError = ${TSEnv:ShortcutsContinueOnError} -ieq "true"

# The folders to look in; the desktops are on unless turned off, the rest off unless turned on
$publicDesktopOn = ${TSEnv:ShortcutsPublicDesktop} -ine "false"
$userDesktopsOn = ${TSEnv:ShortcutsUserDesktops} -ine "false"
$allUsersStartMenuOn = ${TSEnv:ShortcutsAllUsersStartMenu} -ieq "true"
$userStartMenusOn = ${TSEnv:ShortcutsUserStartMenus} -ieq "true"
$allUsersStartupOn = ${TSEnv:ShortcutsAllUsersStartup} -ieq "true"
$userStartupOn = ${TSEnv:ShortcutsUserStartup} -ieq "true"
if (-not ($publicDesktopOn -or $userDesktopsOn -or $allUsersStartMenuOn -or $userStartMenusOn -or $allUsersStartupOn -or $userStartupOn)) {
	throw "No folders chosen: turn on at least one of the desktops, Start menus or Startup folders."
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
	if (-not (Test-Path -Path "$targetDrive\Windows\System32" -PathType Container)) {
		throw "No applied OS found at $targetDrive. Put this step after Apply OS."
	}
	$publicDesktop = "$targetDrive\Users\Public\Desktop"
	$commonStartMenu = "$targetDrive\ProgramData\Microsoft\Windows\Start Menu"
	Write-Host "Windows PE detected, removing shortcuts from the applied OS at $targetDrive"
} else {
	$publicDesktop = [System.Environment]::GetFolderPath("CommonDesktopDirectory")
	$commonStartMenu = [System.Environment]::GetFolderPath("CommonStartMenu")
}
if ($previewOnly) {
	Write-Host "Preview only, nothing will be removed"
}

# Each user profile, and Default (which new users are copied from): its name and folder
function Get-UserProfiles {
	$profiles = New-Object -TypeName 'System.Collections.Generic.List[System.Object]'
	if ($offline) {
		# An applied image: the profile folders it has (Default, and any captured with it)
		foreach ($folder in Get-ChildItem -Path "$targetDrive\Users" -Directory -Force -ErrorAction SilentlyContinue | Sort-Object -Property Name) {
			if (Test-Path -LiteralPath (Join-Path -Path $folder.FullName -ChildPath "NTUSER.DAT") -PathType Leaf) {
				$profiles.Add([pscustomobject]@{ Name = $folder.Name; Path = $folder.FullName })
			}
		}
		return , $profiles
	}
	$profileList = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList"
	$defaultProfile = [System.Environment]::ExpandEnvironmentVariables((Get-ItemProperty -Path $profileList -Name Default).Default)
	$profiles.Add([pscustomobject]@{ Name = "Default"; Path = $defaultProfile })
	foreach ($key in Get-ChildItem -Path $profileList) {
		# Accounts people sign in with: local and domain (S-1-5-21-...) and Microsoft Entra ID (S-1-12-1-...)
		if ($key.PSChildName -notmatch '^S-1-(5-21|12-1)-[\d-]+$') {
			continue
		}
		$path = [System.Environment]::ExpandEnvironmentVariables("$($key.GetValue("ProfileImagePath"))")
		if ($path -ne "" -and (Test-Path -LiteralPath $path -PathType Container)) {
			$profiles.Add([pscustomobject]@{ Name = Split-Path -Path $path -Leaf; Path = $path })
		}
	}
	return , $profiles
}

# The folders, in order: the shared ones, then each profile's
$locations = New-Object -TypeName 'System.Collections.Generic.List[System.Object]'
function Add-Location($label, $root, $isStartMenu) {
	$locations.Add([pscustomobject]@{ Label = $label; Root = $root.TrimEnd("\"); IsStartMenu = $isStartMenu })
}
if ($publicDesktopOn) {
	Add-Location "Public Desktop" $publicDesktop $false
}
if ($allUsersStartMenuOn) {
	Add-Location "All Users Start Menu" $commonStartMenu $true
}
if ($allUsersStartupOn) {
	Add-Location "All Users Startup" "$commonStartMenu\Programs\Startup" $false
}
if ($userDesktopsOn -or $userStartMenusOn -or $userStartupOn) {
	$userProfiles = Get-UserProfiles
	foreach ($userProfile in $userProfiles) {
		$startMenu = "$($userProfile.Path)\AppData\Roaming\Microsoft\Windows\Start Menu"
		if ($userDesktopsOn) {
			Add-Location "$($userProfile.Name): Desktop" "$($userProfile.Path)\Desktop" $false
		}
		if ($userStartMenusOn) {
			Add-Location "$($userProfile.Name): Start Menu" $startMenu $true
		}
		if ($userStartupOn) {
			Add-Location "$($userProfile.Name): Startup" "$startMenu\Programs\Startup" $false
		}
	}
}

#
# Shortcut targets: what a .lnk starts (with its arguments), or the address in a .url
#

$shell = $null
try {
	$shell = New-Object -ComObject WScript.Shell
} catch {
	Write-Host "Shortcut targets can't be read here (no Windows Script Host), so patterns are tried on names and paths only"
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
# Remove the matching shortcuts from each folder
#

$removed = 0
$matched = 0
$seen = 0
$failures = New-Object -TypeName 'System.Collections.Generic.List[System.String]'

function Register-Failure($message, $item) {
	if (-not $continueOnError) {
		throw $message
	}
	Write-Warning $message
	$failures.Add($item)
}

foreach ($location in $locations) {
	if (-not (Test-Path -LiteralPath $location.Root -PathType Container)) {
		continue
	}
	# The Start menu's own Startup folder has its own choice
	$startupFolder = "$($location.Root)\Programs\Startup\"
	$files = Get-ChildItem -LiteralPath $location.Root -Recurse -File -Force -ErrorAction SilentlyContinue |
		Where-Object { $_.Extension -in $shortcutExtensions -and -not ($location.IsStartMenu -and $_.FullName.StartsWith($startupFolder, [System.StringComparison]::OrdinalIgnoreCase)) } |
		Sort-Object -Property FullName
	$emptied = New-Object -TypeName 'System.Collections.Generic.HashSet[System.String]' -ArgumentList ([System.StringComparer]::OrdinalIgnoreCase)
	foreach ($file in $files) {
		$seen++
		$relative = $file.FullName.Substring($location.Root.Length + 1)
		$texts = [ordered]@{
			name   = [System.IO.Path]::GetFileNameWithoutExtension($file.Name)
			path   = $relative.Substring(0, $relative.Length - $file.Extension.Length)
			target = Get-ShortcutTarget $file
		}
		$included = Find-Match $includePatterns $texts
		if ($null -eq $included) {
			continue
		}
		$excluded = Find-Match $excludePatterns $texts
		if ($null -ne $excluded) {
			Write-Host "$($location.Label): keeping $relative (excluded by $excluded)"
			continue
		}
		$matched++
		if ($previewOnly) {
			Write-Host "$($location.Label): would remove $relative (matched $included)"
			continue
		}
		try {
			Remove-Item -LiteralPath $file.FullName -Force
			Write-Host "$($location.Label): removed $relative (matched $included)"
			$removed++
			$null = $emptied.Add($file.DirectoryName)
		} catch {
			Register-Failure "$($location.Label): unable to remove $relative`: $($_.Exception.Message)" "$($location.Label)\$relative"
		}
	}

	# Folders this run emptied, deepest first, up to (never including) the folder itself, Programs or Startup
	$keep = New-Object -TypeName 'System.Collections.Generic.HashSet[System.String]' -ArgumentList ([System.StringComparer]::OrdinalIgnoreCase)
		$null = $keep.Add($location.Root)
		$null = $keep.Add("$($location.Root)\Programs")
		$null = $keep.Add("$($location.Root)\Programs\Startup")
	foreach ($folder in $emptied | Sort-Object -Property Length -Descending) {
		$current = $folder
		while ($current.StartsWith("$($location.Root)\", [System.StringComparison]::OrdinalIgnoreCase) -and -not $keep.Contains($current) -and (Test-Path -LiteralPath $current -PathType Container)) {
			$left = Get-ChildItem -LiteralPath $current -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -ine "desktop.ini" }
			if ($null -ne $left) {
				break
			}
			try {
				Remove-Item -LiteralPath $current -Recurse -Force
				Write-Host "$($location.Label): removed the folder $($current.Substring($location.Root.Length + 1)), now empty"
			} catch {
				Write-Warning "$($location.Label): unable to remove the empty folder $current`: $($_.Exception.Message)"
				break
			}
			$current = Split-Path -Path $current -Parent
		}
	}
}

if ($null -ne $shell) {
	$null = [System.Runtime.InteropServices.Marshal]::ReleaseComObject($shell)
}

if ($previewOnly) {
	Write-Host "Preview complete: $matched of $seen shortcut(s) would be removed"
} elseif ($failures.Count -gt 0) {
	Write-Warning "Removed $removed of $seen shortcut(s); $($failures.Count) could not be removed: $($failures -join ', ')"
} else {
	Write-Host "Removed $removed of $seen shortcut(s)"
}
$global:LASTEXITCODE = 0
