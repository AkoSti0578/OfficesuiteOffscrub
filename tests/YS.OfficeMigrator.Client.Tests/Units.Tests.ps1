# The building blocks: detection, planning, decisions, exit codes and configuration.

BeforeAll {
    . (Join-Path $PSScriptRoot 'TestMachine.ps1')
    Import-Module (Join-Path $script:ClientRoot 'Share/client/YSOfficeMigrator.psm1') -Force
    function Use-Settings([hashtable] $Settings = (New-TestSettings)) {
        # A context without files, for functions that only calculate.
        $catalog = Get-Content (Join-Path $script:ClientRoot 'Share/client/catalog.json') -Raw | ConvertFrom-Json
        InModuleScope YSOfficeMigrator -Parameters @{ s = ($Settings | ConvertTo-Json -Depth 8 | ConvertFrom-Json); c = $catalog; t = "$TestDrive" } {
            $script:Context = [pscustomobject]@{ Settings = $s; Catalog = $c; DryRun = $false; LogFolder = $t; StateFolder = $t; SourceFolder = $t; State = $null; Root = $t; PackagePath = $t; Manifest = $null }
        }
    }
    function Get-Products([object[]] $Msi = @(), [object[]] $ClickToRun = @()) {
        $null = New-TestMachine -Msi $Msi -ClickToRun $ClickToRun
        @(InModuleScope YSOfficeMigrator { (Get-YSInventory).products })
    }
    function Get-Plan([object[]] $Products, [hashtable] $Capabilities = @{}, [string] $Language = 'nl-nl', [string[]] $Template = @('O365ProPlusRetail')) {
        $all = @{ offScrub = $true; offScrubReason = ''; getHelp = $true; getHelpReason = ''; getHelpSelectsVersion = $false; withoutUninstaller = @() }
        foreach ($key in $Capabilities.Keys) { $all[$key] = $Capabilities[$key] }
        InModuleScope YSOfficeMigrator -Parameters @{ p = $Products; c = [pscustomobject]$all; l = $Language; t = $Template } { New-YSPlan -Products $p -Capabilities $c -SystemLanguage $l -TemplateProducts $t }
    }
}

