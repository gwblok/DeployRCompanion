Write-Host "Install PowerShell modules"

Import-Module DeployR.Utility

$ErrorActionPreference = "Stop"

# Drive letters.  Change them here; everything below is built from these.
$osDrive = "S:"   # Applied OS in Windows PE, when DeployR's OSDTargetSystemDrive variable isn't set

$defaultRepository = "https://www.powershellgallery.com/api/v2"
$workFolder = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath "PowerShellModules"
$downloadTries = 3
$nugetTimeoutSeconds = 300
# The version PowerShellGet asks for before Install-Module runs without the NuGet prompt
$nugetMinimumVersion = [System.Version]"2.8.5.201"

# Environment variables first, then DeployR variables (which would blank unknown names)
function Resolve-Option($value) {
	if ([string]::IsNullOrWhiteSpace($value)) {
		return ""
	}
	return Resolve-DeployRVariables ([System.Environment]::ExpandEnvironmentVariables($value.Trim()))
}

# A version from text: the numbers before any prerelease label, at least major.minor
function ConvertTo-ModuleVersion($text) {
	$numbers = ("$text".Trim() -split "[-+]", 2)[0]
	if ($numbers -notmatch '\.') {
		$numbers += ".0"
	}
	$version = $null
	if ([System.Version]::TryParse($numbers, [ref]$version)) {
		return $version
	}
	return $null
}

#
# The options
#

$repository = Resolve-Option ${TSEnv:ModulesRepository}
if ($repository -eq "") {
	$repository = $defaultRepository
}
$repository = $repository.TrimEnd("/")
$powerShell = "${TSEnv:ModulesPowerShell}".Trim()
if ($powerShell -eq "") {
	$powerShell = "Both"
}
if ($powerShell -notin "Both", "WindowsPowerShell", "PowerShell7") {
	throw "PowerShell '$powerShell' is not one of Both, WindowsPowerShell, PowerShell7."
}
$continueOnError = ${TSEnv:ModulesContinueOnError} -ieq "true"
$setUpNuGet = ${TSEnv:ModulesSetUpNuGet} -ine "false"
$contentFolder = "${TSEnv:_Content-ModulesContent}".Trim()

# One module per line: a name, optionally followed by a version; # starts a comment
$requests = New-Object -TypeName 'System.Collections.Generic.List[System.Object]'
foreach ($line in "$(${TSEnv:ModulesList})" -split "\r?\n") {
	$entry = Resolve-Option (($line -split "#", 2)[0])
	if ($entry -eq "") {
		continue
	}
	$parts = $entry -split "\s+"
	if ($parts.Count -gt 2) {
		throw "'$entry' isn't a module name, optionally followed by a version."
	}
	$version = $null
	if ($parts.Count -eq 2) {
		$version = ConvertTo-ModuleVersion $parts[1]
		if ($null -eq $version) {
			throw "'$($parts[1])' in '$entry' isn't a version, such as 5.5.0."
		}
	}
	$requests.Add([pscustomobject]@{ Name = $parts[0]; Version = $version })
}
if ($requests.Count -eq 0) {
	throw "No modules are listed: put one module name per line."
}

#
# Where they go: the all-users module folders of the running Windows, or of the applied OS in Windows PE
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
	$programFiles = "$targetDrive\Program Files"
	Write-Host "Windows PE detected, installing into the applied OS at $targetDrive"
} else {
	$programFiles = $env:ProgramFiles
}

$targets = New-Object -TypeName 'System.Collections.Generic.List[System.Object]'
if ($powerShell -in "Both", "WindowsPowerShell") {
	$targets.Add([pscustomobject]@{ Label = "Windows PowerShell"; Edition = "Desktop"; Folder = "$programFiles\WindowsPowerShell\Modules" })
}
if ($powerShell -in "Both", "PowerShell7") {
	$targets.Add([pscustomobject]@{ Label = "PowerShell 7"; Edition = "Core"; Folder = "$programFiles\PowerShell\Modules" })
	if ($null -eq (Get-ChildItem -Path "$programFiles\PowerShell\*\pwsh.exe" -ErrorAction SilentlyContinue)) {
		Write-Host "PowerShell 7 isn't installed yet; its modules are put in $programFiles\PowerShell\Modules, ready for it"
	}
}
Write-Host "Modules from $(if ($contentFolder -ne '') { "the content ($contentFolder), then " })$repository for $(($targets | ForEach-Object { $_.Label }) -join ' and ')"

