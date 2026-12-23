Write-Host "Pause Windows Update"

Import-Module DeployR.Utility

$ErrorActionPreference = "Stop"

# Drive letters.  Change them here; everything below is built from these.
$osDrive = "S:"   # Applied OS in Windows PE, when DeployR's OSDTargetSystemDrive variable isn't set

$mountPrefix = "DeployR_"

# Windows lets updates be paused for up to 35 days unless FlightSettingsMaxPauseDays allows more
$windowsMaxPauseDays = 35

$mode = "${TSEnv:UpdateMode}".Trim()
if ($mode -eq "") {
	$mode = "Pause"
}
if ($mode -notin "Pause", "Disable", "Resume") {
	throw "Mode '$mode' is not Pause, Disable or Resume."
}
$days = [int]"0${TSEnv:UpdatePauseDays}"
if ($days -le 0) {
	$days = 7
}
$storeApps = ${TSEnv:UpdateStoreApps} -ieq "true"
$stopNow = ${TSEnv:UpdateStopNow} -ine "false"

function Invoke-Reg {
	param([string[]] $Arguments)
	# reg.exe's messages on stderr are its answer (reg import even reports success there); Windows PowerShell would
	# otherwise stop on them
	$ErrorActionPreference = "Continue"
	$output = & reg.exe @Arguments 2>&1 | ForEach-Object { if ($_ -is [System.Management.Automation.ErrorRecord]) { $_.Exception.Message } else { "$_" } } | Out-String
	return [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $output.Trim() }
}
#
# The Windows to change: the applied OS in Windows PE (its SOFTWARE hive loaded), otherwise the running one
#

$offline = Test-Path "HKLM:\System\CurrentControlSet\Control\MiniNT"
if ($offline) {
	$targetDrive = ${TSEnv:OSDTargetSystemDrive}
	if ([string]::IsNullOrWhiteSpace($targetDrive)) {
		$targetDrive = $osDrive
	}
	# Accept S, S: or S:\ and use S:
	$targetDrive = $targetDrive.Trim().TrimEnd("\").TrimEnd(":") + ":"
	$softwareFile = "$targetDrive\Windows\System32\config\SOFTWARE"
	if (-not (Test-Path -Path $softwareFile -PathType Leaf)) {
		throw "No applied OS found at $targetDrive. Put this step after Apply OS."
	}
	$softwareRoot = "$($mountPrefix)SOFTWARE"
	Write-Host "Windows PE detected, changing the applied OS at $targetDrive"
} else {
	$softwareRoot = "SOFTWARE"
	Write-Host "Full OS detected, changing this Windows"
}

$pauseKey = "Microsoft\WindowsUpdate\UX\Settings"
$policyKey = "Policies\Microsoft\Windows\WindowsUpdate\AU"
$storeKey = "Microsoft\Windows\CurrentVersion\WindowsStore\WindowsUpdate"
$pauseNames = New-Object -TypeName 'System.Collections.Generic.List[System.String]'
	$pauseNames.Add("PauseUpdatesStartTime")
	$pauseNames.Add("PauseUpdatesExpiryTime")
	$pauseNames.Add("PauseFeatureUpdatesStartTime")
	$pauseNames.Add("PauseFeatureUpdatesEndTime")
	$pauseNames.Add("PauseQualityUpdatesStartTime")
	$pauseNames.Add("PauseQualityUpdatesEndTime")

# Registry through .NET; every key is closed before the hive unloads
function Set-Value($key, $name, $value) {
	$handle = [Microsoft.Win32.Registry]::LocalMachine.CreateSubKey("$softwareRoot\$key")
	try {
		if ($value -is [int]) {
			$handle.SetValue($name, $value, [Microsoft.Win32.RegistryValueKind]::DWord)
		} else {
			$handle.SetValue($name, [string]$value, [Microsoft.Win32.RegistryValueKind]::String)
		}
	} finally {
		$handle.Dispose()
	}
}

function Remove-Value($key, $name) {
	$handle = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey("$softwareRoot\$key", $true)
	if ($null -ne $handle) {
		try {
			$handle.DeleteValue($name, $false)
		} finally {
			$handle.Dispose()
		}
	}
}

if ($offline) {
	$result = Invoke-Reg "load", "HKLM\$softwareRoot", $softwareFile
	if ($result.ExitCode -ne 0) {
		throw "Unable to load $softwareFile`: $($result.Output)"
	}
}
try {
	switch ($mode) {
		"Pause" {
			# The values Settings > Windows Update > Pause writes: users see when it ends and can resume early
			if ($days -gt $windowsMaxPauseDays) {
				Set-Value $pauseKey "FlightSettingsMaxPauseDays" $days
			}
			$start = [DateTime]::UtcNow
			$end = $start.AddDays($days)
			foreach ($name in $pauseNames) {
				$time = if ($name -like "*StartTime") { $start } else { $end }
				Set-Value $pauseKey $name $time.ToString("yyyy-MM-ddTHH:mm:ssZ", [System.Globalization.CultureInfo]::InvariantCulture)
			}
			Write-Host "Windows Update paused for $days day(s), until $($end.ToString('yyyy-MM-dd HH:mm')) UTC; users can resume it in Settings"
		}
		"Disable" {
			# Policy: no automatic updates until the policy is removed (Resume), though users can still check by hand
			Set-Value $policyKey "NoAutoUpdate" 1
			Write-Host "Automatic Windows Update turned off by policy (NoAutoUpdate); run this step with Resume to turn it back on"
		}
		"Resume" {
			foreach ($name in $pauseNames) {
				Remove-Value $pauseKey $name
			}
			Remove-Value $pauseKey "FlightSettingsMaxPauseDays"
			Remove-Value $policyKey "NoAutoUpdate"
			Write-Host "Windows Update resumed: pause and NoAutoUpdate removed (other Windows Update policies are left as they are)"
		}
	}

	# Store app updates have their own switch, and are often most of the downloads after a deployment
	if ($mode -eq "Resume") {
		Remove-Value $storeKey "AutoDownload"
		Write-Host "Store app updates: back to the user's setting"
	} elseif ($storeApps) {
		Set-Value $storeKey "AutoDownload" 2
		Write-Host "Store app updates: automatic updates off (users can turn them back on in the Store)"
	}
} finally {
	if ($offline) {
		[System.GC]::Collect()
		[System.GC]::WaitForPendingFinalizers()
		$result = Invoke-Reg "unload", "HKLM\$softwareRoot"
		if ($result.ExitCode -ne 0) {
			Write-Warning "Unable to unload HKEY_LOCAL_MACHINE\$($softwareRoot): $($result.Output)"
		}
	}
}

# A download already under way carries on until Windows Update reads its settings again, so stop it: the services
# start again on demand and read the pause or policy then. A service that won't stop is a warning, not a failure.
if (-not $offline -and $mode -ne "Resume" -and $stopNow) {
	foreach ($name in "wuauserv", "UsoSvc") {
		$service = Get-Service -Name $name -ErrorAction SilentlyContinue
		if ($null -eq $service -or $service.Status -eq "Stopped") {
			continue
		}
		try {
			$service.Stop()
			$service.WaitForStatus("Stopped", [TimeSpan]::FromSeconds(60))
			Write-Host "Stopped $name, so downloads under way end now"
		} catch {
			Write-Warning "Unable to stop $name within a minute ($($_.Exception.Message)); downloads under way may carry on until it next reads its settings"
		}
	}
}

$global:LASTEXITCODE = 0