Describe 'Detection' {
    BeforeEach { Initialize-TestMocks; Use-Settings }

    It 'reads <Code>' -ForEach @(
        @{ Code = '{90160000-0011-0000-1000-0000000FF1CE}'; Major = 16; Sku = '0011'; Lcid = 0; Architecture = 'x64' }
        @{ Code = '{90150000-0051-0413-0000-0000000FF1CE}'; Major = 15; Sku = '0051'; Lcid = 1043; Architecture = 'x86' }
        @{ Code = '{90140000-00D1-0409-1000-0000000FF1CE}'; Major = 14; Sku = '00D1'; Lcid = 1033; Architecture = 'x64' }
        @{ Code = '{90110413-6000-11D3-8CFE-0150048383C9}'; Major = 11; Sku = '2003-11'; Lcid = 1043; Architecture = 'x86' }
    ) {
        $result = InModuleScope YSOfficeMigrator -Parameters @{ c = $Code } { ConvertFrom-YSMsiProductCode $c }
        $result.Major | Should -Be $Major
        $result.Sku | Should -Be $Sku
        $result.Lcid | Should -Be $Lcid
        $result.Architecture | Should -Be $Architecture
    }

    It 'ignores codes that are not Office' {
        InModuleScope YSOfficeMigrator { ConvertFrom-YSMsiProductCode '{1D8E6291-B0D5-35EC-8441-6616F567A0F7}' } | Should -BeNullOrEmpty
    }

    It 'finds every MSI version with its bitness and languages' {
        $products = Get-Products -Msi @(
            New-MsiOffice -Major 12 -SetupId ENTERPRISE -Sku 0030 -Name 'Microsoft Office Enterprise 2007'
            New-MsiOffice -Major 14 -SetupId PROPLUS -Sku 0011 -Name 'Microsoft Office Professional Plus 2010' -Architecture x64 -Lcids 1043, 1033
            New-MsiOffice -Major 15 -SetupId STANDARD -Sku 0012 -Name 'Microsoft Office Standard 2013'
            New-MsiOffice -Major 16 -SetupId PRJPRO -Sku 003B -Name 'Microsoft Project Professional 2016'
        )
        $products.release | Should -Be 'msi-2007', 'msi-2010', 'msi-2013', 'msi-2016'
        $products.family | Should -Be 'suite', 'suite', 'suite', 'project'
        $products.architecture | Should -Be 'x86', 'x64', 'x86', 'x86'
        $products[1].languages | Should -Be 'en-us', 'nl-nl'
    }

    It 'recognises <Id> as <Release>' -ForEach @(
        @{ Id = 'O365ProPlusRetail'; Release = 'c2r-m365-enterprise'; Family = 'suite' }
        @{ Id = 'O365BusinessRetail'; Release = 'c2r-m365-business'; Family = 'suite' }
        @{ Id = 'O365HomePremRetail'; Release = 'c2r-m365-consumer'; Family = 'suite' }
        @{ Id = 'HomeBusiness2019Retail'; Release = 'c2r-2019'; Family = 'suite' }
        @{ Id = 'ProPlus2021Volume'; Release = 'c2r-ltsc2021'; Family = 'suite' }
        @{ Id = 'Professional2021Retail'; Release = 'c2r-2021'; Family = 'suite' }
        @{ Id = 'ProPlus2024Volume'; Release = 'c2r-ltsc2024'; Family = 'suite' }
        @{ Id = 'Home2024Retail'; Release = 'c2r-2024'; Family = 'suite' }
        @{ Id = 'ProfessionalRetail'; Release = 'c2r-2016'; Family = 'suite' }
        @{ Id = 'VisioPro2019Volume'; Release = 'c2r-2019'; Family = 'visio' }
        @{ Id = 'ProjectStdXVolume'; Release = 'c2r-2016'; Family = 'project' }
        @{ Id = 'AccessRuntimeRetail'; Release = 'c2r-2016'; Family = 'accessruntime' }
    ) {
        $product = Get-Products -ClickToRun (New-ClickToRun -ProductIds $Id -Languages 'nl-nl', 'de-de')
        $product.release | Should -Be $Release
        $product.family | Should -Be $Family
        $product.languages | Should -Be 'de-de', 'nl-nl'
        $product.channel | Should -Be 'MonthlyEnterprise'
    }

    It 'finds Office 2013 Click-to-Run as its own version' {
        (Get-Products -ClickToRun (New-ClickToRun -Major 15 -ProductIds 'HomeBusinessRetail')).release | Should -Be 'c2r-2013'
    }

    It 'finds the Access Database Engine per language' {
        $product = Get-Products -Msi (New-UninstallEntry '{90160000-00D1-0409-1000-0000000FF1CE}' 'Microsoft Access database engine 2016 (English)' '16.0.4519.1000')
        $product.family | Should -Be 'accessdatabaseengine'
        $product.architecture | Should -Be 'x64'
        $product.productCode | Should -Be '{90160000-00D1-0409-1000-0000000FF1CE}'
    }

    It 'does not mistake the hidden parts of Click-to-Run for an MSI version' {
        Get-Products -Msi @(
            New-UninstallEntry '{90160000-008C-0000-1000-0000000FF1CE}' 'Office 16 Click-to-Run Extensibility Component' '16.0.1'
            New-UninstallEntry '{90160000-007E-0000-1000-0000000FF1CE}' 'Office 16 Click-to-Run Licensing Component' '16.0.1'
        ) | Should -BeNullOrEmpty
    }

    It 'lists server products as something that has to stay' {
        $product = Get-Products -Msi (New-UninstallEntry '{90160000-110D-0000-1000-0000000FF1CE}' 'Microsoft SharePoint Server 2016' '16.0.4351.1000')
        $product.family | Should -Be 'server'
    }
}

