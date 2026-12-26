#Requires -Version 7.0

<#
.SYNOPSIS
    Finds DeployR content items that nothing on the server refers to.
.DESCRIPTION
    Read-only. Reads every task sequence, step definition, boot image, and content item from the
    connected server and looks for each content-item ID anywhere in their metadata: step content,
    application lists, option defaults, scripts, and boot-image assignments. Every version counts,
    including inactive ones.

    Each content item gets one state:
    - Used: its ID appears in at least one other object;
    - Check: its ID appears nowhere, but DeployR can still choose it by tag, or by manufacturer
      and model for driver packs;
    - Unused: neither applies;
    - BuiltIn: supplied by DeployR.

    Any failed read stops the scan, because a partial scan could report used content as unused.
    IDs that come from outside the server, such as a web service, or that are inside content
    files cannot be found.
.EXAMPLE
    . .\CompanionContentUsage.ps1
    Get-CompanionContentUsage
.NOTES
    Created: 2026-12-24
    Change History:
    2026-12-24 - Add the read-only content usage scan.
#>

function Get-ContentUsageExport([string]$Type, [string]$Id, [string]$Why) {
    $expected = [guid]::Empty
    if (-not [guid]::TryParse($Id, [ref]$expected) -or $expected -eq [guid]::Empty) { throw "DeployR returned an invalid $Type ID: '$Id'." }
    Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters ([ordered]@{ Type = $Type; Id = $Id; Export = [switch]$true }) -Why $Why -Once "usage-$Type"
    $text = [string]((Get-DeployRMetadata -Type $Type -Id $Id -Export -ErrorAction Stop) -join "`n")
    try { $data = $text | ConvertFrom-Json }
    catch { throw "DeployR returned invalid JSON for $Type ${Id}: $($_.Exception.Message)" }
    $actual = [guid]::Empty
    if ($null -eq $data -or -not [guid]::TryParse([string]$data.id, [ref]$actual) -or $actual -ne $expected) { throw "DeployR returned a different object for $Type $Id." }
    if ($null -eq $data.PSObject.Properties['versions']) { throw "DeployR did not include versions for $Type $Id." }
    return [pscustomobject]@{ Id = $expected.ToString(); Data = $data; Text = $text }
}

function Get-CompanionContentUsage {
    $sources = [Collections.Generic.List[object]]::new()
    $contentItems = [Collections.Generic.List[object]]::new()
    $labels = [ordered]@{ ContentItem = 'Content item'; TaskSequence = 'Task sequence'; StepDefinition = 'Step definition' }
    foreach ($type in $labels.Keys) {
        Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters ([ordered]@{ Type = $type }) -Why "Lists every $($labels[$type].ToLowerInvariant()) to search." -Once "list-$type"
        $summaries = @(Get-DeployRMetadata -Type $type -ErrorAction Stop | Where-Object { $_ })
        Write-Activity "Reading $($summaries.Count) $($labels[$type].ToLowerInvariant())(s)."
        foreach ($summary in $summaries) {
            $export = Get-ContentUsageExport $type ([string]$summary.id) "Reads all versions of each $($labels[$type].ToLowerInvariant()) to find content-item IDs. Companion repeats this for every one; only the first is shown."
            $sources.Add([pscustomobject]@{ Id = $export.Id; Label = "$($labels[$type]): $($export.Data.name)"; Text = $export.Text })
            if ($type -eq 'ContentItem') { $contentItems.Add($export) }
        }
    }
    Write-CommandTrace -Command 'Get-DeployRMetadata' -Parameters ([ordered]@{ Type = 'BootImage' }) -Why 'Lists the boot images of every platform with their assigned content.' -Once 'list-BootImage'
    foreach ($image in @(Get-DeployRMetadata -Type BootImage -ErrorAction Stop | Where-Object { $_ })) {
        $sources.Add([pscustomobject]@{ Id = [string]$image.id; Label = "Boot image: $($image.name)"; Text = ($image | ConvertTo-Json -Depth 100 -Compress) })
    }

    $usedBy = @{}
    foreach ($item in $contentItems) { $usedBy[$item.Id] = [Collections.Generic.SortedSet[string]]::new([StringComparer]::OrdinalIgnoreCase) }
    foreach ($source in $sources) {
        foreach ($match in [regex]::Matches($source.Text, '(?i)[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}')) {
            $id = $match.Value.ToLowerInvariant()
            if ($id -ne $source.Id -and $usedBy.ContainsKey($id)) { $null = $usedBy[$id].Add($source.Label) }
        }
    }

    $items = foreach ($item in $contentItems | Sort-Object { [string]$_.Data.name }) {
        $versions = @($item.Data.versions | Where-Object { $_ })
        $reasons = [Collections.Generic.List[string]]::new()
        $tags = @(@($item.Data.tags) + @($versions | ForEach-Object { $_.tags }) | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } | Sort-Object -Unique)
        if ($tags.Count) { $reasons.Add("Its tags ($($tags -join ', ')) can select it for Cache content steps or deployment media.") }
        # The purpose is a name or, on some servers, the enum number.
        if ([string]$item.Data.contentItemPurpose -in @('DriverPack', 'Drivers', '2')) {
            $models = @($versions | Where-Object { $_.driverManufacturer -and $_.driverModel } | ForEach-Object { "$($_.driverManufacturer) $($_.driverModel)" } | Sort-Object -Unique)
            if ($models.Count) { $reasons.Add("The Inject drivers step can select it for: $($models -join ', ').") }
        }
        $state = if ($item.Data.readOnly -eq $true -or $item.Id.StartsWith('00000000-')) { 'BuiltIn' }
        elseif ($usedBy[$item.Id].Count) { 'Used' }
        elseif ($reasons.Count) { 'Check' }
        else { 'Unused' }
        $size = [long]0
        foreach ($version in $versions) { if ($version.contentSize) { $size += [long]$version.contentSize } }
        @{ id = [string]$item.Data.id; state = $state; size = $size; usedBy = @($usedBy[$item.Id]); reasons = @($reasons) }
    }
    return @{ items = @($items | Where-Object { $_ }) }
}
