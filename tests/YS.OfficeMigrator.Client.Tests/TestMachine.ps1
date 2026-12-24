# A simulated Windows machine for the client tests. It keeps a list of installed products in the form Windows reports
# them, and the simulated tools (OffScrub, Get Help, msiexec, setup.exe) change that list the way the real ones would.
# Nothing here starts a real program.

$script:ClientRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../src/YS.OfficeMigrator.Client'))
$env:COMPUTERNAME = 'PC-TEST01'
# Join-Path wants an existing drive, also on the Linux machines where these tests may run.
if (-not $env:SystemRoot) { $env:SystemRoot = '/Windows' }
$global:OfficeFolder = if ($env:SystemRoot -eq '/Windows') { '/Program Files/Microsoft Office' } else { 'C:\Program Files\Microsoft Office' }

#region Building blocks

function New-UninstallEntry([string] $Key, [string] $Name, [string] $Version = '', [string] $View = 'x64', [string] $Uninstall = 'x') {
    [pscustomobject]@{ Key = $Key; View = $View; DisplayName = $Name; DisplayVersion = $Version; UninstallString = $Uninstall; Hidden = $false }
}

function New-MsiOffice {
    # One Office MSI product as it appears in the registry: a setup entry plus the hidden components.
    param([int] $Major, [string] $SetupId, [string] $Sku, [string] $Name, [string] $Architecture = 'x86', [int[]] $Lcids = @(1043))
    $view = if ($Architecture -eq 'x64') { 'x64' } else { 'x86' }
    $platform = if ($Architecture -eq 'x64') { '1' } else { '0' }
    $key = if ($Major -eq 12) { $SetupId } else { "Office$Major.$SetupId" }
    New-UninstallEntry $key $Name "$Major.0.4569.1506" $view ('"C:\Program Files (x86)\Common Files\Microsoft Shared\OFFICE{0}\Office Setup Controller\setup.exe" /uninstall {1} /dll OSETUP.DLL' -f $Major, $SetupId)
    foreach ($lcid in @(0) + $Lcids) {
        New-UninstallEntry ('{{90{0:00}0000-{1}-{2:X4}-{3}000-0000000FF1CE}}' -f $Major, $Sku, $lcid, $platform) "$Name ($lcid)" "$Major.0.4569.1506" $view
    }
}

function New-ClickToRun {
    param([string[]] $ProductIds, [string] $Platform = 'x64', [int] $Major = 16, [string[]] $Languages = @('nl-nl'), [string] $Channel = 'MonthlyEnterprise', [string] $Version = '16.0.19000.20000')
    $guids = @{ MonthlyEnterprise = '55336b82-a18d-4dd6-b5f6-9e5095c314a6'; Current = '492350f6-3a01-4f97-b9c0-c7c6ddf67d60' }
    [pscustomobject]@{ Major = $Major; ProductIds = $ProductIds; Platform = $Platform; Version = $Version; Languages = $Languages; Channel = "http://officecdn.microsoft.com/pr/$($guids[$Channel])" }
}

