Write-Host "Configure power plan"

Import-Module DeployR.Utility

$ErrorActionPreference = "Stop"

# Power settings belong to the running Windows, so this can't run in Windows PE
if (Test-Path "HKLM:\System\CurrentControlSet\Control\MiniNT") {
	throw "This step only runs in the full OS. Put it after Reboot."
}

# Subgroup and setting GUIDs (powercfg has no aliases for some of these on devices without a lid)
$settingIds = @{
	LidClose    = "4f971e89-eebd-4455-a8de-9e59040e7347", "5ca83367-6e45-459f-a27b-476b1d01c936"
	PowerButton = "4f971e89-eebd-4455-a8de-9e59040e7347", "7648efa3-dd9c-4e3e-b566-50f929386280"
	Screen      = "7516b95f-f776-4464-8c53-06167f40cc99", "3c0bc021-c8a8-4e07-a973-6b14cbcb2b7e"
	Sleep       = "238c9fa8-0aad-41ed-83f4-97be242c8f20", "29f6c1db-86da-48c5-9fdb-f2b67b1f44da"
	Hibernate   = "238c9fa8-0aad-41ed-83f4-97be242c8f20", "9d7815a6-7ee4-497e-8888-515a05f02364"
	UsbSuspend  = "2a737441-1930-4402-8d77-b2bebba308a3", "48e6b7a6-50f5-4782-a5d4-53bb8f07e226"
}

# Drop-down value -> powercfg value and name for the lid and power button
$buttonActions = @{
	DoNothing      = 0, "Do nothing"
	Sleep          = 1, "Sleep"
	Hibernate      = 2, "Hibernate"
	ShutDown       = 3, "Shut down"
	TurnOffDisplay = 4, "Turn off the display"
}

function Invoke-PowerCfg {
	param([string[]] $Arguments)
	# powercfg's messages on stderr are its answer; Windows PowerShell would otherwise stop on them
	$ErrorActionPreference = "Continue"
	$output = & powercfg.exe @Arguments 2>&1 | ForEach-Object { if ($_ -is [System.Management.Automation.ErrorRecord]) { $_.Exception.Message } else { "$_" } } | Out-String
	return [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $output.Trim() }
}

# Group Policy and MDM power settings override a plan's own values
$policyRoot = "HKLM:\SOFTWARE\Policies\Microsoft\Power\PowerSettings"
$mdmPowerPolicies = "HKLM:\SOFTWARE\Microsoft\PolicyManager\current\device\Power"

# Log what the step was given, so a blank option is easy to spot
$optionNames = "PowerPlan", "PowerPlanCustomGuid", "PowerActivate", "DeployRPowerPlan", "PowerLidCloseAC", "PowerLidCloseDC", "PowerButtonAC", "PowerButtonDC",
	"PowerScreenAC", "PowerScreenDC", "PowerSleepAC", "PowerSleepDC", "PowerHibernateAC", "PowerHibernateDC",
	"PowerUsbSuspendOff", "PowerHibernationOff", "PowerFastStartupOff"
$received = New-Object -TypeName 'System.Collections.Generic.List[System.String]'
foreach ($name in $optionNames) {
	$received.Add("$name='$((Get-Item -Path "tsenv:$name" -ErrorAction SilentlyContinue).Value)'")
}
Write-Host "Options: $($received -join ', ')"

#
# Pick the plan
#

# GUID -> name of every plan on this device
$plans = @{}
foreach ($line in (Invoke-PowerCfg "/list").Output -split "\r?\n") {
	if ($line -match "([0-9a-fA-F-]{36})\s+\((.+?)\)") {
		$plans[$Matches[1].ToLower()] = $Matches[2]
	}
}

# DeployR runs the task sequence on High performance and, when it ends, makes the plan in DeployRPowerPlan active
# (the plan that was active when DeployR started, unless the task sequence set another), so that's the plan that
# counts as active here
$restorePlan = "${TSEnv:DeployRPowerPlan}".Trim().Trim("{", "}").ToLower()