#
# Downloads: a WebClient through the system proxy, signed in as this account wherever a proxy or server asks
#

function New-WebClient {
	$client = New-Object -TypeName 'System.Net.WebClient'
	$client.UseDefaultCredentials = $true
	$proxy = [System.Net.WebRequest]::GetSystemWebProxy()
	$proxy.Credentials = [System.Net.CredentialCache]::DefaultNetworkCredentials
	$client.Proxy = $proxy
	$client.Headers.Add("User-Agent", "DeployR.CustomSteps")
	return $client
}

# The HTTP status of a failed WebClient call, or 0
function Get-HttpStatus($record) {
	$exception = $record.Exception
	while ($null -ne $exception) {
		if ($exception -is [System.Net.WebException] -and $null -ne $exception.Response) {
			return [int]$exception.Response.StatusCode
		}
		$exception = $exception.InnerException
	}
	return 0
}

# Text from a URL, tried a few times; $null when the server says it isn't there
function Get-WebText($url) {
	for ($attempt = 1; $attempt -le $downloadTries; $attempt++) {
		$client = New-WebClient
		try {
			return $client.DownloadString($url)
		} catch {
			if ((Get-HttpStatus $_) -eq 404) {
				return $null
			}
			if ($attempt -eq $downloadTries) {
				throw "Unable to read $url after $downloadTries tries: $($_.Exception.Message)"
			}
			Start-Sleep -Seconds 5
		} finally {
			$client.Dispose()
		}
	}
}

function Get-WebFile($url, $target) {
	for ($attempt = 1; $attempt -le $downloadTries; $attempt++) {
		$client = New-WebClient
		try {
			$client.DownloadFile($url, $target)
			return
		} catch {
			Remove-Item -Path $target -Force -ErrorAction SilentlyContinue
			if ($attempt -eq $downloadTries) {
				throw "Unable to download $url after $downloadTries tries: $($_.Exception.Message)"
			}
			Write-Warning "Download $attempt of $downloadTries of $url failed: $($_.Exception.Message)"
			Start-Sleep -Seconds 5
		} finally {
			$client.Dispose()
		}
	}
}

#
# The repository's NuGet v2 feed (the PowerShell Gallery's, or an internal one)
#

$feedNamespaces = @{
	a = "http://www.w3.org/2005/Atom"
	m = "http://schemas.microsoft.com/ado/2007/08/dataservices/metadata"
	d = "http://schemas.microsoft.com/ado/2007/08/dataservices"
}

# The packages a feed URL lists, and the next page's URL; $null when the server says there's nothing there
function Read-Feed($url) {
	$text = Get-WebText $url
	if ($null -eq $text) {
		return $null
	}
	$xml = New-Object -TypeName 'System.Xml.XmlDocument'
	$xml.LoadXml($text)
	$namespaces = New-Object -TypeName 'System.Xml.XmlNamespaceManager' -ArgumentList $xml.NameTable
	foreach ($prefix in $feedNamespaces.Keys) {
		$namespaces.AddNamespace($prefix, $feedNamespaces[$prefix])
	}
	$packages = New-Object -TypeName 'System.Collections.Generic.List[System.Object]'
	foreach ($entry in $xml.SelectNodes("/a:feed/a:entry | /a:entry", $namespaces)) {
		$properties = $entry.SelectSingleNode("m:properties", $namespaces)
		$value = { param($name) $node = $properties.SelectSingleNode("d:$name", $namespaces); if ($null -eq $node) { "" } else { $node.InnerText } }
		# Dependencies: Id:range:framework|Id:range:framework
		$dependencies = New-Object -TypeName 'System.Collections.Generic.List[System.Object]'
		foreach ($dependency in (& $value "Dependencies") -split "\|") {
			$fields = $dependency -split ":"
			if ($fields[0].Trim() -ne "") {
				$dependencies.Add([pscustomobject]@{ Id = $fields[0].Trim(); Range = $(if ($fields.Count -gt 1) { $fields[1] } else { "" }) })
			}
		}
		# Editions the module says it supports, from its PSEdition_ tags; none means it doesn't say
		$editions = New-Object -TypeName 'System.Collections.Generic.List[System.String]'
		foreach ($tag in (& $value "Tags") -split "\s+") {
			if ($tag -match '^PSEdition_(Desktop|Core)$') {
				$editions.Add($Matches[1])
			}
		}
		$content = $entry.SelectSingleNode("a:content", $namespaces)
		$packages.Add([pscustomobject]@{
			Id            = & $value "Id"
			Version       = & $value "Version"
			IsPrerelease  = (& $value "IsPrerelease") -eq "true"
			Hash          = & $value "PackageHash"
			HashAlgorithm = & $value "PackageHashAlgorithm"
			Dependencies  = $dependencies
			Editions      = $editions
			Source        = $(if ($null -ne $content) { $content.GetAttribute("src") } else { "" })
		})
	}
	$next = $xml.SelectSingleNode("/a:feed/a:link[@rel='next']", $namespaces)
	return [pscustomobject]@{ Packages = $packages; Next = $(if ($null -ne $next) { $next.GetAttribute("href") } else { $null }) }
}