Describe 'Plan' {
    BeforeEach { Initialize-TestMocks; Use-Settings }

    It 'never removes a server product, and never uses "everything" next to one' {
        Use-Settings (New-TestSettings -Install @{ enabled = $false })
        $products = Get-Products -Msi @(
            New-MsiOffice -Major 14 -SetupId PROPLUS -Sku 0011 -Name 'Office 2010'
            New-UninstallEntry '{90140000-110D-0000-1000-0000000FF1CE}' 'Microsoft SharePoint Server 2010' '14.0.4763.1000'
        )
        $plan = Get-Plan $products
        $plan.remove[0].all | Should -BeFalse
        $plan.remove[0].products | Should -Be 'PROPLUS'
        $plan.remove[0].engines | Should -Be 'offscrub', 'office'
        $plan.notes -match 'SharePoint' | Should -Not -BeNullOrEmpty
    }

    It 'leaves a version alone that was not selected' {
        Use-Settings (New-TestSettings -Removal @{ releases = @('msi-2010') } -Install @{ enabled = $false })
        $plan = Get-Plan (Get-Products -Msi @((New-MsiOffice -Major 14 -SetupId PROPLUS -Sku 0011 -Name 'Office 2010') + (New-MsiOffice -Major 15 -SetupId PROPLUS -Sku 0011 -Name 'Office 2013')))
        $plan.remove.Count | Should -Be 1
        $plan.remove[0].major | Should -Be 14
    }

    It 'never starts OffScrubc2r when one Click-to-Run product has to stay' {
        Use-Settings (New-TestSettings -Removal @{ families = @('suite') } -Install @{ enabled = $false })
        $plan = Get-Plan (Get-Products -ClickToRun (New-ClickToRun -ProductIds 'ProPlus2019Volume', 'VisioPro2019Volume'))
        $plan.remove.kind | Should -Be 'odt'
        $plan.remove[0].products | Should -Be 'ProPlus2019Volume'
    }

    It 'blocks <Name>' -ForEach @(
        @{ Name = 'Visio 2016 MSI next to Microsoft 365'; Families = @('suite'); Msi = @{ Major = 16; SetupId = 'VISPRO'; Sku = '0051'; Name = 'Visio 2016'; Architecture = 'x64' }; Message = 'dezelfde versie' }
        @{ Name = 'a 32-bit product next to 64-bit Microsoft 365'; Families = @('suite'); Msi = @{ Major = 14; SetupId = 'VISIO'; Sku = '0051'; Name = 'Visio 2010' }; Message = 'dezelfde bitversie' }
    ) {
        Use-Settings (New-TestSettings -Removal @{ families = $Families })
        $plan = Get-Plan (Get-Products -Msi (New-MsiOffice @Msi))
        $plan.action | Should -Be 'blocked'
        $plan.blocked -join ' ' | Should -Match $Message
    }

    It 'blocks a second Click-to-Run suite that has to stay' {
        Use-Settings (New-TestSettings -Removal @{ releases = @('msi-2010') })
        (Get-Plan (Get-Products -ClickToRun (New-ClickToRun -ProductIds 'O365BusinessRetail'))).blocked -join ' ' | Should -Match 'Twee Click-to-Run'
    }

    It 'allows the Access Database Engine 2016 with the same bitness, and blocks it with another' {
        $engine = { param($bits) New-UninstallEntry "{90160000-00D1-0409-$($bits)000-0000000FF1CE}" 'Access database engine 2016' '16.0.4519.1000' }
        (Get-Plan (Get-Products -Msi (& $engine 1))).action | Should -Be 'migrate'
        (Get-Plan (Get-Products -Msi (& $engine 0))).action | Should -Be 'blocked'
    }

    It 'does not use Get Help when that would remove more than selected' {
        $products = Get-Products -Msi @(
            New-MsiOffice -Major 14 -SetupId PROPLUS -Sku 0011 -Name 'Office 2010' -Architecture x64
            New-UninstallEntry '{90140000-00D1-0409-1000-0000000FF1CE}' 'Access database engine 2010' '14.0.7015.1000'
        )
        (Get-Plan $products).remove[0].engines | Should -Be 'offscrub', 'office'
        Use-Settings (New-TestSettings -Removal @{ engine = 'getHelp' })
        foreach ($selects in $true, $false) {
            $plan = Get-Plan $products -Capabilities @{ getHelpSelectsVersion = $selects }
            $plan.action | Should -Be 'blocked'
            $plan.blocked -join ' ' | Should -Match 'producten verwijderen die moeten blijven'
        }
    }

    It 'uses a Get Help that cannot choose a version only when nothing at all has to stay' {
        $office = New-MsiOffice -Major 14 -SetupId PROPLUS -Sku 0011 -Name 'Office 2010'
        $engine = New-UninstallEntry '{90160000-00D1-0409-1000-0000000FF1CE}' 'Access database engine 2016' '16.0.4519.1000'
        (Get-Plan (Get-Products -Msi $office)).remove[0].engines | Should -Be 'offscrub', 'office', 'gethelp'
        $products = Get-Products -Msi (@($office) + @($engine))
        (Get-Plan $products).remove[0].engines | Should -Be 'offscrub', 'office'
        (Get-Plan $products -Capabilities @{ getHelpSelectsVersion = $true }).remove[0].engines | Should -Be 'offscrub', 'office', 'gethelp'
    }

    It 'does not count on an uninstall program that is not there' {
        $products = Get-Products -Msi (New-MsiOffice -Major 16 -SetupId PROPLUS -Sku 0011 -Name 'Office 2016')
        $missing = @{ withoutUninstaller = @('MSI|16|PROPLUS') }
        (Get-Plan $products -Capabilities $missing).remove[0].engines | Should -Be 'offscrub', 'gethelp'
        $plan = Get-Plan $products -Capabilities ($missing + @{ offScrub = $false; offScrubReason = 'x'; getHelp = $false; getHelpReason = 'y' })
        $plan.action | Should -Be 'blocked'
        $plan.blocked -join ' ' | Should -Match 'het eigen verwijderprogramma ontbreekt'
    }

    It 'uses only what the engineer chose: <Setting> gives <Expected>' -ForEach @(
        @{ Setting = 'offScrub'; Expected = @('offscrub') }, @{ Setting = 'getHelp'; Expected = @('gethelp') }, @{ Setting = 'auto'; Expected = @('offscrub', 'office', 'gethelp') }
    ) {
        Use-Settings (New-TestSettings -Removal @{ engine = $Setting })
        (Get-Plan (Get-Products -Msi (New-MsiOffice -Major 15 -SetupId PROPLUS -Sku 0011 -Name 'Office 2013'))).remove[0].engines | Should -Be $Expected
        (Get-Plan (Get-Products -ClickToRun (New-ClickToRun -ProductIds 'ProPlus2019Volume'))).remove[0].engines | Should -Be $Expected
    }

    It 'installs when the <Name> differs' -ForEach @(
        @{ Name = 'channel'; Office = @{ Channel = 'Current' } }
        @{ Name = 'language'; Office = @{ Languages = @('en-us') } }
    ) {
        $plan = Get-Plan (Get-Products -ClickToRun (New-ClickToRun -ProductIds 'O365ProPlusRetail' @Office))
        $plan.action | Should -Be 'migrate'
        $plan.remove | Should -BeNullOrEmpty
        $plan.install.needed | Should -BeTrue
    }

    It 'follows the language of Windows: <System> gives <Expected>' -ForEach @(
        @{ System = 'de-de'; Expected = 'de-de' }, @{ System = 'nl-be'; Expected = 'nl-nl' }, @{ System = 'xx-xx'; Expected = 'nl-nl' }
    ) {
        Use-Settings (New-TestSettings -Install @{ languageMode = 'matchOs' })
        (Get-Plan -Products @() -Language $System).install.languages | Should -Be $Expected
    }

    It 'says so when Visio is removed and does not come back' {
        Use-Settings (New-TestSettings -Install @{ whereInstalled = @() })
        (Get-Plan (Get-Products -Msi (New-MsiOffice -Major 14 -SetupId VISIO -Sku 0051 -Name 'Visio 2010'))).notes -match 'niet teruggezet' | Should -Not -BeNullOrEmpty
    }
}