$choice = ${TSEnv:PowerPlan}
switch ($choice) {
	{ [string]::IsNullOrWhiteSpace($_) -or $_ -eq "Active" } {
		if ($restorePlan -match "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$") {
			$planGuid = $restorePlan
			Write-Host "Active plan: the plan DeployR makes active when the task sequence ends (DeployRPowerPlan)"
		} else {
			$active = (Invoke-PowerCfg "/getactivescheme").Output
			if ($active -notmatch "([0-9a-fA-F-]{36})") {
				throw "Unable to find the active power plan: $active"
			}
			$planGuid = $Matches[1].ToLower()
			Write-Warning "DeployRPowerPlan isn't set, so the plan active now is used; DeployR normally uses High performance during the task sequence"
		}
	}
	"Custom" {
		$planGuid = "${TSEnv:PowerPlanCustomGuid}".Trim().Trim("{", "}").ToLower()
		if ($planGuid -notmatch "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$") {
			throw "Custom plan GUID '${TSEnv:PowerPlanCustomGuid}' is not a GUID."
		}
	}
	default {
		$planGuid = $choice.ToLower()
	}
}
if (-not $plans.ContainsKey($planGuid)) {
	throw "Power plan $planGuid isn't on this device (it has: $(($plans.Values | Sort-Object) -join ', ')). Ultimate Performance only exists on some editions and devices."
}
$planName = $plans[$planGuid]
Write-Host "Modifying the $planName plan ($planGuid) in place"

# A policy that picks the active plan wins over this step's choice
$policyPlan = (Get-ItemProperty -Path $policyRoot -Name ActivePowerScheme -ErrorAction SilentlyContinue).ActivePowerScheme
if (-not [string]::IsNullOrWhiteSpace($policyPlan)) {
	Write-Warning "Group Policy makes $policyPlan the active plan, so Windows may switch away from the plan changed here."
}
if ((Test-Path -Path $mdmPowerPolicies) -and $null -ne (Get-Item -Path $mdmPowerPolicies).Property) {
	Write-Warning "MDM (for example Intune) power policies are set on this device and override plan settings they cover."
}

#
# Change its settings
#

$skipped = 0
$changed = 0
$notStored = New-Object -TypeName 'System.Collections.Generic.List[System.String]'

# Read a value back from a plan (hidden settings included); $null when it can't be read
function Get-PlanValue($scheme, $setting, $power) {
	$result = Invoke-PowerCfg "/qh", $scheme, $settingIds[$setting][0], $settingIds[$setting][1]
	if ($result.Output -match "Current $power Power Setting Index: 0x([0-9a-fA-F]+)") {
		return [Convert]::ToInt64($Matches[1], 16)
	}
	return $null
}

# Set one value for plugged in (AC) or on battery (DC) and check it was stored; a setting this device doesn't have is
# skipped with a warning
function Set-PlanValue($label, $setting, $power, $value, $display) {
	$verb = if ($power -eq "AC") { "/setacvalueindex" } else { "/setdcvalueindex" }
	$powerLabel = if ($power -eq "AC") { "plugged in" } else { "on battery" }
	$result = Invoke-PowerCfg $verb, $planGuid, $settingIds[$setting][0], $settingIds[$setting][1], ([string]$value)
	if ($result.ExitCode -ne 0) {
		Write-Warning "$label ($powerLabel) not changed, this device doesn't support it: $($result.Output)"
		$script:skipped++
		return
	}

	$stored = Get-PlanValue $planGuid $setting $power
	if ($null -ne $stored -and $stored -ne [long]$value) {
		Write-Warning "$label ($powerLabel) was set to $display but the plan still holds $stored"
		$script:notStored.Add("$label ($powerLabel)")
		return
	}
	Write-Host "$label ($powerLabel): $display"
	$script:changed++

	# A policy for the same setting overrides the plan
	$policyValue = (Get-ItemProperty -Path "$policyRoot\$($settingIds[$setting][1])" -Name "$($power)SettingIndex" -ErrorAction SilentlyContinue)."$($power)SettingIndex"
	if ($null -ne $policyValue) {
		Write-Warning "Group Policy sets $label ($powerLabel) to $policyValue, which overrides the plan"
	}
}

# Lid and power button: a drop-down value, or Unchanged
function Set-ButtonAction($label, $setting, $power, $choice) {
	if ([string]::IsNullOrWhiteSpace($choice) -or $choice -eq "Unchanged") {
		return
	}
	if (-not $buttonActions.ContainsKey($choice)) {
		throw "$label has an unknown action '$choice'."
	}
	Set-PlanValue $label $setting $power $buttonActions[$choice][0] $buttonActions[$choice][1]
}

# Timeouts: minutes, Never or 0 for never, blank for unchanged
function Set-Timeout($label, $setting, $power, $text) {
	if ([string]::IsNullOrWhiteSpace($text)) {
		return
	}
	$text = $text.Trim()
	if ($text -ieq "Never" -or $text -eq "0") {
		Set-PlanValue $label $setting $power 0 "Never"
	} elseif ($text -match "^\d+$") {
		Set-PlanValue $label $setting $power ([int]$text * 60) "$text minute(s)"
	} else {
		throw "$label must be a number of minutes, Never or 0 (got '$text')."
	}
}

