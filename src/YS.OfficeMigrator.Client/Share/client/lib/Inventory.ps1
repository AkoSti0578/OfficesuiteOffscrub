# Translates what Windows reports into a list of Office products. Nothing here changes the machine.

function ConvertFrom-YSMsiProductCode {
    <#
    .SYNOPSIS
        Reads version, product, language and bitness from an Office product code.
    .DESCRIPTION
        {BRMMmmmm-PPPP-LLLL-p000-D000000FF1CE}: MM major version, PPPP product, LLLL language, p platform.
        Documented by Microsoft for Office 2007 and later. Office 2003 uses {BRTTLLLL-6000-11D3-8CFE-0150048383C9}.
    #>
    param([Parameter(Mandatory)] [string] $Code)
    if ($Code -match '^\{[0-9A-F]{2}([0-9A-F]{2})[0-9A-F]{4}-([0-9A-F]{4})-([0-9A-F]{4})-([01])[0-9A-F]{3}-[0-9A-F]000000FF1CE\}$') {
        $major = 0
        if (-not [int]::TryParse($Matches[1], [ref]$major)) { return }
        return [pscustomobject]@{
            Major        = $major
            Sku          = $Matches[2].ToUpperInvariant()
            Lcid         = [Convert]::ToInt32($Matches[3], 16)
            Architecture = if ($Matches[4] -eq '1') { 'x64' } else { 'x86' }
        }
    }
    if ($Code -match '^\{9[0-9A-F]([0-9A-F]{2})([0-9A-F]{4})-6000-11D3-8CFE-0150048383C9\}$') {
        [pscustomobject]@{ Major = 11; Sku = '2003-' + $Matches[1].ToUpperInvariant(); Lcid = [Convert]::ToInt32($Matches[2], 16); Architecture = 'x86' }
    }
}

function Get-YSLanguageId {
    param([int] $Lcid)
    $language = $script:Context.Catalog.languages | Where-Object { $_.lcid -eq $Lcid } | Select-Object -First 1
    if ($language) { $language.id }
}

function Get-YSFamilyForSetupId {
    # Office14.VISIO, Office16.PRJPROR and so on. Unknown names stay unknown: they are reported and never removed.
    param([Parameter(Mandatory)] [string] $SetupId)
    $id = $SetupId.ToUpperInvariant()
    foreach ($family in $script:Context.Catalog.families) {
        if (@($family.msiSetupIds) -contains $id) { return $family.key }
    }
    if ($id -match '^(OMUI|PROOFKIT|VISMUI|PRJMUI|SPDMUI|LANGUAGEPACK)') { return 'languagepack' }
    if (@($script:Context.Catalog.suiteSetupIds) -contains $id) { return 'suite' }
    'unknown'
}

function Get-YSReleaseForClickToRun {
    param([Parameter(Mandatory)] [string] $ProductId, [Parameter(Mandatory)] [int] $Major)
    if ($Major -eq 15) { return 'c2r-2013' }
    $releases = @($script:Context.Catalog.releases | Where-Object { $_.technology -eq 'C2R' -and $_.PSObject.Properties['productIdPattern'] })
    # The 2016 pattern matches every product without a year, so the more specific ones go first.
    foreach ($release in @($releases | Sort-Object { $_.key -eq 'c2r-2016' })) {
        if ($ProductId -match $release.productIdPattern) { return $release.key }
    }
    'unknown'
}

function Get-YSFamilyForClickToRun {
    param([Parameter(Mandatory)] [string] $ProductId)
    foreach ($family in $script:Context.Catalog.families) {
        if ($family.c2rPattern -and $ProductId -match $family.c2rPattern) { return $family.key }
    }
    'suite'
}

function New-YSProduct {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Only builds an object in memory.')]
    param([hashtable] $Values)
    $product = [ordered]@{
        name = ''; technology = ''; major = 0; release = 'unknown'; family = 'unknown'; productId = $null; productCode = $null
        version = $null; architecture = $null; channel = $null; languages = @()
    }
    foreach ($key in $Values.Keys) { $product[$key] = $Values[$key] }
    [pscustomobject]$product
}