# A NuGet version range: 1.2 (at least), [1.2] (exactly), [1.2, 2.0) and so on; empty is any version
function ConvertTo-VersionRange($text) {
	$text = "$text".Trim()
	$range = [pscustomobject]@{ Min = $null; MinInclusive = $true; Max = $null; MaxInclusive = $true; Text = $text }
	if ($text -eq "") {
		return $range
	}
	if ($text -notmatch '^[\[\(]') {
		$range.Min = ConvertTo-ModuleVersion $text
		return $range
	}
	$range.MinInclusive = $text.StartsWith("[")
	$range.MaxInclusive = $text.EndsWith("]")
	$inner = $text.Substring(1, $text.Length - 2)
	if ($inner -notmatch ",") {
		$range.Min = ConvertTo-ModuleVersion $inner
		$range.Max = $range.Min
		return $range
	}
	$low, $high = $inner -split ",", 2
	if ($low.Trim() -ne "") {
		$range.Min = ConvertTo-ModuleVersion $low
	}
	if ($high.Trim() -ne "") {
		$range.Max = ConvertTo-ModuleVersion $high
	}
	return $range
}

function New-ExactRange($version) {
	return [pscustomobject]@{ Min = $version; MinInclusive = $true; Max = $version; MaxInclusive = $true; Text = "$version" }
}

# A version with its missing parts as 0, so 5.5 and 5.5.0 compare equal (System.Version puts 5.5 first)
function ConvertTo-Comparable($version) {
	if ($null -eq $version) {
		return $null
	}
	return New-Object -TypeName 'System.Version' -ArgumentList $version.Major, $version.Minor, ([Math]::Max($version.Build, 0)), ([Math]::Max($version.Revision, 0))
}

function Test-SameVersion($left, $right) {
	return $null -ne $left -and $null -ne $right -and (ConvertTo-Comparable $left) -eq (ConvertTo-Comparable $right)
}

function Test-VersionRange($version, $range) {
	if ($null -eq $version) {
		return $false
	}
	$version = ConvertTo-Comparable $version
	$min = ConvertTo-Comparable $range.Min
	$max = ConvertTo-Comparable $range.Max
	if ($null -ne $min -and ($version -lt $min -or (-not $range.MinInclusive -and $version -eq $min))) {
		return $false
	}
	if ($null -ne $max -and ($version -gt $max -or (-not $range.MaxInclusive -and $version -eq $max))) {
		return $false
	}
	return $true
}

