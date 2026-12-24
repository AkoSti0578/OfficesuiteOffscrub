# Decides what has to happen on this machine. Pure logic: inventory and settings in, plan out.

function Test-YSSelected {
    # A product is only removed when both its version and its kind were selected. Unknown products never are.
    param([Parameter(Mandatory)] $Product)
    $removal = $script:Context.Settings.removal
    [bool]$removal.enabled -and @($removal.releases) -contains $Product.release -and @($removal.families) -contains $Product.family
}

function Test-YSTargetSuite {
    param([Parameter(Mandatory)] $Product)
    $Product.technology -eq 'C2R' -and $Product.major -eq 16 -and $Product.productId -eq $script:Context.Settings.install.productId
}

function Get-YSArchitectureName {
    if ([int]$script:Context.Settings.install.architecture -eq 32) { 'x86' } else { 'x64' }
}

function Get-YSTargetLanguage {
    <#
    .SYNOPSIS
        Resolves "language of Windows" and "same as before" to a fixed list, before anything is removed.
    #>
    param([Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Products, [string] $SystemLanguage)
    $install = $script:Context.Settings.install
    $configured = @($install.languages)
    $known = @($script:Context.Catalog.languages | ForEach-Object { $_.id })
    $wanted = switch ($install.languageMode) {
        'matchOs' {
            $match = $null
            if ($SystemLanguage) {
                $match = $known | Where-Object { $_ -eq $SystemLanguage } | Select-Object -First 1
                # Belgian Dutch (nl-be) has no Office of its own; take the first language with the same root.
                if (-not $match) { $match = $known | Where-Object { ($_ -split '-')[0] -eq ($SystemLanguage -split '-')[0] } | Select-Object -First 1 }
            }
            if ($match) { @($match) + @($configured | Select-Object -Skip 1) } else { $configured }
        }
        'matchPrevious' {
            $previous = @($Products | Where-Object { $_.family -ne 'accessdatabaseengine' } | ForEach-Object { $_.languages } |
                    Where-Object { $known -contains $_ } | Select-Object -Unique)
            if ($previous.Count -gt 0) {
                # The first language becomes the display language; prefer the configured one when it was there before.
                @($configured | Where-Object { $previous -contains $_ }) + $previous
            }
            else { $configured }
        }
        default { $configured }
    }
    @($wanted | Select-Object -Unique)
}

function Get-YSVisioProjectLanguage {
    param([Parameter(Mandatory)] [string[]] $Languages)
    @(foreach ($id in $Languages) {
            $language = $script:Context.Catalog.languages | Where-Object { $_.id -eq $id } | Select-Object -First 1
            if ($language -and $language.PSObject.Properties['visioProject']) { $language.visioProject } else { $id }
        }) | Select-Object -Unique
}

function Get-YSMissingLanguage {
    # When Windows does not tell which languages there are, installing again and again would not change that.
    param([Parameter(Mandatory)] $Product, [string[]] $Needed)
    if (@($Product.languages).Count -eq 0) { return }
    @($Needed | Where-Object { @($Product.languages) -notcontains $_ })
}

function Get-YSConflict {
    <#
    .SYNOPSIS
        Reasons why Microsoft 365 Apps cannot be installed next to what stays behind.
    #>
    param([Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Kept)
    $architecture = Get-YSArchitectureName
    foreach ($product in $Kept) {
        if ($product.technology -eq 'APPX') { continue }
        $label = '{0} ({1})' -f $product.name, $product.architecture
        if ($product.technology -eq 'MSI' -and $product.major -eq 16 -and $product.family -ne 'accessdatabaseengine') {
            "$label blijft staan, maar is dezelfde versie als Microsoft 365 met een andere installatietechniek. Dat wordt niet ondersteund."
        }
        elseif ($product.technology -eq 'C2R' -and $product.family -eq 'suite' -and -not (Test-YSTargetSuite $product)) {
            "$label blijft staan. Twee Click-to-Run-pakketten met dezelfde programma's kunnen niet naast elkaar."
        }
        elseif ($product.architecture -and $product.architecture -ne $architecture -and -not ($product.technology -eq 'C2R' -and $product.major -eq 16 -and (Test-YSSubscriptionProduct $product))) {
            "$label blijft staan, maar Microsoft 365 wordt in $architecture geïnstalleerd. Alle Office-producten moeten dezelfde bitversie hebben."
        }
    }
}

function Test-YSSubscriptionProduct {
    # Microsoft 365 Apps and the subscription versions of Visio and Project can change bitness with MigrateArch.
    param([Parameter(Mandatory)] $Product)
    $Product.productId -match '^(O365|VisioProRetail$|ProjectProRetail$)'
}

function Get-YSEngineOrder {
    <#
    .SYNOPSIS
        Engines that may be used for one removal step, in order of preference.
    #>
    param(
        [Parameter(Mandatory)] $Capabilities,
        [bool] $OffScrubPossible,
        [bool] $OfficePossible,
        [bool] $GetHelpPossible
    )
    $setting = $script:Context.Settings.removal.engine
    $order = @()
    if ($setting -ne 'getHelp' -and $OffScrubPossible -and $Capabilities.offScrub) { $order += 'offscrub' }
    # What came with the product itself. Predictable and offline, so it goes before Get Help.
    if ($setting -eq 'auto' -and $OfficePossible) { $order += 'office' }
    if ($setting -ne 'offScrub' -and $GetHelpPossible -and $Capabilities.getHelp) { $order += 'gethelp' }
    $order
}

function Get-YSRemovalStep {
    <#
    .SYNOPSIS
        Groups the products to remove into as few steps as possible, without ever taking a product that has to stay.
    #>
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Remove,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Kept,
        [Parameter(Mandatory)] $Capabilities
    )
    $releases = $script:Context.Catalog.releases

    $msi = @($Remove | Where-Object { $_.technology -eq 'MSI' })
    $clickToRun = @($Remove | Where-Object { $_.technology -eq 'C2R' })
    # Builds of Get Help that cannot choose a version remove every Office product there is.
    $mayTakeAll = $Capabilities.getHelpSelectsVersion -or $Kept.Count -eq 0
    $hasUninstaller = { param($products) @($products | Where-Object { @($Capabilities.withoutUninstaller) -contains (Get-YSProductKey $_) }).Count -eq 0 }

    foreach ($product in @($Remove | Where-Object { $_.technology -eq 'APPX' })) {
        New-YSRemovalStep -Kind 'appx' -Title $product.name -Major 16 -Engines @('appx') -Products @($product)
    }

    # Old versions first; the one that is probably still in use goes last.
    foreach ($group in @($msi | Group-Object major | Sort-Object { [int]$_.Name })) {
        $major = [int]$group.Name
        $release = $releases | Where-Object { $_.technology -eq 'MSI' -and $_.major -eq $major } | Select-Object -First 1
        $all = @($Kept | Where-Object { $_.technology -eq 'MSI' -and $_.major -eq $major }).Count -eq 0
        # Get Help removes at least a complete version, whatever its technology.
        $wholeVersion = $mayTakeAll -and $all -and @($Kept | Where-Object { $_.major -eq $major -and $_.technology -ne 'APPX' }).Count -eq 0
        $withSetup = @($group.Group | Where-Object { $_.productId })
        $withCode = @($group.Group | Where-Object { -not $_.productId })

        # OffScrub accepts "everything" or a list of setup IDs. Office 2003 and the runtimes have only a product code.
        if ($withSetup.Count -gt 0 -or ($all -and $major -eq 11)) {
            $products = if ($all -and $major -eq 11) { $group.Group } else { $withSetup }
            $engines = @(Get-YSEngineOrder -Capabilities $Capabilities -OffScrubPossible $true -OfficePossible ($major -ne 11 -and (& $hasUninstaller $withSetup)) -GetHelpPossible ($wholeVersion -and [bool]$release.getHelp))
            # Office 2003 is a normal Windows Installer product without a setup program of its own.
            if ($major -eq 11 -and ($engines -contains 'offscrub' -or $script:Context.Settings.removal.engine -eq 'auto')) { $engines += 'msiexec' }
            New-YSRemovalStep -Kind 'msi' -Title $release.name -Major $major -Engines $engines -Products $products -All ($all -and ($withCode.Count -eq 0 -or $major -eq 11)) -Script $release.offScrub -GetHelp @($release.getHelp | Where-Object { $_ })
            if ($major -eq 11) { $withCode = @() }
        }
        if ($withCode.Count -gt 0) {
            New-YSRemovalStep -Kind 'msi' -Title (Format-YSProductList $withCode) -Major $major -Engines @('msiexec') -Products $withCode
        }
    }

    foreach ($product in @($clickToRun | Where-Object { $_.major -eq 14 })) {
        $possible = $mayTakeAll -and @($Kept | Where-Object { $_.major -eq 14 }).Count -eq 0
        New-YSRemovalStep -Kind 'c2r' -Title $product.name -Major 14 -Engines @(Get-YSEngineOrder -Capabilities $Capabilities -OffScrubPossible $false -GetHelpPossible $possible) -Products @($product) -All $true -GetHelp @('2010')
    }

    $modern = @($clickToRun | Where-Object { $_.major -ge 15 })
    if ($modern.Count -eq 0) { return }
    if (@($Kept | Where-Object { $_.technology -eq 'C2R' -and $_.major -ge 15 }).Count -eq 0) {
        # OffScrubc2r removes the complete Click-to-Run installation, so it may only run when nothing has to stay.
        $versions = @($modern | ForEach-Object { $key = $_.release; ($releases | Where-Object { $_.key -eq $key }).getHelp } | Where-Object { $_ } | Select-Object -Unique)
        $msiStays = @($Kept | Where-Object { $_.technology -eq 'MSI' -and $_.major -ge 15 }).Count -gt 0
        $engines = @(Get-YSEngineOrder -Capabilities $Capabilities -OffScrubPossible $true -OfficePossible (& $hasUninstaller $modern) -GetHelpPossible ($mayTakeAll -and -not $msiStays -and $versions.Count -gt 0))
        New-YSRemovalStep -Kind 'c2r' -Title 'Office Click-to-Run' -Major 16 -Engines $engines -Products $modern -All $true -Script 'OffScrubc2r.vbs' -GetHelp $versions
        return
    }

    $modern16 = @($modern | Where-Object { $_.major -eq 16 })
    if ($modern16.Count -gt 0) {
        New-YSRemovalStep -Kind 'odt' -Title (Format-YSProductList $modern16) -Major 16 -Engines @('odt') -Products $modern16
    }
    $modern15 = @($modern | Where-Object { $_.major -eq 15 })
    if ($modern15.Count -gt 0) {
        $possible = $mayTakeAll -and @($Kept | Where-Object { $_.major -eq 15 }).Count -eq 0
        # OffScrubc2r would take the products that stay, so here the program of Office itself is allowed with every setting.
        $engines = @(if (& $hasUninstaller $modern15) { 'office' }) + @(Get-YSEngineOrder -Capabilities $Capabilities -OffScrubPossible $false -GetHelpPossible $possible)
        New-YSRemovalStep -Kind 'c2r' -Title 'Office 2013 Click-to-Run' -Major 15 -Engines $engines -Products $modern15 -All $true -GetHelp @('2013')
    }
}

function New-YSRemovalStep {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Only builds an object in memory.')]
    param(
        [Parameter(Mandatory)] [string] $Kind,
        [Parameter(Mandatory)] [string] $Title,
        [Parameter(Mandatory)] [int] $Major,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [string[]] $Engines,
        [Parameter(Mandatory)] [object[]] $Products,
        # Nothing of this version and technology has to stay behind.
        [bool] $All,
        [string] $Script,
        [string[]] $GetHelp = @()
    )
    [pscustomobject]@{
        kind     = $Kind
        title    = $Title
        major    = $Major
        engines  = @($Engines)
        all      = $All
        script   = $Script
        getHelp  = @($GetHelp)
        products = @($Products | ForEach-Object { if ($_.productId) { $_.productId } else { $_.productCode } })
        targets  = @($Products | ForEach-Object { Get-YSProductKey $_ })
        done     = $false
    }
}

function Get-YSInstallPlan {
    <#
    .SYNOPSIS
        Products and languages Microsoft 365 needs on this machine, and whether the current installation already has them.
    #>
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Products,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Remove,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Kept,
        [string] $SystemLanguage,
        [string[]] $TemplateProducts = @()
    )
    $install = $script:Context.Settings.install
    $languages = @(Get-YSTargetLanguage -Products $Products -SystemLanguage $SystemLanguage)
    $ids = @($TemplateProducts)
    if ($ids.Count -eq 0) { $ids = @($install.productId) }
    foreach ($option in @($install.whereInstalled)) {
        $wasThere = @($Remove | Where-Object { $_.family -eq $option.family }).Count -gt 0
        $already = @($Kept | Where-Object { $_.productId -eq $option.productId }).Count -gt 0
        if (($wasThere -or $already) -and $ids -notcontains $option.productId) { $ids += $option.productId }
    }

    $architecture = Get-YSArchitectureName
    $reasons = @()
    foreach ($id in $ids) {
        $existing = $Kept | Where-Object { $_.technology -eq 'C2R' -and $_.major -eq 16 -and $_.productId -eq $id } | Select-Object -First 1
        if (-not $existing) { $reasons += "$id staat er nog niet op"; continue }
        if ($existing.architecture -ne $architecture) { $reasons += "$id is $($existing.architecture) in plaats van $architecture" }
        if ($existing.channel -ne $install.channel) { $reasons += "$id gebruikt een ander updatekanaal" }
        $needed = if ($id -match '^(Visio|Project)') { Get-YSVisioProjectLanguage $languages } else { $languages }
        $missing = @(Get-YSMissingLanguage -Product $existing -Needed $needed)
        if ($missing.Count -gt 0) { $reasons += "$id mist de taal $($missing -join ', ')" }
    }
    [pscustomobject]@{
        needed       = $reasons.Count -gt 0
        reasons      = @($reasons)
        products     = @($ids)
        languages    = @($languages)
        architecture = $architecture
        channel      = $install.channel
        # The bitness can only be switched in place when the existing products are kept.
        migrateArch  = @($Kept | Where-Object { $_.technology -eq 'C2R' -and $_.major -eq 16 -and $_.architecture -ne $architecture }).Count -gt 0
    }
}

