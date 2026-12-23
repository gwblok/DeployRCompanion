Write-Host "Remove apps"

Import-Module DeployR.Utility

$ErrorActionPreference = "Stop"

# Drive letters.  Change them here; everything below is built from these.
$osDrive = "S:"   # Applied OS in Windows PE, when DeployR's OSDTargetSystemDrive variable isn't set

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
	return ,$patterns
}

# The first pattern matching the name, or $null
function Find-Pattern($patterns, $name) {
	foreach ($pattern in $patterns) {
		if ($pattern.IsMatch($name)) {
			return $pattern.ToString()
		}
	}
	return $null
}

$includePatterns = Get-Patterns ${TSEnv:AppxInclude} "Include"
$excludePatterns = Get-Patterns ${TSEnv:AppxExclude} "Exclude"
$previewOnly = ${TSEnv:AppxPreviewOnly} -ieq "true"
if ($includePatterns.Count -eq 0) {
	throw "No include patterns specified."
}
Write-Host "Include patterns: $($includePatterns.Count), exclude patterns: $($excludePatterns.Count)"

# In Windows PE, work on the applied OS; otherwise on the running OS
$inWinPE = Test-Path "HKLM:\System\CurrentControlSet\Control\MiniNT"
if ($inWinPE) {
	$targetDrive = ${TSEnv:OSDTargetSystemDrive}
	if ([string]::IsNullOrWhiteSpace($targetDrive)) {
		$targetDrive = $osDrive
	}
	# Accept S, S: or S:\ and use S:
	$targetDrive = $targetDrive.Trim().TrimEnd("\").TrimEnd(":") + ":"
	$imagePath = "$targetDrive\"
	if (-not (Test-Path -Path "$($imagePath)Windows" -PathType Container)) {
		throw "No applied OS found at $imagePath. Put this step after Apply OS."
	}
	Write-Host "Windows PE detected, removing provisioned apps from the applied OS at $imagePath"
	$provisioned = Get-AppxProvisionedPackage -Path $imagePath
} else {
	Write-Host "Full OS detected, removing provisioned apps and apps installed for existing users"
	$provisioned = Get-AppxProvisionedPackage -Online
}
if ($previewOnly) {
	Write-Host "Preview only, nothing will be removed"
}

$removed = 0
$failures = New-Object -TypeName 'System.Collections.Generic.List[System.String]'

# Provisioned apps (installed for each new user)
foreach ($package in $provisioned | Sort-Object -Property DisplayName) {
	$name = $package.DisplayName
	$included = Find-Pattern $includePatterns $name
	if ($null -eq $included) {
		Write-Host "Keeping provisioned app $name"
		continue
	}
	$excluded = Find-Pattern $excludePatterns $name
	if ($null -ne $excluded) {
		Write-Host "Keeping provisioned app $name (excluded by '$excluded')"
		continue
	}
	if ($previewOnly) {
		Write-Host "Would remove provisioned app $name (matched '$included')"
		continue
	}
	try {
		Write-Host "Removing provisioned app $name (matched '$included')"
		if ($inWinPE) {
			$null = Remove-AppxProvisionedPackage -Path $imagePath -PackageName $package.PackageName
		} else {
			$null = Remove-AppxProvisionedPackage -Online -PackageName $package.PackageName
		}
		Write-Host "Removed provisioned app $name"
		$removed++
	} catch {
		Write-Warning "Unable to remove provisioned app ${name}: $($_.Exception.Message)"
		$failures.Add($name)
	}
}

# Apps already installed for user profiles (full OS only; an offline image has none)
if (-not $inWinPE) {
	foreach ($app in Get-AppxPackage -AllUsers | Sort-Object -Property Name) {
		$included = Find-Pattern $includePatterns $app.Name
		if ($null -eq $included -or $null -ne (Find-Pattern $excludePatterns $app.Name)) {
			continue
		}
		if ($app.NonRemovable) {
			Write-Host "Skipping installed app $($app.Name), Windows marks it non-removable"
			continue
		}
		if ($app.IsFramework) {
			Write-Host "Skipping installed framework $($app.PackageFullName), apps depend on it"
			continue
		}
		if ($previewOnly) {
			Write-Host "Would remove installed app $($app.PackageFullName) (matched '$included')"
			continue
		}
		try {
			Write-Host "Removing installed app $($app.PackageFullName) (matched '$included')"
			Remove-AppxPackage -Package $app.PackageFullName -AllUsers
			Write-Host "Removed installed app $($app.PackageFullName)"
			$removed++
		} catch {
			Write-Warning "Unable to remove installed app $($app.PackageFullName): $($_.Exception.Message)"
			$failures.Add($app.PackageFullName)
		}
	}
}

if ($previewOnly) {
	Write-Host "Preview complete"
} elseif ($failures.Count -gt 0) {
	Write-Warning "Removed $removed app(s), $($failures.Count) could not be removed: $($failures -join ', ')"
} else {
	Write-Host "Removed $removed app(s)"
}
$global:LASTEXITCODE = 0