Describe 'Exit codes' {
    It 'OffScrub <Code> means <Outcome>' -ForEach @(
        @{ Code = 0; Outcome = 'success'; Reboot = $false }, @{ Code = 1; Outcome = 'failed'; Reboot = $false }, @{ Code = 2; Outcome = 'reboot'; Reboot = $true }
        @{ Code = 3; Outcome = 'failed'; Reboot = $true }, @{ Code = 4; Outcome = 'failed'; Reboot = $false }, @{ Code = 8; Outcome = 'success'; Reboot = $false }
        @{ Code = 10; Outcome = 'reboot'; Reboot = $true }, @{ Code = 16; Outcome = 'failed'; Reboot = $false }, @{ Code = 32; Outcome = 'reboot'; Reboot = $true }
        @{ Code = 64; Outcome = 'failed'; Reboot = $false }, @{ Code = 128; Outcome = 'failed'; Reboot = $false }, @{ Code = 256; Outcome = 'failed'; Reboot = $false }
        @{ Code = 512; Outcome = 'failed'; Reboot = $false }, @{ Code = 1024; Outcome = 'failed'; Reboot = $false }, @{ Code = 2048; Outcome = 'failed'; Reboot = $false }
        @{ Code = 4096; Outcome = 'failed'; Reboot = $false }, @{ Code = -1; Outcome = 'failed'; Reboot = $false }
    ) {
        $result = InModuleScope YSOfficeMigrator -Parameters @{ c = $Code } { ConvertFrom-YSOffScrubExitCode $c }
        $result.outcome | Should -Be $Outcome
        $result.reboot | Should -Be $Reboot
        $result.text | Should -Not -BeNullOrEmpty
    }

    It 'Get Help <Text> means <Outcome>' -ForEach @(
        @{ Text = '00: Successfully completed this scenario.'; Outcome = 'reboot' }, @{ Text = '06: Office programs are running.'; Outcome = 'failed' }
        @{ Text = '08: Multiple Office versions were found.'; Outcome = 'failed' }, @{ Text = '09: Failure to remove Office.'; Outcome = 'failed' }
        @{ Text = '10: needs to run elevated'; Outcome = 'failed' }, @{ Text = '66: We could not find the specified Office version.'; Outcome = 'nothing' }
        @{ Text = '67: The Office version that you have specified is invalid.'; Outcome = 'failed' }, @{ Text = '68: We could not find any Office version.'; Outcome = 'nothing' }
        @{ Text = '99: something new'; Outcome = 'failed' }
    ) {
        InModuleScope YSOfficeMigrator -Parameters @{ t = $Text } { (ConvertFrom-YSGetHelpResult ([pscustomobject]@{ ExitCode = 0; TimedOut = $false; Output = "Starting...`r`n$t" })).outcome } | Should -Be $Outcome
    }

    It 'Get Help without a choice of version: <Text> means <Outcome>' -ForEach @(
        @{ Text = "Scenario completed successfully.`r`nExecutionResultDetails: Uninstall office is running in the background."; Outcome = 'started' }
        @{ Text = "  - Uninstall Office Scenario failed.`r`n  - Access denied"; Outcome = 'failed' }
        @{ Text = "The scenario requires an elevated command-prompt.`r`nDiagnostic action completed."; Outcome = 'failed' }
        @{ Text = "A catastrophic error occurred. Please check your arguments and retry.No such host is known."; Outcome = 'failed' }
        @{ Text = "Error: Invalid command line arguments`r`nUsage: GetHelpCmd.exe [options]"; Outcome = 'failed' }
        @{ Text = ''; Outcome = 'failed' }, @{ Text = 'Diagnostic action completed.'; Outcome = 'failed' }
    ) {
        $answer = InModuleScope YSOfficeMigrator -Parameters @{ t = $Text } { ConvertFrom-YSGetHelpText ([pscustomobject]@{ ExitCode = 0; TimedOut = $false; Output = $t }) }
        $answer.outcome | Should -Be $Outcome
        $answer.text | Should -BeOfType [string]
    }

    It 'accepts only the uninstall programs of Office: <Command>' -ForEach @(
        @{ Command = '"C:\Program Files\Common Files\Microsoft Shared\OFFICE16\Office Setup Controller\setup.exe" /uninstall PROPLUS /dll OSETUP.DLL'; Accepted = $true }
        @{ Command = 'C:\Program Files (x86)\Common Files\Microsoft Shared\OFFICE12\Office Setup Controller\setup.exe /uninstall OMUI.nl-nl'; Accepted = $true }
        @{ Command = '"C:\Program Files\Microsoft Office 15\ClientX64\OfficeClickToRun.exe" scenario=install scenariosubtype=uninstall productstoremove=ProPlusRetail_nl-nl_x-none'; Accepted = $true }
        @{ Command = '"C:\Program Files\Common Files\Microsoft Shared\OFFICE16\Office Setup Controller\setup.exe" /uninstall PROPLUS & calc.exe'; Accepted = $false }
        @{ Command = '"C:\Users\piet\Common Files\setup.exe" /uninstall PROPLUS'; Accepted = $false }
        @{ Command = '"C:\Users\Common Files\Microsoft Shared\OFFICE16\..\OFFICE16\Office Setup Controller\setup.exe" /uninstall PROPLUS'; Accepted = $false }
        @{ Command = 'MsiExec.exe /X{90140000-00D1-0413-1000-0000000FF1CE}'; Accepted = $false }, @{ Command = ''; Accepted = $false }
    ) {
        Mock -ModuleName YSOfficeMigrator Test-YSProgramFile { $true }
        $result = InModuleScope YSOfficeMigrator -Parameters @{ c = $Command } { Get-YSUninstallCommand $c }
        [bool]$result | Should -Be $Accepted
    }

    It 'writes the silent uninstall as Microsoft documents it' {
        [xml]$xml = InModuleScope YSOfficeMigrator { New-YSSilentUninstallConfig -ProductId 'PROPLUS' -LogFolder 'C:\log & co' }
        $xml.Configuration.Product | Should -Be 'PROPLUS'
        $xml.Configuration.Display.Level | Should -Be 'None'
        $xml.Configuration.Display.SuppressModal | Should -Be 'Yes'
        $xml.Configuration.Logging.Path | Should -Be 'C:\log & co'
        @($xml.Configuration.Setting | Where-Object { $_.Id -eq 'SETUP_REBOOT' }).Value | Should -Be 'Never'
    }

    It 'uses the exit code of Get Help when there is no text' {
        InModuleScope YSOfficeMigrator { (ConvertFrom-YSGetHelpResult ([pscustomobject]@{ ExitCode = 68; TimedOut = $false; Output = '' })).outcome } | Should -Be 'nothing'
    }

    It 'msiexec <Code> means <Outcome>' -ForEach @(
        @{ Code = 0; Outcome = 'success' }, @{ Code = 1605; Outcome = 'nothing' }, @{ Code = 1614; Outcome = 'nothing' }, @{ Code = 3010; Outcome = 'reboot' }
        @{ Code = 1641; Outcome = 'reboot' }, @{ Code = 1618; Outcome = 'failed' }, @{ Code = 1603; Outcome = 'failed' }
    ) { InModuleScope YSOfficeMigrator -Parameters @{ c = $Code } { (ConvertFrom-YSMsiExitCode $c).outcome } | Should -Be $Outcome }

    It 'setup.exe <Code> means <Outcome>' -ForEach @(@{ Code = 0; Outcome = 'success' }, @{ Code = 3010; Outcome = 'reboot' }, @{ Code = 17002; Outcome = 'failed' }, @{ Code = -1; Outcome = 'failed' }) {
        InModuleScope YSOfficeMigrator -Parameters @{ c = $Code } { (ConvertFrom-YSSetupExitCode $c).outcome } | Should -Be $Outcome
    }
}

