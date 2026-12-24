# Installs Microsoft 365 Apps from the local source and checks the result.

function ConvertFrom-YSSetupExitCode {
    param([Parameter(Mandatory)] [int] $Code)
    switch ($Code) {
        0 { return [pscustomobject]@{ outcome = 'success'; reboot = $false; text = 'gelukt' } }
        { $_ -in 1641, 3010 } { return [pscustomobject]@{ outcome = 'reboot'; reboot = $true; text = 'gelukt, herstart nodig' } }
        -1 { return [pscustomobject]@{ outcome = 'failed'; reboot = $false; text = 'gestopt omdat het te lang duurde' } }
    }
    # Office shows its error codes in this form, for example 30015-1011. The log file holds the details.
    [pscustomobject]@{ outcome = 'failed'; reboot = $false; text = "setup.exe gaf code $Code (0x$('{0:X8}' -f $Code))" }
}

function Invoke-YSOfficeSetup {
    param([Parameter(Mandatory)] $InstallPlan, [Parameter(Mandatory)] $Source, [int] $Attempt = 1)
    $check = Test-YSOfficeSource -InstallPlan $InstallPlan -Kind $Source.kind
    if (-not $check.ok) { throw "De installatiebestanden zijn niet in orde: $($check.reason)" }
    $setup = Get-YSPackageFile 'ODT\setup.exe'
    $configuration = Join-Path $script:Context.StateFolder 'configure.xml'
    # The deployment tool gives up completely when it cannot remove an old MSI version. One try with that safety net is enough.
    [IO.File]::WriteAllText($configuration, (New-YSConfiguration -InstallPlan $InstallPlan -Purpose Configure -SourcePath $Source.path -Version $check.version -WithoutRemoveMsi:($Attempt -gt 1)))
    $null = Stop-YSOfficeProcess
    $result = Invoke-YSProcess -FilePath $setup -Arguments ('/configure "{0}"' -f $configuration) -TimeoutMinutes 180
    ConvertFrom-YSSetupExitCode -Code $result.ExitCode
}

function Get-YSExpectedApp {
    # Programs that must be on the disk after the installation.
    param([Parameter(Mandatory)] [string[]] $Products)
    $excluded = @($script:Context.Settings.install.excludedApps)
    if (@($Products | Where-Object { $_ -match '^O365' }).Count -gt 0) {
        foreach ($app in $script:Context.Catalog.apps) {
            if ($app.exe -and $excluded -notcontains $app.id) { $app.exe }
        }
    }
    if (@($Products | Where-Object { $_ -match '^Visio' }).Count -gt 0) { 'VISIO.EXE' }
    if (@($Products | Where-Object { $_ -match '^Project' }).Count -gt 0) { 'WINPROJ.EXE' }
}

function Get-YSOfficeFolder {
    foreach ($configuration in @(Get-YSClickToRunConfiguration | Where-Object { $_.Major -eq 16 })) {
        if ($configuration.InstallPath) { return Join-Path (Join-Path $configuration.InstallPath 'root') 'Office16' }
    }
}

function Test-YSInstallation {
    <#
    .SYNOPSIS
        Compares what is installed with what was planned.
    .OUTPUTS
        ok, problems (the installation has to run again) and warnings (reported only).
    #>
    param([Parameter(Mandatory)] $InstallPlan, [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Products, [string] $ExpectedVersion)
    $problems = @()
    $warnings = @()
    foreach ($id in @($InstallPlan.products)) {
        $product = $Products | Where-Object { $_.technology -eq 'C2R' -and $_.major -eq 16 -and $_.productId -eq $id } | Select-Object -First 1
        if (-not $product) { $problems += "$id is niet geïnstalleerd."; continue }
        if ($product.architecture -ne $InstallPlan.architecture) { $problems += "$id is $($product.architecture) in plaats van $($InstallPlan.architecture)." }
        $needed = if ($id -match '^(Visio|Project)') { @(Get-YSVisioProjectLanguage $InstallPlan.languages) } else { @($InstallPlan.languages) }
        if (@($product.languages).Count -eq 0) { $warnings += "De talen van $id zijn niet te bepalen." }
        $missing = @(Get-YSMissingLanguage -Product $product -Needed $needed)
        if ($missing.Count -gt 0) { $problems += "$id mist de taal $($missing -join ', ')." }
        # A policy can change the channel right after the installation. Installing again would not help.
        if ($product.channel -and $product.channel -ne $InstallPlan.channel) { $warnings += "$id gebruikt kanaal $($product.channel) in plaats van $($InstallPlan.channel). Staat er een GPO of Cloud Update op het updatekanaal?" }
        if ($ExpectedVersion -and $product.version -and [version]$product.version -lt [version]$ExpectedVersion) { $problems += "$id heeft versie $($product.version), verwacht was $ExpectedVersion." }
    }
    if ($problems.Count -eq 0) {
        $folder = Get-YSOfficeFolder
        foreach ($exe in @(Get-YSExpectedApp -Products @($InstallPlan.products))) {
            if (-not $folder -or -not (Test-YSProgramFile (Join-Path $folder $exe))) { $problems += "$exe ontbreekt." }
        }
    }
    [pscustomobject]@{ ok = $problems.Count -eq 0; problems = @($problems); warnings = @($warnings) }
}

function Test-YSWorkingOffice {
    # Does the user still have any Office suite? Decides between "try again later" and "red in the dashboard".
    param([Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Products)
    @($Products | Where-Object { $_.family -eq 'suite' }).Count -gt 0
}
