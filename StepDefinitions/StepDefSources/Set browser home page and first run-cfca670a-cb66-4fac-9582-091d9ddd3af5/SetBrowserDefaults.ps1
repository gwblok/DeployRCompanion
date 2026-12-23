Write-Host "Set browser home page and first run"

Import-Module DeployR.Utility

$ErrorActionPreference = "Stop"

# Drive letters.  Change them here; everything below is built from these.
$osDrive = "S:"   # Applied OS in Windows PE, when DeployR's OSDTargetSystemDrive variable isn't set

$mountPrefix = "DeployR_"

# Environment variables first, then DeployR variables (which would blank unknown names)
function Resolve-Option($value) {
	if ([string]::IsNullOrWhiteSpace($value)) {
		return ""
	}
	$value = [System.Environment]::ExpandEnvironmentVariables($value.Trim())
	return Resolve-DeployRVariables $value
}

# Home pages: the first is the home page, and all of them open at startup
$pages = New-Object -TypeName 'System.Collections.Generic.List[System.String]'
foreach ($page in ((Resolve-Option ${TSEnv:BrowserHomePages}) -split '[,\s]+')) {
	if ($page -ne "") {
		$pages.Add($page)
	}
}
$previousSession = ${TSEnv:BrowserStartup} -ieq "PreviousSession"
$quiet = ${TSEnv:BrowserQuietFirstRun} -ine "false"
$browsers = New-Object -TypeName 'System.Collections.Generic.List[System.String]'
foreach ($name in "Edge", "Chrome", "Firefox") {
	if ((Get-Item -Path "tsenv:Browser$name" -ErrorAction SilentlyContinue).Value -ine "false") {
		$browsers.Add($name)
	}
}
if ($browsers.Count -eq 0) {
	Write-Host "No browsers chosen, nothing to do"
	$global:LASTEXITCODE = 0
	return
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
	$programFiles = "$targetDrive\Program Files"
	$softwareRoot = "$($mountPrefix)SOFTWARE"
	Write-Host "Windows PE detected, changing the applied OS at $targetDrive"
} else {
	$programFiles = $env:ProgramFiles
	$softwareRoot = "SOFTWARE"
	Write-Host "Full OS detected, changing this Windows"
}

# Policy values, through .NET so JSON and empty strings need no quoting; every key is closed before the hive unloads
function Set-PolicyValue($key, $name, $value) {
	$handle = [Microsoft.Win32.Registry]::LocalMachine.CreateSubKey("$softwareRoot\Policies\$key")
	try {
		if ($value -is [int]) {
			$handle.SetValue($name, $value, [Microsoft.Win32.RegistryValueKind]::DWord)
		} elseif ($value -is [System.Array]) {
			$handle.SetValue($name, [string[]]$value, [Microsoft.Win32.RegistryValueKind]::MultiString)
		} else {
			$handle.SetValue($name, [string]$value, [Microsoft.Win32.RegistryValueKind]::String)
		}
	} finally {
		$handle.Dispose()
	}
}

# A numbered list key (1, 2, 3...), replacing whatever list was there
function Set-PolicyList($key, $values) {
	[Microsoft.Win32.Registry]::LocalMachine.DeleteSubKeyTree("$softwareRoot\Policies\$key", $false)
	for ($index = 0; $index -lt $values.Count; $index++) {
		Set-PolicyValue $key ([string]($index + 1)) $values[$index]
	}
}

# Edge and Chrome share their policy names; Recommended ones are defaults users can change
function Set-ChromiumStartup($key) {
	if ($pages.Count -gt 0) {
		Set-PolicyValue "$key\Recommended" "HomepageLocation" $pages[0]
		Set-PolicyValue "$key\Recommended" "HomepageIsNewTabPage" 0
		Set-PolicyValue "$key\Recommended" "ShowHomeButton" 1
	}
	if ($previousSession) {
		Set-PolicyValue "$key\Recommended" "RestoreOnStartup" 1
	} elseif ($pages.Count -gt 0) {
		Set-PolicyValue "$key\Recommended" "RestoreOnStartup" 4
		Set-PolicyList "$key\Recommended\RestoreOnStartupURLs" $pages
	}
}