Describe 'OffScrub command line' {
    BeforeAll {
        function Get-Line([string] $Text, [bool] $All, [string] $Kind = 'msi', [string[]] $Products = @('PROPLUS', 'VISIO')) {
            InModuleScope YSOfficeMigrator -Parameters @{ t = $Text; s = [pscustomobject]@{ all = $All; kind = $Kind; products = $Products; script = 'x.vbs' } } { Get-YSOffScrubArgument -ScriptText $t -Step $s -LogFolder 'C:\log' }
        }
    }
    It 'prefers CLIENTALL' { Get-Line '"CLIENTALL" "ALL" "/QUIET" "/NOCANCEL" "/LOG"' $true | Should -Be 'CLIENTALL /QUIET /NOCANCEL /LOG "C:\log"' }
    It 'uses ALL when the script has nothing better' { Get-Line '"ALL" "/Q"' $true | Should -Be 'ALL /Q' }
    It 'names products when something has to stay' { Get-Line '"CLIENTALL" "/QUIET"' $false | Should -Be 'PROPLUS,VISIO /QUIET' }
    It 'refuses a partial Click-to-Run removal' { { Get-Line '"ALL" "/QUIET"' $false 'c2r' } | Should -Throw }
    It 'refuses a script without a quiet mode' { { Get-Line '"CLIENTALL"' $true } | Should -Throw '*stille modus*' }
    It 'refuses strange product names' { { Get-Line '"CLIENTALL" "/QUIET"' $false 'msi' @('X" & calc') } | Should -Throw '*Onverwachte productnaam*' }
}