function New-TestMachine {
    param([object[]] $Msi = @(), [object[]] $ClickToRun = @(), [object[]] $Store = @(), [hashtable] $With = @{})
    $machine = [pscustomobject]@{
        Msi              = [Collections.ArrayList]@($Msi)
        ClickToRun       = [Collections.ArrayList]@($ClickToRun)
        Store            = [Collections.ArrayList]@($Store)
        Now              = [DateTime]::SpecifyKind([DateTime]'2027-01-11T10:00:00', 'Utc')
        BootTime         = [DateTime]::SpecifyKind([DateTime]'2027-01-11T07:00:00', 'Utc')
        ProductType      = 'workstation'
        MultiSession     = $false
        Build            = '22631'
        FreeGB           = 80
        OnBattery        = $false
        InstallerBusy    = $false
        InventoryBroken  = 0
        WindowOpen       = $false
        PendingReboot    = $false
        VBScript         = $true
        Publisher        = $false
        AddIns           = @()
        SystemLanguage   = 'nl-nl'
        Users            = @()
        Apps             = @()
        ShareOnline      = $true
        CdnOnline        = $true
        RestartWorks     = $true
        # Answers of the simulated window, in order. Empty means no answer.
        Answers          = [Collections.Queue]::new()
        # Exit codes for the tools, in order; empty means 0.
        OffScrubCodes    = [Collections.Queue]::new()
        GetHelpOutput    = [Collections.Queue]::new()
        SetupCodes       = [Collections.Queue]::new()
        # Tools that return a code without doing their work.
        BrokenOffScrub   = 0
        BrokenSetup      = 0
        BrokenGetHelp    = 0
        BrokenUninstall  = 0
        # Get Help as Microsoft offers it today: takes everything, works in the background and knows no -OfficeVersion.
        GetHelpKnowsVersion = $false
        BackgroundMinutes = 25
        BackgroundDone   = $null
        SignatureValid   = $true
        # Called before every simulated command with the name of the tool; throw to simulate a power cut.
        BeforeCommand    = $null
        Commands         = [Collections.ArrayList]::new()
        Dialogs          = [Collections.ArrayList]::new()
        Restarts         = 0
        TaskRemoved      = $false
        ClosedByForce    = 0
    }
    foreach ($key in $With.Keys) { $machine.$key = $With[$key] }
    $global:Machine = $machine
    $machine
}

#endregion

#region Package

function New-TestSettings {
    param([hashtable] $Removal = @{}, [hashtable] $Install = @{}, [hashtable] $User = @{}, [hashtable] $Client = @{}, [hashtable] $Engines = @{}, [string] $Mode = 'production')
    $catalog = Get-Content (Join-Path $script:ClientRoot 'Share/client/catalog.json') -Raw | ConvertFrom-Json
    $settings = @{
        schemaVersion = 1; packageId = '0f0e0d0c-0b0a-0908-0706-050403020100'; createdUtc = '2027-01-10T09:00:00Z'; mode = $Mode
        brand         = @{ company = 'Yellow Spring'; product = 'YS Office Migrator'; slogan = 'ICT kan slimmer. Het kan.'; customer = 'Bakkerij Jansen & Zoön'; customerLogo = $null }
        paths         = @{ share = ''; log = '' }
        removal       = @{ enabled = $true; engine = 'auto'; cleanReinstall = $false
            releases      = @($catalog.releases | ForEach-Object { $_.key })
            families      = @($catalog.families | Where-Object { -not $_.PSObject.Properties['keepByDefault'] } | ForEach-Object { $_.key })
        }
        install       = @{ enabled = $true; productId = 'O365ProPlusRetail'; architecture = 64; channel = 'MonthlyEnterprise'; version = $null; languageMode = 'fixed'
            languages     = @('nl-nl'); whereInstalled = @(@{ family = 'visio'; productId = 'VisioProRetail' }, @{ family = 'project'; productId = 'ProjectProRetail' })
            excludedApps  = @('Groove', 'Lync', 'Publisher'); source = 'shareThenCdn'; onlyWhereOffice = $false; sourceVersion = '16.0.19426.20218'; sourceLanguages = @('nl-nl', 'en-us')
        }
        user          = @{ behaviour = 'notify'; title = 'Office wordt vernieuwd'; text = 'Sla uw werk op.'; support = $null; maxDeferrals = 3; deferralHours = 4
            deadline                  = '2027-01-25T17:00:00'; windowStart = '19:00'; windowEnd = '06:00'
            windowDays                = @('Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday')
            closeAppsCountdownMinutes = 15; restart = 'ifNeeded'; restartCountdownMinutes = 10; randomDelayMinutes = 0
        }
        client        = @{ allowServers = $false; allowDomainControllers = $false; allowMultiSessionHosts = $false; requireAcPower = $true; maxAttempts = 5 }
        engines       = @{ offScrub = $true; getHelp = $true; getHelpSelectsVersion = $false; getHelpExpiresUtc = $null }
    }
    foreach ($pair in @(@('removal', $Removal), @('install', $Install), @('user', $User), @('client', $Client), @('engines', $Engines))) {
        foreach ($key in $pair[1].Keys) { $settings[$pair[0]][$key] = $pair[1][$key] }
    }
    $settings
}