if ($offline) {
	$result = Invoke-Reg "load", "HKLM\$softwareRoot", $softwareFile
	if ($result.ExitCode -ne 0) {
		throw "Unable to load $softwareFile`: $($result.Output)"
	}
}
try {
	$startup = if ($previousSession) { "previous session" } elseif ($pages.Count -gt 0) { $pages -join ", " } else { "browser default" }

	if ($browsers.Contains("Edge")) {
		Set-ChromiumStartup "Microsoft\Edge"
		if ($quiet) {
			# First run only: no welcome pages, import, promotional tabs or default browser campaigns
			Set-PolicyValue "Microsoft\Edge" "HideFirstRunExperience" 1
			Set-PolicyValue "Microsoft\Edge" "AutoImportAtFirstRun" 4
			Set-PolicyValue "Microsoft\Edge" "PromotionalTabsEnabled" 0
			Set-PolicyValue "Microsoft\Edge" "ShowRecommendationsEnabled" 0
			Set-PolicyValue "Microsoft\Edge" "DefaultBrowserSettingsCampaignEnabled" 0
		}
		Write-Host "Edge: starts on $startup$(if ($quiet) { ', quiet first run' })"
	}

	if ($browsers.Contains("Chrome")) {
		Set-ChromiumStartup "Google\Chrome"
		if ($quiet) {
			Set-PolicyValue "Google\Chrome" "PromotionalTabsEnabled" 0
			Set-PolicyValue "Google\Chrome" "PrivacySandboxPromptEnabled" 0
			# The welcome, sign-in and default browser screens are skipped by initial_preferences next to chrome.exe,
			# read when each new profile is made
			$chromeFolder = "$programFiles\Google\Chrome\Application"
			if (Test-Path -Path $chromeFolder -PathType Container) {
				$preferencesFile = Join-Path -Path $chromeFolder -ChildPath "initial_preferences"
				$preferences = if (Test-Path -Path $preferencesFile -PathType Leaf) { Get-Content -Path $preferencesFile -Raw | ConvertFrom-Json -AsHashtable } else { @{} }
				if (-not $preferences.ContainsKey("distribution")) {
					$preferences.distribution = @{}
				}
				$preferences.distribution.skip_first_run_ui = $true
				$preferences.distribution.suppress_first_run_default_browser_prompt = $true
				$preferences.distribution.suppress_first_run_bubble = $true
				$preferences.distribution.import_bookmarks = $false
				$preferences.distribution.import_history = $false
				$preferences.distribution.import_home_page = $false
				$preferences.distribution.import_search_engine = $false
				$preferences.sync_promo = @{ show_on_first_run_allowed = $false }
				[System.IO.File]::WriteAllText($preferencesFile, ($preferences | ConvertTo-Json -Depth 10), (New-Object -TypeName 'System.Text.UTF8Encoding' -ArgumentList $false))
				Write-Host "Chrome: first run screens skipped ($preferencesFile)"
			} else {
				Write-Warning "Chrome isn't installed at $chromeFolder yet, so its welcome screens stay; put this step after Chrome is installed to skip them"
			}
		}
		Write-Host "Chrome: starts on $startup$(if ($quiet) { ', quiet first run' })"
	}

	if ($browsers.Contains("Firefox")) {
		if ($pages.Count -gt 0) {
			Set-PolicyValue "Mozilla\Firefox\Homepage" "URL" $pages[0]
			Set-PolicyList "Mozilla\Firefox\Homepage\Additional" ([string[]]($pages | Select-Object -Skip 1))
			Set-PolicyValue "Mozilla\Firefox" "ShowHomeButton" 1
		}
		if ($previousSession -or $pages.Count -gt 0) {
			Set-PolicyValue "Mozilla\Firefox\Homepage" "StartPage" $(if ($previousSession) { "previous-session" } else { "homepage" })
			Set-PolicyValue "Mozilla\Firefox\Homepage" "Locked" 0
		}
		if ($quiet) {
			# Empty pages mean none: no welcome, what's new or privacy notice tabs, no default browser check, no tours
			Set-PolicyValue "Mozilla\Firefox" "OverrideFirstRunPage" ""
			Set-PolicyValue "Mozilla\Firefox" "OverridePostUpdatePage" ""
			Set-PolicyValue "Mozilla\Firefox" "DontCheckDefaultBrowser" 1
			Set-PolicyValue "Mozilla\Firefox\UserMessaging" "SkipOnboarding" 1
			Set-PolicyValue "Mozilla\Firefox\UserMessaging" "ExtensionRecommendations" 0
			Set-PolicyValue "Mozilla\Firefox\UserMessaging" "FeatureRecommendations" 0
			Set-PolicyValue "Mozilla\Firefox\UserMessaging" "MoreFromMozilla" 0
			Set-PolicyValue "Mozilla\Firefox\UserMessaging" "Locked" 0
			Set-PolicyValue "Mozilla\Firefox" "Preferences" ([string[]]('{ "datareporting.policy.firstRunURL": { "Value": "", "Status": "default" } }'))
		}
		Write-Host "Firefox: starts on $startup$(if ($quiet) { ', quiet first run' })"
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

$global:LASTEXITCODE = 0
