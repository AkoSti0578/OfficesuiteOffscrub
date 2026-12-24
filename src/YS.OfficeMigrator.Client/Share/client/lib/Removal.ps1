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

#region Get Help

function ConvertFrom-YSGetHelpResult {
    <#
    .SYNOPSIS
        Translates the result of the Office Uninstall scenario. Microsoft documents the codes as text in the window, so the
        text goes first and the exit code second.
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

function Invoke-YSGetHelp {
    param([Parameter(Mandatory)] $Step, [Parameter(Mandatory)] [AllowNull()] $Permit)
    Assert-YSRemovalPermit $Permit
    foreach ($file in @($script:Context.Manifest.files | Where-Object { $_.group -eq 'gethelp' })) { $null = Get-YSPackageFile $file.path }
    $entry = $script:Context.Manifest.files | Where-Object { $_.path -match '^GetHelp\\(.*\\)?GetHelpCmd\.exe$' } | Select-Object -First 1
    if (-not $entry) { throw 'GetHelpCmd.exe zit niet in dit pakket.' }
    $program = Get-YSPackageFile $entry.path
    if (-not (Test-YSMicrosoftSignature $program)) { throw 'GetHelpCmd.exe heeft geen geldige handtekening van Microsoft.' }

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
    $answers = foreach ($code in $codes) {
        $log = Join-Path $script:Context.LogFolder ('msiexec-{0}.log' -f $code.Trim('{', '}'))
        $result = Invoke-YSProcess -FilePath (Get-YSSystemTool 'msiexec.exe') -Arguments ('/x {0} /qn /norestart REBOOT=ReallySuppress /l*v "{1}"' -f $code, $log) -TimeoutMinutes 60
        ConvertFrom-YSMsiExitCode -Code $result.ExitCode
    }
    $failed = @($answers | Where-Object { $_.outcome -eq 'failed' })
    $reboot = @($answers | Where-Object { $_.reboot }).Count -gt 0
    [pscustomobject]@{
        outcome = if ($failed.Count -gt 0) { 'failed' } elseif ($reboot) { 'reboot' } else { 'success' }
        reboot  = $reboot
        text    = @($answers | ForEach-Object { $_.text } | Select-Object -Unique) -join '; '
    }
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
    param([Parameter(Mandatory)] $Step, [Parameter(Mandatory)] [AllowNull()] $Permit)
    Assert-YSRemovalPermit $Permit
    $setup = Get-YSPackageFile 'ODT\setup.exe'
    $configuration = Join-Path $script:Context.StateFolder 'remove.xml'
    [IO.File]::WriteAllText($configuration, (New-YSRemoveConfiguration -Products @($Step.products)))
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
        $name = @{ offscrub = 'OffScrub'; gethelp = 'Get Help'; msiexec = 'Windows Installer'; odt = 'Office Deployment Tool'; appx = 'Store-pakket' }[$engine]
        try {
            $answer = switch ($engine) {
                'offscrub' { Invoke-YSOffScrub -Step $Step -Permit $Permit }
                'gethelp' { Invoke-YSGetHelp -Step $Step -Permit $Permit }
                'msiexec' { Invoke-YSMsiUninstall -Step $Step -Permit $Permit }
                'odt' { Invoke-YSOdtRemove -Step $Step -Permit $Permit }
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
