Write-Host "Configure autologon (Sysinternals)"

Import-Module DeployR.Utility

$ErrorActionPreference = "Stop"

# Autologon stores the password for the running Windows, so this can't run in Windows PE
if (Test-Path "HKLM:\System\CurrentControlSet\Control\MiniNT") {
	throw "This step only runs in the full OS. Put it after Reboot."
}

# Resolve-DeployRVariables won't take an empty string, and blank options are allowed
function Resolve-Option($value) {
	if ([string]::IsNullOrWhiteSpace($value)) {
		return ""
	}
	return Resolve-DeployRVariables $value
}

# Quote one command-line argument the way Windows programs parse them (quotes and trailing backslashes escaped)
function ConvertTo-Argument($value) {
	$escaped = [regex]::Replace($value, '(\\*)"', { param($match) $match.Groups[1].Value * 2 + '\"' })
	$escaped = [regex]::Replace($escaped, '(\\+)$', { param($match) $match.Groups[1].Value * 2 })
	return "`"$escaped`""
}

$userName = Resolve-Option ${TSEnv:AutologonUserName}
$domain = Resolve-Option ${TSEnv:AutologonDomain}
if ([string]::IsNullOrWhiteSpace($userName)) {
	throw "No user name specified."
}
if ([string]::IsNullOrWhiteSpace($domain)) {
	$domain = $env:COMPUTERNAME
}

# The password comes from a DeployR secret when one is named, otherwise from the step's password option.
# Option names containing PASSWORD or SECRET are never logged by DeployR, and the value is never written here.
$secretName = Resolve-Option ${TSEnv:AutologonSecretName}
if (-not [string]::IsNullOrWhiteSpace($secretName)) {
	try {
		$securePassword = Get-Secret -Vault DeployR -Name $secretName -ErrorAction Stop
	} catch {
		throw "Unable to read DeployR secret '$secretName': $($_.Exception.Message)"
	}
	if ($securePassword -isnot [securestring]) {
		throw "DeployR secret '$secretName' is not a password (string) secret."
	}
	$password = (New-Object -TypeName 'System.Net.NetworkCredential' -ArgumentList "", $securePassword).Password
	$passwordSource = "DeployR secret '$secretName'"
} else {
	$password = ${TSEnv:AutologonPassword}
	$passwordSource = "the step's password option"
}
if ([string]::IsNullOrEmpty($password)) {
	throw "No password: set a secret name or a password."
}

# Find Autologon for this architecture in the content item
switch ($env:PROCESSOR_ARCHITECTURE) {
	"ARM64" { $architecture = "arm64"; $exeName = "Autologon64a.exe" }
	"x86" { $architecture = "x86"; $exeName = "Autologon.exe" }
	default { $architecture = "x64"; $exeName = "Autologon64.exe" }
}
$contentFolder = ${TSEnv:_Content-AutologonContent}
if (-not [string]::IsNullOrWhiteSpace($contentFolder)) {
	# The content has one folder per architecture; a plain extracted zip works too
	$exePath = Join-Path -Path $contentFolder -ChildPath "$architecture\$exeName"
	if (-not (Test-Path -Path $exePath -PathType Leaf)) {
		$exePath = Get-ChildItem -Path $contentFolder -Filter $exeName -Recurse -File | Select-Object -First 1 -ExpandProperty FullName
	}
	if ($null -eq $exePath) {
		throw "The Autologon content has no $exeName for $architecture."
	}
	Write-Host "Using $exePath from the Autologon content ($architecture)"
} else {
	# Nothing is downloaded during a deployment: Autologon comes from content
	throw "No Autologon content attached. Attach the Sysinternals Autologon content item."
}

# Only run it if Microsoft signed it
$signature = Get-AuthenticodeSignature -FilePath $exePath
if ($signature.Status -ne "Valid" -or $signature.SignerCertificate.Subject -notmatch "O=Microsoft Corporation") {
	throw "$exePath is not validly signed by Microsoft (signature status: $($signature.Status))."
}
Write-Host "Signature checked: $($signature.SignerCertificate.Subject)"

# Configure it.  /accepteula accepts the Sysinternals licence so no dialog appears.
Write-Host "Configuring autologon for $domain\$userName, password from $passwordSource"
$arguments = "/accepteula $(ConvertTo-Argument $userName) $(ConvertTo-Argument $domain) $(ConvertTo-Argument $password)"
$process = Start-Process -FilePath $exePath -ArgumentList $arguments -Wait -PassThru -WindowStyle Hidden
$arguments = $null
$password = $null
$securePassword = $null

# Check it took, rather than relying on Autologon's exit code
$winlogon = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon"
$settings = Get-ItemProperty -Path $winlogon
if ($settings.AutoAdminLogon -ne "1" -or $settings.DefaultUserName -ne $userName) {
	throw "Autologon did not configure Windows (exit code $($process.ExitCode), AutoAdminLogon = '$($settings.AutoAdminLogon)', DefaultUserName = '$($settings.DefaultUserName)')."
}

# Limit the number of automatic logons, or clear an old limit
$logonCount = ${TSEnv:AutologonCount}
if (-not [string]::IsNullOrWhiteSpace($logonCount) -and [int]$logonCount -gt 0) {
	Write-Host "Limiting autologon to $logonCount logon(s)"
	Set-ItemProperty -Path $winlogon -Name AutoLogonCount -Value ([int]$logonCount) -Type DWord
} elseif ($null -ne $settings.AutoLogonCount) {
	Write-Host "Removing the previous autologon limit"
	Remove-ItemProperty -Path $winlogon -Name AutoLogonCount
}

Write-Host "Autologon configured for $domain\$userName"
$global:LASTEXITCODE = 0