function New-YSPlan {
    <#
    .SYNOPSIS
        Combines inventory, settings and what this machine can do into one plan, or into reasons not to start at all.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Only builds an object in memory.')]
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Products,
        [Parameter(Mandatory)] $Capabilities,
        [string] $SystemLanguage = '',
        [string[]] $TemplateProducts = @()
    )
    $settings = $script:Context.Settings
    $installing = [bool]$settings.install.enabled
    $blocked = @()
    $notes = @()

    $remove = @()
    $kept = @()
    foreach ($product in $Products) {
        $wanted = $installing -and -not $settings.removal.cleanReinstall -and
            ((Test-YSTargetSuite $product) -or ($product.technology -eq 'C2R' -and $product.major -eq 16 -and
                    (@($settings.install.whereInstalled | ForEach-Object { $_.productId }) + $TemplateProducts) -contains $product.productId))
        if (-not $wanted -and (Test-YSSelected $product)) { $remove += $product } else { $kept += $product }
    }

    $steps = @(Get-YSRemovalStep -Remove $remove -Kept $kept -Capabilities $Capabilities)
    foreach ($step in $steps) {
        if (@($step.engines).Count -eq 0) {
            $blocked += Get-YSNoEngineReason -Step $step -Capabilities $Capabilities
        }
    }

    $installPlan = $null
    if ($installing) {
        $installPlan = Get-YSInstallPlan -Products $Products -Remove $remove -Kept $kept -SystemLanguage $SystemLanguage -TemplateProducts $TemplateProducts
        $blocked += @(Get-YSConflict -Kept $kept)
        # After removing an old version, the configuration always runs: it repairs what the removal may have touched.
        if ($steps.Count -gt 0) { $installPlan.needed = $true }
        foreach ($family in 'visio', 'project') {
            $gone = @($remove | Where-Object { $_.family -eq $family })
            if ($gone.Count -gt 0 -and @($installPlan.products | Where-Object { $_ -match "^$family" }).Count -eq 0) {
                $notes += "$($gone[0].name) wordt verwijderd en niet teruggezet, volgens de gekozen instellingen."
            }
        }
    }
    foreach ($product in @($kept | Where-Object { $_.family -eq 'server' })) {
        $notes += "Serverproduct $($product.name) wordt nooit verwijderd."
    }
    foreach ($product in @($kept | Where-Object { $_.family -ne 'server' -and ($_.release -eq 'unknown' -or $_.family -eq 'unknown') })) {
        $notes += "Onbekend product $($product.name) wordt met rust gelaten."
    }

    $action = if ($blocked.Count -gt 0) { 'blocked' }
    elseif ($steps.Count -gt 0 -or ($installPlan -and $installPlan.needed)) { 'migrate' }
    else { 'none' }
    [pscustomobject]@{
        action  = $action
        blocked = @($blocked)
        remove  = $steps
        kept    = @($kept | ForEach-Object { $_.productId; $_.productCode } | Where-Object { $_ })
        install = $installPlan
        notes   = @($notes)
    }
}

function Get-YSNoEngineReason {
    param([Parameter(Mandatory)] $Step, [Parameter(Mandatory)] $Capabilities)
    $why = @()
    $setting = $script:Context.Settings.removal.engine
    if ($setting -ne 'getHelp') {
        if (-not $Step.script) { $why += 'OffScrub kent deze versie niet' }
        elseif (-not $Capabilities.offScrub) { $why += $Capabilities.offScrubReason }
    }
    if (@($Step.targets | Where-Object { @($Capabilities.withoutUninstaller) -contains $_ }).Count -gt 0) { $why += 'het eigen verwijderprogramma ontbreekt of is beschadigd' }
    if ($setting -ne 'offScrub') {
        if (-not $Capabilities.getHelp) { $why += $Capabilities.getHelpReason }
        elseif (@($Step.getHelp).Count -eq 0) { $why += 'Get Help ondersteunt deze versie niet' }
        else { $why += 'Get Help zou ook producten verwijderen die moeten blijven' }
    }
    "$($Step.title) kan hier niet verwijderd worden: $($why -join '; ')."
}