Describe 'User decisions' {
    BeforeAll {
        function Get-Decision([hashtable] $User, [string] $Now, [hashtable] $With = @{}) {
            Use-Settings (New-TestSettings -User $User)
            InModuleScope YSOfficeMigrator -Parameters @{ n = [DateTime]$Now; w = $With } { Get-YSUserDecision -Now $n @w }
        }
        function Resolve-Answer([hashtable] $User, [string] $Now, $Code, [hashtable] $With = @{ UserPresent = $true }, [bool] $AppsAfter = $false) {
            Use-Settings (New-TestSettings -User $User)
            InModuleScope YSOfficeMigrator -Parameters @{ n = [DateTime]$Now; w = $With; c = $Code; a = $AppsAfter } { Resolve-YSUserAnswer -Decision (Get-YSUserDecision -Now $n @w) -Code $c -Now $n -AppsRunning $a }
        }
    }

    It '<Behaviour>, <Case>: <Expected>' -ForEach @(
        @{ Behaviour = 'notify'; Case = 'nobody'; Now = '2027-01-11T10:00'; With = @{}; Expected = 'proceed' }
        @{ Behaviour = 'notify'; Case = 'Office in the background'; Now = '2027-01-11T10:00'; With = @{ AppsRunning = $true }; Expected = 'wait' }
        @{ Behaviour = 'notify'; Case = 'user'; Now = '2027-01-11T10:00'; With = @{ UserPresent = $true }; Expected = 'prompt' }
        @{ Behaviour = 'notify'; Case = 'user after deadline'; Now = '2027-01-25T17:00'; With = @{ UserPresent = $true }; Expected = 'final' }
        @{ Behaviour = 'noUser'; Case = 'user'; Now = '2027-01-11T10:00'; With = @{ UserPresent = $true }; Expected = 'wait' }
        @{ Behaviour = 'noUser'; Case = 'user after deadline'; Now = '2027-01-26T10:00'; With = @{ UserPresent = $true }; Expected = 'final' }
        @{ Behaviour = 'timeWindow'; Case = 'daytime'; Now = '2027-01-11T10:00'; With = @{}; Expected = 'wait' }
        @{ Behaviour = 'timeWindow'; Case = 'evening, nobody'; Now = '2027-01-11T21:00'; With = @{}; Expected = 'proceed' }
        @{ Behaviour = 'timeWindow'; Case = 'after midnight'; Now = '2027-01-12T03:00'; With = @{}; Expected = 'proceed' }
        @{ Behaviour = 'timeWindow'; Case = 'evening, user'; Now = '2027-01-11T21:00'; With = @{ UserPresent = $true }; Expected = 'prompt' }
        @{ Behaviour = 'timeWindow'; Case = 'daytime after deadline'; Now = '2027-01-26T10:00'; With = @{ UserPresent = $true }; Expected = 'final' }
    ) { (Get-Decision @{ behaviour = $Behaviour } $Now $With).action | Should -Be $Expected }

    It 'a window past midnight belongs to the day it starts' {
        $friday = @{ behaviour = 'timeWindow'; windowDays = @('Friday') }
        (Get-Decision $friday '2027-01-16T03:00').action | Should -Be 'proceed'   # Saturday morning
        (Get-Decision $friday '2027-01-15T03:00').action | Should -Be 'wait'      # Friday morning
        (Get-Decision $friday '2027-01-15T03:00').until | Should -Be ([DateTime]'2027-01-15T19:00')
    }

    It 'never waits past the deadline' {
        (Get-Decision @{} '2027-01-25T16:30' @{ UserPresent = $true; NextPrompt = [DateTime]'2027-01-25T20:00' }).until | Should -Be ([DateTime]'2027-01-25T17:00')
    }

    It 'only believes answers that fit the question: code <Code> gives <Expected>' -ForEach @(
        @{ Code = 10; Expected = 'proceed'; Counts = $false }, @{ Code = 11; Expected = 'wait'; Counts = $true }, @{ Code = 12; Expected = 'wait'; Counts = $false }
        @{ Code = 13; Expected = 'wait'; Counts = $false }, @{ Code = 0; Expected = 'wait'; Counts = $false }, @{ Code = 1; Expected = 'wait'; Counts = $false }
        @{ Code = -196608; Expected = 'wait'; Counts = $false }, @{ Code = $null; Expected = 'wait'; Counts = $false }
    ) {
        $answer = Resolve-Answer @{} '2027-01-11T10:00' $Code
        $answer.action | Should -Be $Expected
        $answer.countDeferral | Should -Be $Counts
    }

    It 'does not accept postponing when it is used up' {
        $answer = Resolve-Answer @{} '2027-01-11T10:00' 11 @{ UserPresent = $true; DeferralsUsed = 3 }
        $answer.countDeferral | Should -BeFalse
        $answer.next | Should -Be ([DateTime]'2027-01-11T11:00')
    }

    It 'checks itself whether the programs are closed' { (Resolve-Answer @{} '2027-01-11T10:00' 10 -AppsAfter $true).action | Should -Be 'wait' }
    It 'uses the maintenance window when nobody answers and nothing is open' { (Resolve-Answer @{ behaviour = 'timeWindow' } '2027-01-11T21:00' 13).action | Should -Be 'proceed' }
    It 'leaves open work alone in the maintenance window' { (Resolve-Answer @{ behaviour = 'timeWindow' } '2027-01-11T21:00' 13 -AppsAfter $true).action | Should -Be 'wait' }
}