function Get-YSMsiProduct {
    <#
    .SYNOPSIS
        Finds Office products installed with Windows Installer, from 2003 up to 2016.
    #>
    param([Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Entries)

    $components = @(foreach ($entry in $Entries) {
            $code = ConvertFrom-YSMsiProductCode -Code $entry.Key
            if ($code) { $code | Add-Member -NotePropertyName Entry -NotePropertyValue $entry -PassThru }
        })

    $covered = @{}
    foreach ($entry in $Entries) {
        # Office 2010 and later: "Office14.PROPLUS", language packs "Office14.OMUI.nl-nl". Office 2007: just "PROPLUS", recognisable by its setup program.
        $setupId = $null; $major = 0
        if ($entry.Key -match '^Office(14|15|16)\.(\w+(\.[\w-]+)?)$') {
            $major = [int]$Matches[1]; $setupId = $Matches[2]
        }
        elseif ($entry.Key -match '^\w+$' -and $entry.UninstallString -match 'Office Setup Controller') {
            $setupId = $entry.Key
            $major = if ($entry.DisplayVersion -match '^(\d+)\.') { [int]$Matches[1] } else { 12 }
        }
        if (-not $setupId -or $setupId -match '^Click2Run') { continue }

        $family = Get-YSFamilyForSetupId -SetupId $setupId
        $same = @($components | Where-Object { $_.Major -eq $major -and [Convert]::ToInt32($_.Sku, 16) -lt 0x1000 })
        $architecture = if (@($same | Where-Object { $_.Architecture -eq 'x64' }).Count -gt 0 -and $entry.View -eq 'x64') { 'x64' } else { 'x86' }
        $languages = @($same | Where-Object { $_.Lcid -gt 0 -and $_.Sku -ne '001F' -and $_.Sku -ne '00D1' } |
                ForEach-Object { Get-YSLanguageId $_.Lcid } | Where-Object { $_ } | Sort-Object -Unique)
        $covered["$major|$family"] = $true
        New-YSProduct @{
            name = $entry.DisplayName; technology = 'MSI'; major = $major; release = Get-YSMsiRelease $major; family = $family
            productId = $setupId.ToUpperInvariant(); version = $entry.DisplayVersion; architecture = $architecture; languages = $languages
        }
    }

    # Products without a setup entry of their own: Office 2003, Access Database Engine and some runtimes.
    foreach ($component in $components) {
        $family = $null
        if ($component.Major -eq 11) {
            # Numbering of Office 2003 (KB832672). SharePoint Services (14) and Project Server (32) are server products.
            $sku = $component.Sku.Substring(5)
            $family = if ($sku -eq '14' -or $sku -eq '32') { 'server' } else { switch -Regex ($sku) {
                '^(11|12|13|15|16|18|19|1A|1B|A1|CA|E0|E3)$' { 'suite' }
                '^(3A|3B)$' { 'project' }
                '^(51|53|55|57)$' { 'visio' }
                '^44$' { 'infopath' }
                '^17$' { 'sharepointdesigner' }
                '^1C$' { 'accessruntime' }
                '^(1E|1F)$' { 'languagepack' }
                default { 'unknown' }
            } }
        }
        elseif ([Convert]::ToInt32($component.Sku, 16) -ge 0x1000) {
            # SharePoint and Project Server share this numbering. They are listed so that no step treats "everything of this
            # version" as an option on this machine, and they are never removed.
            $family = 'server'
        }
        else {
            $match = $script:Context.Catalog.families | Where-Object { @($_.msiSkus) -contains $component.Sku } | Select-Object -First 1
            # Language files carry the language in the product code and belong to a product listed above. The database
            # engine is the exception: it exists only per language.
            if ($match -and ($component.Lcid -eq 0 -or $component.Sku -eq '00D1')) { $family = $match.key }
        }
        if (-not $family -or $covered["$($component.Major)|$family"]) { continue }
        if ($family -eq 'server') { $covered["$($component.Major)|server"] = $true }
        New-YSProduct @{
            name = $component.Entry.DisplayName; technology = 'MSI'; major = $component.Major; release = Get-YSMsiRelease $component.Major
            family = $family; productCode = $component.Entry.Key; version = $component.Entry.DisplayVersion; architecture = $component.Architecture
            languages = @(Get-YSLanguageId $component.Lcid | Where-Object { $_ })
        }
    }
}

function Get-YSMsiRelease {
    param([int] $Major)
    $release = $script:Context.Catalog.releases | Where-Object { $_.technology -eq 'MSI' -and $_.major -eq $Major } | Select-Object -First 1
    if ($release) { $release.key } else { 'unknown' }
}

function Get-YSChannelName {
    param([string] $Url)
    foreach ($channel in $script:Context.Catalog.channels) {
        if ($Url -and $Url -match [regex]::Escape($channel.guid)) { return $channel.key }
    }
    $null
}

function Get-YSClickToRunProduct {
    param([Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Entries)
    foreach ($configuration in @(Get-YSClickToRunConfiguration)) {
        $channel = Get-YSChannelName $configuration.UpdateChannel
        if (-not $channel) { $channel = Get-YSChannelName $configuration.CdnBaseUrl }
        foreach ($id in $configuration.ProductIds) {
            # Every product has one entry per language, for example "O365ProPlusRetail - nl-nl".
            $arp = @($Entries | Where-Object { $_.Key -match ('^' + [regex]::Escape($id) + ' - ([a-z]{2,3}(-[a-z]+)+)$') })
            $languages = @($arp | ForEach-Object { ($_.Key -split ' - ')[-1].ToLowerInvariant() } | Sort-Object -Unique)
            $name = if ($arp.Count -gt 0 -and $arp[0].DisplayName) { $arp[0].DisplayName -replace ' - [a-z]{2,3}(-[a-z]+)+$', '' } else { $id }
            New-YSProduct @{
                name = $name; technology = 'C2R'; major = $configuration.Major; productId = $id
                release = Get-YSReleaseForClickToRun -ProductId $id -Major $configuration.Major
                family = Get-YSFamilyForClickToRun -ProductId $id
                version = $configuration.Version; architecture = $configuration.Platform; channel = $channel; languages = $languages
            }
        }
    }

    # Office 2010 Click-to-Run is a different, long abandoned technique.
    foreach ($entry in @($Entries | Where-Object { $_.Key -match '^Office14\.Click2Run' } | Select-Object -First 1)) {
        New-YSProduct @{ name = $entry.DisplayName; technology = 'C2R'; major = 14; release = 'c2r-2010'; family = 'suite'; productId = 'Click2Run'; version = $entry.DisplayVersion; architecture = 'x86' }
    }
}

function Get-YSInventory {
    <#
    .SYNOPSIS
        Everything about Office on this machine that a decision can depend on.
    #>
    $entries = @(Get-YSUninstallEntry)
    $products = @(
        Get-YSMsiProduct -Entries $entries
        Get-YSClickToRunProduct -Entries $entries
        foreach ($package in @(Get-YSStorePackage)) {
            New-YSProduct @{ name = 'Office uit de Microsoft Store'; technology = 'APPX'; major = 16; release = 'appx-office'; family = 'suite'; productId = $package.FullName; version = $package.Version; architecture = $package.Architecture.ToLowerInvariant() }
        }
    )
    [pscustomobject]@{
        products     = $products
        addIns32     = @(Get-YSAddIn32 | Sort-Object -Unique)
        hasPublisher = [bool](Test-YSPublisherInstalled)
    }
}

function Format-YSProductList {
    param([AllowEmptyCollection()] [object[]] $Products)
    if (@($Products).Count -eq 0) { return 'geen Office' }
    @($Products | ForEach-Object { if ($_.architecture) { '{0} ({1})' -f $_.name, $_.architecture } else { $_.name } } | Select-Object -Unique) -join ', '
}

function Get-YSProductKey {
    # Identifies one installed product, to see after a removal whether it is really gone.
    param([Parameter(Mandatory)] $Product)
    $id = if ($Product.productId) { $Product.productId } else { $Product.productCode }
    '{0}|{1}|{2}' -f $Product.technology, $Product.major, $id
}
