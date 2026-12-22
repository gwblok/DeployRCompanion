Write-Host "Install DesktopInfo"

Import-Module DeployR.Utility

$ErrorActionPreference = "Stop"

# Drive letters and folders.  Change them here; everything below is built from these.
$osDrive = "S:"                                                                  # Applied OS in Windows PE, when OSDTargetSystemDrive isn't set
$startupFolder = "%ProgramData%\Microsoft\Windows\Start Menu\Programs\StartUp"   # All users' Startup folder

# Windows environment variables kept as they are in the shortcut (expanded by Windows when it opens)
$windowsVariables = "ProgramData", "ALLUSERSPROFILE", "SystemDrive", "SystemRoot", "windir", "ProgramFiles", "ProgramFiles(x86)", "ProgramW6432", "PUBLIC", "USERPROFILE", "APPDATA", "LOCALAPPDATA"

# DeployR variables resolved, Windows variables kept: for text that goes into the shortcut
function Resolve-KeepingWindowsVariables($value) {
	return [regex]::Replace($value, '%([^%]+)%', {
		param($match)
		$name = $match.Groups[1].Value
		if ($windowsVariables -contains $name -or $null -ne [System.Environment]::GetEnvironmentVariable($name)) {
			return $match.Value
		}
		return Resolve-DeployRVariables $match.Value
	})
}

$mode = ${TSEnv:DesktopInfoMode}
if ([string]::IsNullOrWhiteSpace($mode)) {
	$mode = "Install"
}
$install = $mode -in "Install", "InstallAndLaunch"
$launch = $mode -in "Launch", "InstallAndLaunch"