Describe 'Configuration for this machine' {
    BeforeEach {
        Initialize-TestMocks
        $package = New-TestPackage -Folder (Join-Path $TestDrive ([guid]::NewGuid().ToString('N')))
        InModuleScope YSOfficeMigrator -Parameters @{ p = $package } { $null = New-YSContext -Root $p.Root -PackagePath $p.Package -ManifestHash $p.ManifestHash; $script:Context.State = New-YSState; $script:SourceMinimum = @{ base = 50; language = 50 } }
    }

    It 'writes concrete products and languages' {
        [xml]$xml = InModuleScope YSOfficeMigrator {
            New-YSConfiguration -InstallPlan ([pscustomobject]@{ products = @('O365ProPlusRetail', 'VisioProRetail'); languages = @('nl-nl', 'en-gb'); architecture = 'x64'; migrateArch = $true }) -Purpose Configure -SourcePath 'C:\bron' -Version '16.0.1.2'
        }
        $add = $xml.Configuration.Add
        $add.SourcePath | Should -Be 'C:\bron'
        $add.Version | Should -Be '16.0.1.2'
        $add.MigrateArch | Should -Be 'TRUE'
        $add.Product[0].Language.ID | Should -Be 'nl-nl', 'en-gb'
        # Visio does not exist in British English.
        $add.Product[1].ID | Should -Be 'VisioProRetail'
        $add.Product[1].Language.ID | Should -Be 'nl-nl', 'en-us'
        $add.Product[1].ExcludeApp.ID | Should -Contain 'Groove'
        $xml.Configuration.Logging.Path | Should -Not -BeNullOrEmpty
    }

    It 'only downloads with the download configuration' {
        [xml]$xml = InModuleScope YSOfficeMigrator { New-YSConfiguration -InstallPlan ([pscustomobject]@{ products = @('O365ProPlusRetail'); languages = @('nl-nl'); architecture = 'x64'; migrateArch = $true }) -Purpose Download -SourcePath 'C:\bron' }
        $xml.DocumentElement.ChildNodes.Count | Should -Be 1
        $xml.Configuration.Add.HasAttribute('MigrateArch') | Should -BeFalse
        $xml.Configuration.Add.HasAttribute('AllowCdnFallback') | Should -BeFalse
    }

    It 'names every product to remove and never uses All' {
        $text = InModuleScope YSOfficeMigrator { New-YSRemoveConfiguration -Products 'VisioPro2019Volume', 'X' }
        $text | Should -Not -Match 'All='
        ([xml]$text).Configuration.Remove.Product.ID | Should -Be 'VisioPro2019Volume', 'X'
    }

    It 'continues an interrupted copy where it stopped' {
        $source = Join-Path $TestDrive 'big.bin'; $target = Join-Path $TestDrive 'copy/big.bin'
        $bytes = [byte[]]::new(300000); [Random]::new(7).NextBytes($bytes); [IO.File]::WriteAllBytes($source, $bytes)
        $null = New-Item -ItemType Directory (Split-Path $target)
        [IO.File]::WriteAllBytes("$target.partial", $bytes[0..99999])
        InModuleScope YSOfficeMigrator -Parameters @{ s = $source; t = $target } { Copy-YSFileResumable -Source $s -Destination $t -BlockSize 4096 }
        (Get-FileHash $target).Hash | Should -Be (Get-FileHash $source).Hash
        Test-Path "$target.partial" | Should -BeFalse
    }

    It 'copies only the languages this machine needs' {
        $files = InModuleScope YSOfficeMigrator { Get-YSShareSourceFile -Languages 'nl-nl' }
        $files.path -match 'nl-nl' | Should -Not -BeNullOrEmpty
        $files.path -match 'en-us' | Should -BeNullOrEmpty
        $files.path -match 'x-none' | Should -Not -BeNullOrEmpty
    }

    It 'refuses a package file that was changed on the local disk' {
        [IO.File]::WriteAllText((Join-Path $package.Package 'ODT/setup.exe'), 'iets anders')
        InModuleScope YSOfficeMigrator { { Get-YSPackageFile 'ODT\setup.exe' } | Should -Throw '*controlegetal klopt niet*' }
    }

    It 'refuses unsafe paths: <Path>' -ForEach @(@{ Path = '..\x' }, @{ Path = 'a\..\..\x' }, @{ Path = '\\server\x' }, @{ Path = 'C:\x' }, @{ Path = 'a:stream' }) {
        InModuleScope YSOfficeMigrator -Parameters @{ x = $Path } { { Join-YSPath 'root' $x } | Should -Throw '*Onveilig pad*' }
    }

    It 'finds what is missing after an installation' {
        $result = InModuleScope YSOfficeMigrator {
            $plan = [pscustomobject]@{ products = @('O365ProPlusRetail'); languages = @('nl-nl', 'en-us'); architecture = 'x64'; channel = 'MonthlyEnterprise' }
            $product = New-YSProduct @{ technology = 'C2R'; major = 16; productId = 'O365ProPlusRetail'; architecture = 'x64'; languages = @('nl-nl'); channel = 'Current'; version = '16.0.1.1' }
            Test-YSInstallation -InstallPlan $plan -Products @($product) -ExpectedVersion '16.0.2.0'
        }
        $result.ok | Should -BeFalse
        $result.problems -join ' ' | Should -Match 'en-us'
        $result.problems -join ' ' | Should -Match 'verwacht was 16.0.2.0'
        $result.warnings -join ' ' | Should -Match 'updatekanaal'
    }

    It 'notices a missing program' {
        Mock -ModuleName YSOfficeMigrator Test-YSProgramFile { $Path -notmatch 'EXCEL' }
        $null = New-TestMachine -ClickToRun (New-ClickToRun -ProductIds 'O365ProPlusRetail')
        $result = InModuleScope YSOfficeMigrator { Test-YSInstallation -InstallPlan ([pscustomobject]@{ products = @('O365ProPlusRetail'); languages = @('nl-nl'); architecture = 'x64'; channel = 'MonthlyEnterprise' }) -Products (Get-YSInventory).products }
        $result.problems | Should -Be 'EXCEL.EXE ontbreekt.'
    }
}