# The package to install: the newest that fits the range (the newest of all without one), never a prerelease
function Find-RepositoryPackage($name, $range) {
	$escaped = $name.Replace("'", "''")
	if ($null -ne $range -and $null -ne $range.Min -and $range.Min -eq $range.Max) {
		$exact = Read-Feed "$repository/Packages(Id='$escaped',Version='$($range.Min)')"
		if ($null -ne $exact -and $exact.Packages.Count -gt 0) {
			return $exact.Packages[0]
		}
	} else {
		try {
			$latest = Read-Feed "$repository/Packages()?`$filter=tolower(Id) eq '$($escaped.ToLowerInvariant())' and IsLatestVersion eq true"
		} catch {
			# Not every feed answers that query; every version is listed below instead
			$latest = $null
		}
		if ($null -ne $latest -and $latest.Packages.Count -gt 0 -and ($null -eq $range -or (Test-VersionRange (ConvertTo-ModuleVersion $latest.Packages[0].Version) $range))) {
			return $latest.Packages[0]
		}
	}
	# Every version, then the newest that fits
	$all = New-Object -TypeName 'System.Collections.Generic.List[System.Object]'
	$url = "$repository/FindPackagesById()?id='$escaped'"
	while (-not [string]::IsNullOrEmpty($url)) {
		$page = Read-Feed $url
		if ($null -eq $page) {
			break
		}
		$all.AddRange($page.Packages)
		$url = $page.Next
	}
	return $all |
		Where-Object { -not $_.IsPrerelease -and ($null -eq $range -or (Test-VersionRange (ConvertTo-ModuleVersion $_.Version) $range)) } |
		Sort-Object -Property { ConvertTo-ModuleVersion $_.Version } -Descending |
		Select-Object -First 1
}

# A package downloaded once per run, checked against the hash the feed gives for it
$downloads = @{}
function Save-RepositoryPackage($package) {
	$key = "$($package.Id)|$($package.Version)"
	if ($downloads.ContainsKey($key)) {
		return $downloads[$key]
	}
	$null = New-Item -ItemType Directory -Path $workFolder -Force
	$file = Join-Path -Path $workFolder -ChildPath "$($package.Id).$($package.Version).nupkg"
	$source = if ($package.Source -ne "") { $package.Source } else { "$repository/package/$($package.Id)/$($package.Version)" }
	Get-WebFile $source $file
	if ($package.Hash -ne "") {
		$algorithm = if ($package.HashAlgorithm -ne "") { $package.HashAlgorithm.ToUpperInvariant() } else { "SHA512" }
		$hasher = switch ($algorithm) {
			"SHA512" { [System.Security.Cryptography.SHA512]::Create() }
			"SHA256" { [System.Security.Cryptography.SHA256]::Create() }
			default { throw "$($package.Id) $($package.Version) has a $algorithm hash, which this step can't check." }
		}
		$stream = [System.IO.File]::OpenRead($file)
		try {
			$actual = [System.Convert]::ToBase64String($hasher.ComputeHash($stream))
		} finally {
			$stream.Dispose()
			$hasher.Dispose()
		}
		if ($actual -cne $package.Hash) {
			Remove-Item -Path $file -Force
			throw "$($package.Id) $($package.Version) doesn't match the $algorithm hash $repository gives for it."
		}
	}
	$downloads[$key] = $file
	return $file
}