Set-ButtonAction "Lid close action" "LidClose" "AC" ${TSEnv:PowerLidCloseAC}
Set-ButtonAction "Lid close action" "LidClose" "DC" ${TSEnv:PowerLidCloseDC}
Set-ButtonAction "Power button action" "PowerButton" "AC" ${TSEnv:PowerButtonAC}
Set-ButtonAction "Power button action" "PowerButton" "DC" ${TSEnv:PowerButtonDC}
Set-Timeout "Turn off the screen after" "Screen" "AC" ${TSEnv:PowerScreenAC}
Set-Timeout "Turn off the screen after" "Screen" "DC" ${TSEnv:PowerScreenDC}
Set-Timeout "Sleep after" "Sleep" "AC" ${TSEnv:PowerSleepAC}
Set-Timeout "Sleep after" "Sleep" "DC" ${TSEnv:PowerSleepDC}
Set-Timeout "Hibernate after" "Hibernate" "AC" ${TSEnv:PowerHibernateAC}
Set-Timeout "Hibernate after" "Hibernate" "DC" ${TSEnv:PowerHibernateDC}
if (${TSEnv:PowerUsbSuspendOff} -ieq "true") {
	Set-PlanValue "USB selective suspend" "UsbSuspend" "AC" 0 "Disabled"
	Set-PlanValue "USB selective suspend" "UsbSuspend" "DC" 0 "Disabled"
}

# Make it the active plan. Switching now wouldn't last: DeployR makes the plan in DeployRPowerPlan active when the
# task sequence ends, so hand it this plan instead (the task sequence keeps High performance until then)
if (${TSEnv:PowerActivate} -ieq "true") {
	$tsenv:DeployRPowerPlan = $planGuid
	$restorePlan = $planGuid
	Write-Host "$planName becomes the active plan when the task sequence ends (DeployRPowerPlan)"
}

# Re-apply the plan when it's active now, so its changes take effect straight away
$active = (Invoke-PowerCfg "/getactivescheme").Output
if ($active -match $planGuid) {
	$result = Invoke-PowerCfg "/setactive", $planGuid
	if ($result.ExitCode -ne 0) {
		throw "Unable to re-apply ${planName}: $($result.Output)"
	}
}

# Show the settings of the plan that will be active after the task sequence
$finalGuid = if ($plans.ContainsKey($restorePlan)) { $restorePlan } elseif ($active -match "([0-9a-fA-F-]{36})") { $Matches[1].ToLower() } else { "" }
if ($finalGuid -ne "") {
	if ($finalGuid -ne $planGuid) {
		Write-Warning "DeployR makes $($plans[$finalGuid]) the active plan when the task sequence ends, not $planName (turn on Make it the active plan to change that)"
	}
	$summary = New-Object -TypeName 'System.Collections.Generic.List[System.String]'
	foreach ($setting in "Screen", "Sleep", "Hibernate") {
		foreach ($power in "AC", "DC") {
			$seconds = Get-PlanValue $finalGuid $setting $power
			$text = if ($null -eq $seconds) { "?" } elseif ($seconds -eq 0) { "never" } else { "$([math]::Round($seconds / 60)) min" }
			$summary.Add("$setting $power $text")
		}
	}
	Write-Host "In effect after the task sequence ($($plans[$finalGuid])): $($summary -join ', ')"
}

#
# Machine-wide settings (not part of any plan)
#

if (${TSEnv:PowerHibernationOff} -ieq "true") {
	$result = Invoke-PowerCfg "/hibernate", "off"
	if ($result.ExitCode -ne 0) {
		throw "Unable to turn hibernation off: $($result.Output)"
	}
	Write-Host "Hibernation turned off"
}
if (${TSEnv:PowerFastStartupOff} -ieq "true") {
	Set-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power" -Name HiberbootEnabled -Value 0 -Type DWord
	Write-Host "Fast startup turned off"
}

if ($notStored.Count -gt 0) {
	throw "These settings did not stick in the $planName plan: $($notStored -join ', ')."
}
if ($changed -eq 0 -and $skipped -eq 0) {
	Write-Warning "No plan settings were chosen, so the $planName plan was not changed (check the Options line above)."
}
if ($skipped -gt 0) {
	Write-Host "Done: $changed setting(s) changed, $skipped skipped because this device doesn't support them"
} else {
	Write-Host "Done: $changed setting(s) changed"
}
$global:LASTEXITCODE = 0
