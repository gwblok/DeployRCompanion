Write-Host "Set file association"

Import-Module DeployR.Utility

$ErrorActionPreference = "Stop"

# Drive letters.  Change them here; everything below is built from these.
$osDrive = "S:"   # Applied OS in Windows PE, when DeployR's OSDTargetSystemDrive variable isn't set

$mountPrefix = "DeployR_"

# DeployR variables are replaced; any other %name% (such as %SystemRoot%) is kept, so it's expanded on the device
# whenever a file is opened (in Windows PE it would otherwise become the Windows PE drive)
function Resolve-Option($value) {
	if ([string]::IsNullOrWhiteSpace($value)) {
		return ""
	}
	return [regex]::Replace($value.Trim(), '%([^%\s]+)%', {
		param($match)
		$name = $match.Groups[1].Value
		if ($null -ne [System.Environment]::GetEnvironmentVariable($name)) {
			return $match.Value
		}
		$variable = Get-Item -Path "tsenv:$name" -ErrorAction SilentlyContinue
		if ($null -ne $variable) { $variable.Value } else { $match.Value }
	})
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
# The Windows to change
#

$offline = Test-Path "HKLM:\System\CurrentControlSet\Control\MiniNT"
if ($offline) {
	$targetDrive = ${TSEnv:OSDTargetSystemDrive}
	if ([string]::IsNullOrWhiteSpace($targetDrive)) {
		$targetDrive = $osDrive
	}
	$targetDrive = $targetDrive.Trim().TrimEnd("\").TrimEnd(":") + ":"
	$windowsFolder = "$targetDrive\Windows"
	if (-not (Test-Path -Path "$windowsFolder\System32\config\SOFTWARE" -PathType Leaf)) {
		throw "No applied OS found at $targetDrive. Put this step after Apply OS."
	}
	Write-Host "Windows PE detected, changing the applied OS at $targetDrive"
} else {
	$targetDrive = $env:SystemDrive
	$windowsFolder = $env:SystemRoot
	Write-Host "Full OS detected, changing this Windows (users who already signed in keep their own choice)"
}

#
# The options
#

$extensions = New-Object -TypeName 'System.Collections.Generic.List[System.String]'
foreach ($entry in "$(${TSEnv:AssociationExtensions})" -split "[,;\s]+") {
	$entry = $entry.Trim().ToLower()
	if ($entry -eq "") {
		continue
	}
	if (-not $entry.StartsWith(".")) {
		$entry = ".$entry"
	}
	if (-not $extensions.Contains($entry)) {
		$extensions.Add($entry)
	}
}
if ($extensions.Count -eq 0) {
	throw "No file extensions set."
}

$program = Resolve-Option ${TSEnv:AssociationProgram}
if ($program -eq "") {
	throw "No program set."
}
$program = $program.Trim('"')
$progId = "${TSEnv:AssociationProgId}".Trim()
if ($progId -eq "") {
	$progId = "Log.File"
}
$applicationName = "${TSEnv:AssociationAppName}".Trim()
if ($applicationName -eq "") {
	$applicationName = [System.IO.Path]::GetFileNameWithoutExtension($program)
}
$description = "${TSEnv:AssociationDescription}".Trim()
Write-Host "Options: extensions $($extensions -join ', '), program $program, ProgId $progId, name $applicationName"

# Where the program is on the target: in Windows PE, the Windows PE drive in an expanded path becomes the OS drive
$programOnTarget = [System.Environment]::ExpandEnvironmentVariables($program)
if ($offline -and $programOnTarget -like "$env:SystemDrive\*") {
	$programOnTarget = $targetDrive + $programOnTarget.Substring($env:SystemDrive.Length)
}

# The program from the content (CMTrace.exe out of the box), copied into place only when it's missing, so a copy
# already there (a newer one, say) is kept
$contentFolder = ${TSEnv:_Content-AssociationContent}
$programName = [System.IO.Path]::GetFileName($programOnTarget)
if (Test-Path -Path $programOnTarget -PathType Leaf) {
	Write-Host "$programOnTarget is already there, kept as it is"
} elseif (-not [string]::IsNullOrWhiteSpace($contentFolder)) {
	$source = Join-Path -Path $contentFolder -ChildPath $programName
	if (-not (Test-Path -Path $source -PathType Leaf)) {
		Write-Warning "The program content has no $programName, so nothing is copied"
	} else {
		$null = New-Item -ItemType Directory -Path (Split-Path -Path $programOnTarget -Parent) -Force
		Copy-Item -Path $source -Destination $programOnTarget -Force
		Write-Host "Copied $programName from the content to $programOnTarget"
	}
}
if (-not (Test-Path -Path $programOnTarget -PathType Leaf)) {
	Write-Warning "$program isn't at $programOnTarget yet; the association is set anyway, so copy it there before anyone opens a file"
}

#
# The ProgId and extensions, machine-wide (HKLM\SOFTWARE\Classes)
#

$loaded = $false
if ($offline) {
	$softwareFile = "$windowsFolder\System32\config\SOFTWARE"
	$result = Invoke-Reg "load", "HKLM\$($mountPrefix)SOFTWARE", $softwareFile
	if ($result.ExitCode -ne 0) {
		throw "Unable to load $softwareFile`: $($result.Output)"
	}
	$loaded = $true
	$classesPath = "$($mountPrefix)SOFTWARE\Classes"
} else {
	$classesPath = "SOFTWARE\Classes"
}

# Set one value under HKLM, closing the key straight away so the hive can be unloaded
function Set-ClassValue($path, $name, $value, $kind) {
	$key = [Microsoft.Win32.Registry]::LocalMachine.CreateSubKey("$classesPath\$path")
	try {
		$key.SetValue($name, $value, $kind)
	} finally {
		$key.Dispose()
	}
}

try {
	$command = "`"$program`" `"%1`""
	if ($description -ne "") {
		Set-ClassValue $progId "" $description ([Microsoft.Win32.RegistryValueKind]::String)
	}
	Set-ClassValue "$progId\DefaultIcon" "" "$program,0" ([Microsoft.Win32.RegistryValueKind]::ExpandString)
	Set-ClassValue "$progId\shell\open\command" "" $command ([Microsoft.Win32.RegistryValueKind]::ExpandString)
	Write-Host "ProgId $progId opens files with $command"
	foreach ($extension in $extensions) {
		Set-ClassValue $extension "" $progId ([Microsoft.Win32.RegistryValueKind]::String)
		Set-ClassValue "$extension\OpenWithProgids" $progId (New-Object -TypeName 'System.Byte[]' -ArgumentList 0) ([Microsoft.Win32.RegistryValueKind]::None)
	}
	Write-Host "Extensions set to $($progId): $($extensions -join ', ')"

	# A default associations policy replaces the file below
	$policy = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey(($classesPath -replace '\\Classes$', "\Policies\Microsoft\Windows\System"))
	if ($null -ne $policy) {
		try {
			$policyFile = $policy.GetValue("DefaultAssociationsConfiguration")
		} finally {
			$policy.Dispose()
		}
		if (-not [string]::IsNullOrWhiteSpace($policyFile)) {
			Write-Warning "Group Policy sets the default associations file to $policyFile, which is used instead of OEMDefaultAssociations.xml"
		}
	}
} finally {
	if ($loaded) {
		[GC]::Collect()
		[GC]::WaitForPendingFinalizers()
		$result = Invoke-Reg "unload", "HKLM\$($mountPrefix)SOFTWARE"
		if ($result.ExitCode -ne 0) {
			Write-Warning "Unable to unload HKEY_LOCAL_MACHINE\$($mountPrefix)SOFTWARE: $($result.Output)"
		}
	}
}

#
# The default for each new user: Windows sets every new user's associations at first sign-in from
# OEMDefaultAssociations.xml (which maps .log to Notepad), so change the entries there
#

$associationsFile = "$windowsFolder\System32\OEMDefaultAssociations.xml"
$document = New-Object -TypeName 'System.Xml.XmlDocument'
$document.PreserveWhitespace = $true
if (Test-Path -Path $associationsFile -PathType Leaf) {
	$document.Load($associationsFile)
} else {
	$document.LoadXml("<?xml version=`"1.0`" encoding=`"UTF-8`"?>`r`n<DefaultAssociations>`r`n</DefaultAssociations>`r`n")
}
$rootNode = $document.DocumentElement
foreach ($extension in $extensions) {
	$node = $rootNode.SelectNodes("Association") | Where-Object { $_.GetAttribute("Identifier") -ieq $extension } | Select-Object -First 1
	if ($null -eq $node) {
		$node = $document.CreateElement("Association")
		$null = $rootNode.AppendChild($document.CreateWhitespace("  "))
		$null = $rootNode.AppendChild($node)
		$null = $rootNode.AppendChild($document.CreateWhitespace("`r`n"))
		$was = "nothing"
	} else {
		$was = $node.GetAttribute("ApplicationName")
	}
	# Only the three attributes: the upgrade rules on Windows' own entries would hand the extension back
	$node.RemoveAllAttributes()
	$node.SetAttribute("Identifier", $extension)
	$node.SetAttribute("ProgId", $progId)
	$node.SetAttribute("ApplicationName", $applicationName)
	Write-Host "New users: $extension opens with $applicationName (was $was)"
}
$settings = New-Object -TypeName 'System.Xml.XmlWriterSettings'
$settings.Encoding = New-Object -TypeName 'System.Text.UTF8Encoding' -ArgumentList $false
$writer = [System.Xml.XmlWriter]::Create($associationsFile, $settings)
try {
	$document.Save($writer)
} finally {
	$writer.Dispose()
}
Write-Host "Default associations saved: $associationsFile"

$global:LASTEXITCODE = 0