# Windows PE or the full OS, worked out each time
$inWinPE = Test-Path "HKLM:\System\CurrentControlSet\Control\MiniNT"
if ($inWinPE -and $install) {
	$targetDrive = ${TSEnv:OSDTargetSystemDrive}
	if ([string]::IsNullOrWhiteSpace($targetDrive)) {
		$targetDrive = $osDrive
	}
	$targetDrive = $targetDrive.Trim().TrimEnd("\").TrimEnd(":") + ":"
	if (-not (Test-Path -Path "$targetDrive\Windows" -PathType Container)) {
		throw "No applied OS found at $targetDrive to install into. Put this step after Apply OS, or use Launch now."
	}
}
Write-Host "$(if ($inWinPE) { 'Windows PE' } else { 'Full OS' }) detected; mode: $mode"

# A path with variables, as it is on the OS being installed into: in Windows PE the applied OS's folders
function Get-TargetPath($value) {
	$value = Resolve-KeepingWindowsVariables $value
	if ($inWinPE) {
		$targetFolders = @{
			"ProgramData" = "$targetDrive\ProgramData"; "ALLUSERSPROFILE" = "$targetDrive\ProgramData"; "SystemDrive" = $targetDrive
			"SystemRoot" = "$targetDrive\Windows"; "windir" = "$targetDrive\Windows"; "ProgramFiles" = "$targetDrive\Program Files"
			"ProgramW6432" = "$targetDrive\Program Files"; "ProgramFiles(x86)" = "$targetDrive\Program Files (x86)"; "PUBLIC" = "$targetDrive\Users\Public"
		}
		foreach ($name in $targetFolders.Keys) {
			$value = [regex]::Replace($value, "%$([regex]::Escape($name))%", $targetFolders[$name].Replace('$', '$$'), "IgnoreCase")
		}
	}
	return [System.Environment]::ExpandEnvironmentVariables($value)
}

#
# What to copy
#

$contentFolder = ${TSEnv:_Content-DesktopInfoContent}
if ([string]::IsNullOrWhiteSpace($contentFolder)) {
	throw "No DesktopInfo content attached."
}
$architecture = if ($env:PROCESSOR_ARCHITECTURE -eq "x86") { "x86" } else { "x64" }
if (-not (Test-Path -Path "$contentFolder\$architecture\DesktopInfo.exe" -PathType Leaf)) {
	throw "The DesktopInfo content has no $architecture\DesktopInfo.exe."
}

$folderSetting = "${TSEnv:DesktopInfoFolder}".Trim().TrimEnd("\")
if ($folderSetting -eq "") {
	$folderSetting = "%ProgramData%\DesktopInfo"
}

# The settings: a file name in the content, or a full path
$iniSetting = [System.Environment]::ExpandEnvironmentVariables((Resolve-KeepingWindowsVariables "${TSEnv:DesktopInfoIni}".Trim()))
if ($iniSetting -eq "") {
	$iniSetting = "DesktopInfo.ini"
}
$iniSource = if ([System.IO.Path]::IsPathRooted($iniSetting)) { $iniSetting } else { Join-Path -Path $contentFolder -ChildPath $iniSetting }
if (-not (Test-Path -Path $iniSource -PathType Leaf)) {
	throw "DesktopInfo settings $iniSource not found."
}

# DesktopInfo and its settings (always as DesktopInfo.ini) into a folder
function Copy-DesktopInfo($destination) {
	$null = New-Item -ItemType Directory -Path $destination -Force
	Copy-Item -Path "$contentFolder\$architecture\*" -Destination $destination -Force
	Copy-Item -Path $iniSource -Destination "$destination\DesktopInfo.ini" -Force
	$emulated = if ($env:PROCESSOR_ARCHITECTURE -eq "ARM64") { ", run under emulation on ARM64" } else { "" }
	Write-Host "Copied DesktopInfo $((Get-Item -Path "$destination\DesktopInfo.exe").VersionInfo.ProductVersion) ($architecture$emulated) and $([System.IO.Path]::GetFileName($iniSource)) to $destination"
}

#
# Install: into the OS being deployed, started at every sign-in by a Startup shortcut written with variables only
#

if ($install) {
	$installFolder = Get-TargetPath $folderSetting
	Copy-DesktopInfo $installFolder

	if (${TSEnv:DesktopInfoStartup} -ine "false") {
		$shortcutFolder = Get-TargetPath $startupFolder
		$null = New-Item -ItemType Directory -Path $shortcutFolder -Force
		$shortcutName = "${TSEnv:DesktopInfoShortcutName}".Trim()
		if ($shortcutName -eq "") {
			$shortcutName = "DesktopInfo"
		}
		$shortcutPath = Join-Path -Path $shortcutFolder -ChildPath "$shortcutName.lnk"
		$description = "${TSEnv:DesktopInfoDescription}".Trim()
		if ($description -eq "") {
			$description = "Launches a utility that will show useful system information on the desktop."
		}
		$linkFolder = Resolve-KeepingWindowsVariables $folderSetting

		try {
			$shell = New-Object -ComObject WScript.Shell
		} catch {
			throw "Unable to create the Startup shortcut here (WScript.Shell isn't available): run this step in the full OS. $($_.Exception.Message)"
		}
		if (Test-Path -Path $shortcutPath) {
			Remove-Item -Path $shortcutPath -Force
		}
		$shortcut = $shell.CreateShortcut($shortcutPath)
		$shortcut.TargetPath = "$linkFolder\DesktopInfo.exe"
		$shortcut.Arguments = "/ini=""$linkFolder\DesktopInfo.ini"""
		$shortcut.WorkingDirectory = $linkFolder
		$shortcut.Description = $description
		$shortcut.IconLocation = "$linkFolder\DesktopInfo.exe,0"
		$shortcut.Save()
		$null = [System.Runtime.InteropServices.Marshal]::ReleaseComObject($shortcut)
		$null = [System.Runtime.InteropServices.Marshal]::ReleaseComObject($shell)
		Write-Host "Startup shortcut $shortcutPath runs $linkFolder\DesktopInfo.exe /ini=""$linkFolder\DesktopInfo.ini"" in $linkFolder"
	}
}

#
# Launch now: start DesktopInfo in what is running (Windows PE or the full OS) and carry on without waiting
#

if ($launch) {
	# In Windows PE it runs from Windows PE's own folder; in the full OS from the install folder
	$runFolder = [System.Environment]::ExpandEnvironmentVariables((Resolve-KeepingWindowsVariables $folderSetting))
	if ($inWinPE -or -not $install) {
		Copy-DesktopInfo $runFolder
	}
	# Started through the shell, so it doesn't inherit DeployR's open handles while it keeps running
	$process = Start-Process -FilePath "$runFolder\DesktopInfo.exe" -ArgumentList "/ini=""$runFolder\DesktopInfo.ini""" -WorkingDirectory $runFolder -PassThru
	Write-Host "Started DesktopInfo (process $($process.Id)) from $runFolder; not waiting for it"
}

$global:LASTEXITCODE = 0
