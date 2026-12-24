# Removes old Office. Nothing in this file runs without a permit, and a permit is only given out when the new Office is
# proven to be ready on the local disk, or when the package was made to remove without installing.

$script:RemovalPermit = $null

function Request-YSRemovalPermit {
    <#
    .SYNOPSIS
        The gate before the point of no return. Checks everything again at the last moment instead of trusting the state.
    #>
    $context = $script:Context
    $script:RemovalPermit = $null
    if (-not $context.Settings.removal.enabled) { throw 'Verwijderen staat uit in dit pakket.' }
    if (-not $context.State.plan -or $context.State.plan.action -ne 'migrate') { throw 'Er is geen geldig plan voor deze machine.' }

    if ($context.Settings.install.enabled) {
        $source = $context.State.source
        if (-not $source) { throw 'De installatiebestanden van Microsoft 365 staan nog niet klaar.' }
        $check = Test-YSOfficeSource -InstallPlan $context.State.plan.install -Kind $source.kind
        if (-not $check.ok) { throw "De installatiebestanden van Microsoft 365 zijn niet in orde: $($check.reason)" }
        $null = Get-YSPackageFile 'ODT\setup.exe'
        $null = New-YSConfiguration -InstallPlan $context.State.plan.install -Purpose Configure -SourcePath $source.path
    }

    $script:RemovalPermit = [pscustomobject]@{ GrantedUtc = Get-YSUtcNow }
    $script:RemovalPermit
}

function Assert-YSRemovalPermit {
    param([Parameter(Mandatory)] [AllowNull()] $Permit)
    if ($null -eq $Permit -or $null -eq $script:RemovalPermit -or -not [object]::ReferenceEquals($Permit, $script:RemovalPermit)) {
        throw 'Verwijderen geweigerd: er is geen geldige vrijgave.'
    }
}

#region OffScrub

function ConvertFrom-YSOffScrubExitCode {
    <#
    .SYNOPSIS
        Translates the bitmask of the OffScrub scripts. The numbers come from the constants in the scripts (docs/BRONNEN.md).
    #>
    param([Parameter(Mandatory)] [int] $Code)
    if ($Code -lt 0) { return [pscustomobject]@{ outcome = 'failed'; reboot = $false; text = 'gestopt omdat het te lang duurde' } }
    if ($Code -eq 0) { return [pscustomobject]@{ outcome = 'success'; reboot = $false; text = 'gelukt' } }
    $flags = @(
        @{ bit = 1; bad = $true; text = 'mislukt' },
        @{ bit = 2; reboot = $true; text = 'herstart nodig' },
        @{ bit = 4; bad = $true; text = 'afgebroken door de gebruiker' },
        # Stage 1 is the normal uninstall. When it fails, the script goes on with its own clean-up.
        @{ bit = 8; text = 'gewone deïnstallatie mislukt, daarna opgeruimd' },
        @{ bit = 16; bad = $true; text = 'fout tijdens het opruimen' },
        @{ bit = 32; reboot = $true; text = 'bestanden nog in gebruik' },
        @{ bit = 64; bad = $true; text = 'tweede poging van het script mislukt' },
        @{ bit = 128; bad = $true; text = 'verhoogde rechten geweigerd' },
        @{ bit = 256; bad = $true; text = 'geen verhoogde rechten' },
        @{ bit = 512; bad = $true; text = 'script kon niet starten' },
        @{ bit = 1024; bad = $true; text = 'script kon zichzelf niet opnieuw starten' },
        @{ bit = 2048; bad = $true; text = 'onbekende fout' }
    )
    $set = @($flags | Where-Object { $Code -band $_.bit })
    $known = 0
    foreach ($flag in $set) { $known = $known -bor $flag.bit }
    $failed = @($set | Where-Object { $_.ContainsKey('bad') }).Count -gt 0 -or $known -ne $Code
    $reboot = @($set | Where-Object { $_.ContainsKey('reboot') }).Count -gt 0
    $texts = @($set | ForEach-Object { $_.text })
    if ($known -ne $Code) { $texts += 'onbekende code' }
    [pscustomobject]@{
        outcome = if ($failed) { 'failed' } elseif ($reboot) { 'reboot' } else { 'success' }
        reboot  = $reboot
        text    = $texts -join ', '
    }
}