function New-TestPackage {
    <#
        Writes a complete package to a "share" and prepares the local copy the way the bootstrap does.
    #>
    param([Parameter(Mandatory)] [string] $Folder, [hashtable] $Settings = (New-TestSettings), [string] $InstallXml = '', [string] $InstallFile = '')
    $share = Join-Path $Folder 'share'
    $log = Join-Path $Folder 'log'
    $root = Join-Path $Folder 'local/YellowSpring/OfficeMigrator'
    foreach ($path in $share, $log, $root) { $null = New-Item -ItemType Directory -Path $path -Force }
    $Settings.paths = @{ share = $share; log = $log }

    Copy-Item (Join-Path $script:ClientRoot 'Share/*') $share -Recurse -Force
    # The real scripts are third-party code; the tests need only a file that knows the same switches.
    $switches = 'If UCase(a) = "CLIENTALL" Or "ALL" Or "/QUIET" Or "/NOCANCEL" Or "/LOG" Then'
    $files = @{
        'OffScrub/OffScrub03.vbs' = 'If UCase(a) = "ALL" Or "/QUIET" Or "/NOCANCEL" Or "/LOG" Then'; 'OffScrub/OffScrub07.vbs' = $switches; 'OffScrub/OffScrub10.vbs' = $switches
        'OffScrub/OffScrub_O15msi.vbs' = $switches; 'OffScrub/OffScrub_O16msi.vbs' = $switches; 'OffScrub/OffScrubc2r.vbs' = 'If UCase(a) = "ALL" Or "/QUIET" Or "/NOCANCEL" Or "/LOG" Then'
        'GetHelp/GetHelpCmd.exe' = 'gethelp'; 'GetHelp/lib.dll' = 'lib'; 'ODT/setup.exe' = 'setup'
        'ODT/install.xml' = '<Configuration><Add OfficeClientEdition="64" Channel="MonthlyEnterprise" AllowCdnFallback="TRUE"><Product ID="O365ProPlusRetail"><Language ID="nl-nl" /><ExcludeApp ID="Groove" /><ExcludeApp ID="Lync" /><ExcludeApp ID="Publisher" /></Product></Add><Property Name="FORCEAPPSHUTDOWN" Value="TRUE" /><Updates Enabled="TRUE" Channel="MonthlyEnterprise" /><Display Level="None" AcceptEULA="TRUE" /></Configuration>'
        'settings.json' = ($Settings | ConvertTo-Json -Depth 8)
    }
    if ($InstallFile) { $files['ODT/install.xml'] = [IO.File]::ReadAllText($InstallFile) }
    if ($InstallXml) { $files['ODT/install.xml'] = $files['ODT/install.xml'].Replace('</Configuration>', "$InstallXml</Configuration>") }
    if ($Settings.install.architecture -eq 32) { $files['ODT/install.xml'] = $files['ODT/install.xml'].Replace('"64"', '"32"') }
    foreach ($name in $files.Keys) {
        $path = Join-Path $share $name
        $null = New-Item -ItemType Directory -Path (Split-Path $path -Parent) -Force
        [IO.File]::WriteAllText($path, $files[$name])
    }
    if ($Settings.install.sourceVersion) {
        New-OfficeSource -Folder (Join-Path $share 'ODT') -Version $Settings.install.sourceVersion -Languages $Settings.install.sourceLanguages -Architecture $(if ($Settings.install.architecture -eq 32) { 'x86' } else { 'x64' })
    }

    $hash = Update-TestManifest -Share $share
    $package = Join-Path (Join-Path $root 'packages') $hash.Substring(0, 16)
    $null = New-Item -ItemType Directory -Path $package -Force
    foreach ($file in Get-ChildItem $share -Recurse -File) {
        $relative = $file.FullName.Substring($share.Length + 1)
        if ($relative -match '^ODT[\\/]Office' -or $relative -eq 'bootstrap.ps1') { continue }
        $target = Join-Path $package $relative
        $null = New-Item -ItemType Directory -Path (Split-Path $target -Parent) -Force
        Copy-Item -LiteralPath $file.FullName -Destination $target
    }
    [pscustomobject]@{ Share = $share; Log = $log; Root = $root; Package = $package; ManifestHash = $hash; Settings = $Settings }
}

