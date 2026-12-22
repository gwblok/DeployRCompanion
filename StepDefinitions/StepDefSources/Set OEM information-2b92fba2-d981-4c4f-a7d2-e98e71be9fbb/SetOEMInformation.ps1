Write-Host "Set OEM information"

Import-Module DeployR.Utility

$ErrorActionPreference = "Stop"

# Drive letters.  Change them here; everything below is built from these.
$osDrive = "S:"            # Applied OS in Windows PE, when DeployR's OSDTargetSystemDrive variable isn't set
$installedOSDrive = "C:"   # The same OS once it boots (where the registry points for the logo)

# Step option -> registry value.  The options carry an OEM prefix so they don't hide the
# Manufacturer and Model variables set by gather (step options become task sequence variables).
$valueMap = [ordered]@{
	OEMManufacturer = "Manufacturer"
	OEMModel        = "Model"
	OEMSupportPhone = "SupportPhone"
	OEMSupportHours = "SupportHours"
	OEMSupportURL   = "SupportURL"
}

$values = [ordered]@{}
foreach ($option in $valueMap.Keys) {
	$raw = (Get-Item -Path "tsenv:$option").Value
	if ([string]::IsNullOrWhiteSpace($raw)) {
		continue
	}
	$resolved = Resolve-DeployRVariables $raw
	if (-not [string]::IsNullOrWhiteSpace($resolved)) {
		$values[$valueMap[$option]] = $resolved
	}
}

# Find the logo (optional): base64 text, or a content item holding a .bmp
$logoBytes = $null
$logoBase64 = ${TSEnv:OEMLogoBase64}
$logoFolder = ${TSEnv:_Content-OEMLogo}
if (-not [string]::IsNullOrWhiteSpace($logoBase64)) {
	if (-not [string]::IsNullOrWhiteSpace($logoFolder)) {
		Write-Warning "Both logo base64 and logo content are set, using the base64 logo"
	}
	# Accept a data URI and line breaks
	$logoBase64 = ($logoBase64 -replace "^\s*data:[^,]*,", "") -replace "\s", ""
	try {
		$logoBytes = [Convert]::FromBase64String($logoBase64)
	} catch {
		throw "The logo base64 text is not valid base64."
	}
} elseif (-not [string]::IsNullOrWhiteSpace($logoFolder)) {
	$logoFile = ${TSEnv:_ContentFile-OEMLogo}
	if (-not [string]::IsNullOrWhiteSpace($logoFile) -and $logoFile.EndsWith(".bmp", [StringComparison]::OrdinalIgnoreCase)) {
		$logoSource = Join-Path -Path $logoFolder -ChildPath $logoFile
	} else {
		$logoSource = Get-ChildItem -Path $logoFolder -Filter *.bmp -Recurse -File | Select-Object -First 1 -ExpandProperty FullName
	}
	if ($null -eq $logoSource) {
		throw "The logo content has no .bmp file."
	}
	$logoBytes = [System.IO.File]::ReadAllBytes($logoSource)
}
if ($null -ne $logoBytes -and ($logoBytes.Length -lt 2 -or $logoBytes[0] -ne 0x42 -or $logoBytes[1] -ne 0x4D)) {
	throw "The logo is not a .bmp file."
}

if ($values.Count -eq 0 -and $null -eq $logoBytes) {
	Write-Host "No OEM information specified, nothing to do"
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
# In Windows PE, write to the offline SOFTWARE hive of the applied OS; otherwise to the running OS
$inWinPE = Test-Path "HKLM:\System\CurrentControlSet\Control\MiniNT"
$hiveName = "DeployR_OEM_SOFTWARE"
if ($inWinPE) {
	$targetDrive = ${TSEnv:OSDTargetSystemDrive}
	if ([string]::IsNullOrWhiteSpace($targetDrive)) {
		$targetDrive = $osDrive
	}
	# Accept S, S: or S:\ and use S:
	$targetDrive = $targetDrive.Trim().TrimEnd("\").TrimEnd(":") + ":"
	$windowsPath = "$targetDrive\Windows"
	$logoValue = "$installedOSDrive\Windows\System32\OEM\OEMLogo.bmp"
	$keyPath = "$hiveName\Microsoft\Windows\CurrentVersion\OEMInformation"

	Write-Host "Loading offline SOFTWARE hive from $windowsPath"
	$result = Invoke-Reg "load", "HKLM\$hiveName", "$windowsPath\System32\config\SOFTWARE"
	if ($result.ExitCode -ne 0) {
		throw "Unable to load the offline SOFTWARE hive ($windowsPath\System32\config\SOFTWARE): $($result.Output)"
	}
} else {
	$windowsPath = $env:SystemRoot
	$logoValue = "$windowsPath\System32\OEM\OEMLogo.bmp"
	$keyPath = "SOFTWARE\Microsoft\Windows\CurrentVersion\OEMInformation"
}

try {
	if ($null -ne $logoBytes) {
		Write-Host "Writing logo to $windowsPath\System32\OEM\OEMLogo.bmp"
		$null = MkDir "$windowsPath\System32\OEM" -Force
		[System.IO.File]::WriteAllBytes("$windowsPath\System32\OEM\OEMLogo.bmp", $logoBytes)
		$values["Logo"] = $logoValue
	}

	$key = [Microsoft.Win32.Registry]::LocalMachine.CreateSubKey($keyPath)
	try {
		foreach ($name in $values.Keys) {
			Write-Host "Setting OEM $name = $($values[$name])"
			$key.SetValue($name, $values[$name], [Microsoft.Win32.RegistryValueKind]::String)
		}
	} finally {
		$key.Dispose()
	}
} finally {
	if ($inWinPE) {
		# Release any handles before unloading, or the unload fails and the hive stays locked
		[GC]::Collect()
		[GC]::WaitForPendingFinalizers()
		Write-Host "Unloading offline SOFTWARE hive"
		$result = Invoke-Reg "unload", "HKLM\$hiveName"
		if ($result.ExitCode -ne 0) {
			throw "Unable to unload the offline SOFTWARE hive: $($result.Output)"
		}
	}
}