function Get-YSOffScrubArgument {
    <#
    .SYNOPSIS
        Builds the command line from the switches this copy of the script really has.
    .DESCRIPTION
        The switches differ per script. An unknown first argument is taken for a product name, so the script text decides:
        CLIENTALL when it knows it, ALL only when nothing of this version has to stay, otherwise a list of products.
    #>
    param([Parameter(Mandatory)] [string] $ScriptText, [Parameter(Mandatory)] $Step, [Parameter(Mandatory)] [string] $LogFolder)
    $quoted = @([regex]::Matches($ScriptText, '(?<=")[^"\s]+(?=")') | ForEach-Object { $_.Value })
    $knows = { param($word) $quoted -contains $word }
    $target = if ($Step.all -and (& $knows 'CLIENTALL')) { 'CLIENTALL' }
    elseif ($Step.all -and (& $knows 'ALL')) { 'ALL' }
    elseif (-not $Step.all -and $Step.kind -eq 'msi') { @($Step.products) -join ',' }
    else { throw "$($Step.script) kent de opdracht om alles te verwijderen niet." }
    if ($target -notmatch '^[A-Za-z0-9.,_-]+$') { throw "Onverwachte productnaam: $target" }

    if (-not (& $knows '/QUIET') -and -not (& $knows '/Q')) { throw "$($Step.script) heeft geen stille modus." }
    $arguments = @($target)
    $arguments += if (& $knows '/QUIET') { '/QUIET' } else { '/Q' }
    if (& $knows '/NOCANCEL') { $arguments += '/NOCANCEL' }
    if (& $knows '/LOG') { $arguments += '/LOG'; $arguments += '"' + $LogFolder + '"' }
    $arguments -join ' '
}