# A package's files, without NuGet's own (_rels, package, [Content_Types].xml, the .nuspec)
function Expand-ModulePackage($file, $destination) {
	$null = New-Item -ItemType Directory -Path $destination -Force
	$root = [System.IO.Path]::GetFullPath($destination).TrimEnd("\") + "\"
	$zip = [System.IO.Compression.ZipFile]::OpenRead($file)
	try {
		foreach ($entry in $zip.Entries) {
			$name = [System.Uri]::UnescapeDataString($entry.FullName)
			if ($name.EndsWith("/") -or $name -match '^(_rels/|package/|\[Content_Types\]\.xml$)' -or ($name -notmatch '/' -and $name -like "*.nuspec")) {
				continue
			}
			$path = [System.IO.Path]::GetFullPath((Join-Path -Path $root -ChildPath ($name -replace '/', '\')))
			if (-not $path.StartsWith($root, [System.StringComparison]::OrdinalIgnoreCase)) {
				throw "$([System.IO.Path]::GetFileName($file)) has a file outside its folder ($name)."
			}
			$null = New-Item -ItemType Directory -Path (Split-Path -Path $path -Parent) -Force
			[System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $path, $true)
		}
	} finally {
		$zip.Dispose()
	}
}

#
# Modules on disk: installed ones, and ones in the content (folders as Save-PSResource and Save-Module write them)
#

# A module manifest's data, or just its version when it isn't plain data
function Read-ModuleManifest($path) {
	try {
		return Import-PowerShellDataFile -Path $path
	} catch {
		if ((Get-Content -Path $path -Raw) -match "ModuleVersion\s*=\s*['""]([^'""]+)['""]") {
			return @{ ModuleVersion = $Matches[1] }
		}
		return @{}
	}
}

# A module's versions in a modules folder: <name>\<version>\<name>.psd1, or <name>\<name>.psd1 without a version folder
function Get-ModuleVersions($modulesFolder, $name) {
	$versions = New-Object -TypeName 'System.Collections.Generic.List[System.Object]'
	$moduleFolder = Join-Path -Path $modulesFolder -ChildPath $name
	if (-not (Test-Path -Path $moduleFolder -PathType Container)) {
		return , $versions
	}
	foreach ($folder in Get-ChildItem -Path $moduleFolder -Directory) {
		$version = $null
		if ([System.Version]::TryParse($folder.Name, [ref]$version) -and (Test-Path -Path (Join-Path -Path $folder.FullName -ChildPath "$name.psd1") -PathType Leaf)) {
			$versions.Add([pscustomobject]@{ Version = $version; Path = $folder.FullName })
		}
	}
	$manifest = Join-Path -Path $moduleFolder -ChildPath "$name.psd1"
	if (Test-Path -Path $manifest -PathType Leaf) {
		$version = ConvertTo-ModuleVersion (Read-ModuleManifest $manifest).ModuleVersion
		if ($null -ne $version) {
			$versions.Add([pscustomobject]@{ Version = $version; Path = $moduleFolder })
		}
	}
	return , $versions
}

# The modules a manifest needs, each with the range of versions it accepts
function Get-RequiredModules($data) {
	$required = New-Object -TypeName 'System.Collections.Generic.List[System.Object]'
	foreach ($module in $data.RequiredModules) {
		if ($module -is [string]) {
			$required.Add([pscustomobject]@{ Name = $module; Range = (ConvertTo-VersionRange "") })
		} elseif ($null -ne $module.RequiredVersion) {
			$required.Add([pscustomobject]@{ Name = $module.ModuleName; Range = (New-ExactRange (ConvertTo-ModuleVersion $module.RequiredVersion)) })
		} else {
			$range = ConvertTo-VersionRange ""
			$range.Min = ConvertTo-ModuleVersion $module.ModuleVersion
			$range.Max = ConvertTo-ModuleVersion $module.MaximumVersion
			$required.Add([pscustomobject]@{ Name = $module.ModuleName; Range = $range })
		}
	}
	return , $required
}

# Copy a module folder into place as <modules>\<name>\<version>, replacing a partial copy there
function Install-ModuleFolder($source, $target, $name, $version) {
	$destination = Join-Path -Path $target.Folder -ChildPath "$name\$version"
	if (Test-Path -Path $destination) {
		Remove-Item -Path $destination -Recurse -Force
	}
	$null = New-Item -ItemType Directory -Path $destination -Force
	Copy-Item -Path (Join-Path -Path $source -ChildPath "*") -Destination $destination -Recurse -Force
}

#
# Install one module (and what it needs) for one PowerShell: already there, from the content, or from the repository.
# $range $null means the newest.  Returns $false when the module doesn't support that PowerShell.
#

$installedCount = 0
$presentCount = 0
$inProgress = New-Object -TypeName 'System.Collections.Generic.HashSet[System.String]' -ArgumentList ([System.StringComparer]::OrdinalIgnoreCase)

function Install-ModuleVersion($name, $range, $target, $neededBy) {
	$label = if ($neededBy -ne "") { "$name (needed by $neededBy)" } else { $name }
	$key = "$($target.Edition)|$name"
	if (-not $inProgress.Add($key)) {
		return $true
	}
	try {
		$have = Get-ModuleVersions $target.Folder $name
		if ($null -ne $range) {
			$fits = $have | Where-Object { Test-VersionRange $_.Version $range } | Sort-Object -Property Version -Descending | Select-Object -First 1
			if ($null -ne $fits) {
				Write-Host "$($target.Label): $label $($fits.Version) is already installed"
				$script:presentCount++
				return $true
			}
		}

		# The content first
		$fromContent = $null
		if ($contentFolder -ne "") {
			# Assigned before piping: the list comes back as one object
			$inContent = Get-ModuleVersions $contentFolder $name
			$fromContent = $inContent | Where-Object { $null -eq $range -or (Test-VersionRange $_.Version $range) } | Sort-Object -Property Version -Descending | Select-Object -First 1
		}
		if ($null -ne $fromContent) {
			if ($null -ne ($have | Where-Object { Test-SameVersion $_.Version $fromContent.Version })) {
				Write-Host "$($target.Label): $label $($fromContent.Version) is already installed"
				$script:presentCount++
				return $true
			}
			$data = Read-ModuleManifest (Join-Path -Path $fromContent.Path -ChildPath "$name.psd1")
			$editions = @($data.CompatiblePSEditions | Where-Object { $_ })
			if ($editions.Count -gt 0 -and $editions -notcontains $target.Edition) {
				Write-Warning "$label supports PowerShell $($editions -join ' and ') only, so it isn't installed for $($target.Label)"
				return $false
			}
			Install-ModuleFolder $fromContent.Path $target $name $fromContent.Version
			Write-Host "$($target.Label): installed $label $($fromContent.Version) from the content"
			$script:installedCount++
			$requiredModules = Get-RequiredModules $data
			foreach ($required in $requiredModules) {
				$null = Install-ModuleVersion $required.Name $required.Range $target $name
			}
			return $true
		}

		# Then the repository
		$package = Find-RepositoryPackage $name $range
		if ($null -eq $package) {
			$wanted = if ($null -ne $range -and $range.Text -ne "") { " in version $($range.Text)" } else { "" }
			throw "$label$wanted isn't in $(if ($contentFolder -ne '') { 'the content or ' })$repository"
		}
		$version = ConvertTo-ModuleVersion $package.Version
		if ($null -ne ($have | Where-Object { Test-SameVersion $_.Version $version })) {
			Write-Host "$($target.Label): $label $version is already installed"
			$script:presentCount++
			return $true
		}
		if ($package.Editions.Count -gt 0 -and $package.Editions -notcontains $target.Edition) {
			Write-Warning "$label supports PowerShell $($package.Editions -join ' and ') only, so it isn't installed for $($target.Label)"
			return $false
		}
		$file = Save-RepositoryPackage $package
		$staging = Join-Path -Path $workFolder -ChildPath "$($package.Id).$($package.Version).$($target.Edition)"
		if (Test-Path -Path $staging) {
			Remove-Item -Path $staging -Recurse -Force
		}
		Expand-ModulePackage $file $staging
		# The folder is named for the manifest's own version, which PowerShell matches it against
		$manifest = Join-Path -Path $staging -ChildPath "$($package.Id).psd1"
		if (-not (Test-Path -Path $manifest -PathType Leaf)) {
			throw "$($package.Id) $($package.Version) has no $($package.Id).psd1, so it isn't a module (a script, perhaps)."
		}
		$moduleVersion = ConvertTo-ModuleVersion (Read-ModuleManifest $manifest).ModuleVersion
		if ($null -eq $moduleVersion) {
			$moduleVersion = $version
		}
		Install-ModuleFolder $staging $target $package.Id $moduleVersion
		Remove-Item -Path $staging -Recurse -Force -ErrorAction SilentlyContinue
		Write-Host "$($target.Label): installed $label $moduleVersion from $repository"
		$script:installedCount++
		foreach ($dependency in $package.Dependencies) {
			$null = Install-ModuleVersion $dependency.Id (ConvertTo-VersionRange $dependency.Range) $target $package.Id
		}
		return $true
	} finally {
		$null = $inProgress.Remove($key)
	}
}

#
# Install the list
#

Add-Type -AssemblyName System.IO.Compression.FileSystem
$failures = New-Object -TypeName 'System.Collections.Generic.List[System.String]'
try {
	foreach ($request in $requests) {
		$range = if ($null -ne $request.Version) { New-ExactRange $request.Version } else { $null }
		$supported = 0
		try {
			foreach ($target in $targets) {
				if (Install-ModuleVersion $request.Name $range $target "") {
					$supported++
				}
			}
			if ($supported -eq 0) {
				throw "it doesn't support $(($targets | ForEach-Object { $_.Label }) -join ' or ')"
			}
		} catch {
			$message = "$($request.Name)$(if ($null -ne $request.Version) { " $($request.Version)" }): $($_.Exception.Message)"
			if (-not $continueOnError) {
				throw "Unable to install $message"
			}
			Write-Warning "Unable to install $message"
			$failures.Add($message)
		}
	}
} finally {
	Remove-Item -Path $workFolder -Recurse -Force -ErrorAction SilentlyContinue
}

#
# Windows PowerShell's NuGet provider, so Install-Module and Update-Module work there later without asking for it
#

if ($setUpNuGet -and ($targets | Where-Object { $_.Edition -eq "Desktop" })) {
	$providerFolder = "$programFiles\PackageManagement\ProviderAssemblies\nuget"
	$provider = Get-ChildItem -Path $providerFolder -Directory -ErrorAction SilentlyContinue |
		Where-Object { $version = $null; [System.Version]::TryParse($_.Name, [ref]$version) -and $version -ge $nugetMinimumVersion } |
		Select-Object -First 1
	if ($null -ne $provider) {
		Write-Host "Windows PowerShell's NuGet provider $($provider.Name) is already installed"
	} elseif ($offline) {
		Write-Host "Windows PowerShell's NuGet provider is set up from the full OS only: put this step there too, if Install-Module is to work without asking"
	} else {
		# Windows PowerShell installs it itself (TLS 1.2, through the system proxy as this account), bounded in time;
		# a failure leaves the modules above installed
		$command = '[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12; ' +
			'[Net.WebRequest]::DefaultWebProxy.Credentials = [Net.CredentialCache]::DefaultNetworkCredentials; ' +
			"`$p = Install-PackageProvider -Name NuGet -MinimumVersion $nugetMinimumVersion -Scope AllUsers -Force -ErrorAction Stop; `"`$(`$p.Name) `$(`$p.Version)`""
		$process = New-Object -TypeName 'System.Diagnostics.Process'
		$process.StartInfo.FileName = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
		$process.StartInfo.Arguments = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand $([Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($command)))"
		$process.StartInfo.UseShellExecute = $false
		$process.StartInfo.RedirectStandardOutput = $true
		$process.StartInfo.RedirectStandardError = $true
		$process.StartInfo.CreateNoWindow = $true
		try {
			$null = $process.Start()
			$output = $process.StandardOutput.ReadToEndAsync()
			$errors = $process.StandardError.ReadToEndAsync()
			if (-not $process.WaitForExit($nugetTimeoutSeconds * 1000)) {
				try {
					$process.Kill()
				} catch {
				}
				Write-Warning "Windows PowerShell's NuGet provider didn't install within $nugetTimeoutSeconds seconds; Install-Module will ask for it the first time"
			} elseif ($process.ExitCode -ne 0) {
				Write-Warning "Unable to install Windows PowerShell's NuGet provider ($("$($errors.Result)".Trim() -replace '\s+', ' ')); Install-Module will ask for it the first time"
			} else {
				Write-Host "Installed Windows PowerShell's NuGet provider ($("$($output.Result)".Trim())), so Install-Module doesn't ask for it"
			}
		} catch {
			Write-Warning "Unable to run Windows PowerShell for its NuGet provider ($($_.Exception.Message)); Install-Module will ask for it the first time"
		} finally {
			$process.Dispose()
		}
	}
}

Write-Host "Done: $installedCount module(s) installed, $presentCount already there$(if ($failures.Count -gt 0) { ", $($failures.Count) failed" })"
if ($failures.Count -gt 0) {
	Write-Warning "Not installed (Continue on Error is on): $($failures -join '; ')"
}
$global:LASTEXITCODE = 0