function New-OfficeSource([string] $Folder, [string] $Version, [string[]] $Languages, [string] $Architecture = 'x64') {
    $data = Join-Path $Folder 'Office/Data'
    $versionFolder = Join-Path $data $Version
    $null = New-Item -ItemType Directory -Path $versionFolder -Force
    $bits = if ($Architecture -eq 'x86') { '32' } else { '64' }
    [IO.File]::WriteAllText((Join-Path $data "v$bits.cab"), 'index')
    [IO.File]::WriteAllText((Join-Path $versionFolder "i$($bits)0.cab"), 'cab')
    foreach ($language in @('x-none') + $Languages) { [IO.File]::WriteAllText((Join-Path $versionFolder "stream.$Architecture.$language.dat"), "stream $language " + ('x' * 100)) }
}

function Update-TestManifest([string] $Share) {
    $files = foreach ($file in Get-ChildItem $Share -Recurse -File) {
        $relative = $file.FullName.Substring($Share.Length + 1).Replace('/', '\')
        if ($relative -in 'manifest.json', 'bootstrap.ps1', 'STOP') { continue }
        $group = switch -Wildcard ($relative) { 'ODT\Office\*' { 'source' } 'ODT\*' { 'odt' } 'OffScrub\*' { 'offscrub' } 'GetHelp\*' { 'gethelp' } default { 'core' } }
        $entry = @{ path = $relative; size = $file.Length; sha256 = (Get-FileHash -LiteralPath $file.FullName).Hash; group = $group }
        if ($group -eq 'gethelp') { $entry.createdUtc = '2026-12-20T08:00:00Z'; $entry.modifiedUtc = '2026-12-20T08:00:00Z' }
        $entry
    }
    $path = Join-Path $Share 'manifest.json'
    @{ schemaVersion = 1; packageId = '0f0e0d0c-0b0a-0908-0706-050403020100'; createdUtc = '2027-01-10T09:00:00Z'; files = @($files) } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $path -Encoding UTF8
    (Get-FileHash -LiteralPath $path).Hash
}

#endregion

#region Simulated tools

function Get-MachineCode($Queue) { if ($Queue.Count -gt 0) { $Queue.Dequeue() } else { 0 } }

function Remove-MachineMsi([scriptblock] $Filter) {
    foreach ($entry in @($global:Machine.Msi | Where-Object $Filter)) { $global:Machine.Msi.Remove($entry) }
}

function Get-EntryMajor($Entry) {
    if ($Entry.Key -match '^Office(\d+)\.') { return [int]$Matches[1] }
    if ($Entry.Key -match '^\{90(\d\d)0000-') { return [int]$Matches[1] }
    if ($Entry.Key -match '-6000-11D3-8CFE-') { return 11 }
    12
}

function Remove-MachineMsiProduct([int] $Major, [string] $SetupId) {
    foreach ($parent in @($global:Machine.Msi | Where-Object { (Get-EntryMajor $_) -eq $Major -and ($_.Key -split '\.', 2)[-1] -eq $SetupId })) {
        Remove-MachineMsi { (Get-EntryMajor $_) -eq $Major -and $_.DisplayName -match ('^' + [regex]::Escape($parent.DisplayName) + '( \(\d+\))?$') }
    }
}

function Complete-MachineBackground {
    # What Get Help started in the background is done after a while.
    $m = $global:Machine
    if ($m.BackgroundDone -and $m.Now -ge $m.BackgroundDone) { $m.Msi.Clear(); $m.ClickToRun.Clear(); $m.BackgroundDone = $null }
}

function Invoke-SimulatedProcess {
    param([string] $FilePath, [string] $Arguments)
    $m = $global:Machine
    $tool = ($FilePath -split '[\\/]')[-1]
    if ($Arguments -match 'vbscript-test') { return [pscustomobject]@{ ExitCode = $(if ($m.VBScript) { 42 } else { 1 }); TimedOut = $false; Output = '' } }
    $null = $m.Commands.Add("$tool $Arguments")
    if ($m.BeforeCommand) { & $m.BeforeCommand $tool $Arguments }
    $result = [pscustomobject]@{ ExitCode = 0; TimedOut = $false; Output = '' }

    switch ($tool) {
        'cscript.exe' {
            $result.ExitCode = Get-MachineCode $m.OffScrubCodes
            if ($m.BrokenOffScrub -gt 0) { $m.BrokenOffScrub--; break }
            $null = $Arguments -match '([\w]+)\.vbs" (\S+)'
            $script = $Matches[1]; $target = $Matches[2]
            if ($script -eq 'OffScrubc2r') { $m.ClickToRun.Clear(); break }
            $major = @{ OffScrub03 = 11; OffScrub07 = 12; OffScrub10 = 14; OffScrub_O15msi = 15; OffScrub_O16msi = 16 }[$script]
            if ($target -in 'ALL', 'CLIENTALL') { Remove-MachineMsi { (Get-EntryMajor $_) -eq $major }; break }
            foreach ($id in $target -split ',') { Remove-MachineMsiProduct $major $id }
        }
        'OfficeClickToRun.exe' {
            if ($Arguments -notmatch 'productstoremove=(\w+?)_\S* DisplayLevel=False ForceAppShutdown=True$') { $result.ExitCode = 1; break }
            $id = $Matches[1]
            foreach ($c in @($m.ClickToRun | Where-Object { $_.Major -eq 15 })) { $c.ProductIds = @($c.ProductIds | Where-Object { $_ -ne $id }); if ($c.ProductIds.Count -eq 0) { $m.ClickToRun.Remove($c) } }
        }
        'GetHelpCmd.exe' {
            if (-not $m.GetHelpKnowsVersion) {
                $result.Output = if ($Arguments -match '-OfficeVersion') { "Error: Invalid command line arguments`nUsage: GetHelpCmd.exe [options]" }
                elseif ($m.GetHelpOutput.Count -gt 0) { $m.GetHelpOutput.Dequeue() }
                else { "Starting Microsoft GetHelp Command Line Tool`nDiagnostic action completed.`nScenario completed successfully.`nExecutionResultDetails: Uninstall office is running in the background." }
                if ($m.BrokenGetHelp -gt 0) { $m.BrokenGetHelp--; break }
                if ($result.Output -match 'in the background') { $m.BackgroundDone = $m.Now.AddMinutes($m.BackgroundMinutes) }
                break
            }
            $output = if ($m.GetHelpOutput.Count -gt 0) { $m.GetHelpOutput.Dequeue() } else { '00: Successfully completed this scenario.' }
            $result.Output = "Get Help`n$output"
            if ($m.BrokenGetHelp -gt 0) { $m.BrokenGetHelp--; break }
            if ($output -notmatch '^00') { break }
            $null = $Arguments -match '-OfficeVersion (\S+)'
            $version = $Matches[1]
            $major = @{ '2007' = 12; '2010' = 14; '2013' = 15; '2016' = 16 }[$version]
            if ($major) { Remove-MachineMsi { (Get-EntryMajor $_) -eq $major } }
            if ($version -eq '2013') { foreach ($c in @($m.ClickToRun | Where-Object { $_.Major -eq 15 })) { $m.ClickToRun.Remove($c) } }
            if ($version -in 'M365', '2016', '2019', '2021', '2024') { foreach ($c in @($m.ClickToRun | Where-Object { $_.Major -eq 16 })) { $m.ClickToRun.Remove($c) } }
        }
        'msiexec.exe' {
            $null = $Arguments -match '/x (\{[^}]+\})'
            $code = $Matches[1]
            $result.ExitCode = if (@($m.Msi | Where-Object { $_.Key -eq $code }).Count -gt 0) { 0 } else { 1605 }
            Remove-MachineMsi { $_.Key -eq $code }
        }
        'setup.exe' {
            if ($FilePath -match 'OFFICE(\d\d)\\Office Setup Controller') {
                $major = [int]$Matches[1]
                $null = $Arguments -match '^/uninstall (\S+) /dll OSETUP\.DLL /config "([^"]+)"$'
                $id = $Matches[1]
                [xml]$xml = [IO.File]::ReadAllText($Matches[2])
                # Without a silent configuration the real program waits for a click nobody can give.
                if ($xml.Configuration.Product -ne $id -or $xml.Configuration.Display.Level -ne 'None') { $result.ExitCode = -1; $result.TimedOut = $true; break }
                $result.ExitCode = Get-MachineCode $m.SetupCodes
                if ($m.BrokenUninstall -gt 0) { $m.BrokenUninstall--; $result.ExitCode = 1603; break }
                Remove-MachineMsiProduct $major $id
                break
            }
            $null = $Arguments -match '^/(\w+) "([^"]+)"'
            $verb = $Matches[1]
            [xml]$xml = [IO.File]::ReadAllText($Matches[2])
            if ($verb -eq 'download') {
                if (-not $m.CdnOnline) { $result.ExitCode = 30183; break }
                $languages = @($xml.SelectNodes('//Language') | ForEach-Object { $_.ID } | Select-Object -Unique)
                New-OfficeSource -Folder $xml.Configuration.Add.SourcePath -Version '16.0.19500.20000' -Languages $languages -Architecture $(if ($xml.Configuration.Add.OfficeClientEdition -eq '32') { 'x86' } else { 'x64' })
                break
            }
            $result.ExitCode = Get-MachineCode $m.SetupCodes
            if ($m.BrokenSetup -gt 0) { $m.BrokenSetup--; break }
            # The real tool stops completely when an old MSI version cannot be removed.
            if ($xml.SelectSingleNode('/Configuration/RemoveMSI') -and $m.Msi.Count -gt 0) {
                if ($m.BrokenUninstall -gt 0) { $result.ExitCode = 17002; break }
                $m.Msi.Clear()
            }
            foreach ($node in @($xml.SelectNodes('/Configuration/Remove/Product'))) {
                foreach ($c in @($m.ClickToRun)) { $c.ProductIds = @($c.ProductIds | Where-Object { $_ -ne $node.ID }); if ($c.ProductIds.Count -eq 0) { $m.ClickToRun.Remove($c) } }
            }
            $add = $xml.SelectSingleNode('/Configuration/Add')
            if ($add) {
                $ids = @($add.SelectNodes('Product') | ForEach-Object { $_.ID })
                $languages = @($add.SelectNodes('Product/Language') | ForEach-Object { $_.ID } | Select-Object -Unique)
                $platform = if ($add.OfficeClientEdition -eq '32') { 'x86' } else { 'x64' }
                $existing = $m.ClickToRun | Where-Object { $_.Major -eq 16 } | Select-Object -First 1
                if ($existing) {
                    if ($existing.Platform -ne $platform -and $add.GetAttribute('MigrateArch') -ne 'TRUE') { $result.ExitCode = 30182; break }
                    $ids = @($existing.ProductIds + $ids | Select-Object -Unique)
                    $languages = @($existing.Languages + $languages | Select-Object -Unique)
                    $m.ClickToRun.Remove($existing)
                }
                $null = $m.ClickToRun.Add((New-ClickToRun -ProductIds $ids -Platform $platform -Languages $languages -Channel $add.Channel -Version $add.Version))
            }
        }
        'shutdown.exe' { $m.Restarts++; if ($m.RestartWorks) { $m.BootTime = $m.Now.AddMinutes(2) } }
    }
    $result
}

#endregion

function Initialize-TestMocks {
    # Replaces everything in lib/Platform.ps1 and the window functions.
    Mock -ModuleName YSOfficeMigrator Get-YSUtcNow { $global:Machine.Now }
    Mock -ModuleName YSOfficeMigrator Get-YSLocalNow { $global:Machine.Now.ToLocalTime() }
    Mock -ModuleName YSOfficeMigrator Start-Sleep { }
    Mock -ModuleName YSOfficeMigrator Wait-YSMinute { $global:Machine.Now = $global:Machine.Now.AddMinutes($Count) }
    Mock -ModuleName YSOfficeMigrator Get-YSUninstallEntry {
        if ($global:Machine.InventoryBroken -gt 0) { $global:Machine.InventoryBroken--; throw 'Het register is niet te lezen.' }
        Complete-MachineBackground
        $global:Machine.Msi
        foreach ($c in $global:Machine.ClickToRun) {
            $program = if ($c.Major -eq 15) { 'C:\Program Files\Microsoft Office 15\ClientX64' } else { 'C:\Program Files\Common Files\Microsoft Shared\ClickToRun' }
            foreach ($id in $c.ProductIds) {
                foreach ($language in $c.Languages) { New-UninstallEntry "$id - $language" "$id - $language" $c.Version 'x64' ('"{0}\OfficeClickToRun.exe" scenario=install scenariosubtype=uninstall productstoremove={1}_{2}_x-none' -f $program, $id, $language) }
            }
        }
    }
    Mock -ModuleName YSOfficeMigrator Get-YSClickToRunConfiguration {
        Complete-MachineBackground
        foreach ($c in $global:Machine.ClickToRun) { [pscustomobject]@{ Major = $c.Major; ProductIds = $c.ProductIds; Platform = $c.Platform; Version = $c.Version; CdnBaseUrl = $c.Channel; UpdateChannel = $c.Channel; InstallPath = $global:OfficeFolder } }
    }
    Mock -ModuleName YSOfficeMigrator Get-YSStorePackage { $global:Machine.Store }
    Mock -ModuleName YSOfficeMigrator Test-YSPublisherInstalled { $global:Machine.Publisher }
    Mock -ModuleName YSOfficeMigrator Get-YSAddIn32 { $global:Machine.AddIns }
    Mock -ModuleName YSOfficeMigrator Get-YSOperatingSystem { [pscustomobject]@{ name = 'Windows 11 Pro'; build = $global:Machine.Build; productType = $global:Machine.ProductType; multiSession = $global:Machine.MultiSession; is64Bit = $true; arm64 = $false } }
    Mock -ModuleName YSOfficeMigrator Get-YSBootTime { $global:Machine.BootTime }
    Mock -ModuleName YSOfficeMigrator Get-YSSystemLanguage { $global:Machine.SystemLanguage }
    Mock -ModuleName YSOfficeMigrator Get-YSFreeSpaceGB { $global:Machine.FreeGB }
    Mock -ModuleName YSOfficeMigrator Test-YSOnBattery { $global:Machine.OnBattery }
    Mock -ModuleName YSOfficeMigrator Test-YSInternet { $global:Machine.CdnOnline }
    Mock -ModuleName YSOfficeMigrator Set-YSStayAwake { }
    Mock -ModuleName YSOfficeMigrator Test-YSWindowOpen { $global:Machine.WindowOpen }
    Mock -ModuleName YSOfficeMigrator Stop-YSProgress { }
    Mock -ModuleName YSOfficeMigrator Test-YSInstallerBusy { $global:Machine.InstallerBusy }
    Mock -ModuleName YSOfficeMigrator Test-YSPendingReboot { $global:Machine.PendingReboot }
    Mock -ModuleName YSOfficeMigrator Write-YSEvent { }
    Mock -ModuleName YSOfficeMigrator Invoke-YSProcess { Invoke-SimulatedProcess -FilePath $FilePath -Arguments $Arguments }
    Mock -ModuleName YSOfficeMigrator Get-YSOfficeProcess { $global:Machine.Apps | ForEach-Object { [pscustomobject]@{ Name = $_; Id = 1; SessionId = 1 } } }
    Mock -ModuleName YSOfficeMigrator Stop-YSOfficeProcess { if ($global:Machine.Apps.Count -gt 0) { $global:Machine.ClosedByForce++; $global:Machine.Apps = @() }; $true }
    Mock -ModuleName YSOfficeMigrator Get-YSSignedInUser { $global:Machine.Users }
    Mock -ModuleName YSOfficeMigrator Test-YSMicrosoftSignature { $global:Machine.SignatureValid }
    Mock -ModuleName YSOfficeMigrator Show-YSUserDialog {
        $null = $global:Machine.Dialogs.Add($Mode)
        if ($Mode -eq 'Final') { return 12 }
        if ($global:Machine.Answers.Count -eq 0) { return 13 }
        $answer = $global:Machine.Answers.Dequeue()
        if ($answer -eq 10) { $global:Machine.Apps = @() }
        $answer
    }
    Mock -ModuleName YSOfficeMigrator Show-YSProgress { }
    Mock -ModuleName YSOfficeMigrator Remove-YSStorePackage { $global:Machine.Store.Clear() }
    Mock -ModuleName YSOfficeMigrator Unregister-YSClientTask { $global:Machine.TaskRemoved = $true }
    # Every program is there as soon as Click-to-Run is installed.
    Mock -ModuleName YSOfficeMigrator Test-YSProgramFile { $true }
}

function Invoke-ClientRun($Package) {
    # One start of the scheduled task: a new process with nothing in memory.
    $online = $global:Machine.ShareOnline
    $away = $Package.Share + '.away'
    $logAway = $Package.Log + '.away'
    if (-not $online) { Move-Item $Package.Share $away; Move-Item $Package.Log $logAway }
    try {
        InModuleScope YSOfficeMigrator -Parameters @{ p = $Package } {
            $script:SourceMinimum = @{ base = 50; language = 50 }
            $script:RemovalPermit = $null
            $null = New-YSContext -Root $p.Root -PackagePath $p.Package -ManifestHash $p.ManifestHash
            Start-YSWorkflow
        }
    }
    finally { if (-not $online) { Move-Item $away $Package.Share; Move-Item $logAway $Package.Log } }
}

function Invoke-ClientUntilDone {
    <#
        Starts the client again and again, moving the clock to the moment it asked for, until it is finished.
    #>
    param($Package, [int] $MaxRuns = 40, [scriptblock] $Between)
    foreach ($run in 1..$MaxRuns) {
        $state = Invoke-ClientRun $Package
        if ($state.finished) { return $state }
        if ($Between) { & $Between $state $run }
        $global:Machine.Now = $global:Machine.Now.AddMinutes(15)
        if ($state.notBeforeUtc) {
            $next = if ($state.notBeforeUtc -is [DateTime]) { $state.notBeforeUtc.ToUniversalTime() } else { [DateTime]::Parse($state.notBeforeUtc, [cultureinfo]::InvariantCulture, 'AdjustToUniversal') }
            if ($next -gt $global:Machine.Now) { $global:Machine.Now = $next }
        }
    }
    $state
}

function Read-ReportedStatus($Package) { Get-Content (Join-Path $Package.Log 'PC-TEST01.json') -Raw | ConvertFrom-Json }