function Invoke-YSOffScrub {
    param([Parameter(Mandatory)] $Step, [Parameter(Mandatory)] [AllowNull()] $Permit)
    Assert-YSRemovalPermit $Permit
    $script = Get-YSPackageFile ('OffScrub\' + $Step.script)
    if (-not (Test-YSVBScript)) { throw 'VBScript werkt niet (meer) op deze machine.' }
    $logs = Join-Path $script:Context.LogFolder 'offscrub'
    if (-not (Test-Path -LiteralPath $logs)) { $null = New-Item -ItemType Directory -Path $logs -Force }
    $arguments = Get-YSOffScrubArgument -ScriptText ([IO.File]::ReadAllText($script)) -Step $Step -LogFolder $logs
    $result = Invoke-YSProcess -FilePath (Get-YSSystemTool 'cscript.exe') -Arguments ('//nologo //B "{0}" {1}' -f $script, $arguments) -TimeoutMinutes 120
    ConvertFrom-YSOffScrubExitCode -Code $result.ExitCode
}

#endregion

#region The uninstall programs of Office itself

function New-YSSilentUninstallConfig {
    <#
    .SYNOPSIS
        The silent uninstall that Microsoft documents for setup.exe of Office 2007 and later, with the settings that the
        Office Deployment Tool uses for RemoveMSI (docs/BRONNEN.md).
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Only builds text in memory.')]
    param([Parameter(Mandatory)] [string] $ProductId, [Parameter(Mandatory)] [string] $LogFolder)
    $xml = New-Object Xml.XmlDocument
    $root = $xml.AppendChild($xml.CreateElement('Configuration'))
    $root.SetAttribute('Product', $ProductId)
    foreach ($element in @(
            @('Display', @(@('Level', 'None'), @('CompletionNotice', 'No'), @('SuppressModal', 'Yes'), @('NoCancel', 'No'), @('AcceptEula', 'Yes'))),
            @('Logging', @(@('Type', 'Standard'), @('Path', $LogFolder))),
            @('Setting', @(@('Id', 'MSIRESTARTMANAGERCONTROL'), @('Value', 'Disable'))),
            @('Setting', @(@('Id', 'SETUP_REBOOT'), @('Value', 'Never')))
        )) {
        $node = $root.AppendChild($xml.CreateElement($element[0]))
        foreach ($pair in $element[1]) { $node.SetAttribute($pair[0], $pair[1]) }
    }
    $xml.OuterXml
}

function Get-YSUninstallCommand {
    <#
    .SYNOPSIS
        Splits the uninstall command Windows has on record. Accepts only the two programs of Office that are used here.
    #>
    param([AllowEmptyString()] [AllowNull()] [string] $UninstallString)
    if ($UninstallString -notmatch '^\s*"?([A-Za-z]:\\[^"]+?\.exe)"?\s+(\S.*?)\s*$') { return }
    $path = $Matches[1]
    $arguments = $Matches[2]
    $known = ($path -match '\\Common Files\\Microsoft Shared\\OFFICE1[2-6]\\Office Setup Controller\\setup\.exe$' -and $arguments -match '^/uninstall\s+[\w.-]+(\s+/dll\s+[\w.]+)?$') -or
    ($path -match '\\Microsoft Office 15\\ClientX(64|86)\\OfficeClickToRun\.exe$' -and $arguments -match '(^|\s)productstoremove=\S' -and $arguments -match '^[\w.=|,*\s-]+$')
    if (-not $known -or $path -match '\.\.' -or -not (Test-YSProgramFile $path)) { return }
    [pscustomobject]@{ path = $path; arguments = $arguments }
}

function Get-YSUninstallRecord {
    # What Windows has on record for one product of the plan. Click-to-Run has one record per language.
    param([Parameter(Mandatory)] [string] $Target, [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Entries)
    $technology, $major, $id = $Target -split '\|', 3
    if ($technology -eq 'C2R') { return @($Entries | Where-Object { $_.Key -match ('^' + [regex]::Escape($id) + ' - [a-z-]+$') }) }
    $key = if ([int]$major -eq 12) { $id } else { "Office$major.$id" }
    @($Entries | Where-Object { $_.Key -eq $key } | Select-Object -First 1)
}

function Get-YSTargetWithoutUninstaller {
    <#
    .SYNOPSIS
        Products that cannot be removed with their own uninstall program, because it is gone or unknown. Checked before
        anything starts: a machine on which nothing can work keeps the Office it has.
    #>
    param([Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Products)
    $own = @($Products | Where-Object { $_.productId -and (($_.technology -eq 'MSI' -and $_.major -ge 12) -or ($_.technology -eq 'C2R' -and $_.major -eq 15)) })
    if ($own.Count -eq 0) { return }
    $entries = @(Get-YSUninstallEntry)
    foreach ($product in $own) {
        $target = Get-YSProductKey $product
        $records = @(Get-YSUninstallRecord -Target $target -Entries $entries)
        if ($records.Count -eq 0 -or @($records | Where-Object { -not (Get-YSUninstallCommand $_.UninstallString) }).Count -gt 0) { $target }
    }
}

function Join-YSRemovalAnswer {
    param([Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Answers)
    $failed = @($Answers | Where-Object { $_.outcome -eq 'failed' })
    $reboot = @($Answers | Where-Object { $_.reboot }).Count -gt 0
    [pscustomobject]@{
        outcome = if ($failed.Count -gt 0) { 'failed' } elseif ($reboot) { 'reboot' } else { 'success' }
        reboot  = $reboot
        text    = @($Answers | ForEach-Object { $_.text } | Select-Object -Unique) -join '; '
    }
}

function Invoke-YSOfficeUninstaller {
    <#
    .SYNOPSIS
        Removes products with the uninstall program that came with them: setup.exe for MSI versions, the Office Deployment
        Tool for Click-to-Run. Needs no scripts, no VBScript and no internet, and takes nothing but the named products.
    #>
    param([Parameter(Mandatory)] $Step, [Parameter(Mandatory)] [AllowNull()] $Permit)
    Assert-YSRemovalPermit $Permit
    $entries = @(Get-YSUninstallEntry)
    $modern = @()
    $answers = @()
    foreach ($target in @($Step.targets)) {
        $technology, $major, $id = $target -split '\|', 3
        if ($technology -eq 'C2R' -and [int]$major -ge 16) { $modern += $id; continue }
        $records = @(Get-YSUninstallRecord -Target $target -Entries $entries)
        foreach ($record in $records) {
            # One command can take all languages of a product along.
            if (Wait-YSRemoval -Targets @($target) -Minutes 0) { break }
            $command = Get-YSUninstallCommand $record.UninstallString
            if (-not $command) { $answers += [pscustomobject]@{ outcome = 'failed'; reboot = $false; text = "het verwijderprogramma van $($record.DisplayName) ontbreekt" }; continue }
            $arguments = if ($technology -eq 'C2R') { "$($command.arguments) DisplayLevel=False ForceAppShutdown=True" }
            else {
                $configuration = Join-Path $script:Context.StateFolder 'uninstall.xml'
                [IO.File]::WriteAllText($configuration, (New-YSSilentUninstallConfig -ProductId $id -LogFolder $script:Context.LogFolder))
                '{0} /config "{1}"' -f $command.arguments, $configuration
            }
            $answer = ConvertFrom-YSSetupExitCode -Code (Invoke-YSProcess -FilePath $command.path -Arguments $arguments -TimeoutMinutes 90).ExitCode
            # The program may hand the work to another process and stop early.
            if ($answer.outcome -ne 'failed' -and $record -eq $records[-1]) { $null = Wait-YSRemoval -Targets @($target) -Minutes 10 }
            $answers += $answer
        }
    }
    if ($modern.Count -gt 0) { $answers += Invoke-YSOdtRemove -Products $modern -Permit $Permit }
    Join-YSRemovalAnswer -Answers $answers
}

function Wait-YSRemoval {
    # True as soon as Windows no longer lists the products.
    param([Parameter(Mandatory)] [string[]] $Targets, [Parameter(Mandatory)] [int] $Minutes)
    foreach ($minute in 0..$Minutes) {
        if ($minute -gt 0) { Wait-YSMinute 1 }
        try {
            $present = @((Get-YSInventory).products | ForEach-Object { Get-YSProductKey $_ })
            if (@($Targets | Where-Object { $present -contains $_ }).Count -eq 0) { return $true }
        }
        catch { Write-YSLog "Inventarisatie tijdens het wachten mislukt: $($_.Exception.Message)" -Level warning }
    }
    $false
}

#endregion

#region Get Help

function ConvertFrom-YSGetHelpText {
    <#
    .SYNOPSIS
        Translates the output of the Get Help builds that cannot choose a version. Their exit code is always 0 and they only
        start the removal, so 'started' is the best possible answer (docs/BRONNEN.md).
    #>
    param([Parameter(Mandatory)] $Result)
    if ($Result.TimedOut) { return [pscustomobject]@{ outcome = 'failed'; reboot = $false; text = 'gestopt omdat het te lang duurde' } }
    $answer = switch -Regex ([string]$Result.Output) {
        'Uninstall Office Scenario failed' { @('failed', 'verwijderen mislukt'); break }
        'running in the background|Scenario completed successfully' { @('started', 'begonnen'); break }
        'requires an elevated' { @('failed', 'geen verhoogde rechten'); break }
        'Invalid command line arguments|no scenario specified' { @('failed', 'deze versie begrijpt de opdracht niet'); break }
        'catastrophic error' { @('failed', 'de dienst van Microsoft gaf geen antwoord'); break }
        default { @('failed', 'geen bruikbaar antwoord') }
    }
    [pscustomobject]@{ outcome = $answer[0]; reboot = $false; text = $answer[1] }
}

function ConvertFrom-YSGetHelpResult {
    <#
    .SYNOPSIS
        Translates the result of the builds that can choose a version. Microsoft documents the codes as text in the window,
        so the text goes first and the exit code second.
    #>
    param([Parameter(Mandatory)] $Result)
    $code = $null
    $lines = @([regex]::Matches([string]$Result.Output, '(?m)^\s*(\d{2}):'))
    if ($lines.Count -gt 0) { $code = [int]$lines[-1].Groups[1].Value }
    elseif ($null -ne $Result.ExitCode) { $code = [int]$Result.ExitCode }
    if ($Result.TimedOut) { return [pscustomobject]@{ outcome = 'failed'; reboot = $false; code = $code; text = 'gestopt omdat het te lang duurde' } }
    $answer = switch ($code) {
        0 { @('reboot', 'gelukt, herstart aanbevolen') }
        6 { @('failed', 'er waren nog Office-programma''s open') }
        8 { @('failed', 'meerdere versies gevonden') }
        9 { @('failed', 'verwijderen mislukt') }
        10 { @('failed', 'geen verhoogde rechten') }
        66 { @('nothing', 'deze versie staat er niet (meer)') }
        67 { @('failed', 'deze versie kent Get Help niet') }
        68 { @('nothing', 'geen Office gevonden') }
        default { @('failed', "onbekende code $code") }
    }
    [pscustomobject]@{ outcome = $answer[0]; reboot = $answer[0] -eq 'reboot'; code = $code; text = $answer[1] }
}

function Invoke-YSGetHelpForAll {
    <#
    .SYNOPSIS
        Runs a Get Help build that always removes every Office product, and waits until the work in the background is done.
    #>
    param([Parameter(Mandatory)] [string] $Program, [Parameter(Mandatory)] [AllowNull()] $Permit)
    Assert-YSRemovalPermit $Permit
    # The plan already looked at this. Look once more at what is there now, because this cannot be undone.
    $targets = @($script:Context.State.plan.remove | Where-Object { -not $_.done } | ForEach-Object { $_.targets })
    $others = @((Get-YSInventory).products | Where-Object { $targets -notcontains (Get-YSProductKey $_) })
    if ($others.Count -gt 0) { throw "Get Help zou ook $(Format-YSProductList $others) verwijderen." }

    $null = Stop-YSOfficeProcess -Extra @('teams')
    $answer = ConvertFrom-YSGetHelpText (Invoke-YSProcess -FilePath $Program -Arguments '-S OfficeScrubScenario -AcceptEula' -TimeoutMinutes 120 -WorkingDirectory (Split-Path $Program -Parent))
    if ($answer.outcome -ne 'started') { return $answer }
    if (-not (Wait-YSRemoval -Targets $targets -Minutes 90)) {
        return [pscustomobject]@{ outcome = 'failed'; reboot = $true; text = 'na anderhalf uur nog niet klaar' }
    }
    # The products are gone from the list, but the clean-up may still be busy. A new Office must not get in its way.
    Wait-YSMinute 10
    [pscustomobject]@{ outcome = 'reboot'; reboot = $true; text = 'gelukt, herstart nodig om het opruimen af te ronden' }
}

function Invoke-YSGetHelp {
    param([Parameter(Mandatory)] $Step, [Parameter(Mandatory)] [AllowNull()] $Permit)
    Assert-YSRemovalPermit $Permit
    foreach ($file in @($script:Context.Manifest.files | Where-Object { $_.group -eq 'gethelp' })) { $null = Get-YSPackageFile $file.path }
    $entry = $script:Context.Manifest.files | Where-Object { $_.path -match '^GetHelp\\(.*\\)?GetHelpCmd\.exe$' } | Select-Object -First 1
    if (-not $entry) { throw 'GetHelpCmd.exe zit niet in dit pakket.' }
    $program = Get-YSPackageFile $entry.path
    if (-not (Test-YSMicrosoftSignature $program)) { throw 'GetHelpCmd.exe heeft geen geldige handtekening van Microsoft.' }
    if (-not $script:Context.Settings.engines.getHelpSelectsVersion) { return Invoke-YSGetHelpForAll -Program $program -Permit $Permit }

    $reboot = $false
    $texts = @()
    foreach ($version in @($Step.getHelp)) {
        $answer = $null
        foreach ($attempt in 1..2) {
            # Microsoft's list also contains classic Teams, which starts by itself.
            $null = Stop-YSOfficeProcess -Extra @('teams')
            $arguments = "-S OfficeScrubScenario -AcceptEula -OfficeVersion $version"
            $answer = ConvertFrom-YSGetHelpResult (Invoke-YSProcess -FilePath $program -Arguments $arguments -TimeoutMinutes 120 -WorkingDirectory (Split-Path $program -Parent))
            if ($answer.code -ne 6) { break }
        }
        $texts += "$($version): $($answer.text)"
        if ($answer.reboot) { $reboot = $true }
        if ($answer.outcome -eq 'failed') { return [pscustomobject]@{ outcome = 'failed'; reboot = $reboot; text = $texts -join '; ' } }
    }
    [pscustomobject]@{ outcome = if ($reboot) { 'reboot' } else { 'success' }; reboot = $reboot; text = $texts -join '; ' }
}

#endregion

#region Other methods

function ConvertFrom-YSMsiExitCode {
    param([Parameter(Mandatory)] [int] $Code)
    switch ($Code) {
        0 { return [pscustomobject]@{ outcome = 'success'; reboot = $false; text = 'gelukt' } }
        { $_ -in 1605, 1614 } { return [pscustomobject]@{ outcome = 'nothing'; reboot = $false; text = 'was al verwijderd' } }
        { $_ -in 1641, 3010 } { return [pscustomobject]@{ outcome = 'reboot'; reboot = $true; text = 'gelukt, herstart nodig' } }
        1618 { return [pscustomobject]@{ outcome = 'failed'; reboot = $false; text = 'er loopt al een andere installatie' } }
    }
    [pscustomobject]@{ outcome = 'failed'; reboot = $false; text = "Windows Installer gaf code $Code" }
}

function Invoke-YSMsiUninstall {
    param([Parameter(Mandatory)] $Step, [Parameter(Mandatory)] [AllowNull()] $Permit)
    Assert-YSRemovalPermit $Permit
    $codes = @($Step.products | Where-Object { $_ -match '^\{[0-9A-F-]{36}\}$' })
    if ($codes.Count -eq 0) { throw 'Voor dit product is geen productcode bekend.' }
    $answers = @(foreach ($code in $codes) {
        $log = Join-Path $script:Context.LogFolder ('msiexec-{0}.log' -f $code.Trim('{', '}'))
        $result = Invoke-YSProcess -FilePath (Get-YSSystemTool 'msiexec.exe') -Arguments ('/x {0} /qn /norestart REBOOT=ReallySuppress /l*v "{1}"' -f $code, $log) -TimeoutMinutes 60
        ConvertFrom-YSMsiExitCode -Code $result.ExitCode
    })
    Join-YSRemovalAnswer -Answers $answers
}

function New-YSRemoveConfiguration {
    # Names every product. The All attribute would also take the products that have to stay.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Only builds text in memory.')]
    param([Parameter(Mandatory)] [string[]] $Products)
    $xml = New-Object Xml.XmlDocument
    $root = $xml.AppendChild($xml.CreateElement('Configuration'))
    $remove = $root.AppendChild($xml.CreateElement('Remove'))
    foreach ($id in $Products) {
        $product = $xml.CreateElement('Product')
        $product.SetAttribute('ID', $id)
        $null = $remove.AppendChild($product)
    }
    $property = $root.AppendChild($xml.CreateElement('Property'))
    $property.SetAttribute('Name', 'FORCEAPPSHUTDOWN')
    $property.SetAttribute('Value', 'TRUE')
    $display = $root.AppendChild($xml.CreateElement('Display'))
    $display.SetAttribute('Level', 'None')
    $display.SetAttribute('AcceptEULA', 'TRUE')
    $xml.OuterXml
}

function Invoke-YSOdtRemove {
    param([Parameter(Mandatory)] [string[]] $Products, [Parameter(Mandatory)] [AllowNull()] $Permit)
    Assert-YSRemovalPermit $Permit
    $setup = Get-YSPackageFile 'ODT\setup.exe'
    $configuration = Join-Path $script:Context.StateFolder 'remove.xml'
    [IO.File]::WriteAllText($configuration, (New-YSRemoveConfiguration -Products $Products))
    $result = Invoke-YSProcess -FilePath $setup -Arguments ('/configure "{0}"' -f $configuration) -TimeoutMinutes 90
    ConvertFrom-YSSetupExitCode -Code $result.ExitCode
}

function Invoke-YSAppxRemoval {
    param([Parameter(Mandatory)] $Step, [Parameter(Mandatory)] [AllowNull()] $Permit)
    Assert-YSRemovalPermit $Permit
    Remove-YSStorePackage -FullNames @($Step.products)
    [pscustomobject]@{ outcome = 'success'; reboot = $false; text = 'gelukt' }
}

#endregion

function Get-YSRemainingTarget {
    # What is really still installed. The exit codes are only an indication.
    param([Parameter(Mandatory)] $Step, [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Products)
    $present = @($Products | ForEach-Object { Get-YSProductKey $_ })
    @($Step.targets | Where-Object { $present -contains $_ })
}

function Invoke-YSRemovalStep {
    <#
    .SYNOPSIS
        Runs the engines of one step in order, until the products are really gone.
    .OUTPUTS
        done, reboot and text.
    #>
    param([Parameter(Mandatory)] $Step, [Parameter(Mandatory)] [AllowNull()] $Permit)
    Assert-YSRemovalPermit $Permit
    $reboot = $false
    $texts = @()
    foreach ($engine in @($Step.engines)) {
        if (@(Get-YSRemainingTarget -Step $Step -Products (Get-YSInventory).products).Count -eq 0) {
            return [pscustomobject]@{ done = $true; reboot = $reboot; text = if ($texts) { $texts -join ' ' } else { 'was al verwijderd' } }
        }
        $null = Stop-YSOfficeProcess
        $name = @{ offscrub = 'OffScrub'; office = 'Verwijderprogramma van Office'; gethelp = 'Get Help'; msiexec = 'Windows Installer'; odt = 'Office Deployment Tool'; appx = 'Store-pakket' }[$engine]
        try {
            $answer = switch ($engine) {
                'offscrub' { Invoke-YSOffScrub -Step $Step -Permit $Permit }
                'office' { Invoke-YSOfficeUninstaller -Step $Step -Permit $Permit }
                'gethelp' { Invoke-YSGetHelp -Step $Step -Permit $Permit }
                'msiexec' { Invoke-YSMsiUninstall -Step $Step -Permit $Permit }
                'odt' { Invoke-YSOdtRemove -Products @($Step.products) -Permit $Permit }
                'appx' { Invoke-YSAppxRemoval -Step $Step -Permit $Permit }
                default { throw "Onbekende methode $engine." }
            }
            if ($answer.reboot) { $reboot = $true }
            $texts += "$($name): $($answer.text)."
        }
        catch { $texts += "$($name): $($_.Exception.Message)" }
        Write-YSLog "$($Step.title) - $($texts[-1])"

        if (@(Get-YSRemainingTarget -Step $Step -Products (Get-YSInventory).products).Count -eq 0) {
            return [pscustomobject]@{ done = $true; reboot = $reboot; text = $texts -join ' ' }
        }
        # Files in use: a restart solves that, a second engine does not.
        if ($reboot) { break }
    }
    [pscustomobject]@{ done = $false; reboot = $reboot; text = $texts -join ' ' }
}
