# Complete migrations on a simulated machine: every phase, interruptions at every step and the situations of the brief.

BeforeAll {
    . (Join-Path $PSScriptRoot 'TestMachine.ps1')
    Import-Module (Join-Path $script:ClientRoot 'Share/client/YSOfficeMigrator.psm1') -Force
    $script:user = [pscustomobject]@{ Account = 'JANSEN\piet'; Sid = 'S-1-5-21-1-2-3-1001'; SessionId = 1 }
    function New-Office2010 { New-MsiOffice -Major 14 -SetupId PROPLUS -Sku 0011 -Name 'Microsoft Office Professional Plus 2010' }
    function New-Office2016 { New-MsiOffice -Major 16 -SetupId PROPLUS -Sku 0011 -Name 'Microsoft Office Professional Plus 2016' }
    function New-Visio2016 { New-MsiOffice -Major 16 -SetupId VISPRO -Sku 0051 -Name 'Microsoft Visio Professional 2016' }
    function Get-CommandIndex([string] $Pattern) {
        for ($i = 0; $i -lt $global:Machine.Commands.Count; $i++) { if ($global:Machine.Commands[$i] -match $Pattern) { return $i } }
        -1
    }
}

Describe 'Client' {
    BeforeEach {
        Initialize-TestMocks
        $dir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
    }

    Context 'Complete migration' {
        It 'replaces Office 2010 when nobody is signed in' {
            $null = New-TestMachine -Msi (New-Office2010)
            $package = New-TestPackage -Folder $dir/a
            $state = Invoke-ClientRun $package
            $state.status | Should -Be 'completed'
            $state.finished | Should -BeTrue
            @($Machine.Msi).Count | Should -Be 0
            $Machine.ClickToRun[0].ProductIds | Should -Be 'O365ProPlusRetail'
            $Machine.Commands[0] | Should -Match 'cscript.exe .*OffScrub10\.vbs" CLIENTALL /QUIET /NOCANCEL /LOG'
            $Machine.TaskRemoved | Should -BeTrue
            $status = Read-ReportedStatus $package
            $status.state | Should -Be 'Completed'
            $status.before[0].name | Should -Be 'Microsoft Office Professional Plus 2010'
            $status.after[0].productId | Should -Be 'O365ProPlusRetail'
            Test-Path (Join-Path $package.Root "done/$($package.ManifestHash)") | Should -BeTrue
            Test-Path (Join-Path $package.Root 'source') | Should -BeFalse
            Test-Path (Join-Path $package.Root 'packages') | Should -BeFalse
        }

        It 'handles Office 2010 and Visio 2016 as MSI together with a preinstalled consumer version' {
            $null = New-TestMachine -Msi (@(New-Office2010) + @(New-Visio2016)) -ClickToRun (New-ClickToRun -ProductIds 'O365HomePremRetail' -Languages 'nl-nl', 'en-us')
            $package = New-TestPackage -Folder $dir/a
            $state = Invoke-ClientUntilDone $package
            $state.status | Should -Be 'completed'
            @($Machine.Msi).Count | Should -Be 0
            $Machine.ClickToRun.Count | Should -Be 1
            # Visio was there, so it comes back as the subscription version.
            $Machine.ClickToRun[0].ProductIds | Should -Be 'O365ProPlusRetail', 'VisioProRetail'
            @($Machine.Commands | Where-Object { $_ -match 'cscript' } | ForEach-Object { [regex]::Match($_, 'OffScrub\w+').Value } | Select-Object -Unique) | Should -Be 'OffScrub10', 'OffScrub_O16msi', 'OffScrubc2r'
        }

        It 'leaves a good Microsoft 365 installation alone' {
            $null = New-TestMachine -ClickToRun (New-ClickToRun -ProductIds 'O365ProPlusRetail')
            $state = Invoke-ClientRun (New-TestPackage -Folder $dir/a)
            $state.status | Should -Be 'completed'
            $Machine.Commands | Should -BeNullOrEmpty
        }

        It 'removes old Office next to a good Microsoft 365 without touching Microsoft 365' {
            $null = New-TestMachine -Msi (New-Office2010) -ClickToRun (New-ClickToRun -ProductIds 'O365ProPlusRetail')
            $state = Invoke-ClientRun (New-TestPackage -Folder $dir/a)
            $state.status | Should -Be 'completed'
            Get-CommandIndex 'OffScrubc2r' | Should -Be -1
            @($Machine.Msi).Count | Should -Be 0
        }

        It 'reinstalls a good Microsoft 365 only when a clean reinstall was chosen' {
            $null = New-TestMachine -ClickToRun (New-ClickToRun -ProductIds 'O365ProPlusRetail')
            $state = Invoke-ClientUntilDone (New-TestPackage -Folder $dir/a -Settings (New-TestSettings -Removal @{ cleanReinstall = $true }))
            $state.status | Should -Be 'completed'
            Get-CommandIndex 'OffScrubc2r\.vbs" ALL' | Should -Be 0
            Get-CommandIndex 'setup.exe /configure' | Should -Be 1
        }

        It 'changes 32-bit to 64-bit in place' {
            $null = New-TestMachine -ClickToRun (New-ClickToRun -ProductIds 'O365ProPlusRetail' -Platform x86)
            $state = Invoke-ClientRun (New-TestPackage -Folder $dir/a)
            $state.status | Should -Be 'completed'
            $state.removalStarted | Should -BeTrue
            $Machine.ClickToRun[0].Platform | Should -Be 'x64'
        }

        It 'only installs when removing is switched off' {
            $null = New-TestMachine
            $state = Invoke-ClientRun (New-TestPackage -Folder $dir/a -Settings (New-TestSettings -Removal @{ enabled = $false }))
            $state.status | Should -Be 'completed'
            $state.removalStarted | Should -BeFalse
            $Machine.ClickToRun.Count | Should -Be 1
        }

        It 'only removes when installing was switched off on purpose' {
            $null = New-TestMachine -Msi (New-Office2010)
            $state = Invoke-ClientRun (New-TestPackage -Folder $dir/a -Settings (New-TestSettings -Install @{ enabled = $false; sourceVersion = $null; sourceLanguages = @() }))
            $state.status | Should -Be 'completed'
            @($Machine.Msi).Count | Should -Be 0
            $Machine.ClickToRun.Count | Should -Be 0
            Get-CommandIndex 'setup.exe' | Should -Be -1
        }

        It 'removes Office from the Store' {
            $null = New-TestMachine -Store ([pscustomobject]@{ Name = 'Microsoft.Office.Desktop'; FullName = 'Microsoft.Office.Desktop_16051_x86__8wekyb3d8bbwe'; Version = '16051'; Architecture = 'X86' })
            $state = Invoke-ClientRun (New-TestPackage -Folder $dir/a)
            $state.status | Should -Be 'completed'
            $Machine.Store.Count | Should -Be 0
        }

        It 'uses the languages that were installed before' {
            $null = New-TestMachine -Msi (New-MsiOffice -Major 14 -SetupId PROPLUS -Sku 0011 -Name 'Office 2010' -Lcids 1033, 1043)
            $state = Invoke-ClientRun (New-TestPackage -Folder $dir/a -Settings (New-TestSettings -Install @{ languageMode = 'matchPrevious' }))
            $state.status | Should -Be 'completed'
            $Machine.ClickToRun[0].Languages | Should -Be 'nl-nl', 'en-us'
        }

        It 'reports Publisher and 32-bit add-ins' {
            $null = New-TestMachine -Msi (New-Office2010) -With @{ Publisher = $true; AddIns = @('Exact Globe Outlook') }
            $package = New-TestPackage -Folder $dir/a
            $null = Invoke-ClientRun $package
            $status = Read-ReportedStatus $package
            $status.hasPublisher | Should -BeTrue
            $status.addIns32 | Should -Be 'Exact Globe Outlook'
            @($status.timeline.message) -match 'Publisher' | Should -Not -BeNullOrEmpty
            @($status.timeline.message) -match 'Exact Globe' | Should -Not -BeNullOrEmpty
        }
    }

    Context 'Inventory mode' {
        It 'reports and changes nothing, also on a server' {
            $null = New-TestMachine -Msi (New-Office2010) -With @{ ProductType = 'server' }
            $package = New-TestPackage -Folder $dir/a -Settings (New-TestSettings -Mode inventory -Removal @{ enabled = $false } -Install @{ enabled = $false; sourceVersion = $null })
            $state = Invoke-ClientRun $package
            $state.status | Should -Be 'inventoried'
            $Machine.Commands | Should -BeNullOrEmpty
            (Read-ReportedStatus $package).state | Should -Be 'Inventoried'
        }
    }

    Context 'Removal never starts before the new Office is ready' {
        It 'does not remove anything when <Name>' -ForEach @(
            @{ Name = 'share and CDN are both unreachable'; With = @{ ShareOnline = $false; CdnOnline = $false }; Source = 'shareThenCdn'; Status = 'waiting'; Attempts = 0 }
            @{ Name = 'only the CDN is allowed and it is down'; With = @{ CdnOnline = $false }; Source = 'cdn'; Status = 'waiting'; Attempts = 0 }
            @{ Name = 'the CDN files have no valid signature'; With = @{ SignatureValid = $false }; Source = 'cdn'; Status = 'failed'; Attempts = 5 }
        ) {
            $null = New-TestMachine -Msi (New-Office2010) -With $With
            $package = New-TestPackage -Folder $dir/a -Settings (New-TestSettings -Install @{ source = $Source })
            $state = Invoke-ClientUntilDone $package
            $state.status | Should -Be $Status
            $state.removalStarted | Should -BeFalse
            $state.attempts | Should -Be $Attempts
            Get-CommandIndex 'cscript|GetHelpCmd|msiexec|/configure' | Should -Be -1
            @($Machine.Msi).Count | Should -BeGreaterThan 0
        }

        It 'does not remove anything when a file on the share was changed' {
            $null = New-TestMachine -Msi (New-Office2010)
            $package = New-TestPackage -Folder $dir/a -Settings (New-TestSettings -Install @{ source = 'share' })
            Get-ChildItem $package.Share -Recurse -Filter '*x-none.dat' | ForEach-Object { [IO.File]::WriteAllText($_.FullName, 'y' * $_.Length) }
            $state = Invoke-ClientUntilDone $package
            $state.status | Should -Be 'failed'
            $state.lastError.code | Should -Be 'SOURCE'
            $state.lastError.message | Should -Match 'gewijzigd'
            @($Machine.Msi).Count | Should -BeGreaterThan 0
        }

        It 'refuses when the local source is damaged after it was approved' {
            $null = New-TestMachine -Msi (New-Office2010) -With @{ Users = @($user) }
            $Machine.Answers.Enqueue(11); $Machine.Answers.Enqueue(10)
            $package = New-TestPackage -Folder $dir/a -Settings (New-TestSettings -Install @{ source = 'share' })
            $null = Invoke-ClientRun $package
            Get-ChildItem (Join-Path $package.Root 'source') -Recurse -Filter '*x-none.dat' | ForEach-Object { [IO.File]::WriteAllText($_.FullName, 'kapot') }
            $Machine.Now = $Machine.Now.AddHours(5)
            $state = Invoke-ClientRun $package
            $state.removalStarted | Should -BeFalse
            $state.phase | Should -Be 'stage'
            Get-CommandIndex 'cscript' | Should -Be -1
            # It repairs the source and then continues.
            $state = Invoke-ClientUntilDone $package
            $state.status | Should -Be 'completed'
        }

        It 'refuses every removal function without a permit' {
            $null = New-TestMachine -Msi (New-Office2010)
            $package = New-TestPackage -Folder $dir/a
            InModuleScope YSOfficeMigrator -Parameters @{ p = $package } {
                $script:RemovalPermit = $null
                $script:Context = New-YSContext -Root $p.Root -PackagePath $p.Package -ManifestHash $p.ManifestHash
                $script:Context.State = New-YSState
                $step = [pscustomobject]@{ kind = 'msi'; title = 'x'; major = 14; engines = @('offscrub'); all = $true; script = 'OffScrub10.vbs'; getHelp = @('2010'); products = @('PROPLUS'); targets = @('MSI|14|PROPLUS'); done = $false }
                foreach ($permit in $null, 'ja', ([pscustomobject]@{ GrantedUtc = [DateTime]::UtcNow })) {
                    foreach ($function in 'Invoke-YSOffScrub', 'Invoke-YSOfficeUninstaller', 'Invoke-YSGetHelp', 'Invoke-YSMsiUninstall', 'Invoke-YSAppxRemoval', 'Invoke-YSRemovalStep') {
                        { & $function -Step $step -Permit $permit } | Should -Throw '*geen geldige vrijgave*'
                    }
                    { Invoke-YSOdtRemove -Products 'ProPlusRetail' -Permit $permit } | Should -Throw '*geen geldige vrijgave*'
                    { Invoke-YSGetHelpForAll -Program 'x' -Permit $permit } | Should -Throw '*geen geldige vrijgave*'
                }
                # Without a staged source there is no permit either.
                $script:Context.State.plan = [pscustomobject]@{ action = 'migrate'; install = [pscustomobject]@{ products = @('O365ProPlusRetail'); languages = @('nl-nl'); architecture = 'x64' } }
                { Request-YSRemovalPermit } | Should -Throw '*nog niet klaar*'
            }
            $Machine.Commands | Should -BeNullOrEmpty
        }

        It 'checks the source before the first removal command, in every successful run' {
            $null = New-TestMachine -Msi (New-Office2010)
            $Machine.BeforeCommand = {
                param($tool)
                if ($tool -eq 'cscript.exe') { $global:SourceSeen = (Get-ChildItem (Join-Path $global:PackageUnderTest.Root 'source') -Recurse -File).Count }
            }
            $global:PackageUnderTest = New-TestPackage -Folder $dir/a
            $null = Invoke-ClientRun $global:PackageUnderTest
            $global:SourceSeen | Should -BeGreaterThan 2
        }
    }

    Context 'Power cuts and restarts' {
        It 'finishes after a power cut during "<Tool>"' -ForEach @(
            @{ Tool = 'cscript.exe' }, @{ Tool = 'setup.exe' }
        ) {
            $null = New-TestMachine -Msi (@(New-Office2010) + @(New-Office2016))
            $global:CutOn = $Tool; $global:CutDone = $false
            $Machine.BeforeCommand = { param($tool) if ($tool -eq $global:CutOn -and -not $global:CutDone) { $global:CutDone = $true; throw [OperationCanceledException]::new('stroom weg') } }
            Mock -ModuleName YSOfficeMigrator Write-YSLog { }
            $package = New-TestPackage -Folder $dir/a
            $state = Invoke-ClientUntilDone $package
            $state.status | Should -Be 'completed'
            @($Machine.Msi).Count | Should -Be 0
            $Machine.ClickToRun.Count | Should -Be 1
        }

        It 'continues after the process was killed right after the removal' {
            $null = New-TestMachine -Msi (New-Office2010)
            $package = New-TestPackage -Folder $dir/a
            # Save the state as it is on disk at the moment setup.exe starts, and go back to it: that is a power cut.
            $global:PackageUnderTest = $package
            $Machine.BeforeCommand = { param($tool) if ($tool -eq 'setup.exe') { Copy-Item (Join-Path $global:PackageUnderTest.Root 'state/state.json') (Join-Path $global:PackageUnderTest.Root 'state.saved') -Force } }
            $null = Invoke-ClientRun $package
            $Machine.ClickToRun.Clear(); $Machine.BeforeCommand = $null; $Machine.Commands.Clear()
            $again = New-TestPackage -Folder $dir/b
            $null = New-Item -ItemType Directory -Path (Join-Path $again.Root 'state') -Force
            $text = [IO.File]::ReadAllText((Join-Path $package.Root 'state.saved')).Replace($package.ManifestHash, $again.ManifestHash)
            [IO.File]::WriteAllText((Join-Path $again.Root 'state/state.json'), $text)
            ($text | ConvertFrom-Json).phase | Should -Be 'install'
            ($text | ConvertFrom-Json).removalStarted | Should -BeTrue
            $state = Invoke-ClientUntilDone $again
            $state.status | Should -Be 'completed'
            $Machine.ClickToRun.Count | Should -Be 1
        }

        It 'restarts when OffScrub asks for it and continues with installing' {
            $null = New-TestMachine -Msi (New-Office2010) -With @{ Users = @($user) }
            $Machine.Answers.Enqueue(10)
            $Machine.OffScrubCodes.Enqueue(2)
            $package = New-TestPackage -Folder $dir/a
            $state = Invoke-ClientRun $package
            $state.phase | Should -Be 'reboot'
            $Machine.Restarts | Should -Be 1
            $Machine.Dialogs | Should -Be 'Prompt', 'Restart'
            Get-CommandIndex '/configure' | Should -Be -1
            # The task starts again at boot, before the time it was waiting for.
            $Machine.Now = $Machine.BootTime.AddMinutes(1)
            $state = Invoke-ClientRun $package
            $state.status | Should -Be 'completed'
            $Machine.Restarts | Should -Be 1
        }

        It 'installs without a restart when restarting is not allowed' {
            $null = New-TestMachine -Msi (New-Office2010)
            $Machine.OffScrubCodes.Enqueue(2)
            $state = Invoke-ClientRun (New-TestPackage -Folder $dir/a -Settings (New-TestSettings -User @{ restart = 'never' }))
            $state.status | Should -Be 'completed'
            $Machine.Restarts | Should -Be 0
            @($state.timeline.message) -match 'volgende herstart' | Should -Not -BeNullOrEmpty
        }

        It 'restarts once at the end when that was chosen' {
            $null = New-TestMachine -Msi (New-Office2010)
            $state = Invoke-ClientUntilDone (New-TestPackage -Folder $dir/a -Settings (New-TestSettings -User @{ restart = 'always' }))
            $state.status | Should -Be 'completed'
            $Machine.Restarts | Should -Be 1
        }

        It 'goes on when the machine refuses to restart' {
            $null = New-TestMachine -Msi (New-Office2010) -With @{ RestartWorks = $false }
            $Machine.OffScrubCodes.Enqueue(2)
            $state = Invoke-ClientUntilDone (New-TestPackage -Folder $dir/a)
            $state.status | Should -Be 'completed'
            $Machine.Restarts | Should -Be 3
        }

        It 'survives a damaged state file' {
            $null = New-TestMachine -Msi (New-Office2010) -With @{ OnBattery = $true }
            $package = New-TestPackage -Folder $dir/a
            $null = Invoke-ClientRun $package
            [IO.File]::WriteAllText((Join-Path $package.Root 'state/state.json'), '{ "schemaVersion": 1, "phase": ')
            $Machine.OnBattery = $false
            (Invoke-ClientUntilDone $package).status | Should -Be 'completed'
        }
    }

    Context 'After the removal it never gives up' {
        It 'keeps trying, marks the machine critical and uses the other source' {
            $null = New-TestMachine -Msi (New-Office2010) -With @{ BrokenSetup = 6 }
            $package = $global:PackageUnderTest = New-TestPackage -Folder $dir/a
            $global:SeenCritical = $false
            $state = Invoke-ClientUntilDone $package -Between { param($s) if ((Read-ReportedStatus $global:PackageUnderTest).state -eq 'Critical') { $global:SeenCritical = $true } }
            $state.status | Should -Be 'completed'
            $state.installAttempts | Should -Be 7
            Get-CommandIndex 'setup.exe /download' | Should -BeGreaterThan 0
            $global:SeenCritical | Should -BeTrue
        }

        It 'shows red in the dashboard while there is no Office' {
            $null = New-TestMachine -Msi (New-Office2010) -With @{ BrokenSetup = 1 }
            $package = New-TestPackage -Folder $dir/a
            $state = Invoke-ClientRun $package
            $state.status | Should -Be 'critical'
            (Read-ReportedStatus $package).state | Should -Be 'Critical'
            (Read-ReportedStatus $package).nextAttemptUtc | Should -Not -BeNullOrEmpty
            $Machine.Now = $Machine.Now.AddMinutes(6)
            (Invoke-ClientRun $package).status | Should -Be 'completed'
        }

        It 'installs from the local copy when the network is gone after the removal' {
            $null = New-TestMachine -Msi (New-Office2010)
            $Machine.BeforeCommand = { param($tool) if ($tool -eq 'cscript.exe') { $global:Machine.CdnOnline = $false; Remove-Item $global:PackageUnderTest.Share -Recurse -Force; Remove-Item $global:PackageUnderTest.Log -Recurse -Force } }
            $global:PackageUnderTest = New-TestPackage -Folder $dir/a
            $state = Invoke-ClientRun $global:PackageUnderTest
            $state.status | Should -Be 'completed'
            $state.statusSent | Should -BeFalse
            $Machine.TaskRemoved | Should -BeFalse
            # Later the log share is back and the status is delivered after all.
            $null = New-Item -ItemType Directory $global:PackageUnderTest.Log
            $null = Invoke-ClientRun $global:PackageUnderTest
            (Read-ReportedStatus $global:PackageUnderTest).state | Should -Be 'Completed'
            $Machine.TaskRemoved | Should -BeTrue
        }

        It 'writes to a second file when the first one belongs to an earlier computer account' {
            $null = New-TestMachine -Msi (New-Office2010)
            $package = New-TestPackage -Folder $dir/a
            Mock -ModuleName YSOfficeMigrator Copy-Item { throw [UnauthorizedAccessException]'Toegang geweigerd' } -ParameterFilter { $Destination -match 'PC-TEST01\.json$' -and $Destination -match 'log' }
            (Invoke-ClientRun $package).statusSent | Should -BeTrue
            (Get-Content (Join-Path $package.Log 'PC-TEST01.2.json') -Raw | ConvertFrom-Json).state | Should -Be 'Completed'
        }

        It 'ignores the emergency brake once the removal has started' {
            $null = New-TestMachine -Msi (New-Office2010) -With @{ BrokenSetup = 1 }
            $package = New-TestPackage -Folder $dir/a
            $null = Invoke-ClientRun $package
            [IO.File]::WriteAllText((Join-Path $package.Share 'STOP'), '')
            $Machine.Now = $Machine.Now.AddHours(1)
            (Invoke-ClientRun $package).status | Should -Be 'completed'
        }

        It 'goes on installing when an old product cannot be removed, and says so' {
            $null = New-TestMachine -Msi (New-Office2010) -With @{ BrokenOffScrub = 99; BrokenUninstall = 99; BrokenGetHelp = 99 }
            $state = Invoke-ClientUntilDone (New-TestPackage -Folder $dir/a)
            $state.status | Should -Be 'attention'
            $state.message | Should -Match 'Office 2010 kon niet verwijderd worden'
            $state.removalRounds | Should -Be 3
            $Machine.ClickToRun.Count | Should -Be 1
        }

        It 'does not wait forever for another installation that hangs' {
            $null = New-TestMachine -Msi (New-Office2010)
            $Machine.BeforeCommand = { param($tool) if ($tool -eq 'cscript.exe') { $global:Machine.InstallerBusy = $true } }
            $state = Invoke-ClientUntilDone (New-TestPackage -Folder $dir/a)
            $state.status | Should -Be 'completed'
            $state.installerWaits | Should -Be 13
            @($state.timeline | Where-Object { $_.message -match 'blijft al een uur hangen' }).Count | Should -Be 1
        }

        It 'reaches the installation when an unexpected error keeps coming back after the removal' {
            $null = New-TestMachine -Msi (New-Office2010)
            $Machine.BeforeCommand = { param($tool) if ($tool -eq 'cscript.exe') { $global:Machine.InventoryBroken = 3 } }
            $package = New-TestPackage -Folder $dir/a
            $state = Invoke-ClientRun $package
            $state.status | Should -Be 'critical'
            $state = Invoke-ClientUntilDone $package
            $state.status | Should -Be 'completed'
            $Machine.ClickToRun.Count | Should -Be 1
        }

        It 'keeps the computer awake from the removal on, not before' {
            $null = New-TestMachine -Msi (New-Office2010) -With @{ Users = @($user) }
            $Machine.Answers.Enqueue(11)
            $package = New-TestPackage -Folder $dir/a
            $null = Invoke-ClientRun $package
            Should -Invoke -ModuleName YSOfficeMigrator Set-YSStayAwake -Times 0 -Exactly
            $Machine.Users = @(); $Machine.Now = $Machine.Now.AddHours(5)
            (Invoke-ClientRun $package).status | Should -Be 'completed'
            Should -Invoke -ModuleName YSOfficeMigrator Set-YSStayAwake -ParameterFilter { $Awake }
            Should -Invoke -ModuleName YSOfficeMigrator Set-YSStayAwake -ParameterFilter { -not $Awake }
        }

        It 'stops when removing alone does not work' {
            $null = New-TestMachine -Msi (New-Office2010) -With @{ BrokenOffScrub = 99; BrokenUninstall = 99; BrokenGetHelp = 99 }
            $state = Invoke-ClientUntilDone (New-TestPackage -Folder $dir/a -Settings (New-TestSettings -Install @{ enabled = $false; sourceVersion = $null }))
            $state.status | Should -Be 'failed'
        }
    }

    Context 'Engines' {
        It 'uses the uninstall program of Office <Major> itself when <Case>' -ForEach @(
            @{ Major = 14; Case = 'OffScrub does nothing'; With = @{ BrokenOffScrub = 99 }; Engines = @{} }
            @{ Major = 14; Case = 'VBScript is missing'; With = @{ VBScript = $false }; Engines = @{} }
            @{ Major = 12; Case = 'the package has no OffScrub'; With = @{}; Engines = @{ offScrub = $false; getHelp = $false } }
            @{ Major = 16; Case = 'the package has no OffScrub'; With = @{}; Engines = @{ offScrub = $false } }
        ) {
            $null = New-TestMachine -Msi (New-MsiOffice -Major $Major -SetupId PROPLUS -Sku 0011 -Name 'Microsoft Office Professional Plus') -With $With
            $state = Invoke-ClientUntilDone (New-TestPackage -Folder $dir/a -Settings (New-TestSettings -Engines $Engines))
            $state.status | Should -Be 'completed'
            Get-CommandIndex '^setup.exe /uninstall PROPLUS /dll OSETUP.DLL /config ".*uninstall\.xml"$' | Should -BeGreaterOrEqual 0
            Get-CommandIndex 'GetHelpCmd' | Should -Be -1
        }

        It 'removes Click-to-Run with the Office Deployment Tool when the package has no OffScrub' {
            $null = New-TestMachine -ClickToRun (New-ClickToRun -ProductIds 'ProPlus2019Volume', 'VisioStd2019Volume')
            $state = Invoke-ClientUntilDone (New-TestPackage -Folder $dir/a -Settings (New-TestSettings -Engines @{ offScrub = $false }))
            $state.status | Should -Be 'completed'
            Get-CommandIndex 'setup.exe /configure ".*remove\.xml"' | Should -Be 0
            $Machine.ClickToRun[0].ProductIds | Should -Be 'O365ProPlusRetail', 'VisioProRetail'
        }

        It 'removes Office 2013 Click-to-Run with its own client, also next to a product that stays' {
            $null = New-TestMachine -ClickToRun (New-ClickToRun -Major 15 -ProductIds 'HomeBusinessRetail' -Languages 'nl-nl', 'en-us'), (New-ClickToRun -ProductIds 'O365ProPlusRetail')
            $state = Invoke-ClientUntilDone (New-TestPackage -Folder $dir/a)
            $state.status | Should -Be 'completed'
            @($Machine.Commands -match '^OfficeClickToRun.exe scenario=install .*productstoremove=HomeBusinessRetail_nl-nl_x-none DisplayLevel=False ForceAppShutdown=True$').Count | Should -Be 1
            Get-CommandIndex 'OffScrubc2r|GetHelp' | Should -Be -1
            $Machine.ClickToRun.Count | Should -Be 1
        }

        It 'starts no uninstall program that is not the one of Office' {
            $office = New-Office2010
            $office[0].UninstallString = '"C:\Users\piet\setup.exe" /uninstall PROPLUS'
            $null = New-TestMachine -Msi $office
            $state = Invoke-ClientUntilDone (New-TestPackage -Folder $dir/a -Settings (New-TestSettings -Engines @{ offScrub = $false; getHelp = $false }))
            # Known before anything starts, so the old Office stays.
            $state.status | Should -Be 'attention'
            $state.message | Should -Match 'het eigen verwijderprogramma ontbreekt'
            $state.removalStarted | Should -BeFalse
            $Machine.Commands.Count | Should -Be 0
        }

        It 'uses Get Help as the last resort, waits for its work in the background and restarts before installing' {
            $null = New-TestMachine -Msi (New-Office2010) -ClickToRun (New-ClickToRun -ProductIds 'ProPlus2019Volume') -With @{ BrokenOffScrub = 99; BrokenUninstall = 99 }
            $state = Invoke-ClientUntilDone (New-TestPackage -Folder $dir/a)
            $state.status | Should -Be 'completed'
            @($Machine.Commands -match 'GetHelpCmd.exe -S OfficeScrubScenario -AcceptEula$').Count | Should -Be 1
            $Machine.Restarts | Should -Be 1
            Get-CommandIndex 'shutdown' | Should -BeLessThan (Get-CommandIndex 'configure\.xml')
            $Machine.ClickToRun[0].ProductIds | Should -Be 'O365ProPlusRetail'
        }

        It 'does not install while Get Help is still busy' {
            $null = New-TestMachine -Msi (New-Office2010) -With @{ BackgroundMinutes = 100 }
            $package = New-TestPackage -Folder $dir/a -Settings (New-TestSettings -Removal @{ engine = 'getHelp' })
            $state = Invoke-ClientRun $package
            Get-CommandIndex 'configure\.xml' | Should -Be -1
            @($state.timeline | Where-Object { $_.message -match 'anderhalf uur' }).Count | Should -Be 1
            (Invoke-ClientUntilDone $package).status | Should -Be 'completed'
        }

        It 'does not use a Get Help that works in the background when restarting is switched off' {
            $null = New-TestMachine -Msi (New-Office2010)
            $state = Invoke-ClientUntilDone (New-TestPackage -Folder $dir/a -Settings (New-TestSettings -Removal @{ engine = 'getHelp' } -User @{ restart = 'never' }))
            $state.status | Should -Be 'attention'
            $state.message | Should -Match 'herstarten staat uit'
            $Machine.Commands.Count | Should -Be 0
        }

        It 'never uses a Get Help that takes everything when something has to stay' {
            $ace = New-UninstallEntry '{90160000-00D1-0413-1000-0000000FF1CE}' 'Microsoft Access database engine 2016 (Dutch)' '16.0.4519.1000'
            $null = New-TestMachine -Msi (@(New-Office2010) + @($ace)) -With @{ BrokenOffScrub = 99; BrokenUninstall = 99 }
            $null = Invoke-ClientUntilDone (New-TestPackage -Folder $dir/a)
            Get-CommandIndex 'GetHelpCmd' | Should -Be -1
            $Machine.Msi.Key | Should -Contain $ace.Key
        }

        It 'stops Get Help at the last moment when a product appeared that is not in the plan' {
            $null = New-TestMachine -Msi (New-Office2010) -With @{ BrokenOffScrub = 99; BrokenUninstall = 99 }
            $Machine.BeforeCommand = { param($tool) if ($tool -eq 'cscript.exe' -and $global:Machine.ClickToRun.Count -eq 0) { $null = $global:Machine.ClickToRun.Add((New-ClickToRun -ProductIds 'VisioProRetail')) } }
            $state = Invoke-ClientUntilDone (New-TestPackage -Folder $dir/a)
            Get-CommandIndex 'GetHelpCmd' | Should -Be -1
            @($state.timeline | Where-Object { $_.message -match 'Get Help zou ook' }) | Should -Not -BeNullOrEmpty
        }

        It 'waits for internet before it removes anything with Get Help' {
            $null = New-TestMachine -Msi (New-Office2010) -With @{ CdnOnline = $false }
            $package = New-TestPackage -Folder $dir/a -Settings (New-TestSettings -Removal @{ engine = 'getHelp' })
            $state = Invoke-ClientRun $package
            $state.removalStarted | Should -BeFalse
            $state.message | Should -Match 'internet nodig'
            $Machine.CdnOnline = $true
            (Invoke-ClientUntilDone $package).status | Should -Be 'completed'
        }

        It 'names the version when the Get Help in the package can do that' {
            $null = New-TestMachine -Msi (New-Office2010) -With @{ GetHelpKnowsVersion = $true }
            $settings = New-TestSettings -Removal @{ engine = 'getHelp' } -Engines @{ getHelpSelectsVersion = $true; getHelpExpiresUtc = '2027-03-20T00:00:00Z' }
            (Invoke-ClientUntilDone (New-TestPackage -Folder $dir/a -Settings $settings)).status | Should -Be 'completed'
            Get-CommandIndex 'GetHelpCmd.exe -S OfficeScrubScenario -AcceptEula -OfficeVersion 2010$' | Should -Be 0
        }

        It 'installs without the RemoveMSI safety net after that stopped the first attempt' {
            $null = New-TestMachine -Msi (New-Office2010) -With @{ BrokenOffScrub = 99; BrokenUninstall = 99; BrokenGetHelp = 99 }
            $package = New-TestPackage -Folder $dir/a -InstallXml '<RemoveMSI />'
            $state = Invoke-ClientUntilDone $package
            $state.installAttempts | Should -Be 2
            $state.status | Should -Be 'attention'
            $Machine.ClickToRun.Count | Should -Be 1
        }

        It 'does not start at all when VBScript is missing and only OffScrub is allowed' {
            $null = New-TestMachine -Msi (New-Office2010) -With @{ VBScript = $false }
            $state = Invoke-ClientRun (New-TestPackage -Folder $dir/a -Settings (New-TestSettings -Removal @{ engine = 'offScrub' }))
            $state.status | Should -Be 'attention'
            $state.message | Should -Match 'VBScript werkt niet'
            $Machine.Commands | Should -BeNullOrEmpty
        }

        It 'does not start when Get Help has expired and is the only engine' {
            $null = New-TestMachine -Msi (New-Office2010)
            $state = Invoke-ClientRun (New-TestPackage -Folder $dir/a -Settings (New-TestSettings -Removal @{ engine = 'getHelp' } -Engines @{ getHelpSelectsVersion = $true; getHelpExpiresUtc = '2027-01-01T00:00:00Z' }))
            $state.status | Should -Be 'attention'
            $state.message | Should -Match 'verlopen'
        }

        It 'tries again after Get Help reports open programs' {
            $null = New-TestMachine -Msi (New-Office2010) -With @{ GetHelpKnowsVersion = $true }
            $Machine.GetHelpOutput.Enqueue('06: Office programs are running. Please close all open Office programs and then rerun this scenario.')
            $state = Invoke-ClientUntilDone (New-TestPackage -Folder $dir/a -Settings (New-TestSettings -Removal @{ engine = 'getHelp' } -Engines @{ getHelpSelectsVersion = $true }))
            $state.status | Should -Be 'completed'
            @($Machine.Commands -match 'GetHelpCmd').Count | Should -Be 2
        }

        It 'uses the Office Deployment Tool when only one Click-to-Run product has to go' {
            $null = New-TestMachine -ClickToRun (New-ClickToRun -ProductIds 'O365ProPlusRetail', 'ProjectPro2019Retail')
            $state = Invoke-ClientRun (New-TestPackage -Folder $dir/a -Settings (New-TestSettings -Install @{ whereInstalled = @() }))
            $state.status | Should -Be 'completed'
            Get-CommandIndex 'OffScrubc2r|GetHelp' | Should -Be -1
            $Machine.ClickToRun[0].ProductIds | Should -Be 'O365ProPlusRetail'
        }

        It 'removes Office 2003 with Windows Installer when the package has no OffScrub' {
            $null = New-TestMachine -Msi (New-UninstallEntry '{90110413-6000-11D3-8CFE-0150048383C9}' 'Microsoft Office Professional Editie 2003' '11.0.8173.0' 'x86')
            $state = Invoke-ClientUntilDone (New-TestPackage -Folder $dir/a -Settings (New-TestSettings -Engines @{ offScrub = $false }))
            $state.status | Should -Be 'completed'
            Get-CommandIndex 'msiexec.exe /x \{90110413-6000-11D3-8CFE-0150048383C9\} /qn' | Should -Be 0
        }

        It 'removes Office 2003 with OffScrub, never with Get Help' {
            $null = New-TestMachine -Msi (New-UninstallEntry '{90110413-6000-11D3-8CFE-0150048383C9}' 'Microsoft Office Professional Editie 2003' '11.0.8173.0' 'x86')
            $state = Invoke-ClientUntilDone (New-TestPackage -Folder $dir/a)
            $state.status | Should -Be 'completed'
            Get-CommandIndex 'OffScrub03\.vbs" ALL /QUIET' | Should -Be 0
            Get-CommandIndex 'GetHelpCmd' | Should -Be -1
        }

        It 'keeps the Access Database Engine and names every product instead of removing the whole version' {
            $ace = New-UninstallEntry '{90140000-00D1-0413-1000-0000000FF1CE}' 'Microsoft Access database engine 2010 (Dutch)' '14.0.7015.1000'
            $null = New-TestMachine -Msi (@(New-Office2010) + @($ace))
            $state = Invoke-ClientUntilDone (New-TestPackage -Folder $dir/a)
            $state.status | Should -Be 'completed'
            Get-CommandIndex 'OffScrub10\.vbs" PROPLUS ' | Should -Be 0
            $Machine.Msi.Key | Should -Be $ace.Key
        }
    }

    Context 'Emergency brake and waiting' {
        It 'does nothing while there is a STOP file, and continues when it is gone' {
            $null = New-TestMachine -Msi (New-Office2010)
            $package = New-TestPackage -Folder $dir/a
            [IO.File]::WriteAllText((Join-Path $package.Share 'STOP'), '')
            $state = Invoke-ClientRun $package
            $state.status | Should -Be 'waiting'
            $state.message | Should -Match 'Noodrem'
            $Machine.Commands | Should -BeNullOrEmpty
            Remove-Item (Join-Path $package.Share 'STOP')
            $Machine.Now = $Machine.Now.AddMinutes(16)
            (Invoke-ClientRun $package).status | Should -Be 'completed'
        }

        It 'stops between staging and removing when the brake is pulled' {
            $null = New-TestMachine -Msi (New-Office2010) -With @{ Users = @($user) }
            $Machine.Answers.Enqueue(11); $Machine.Answers.Enqueue(10)
            $package = New-TestPackage -Folder $dir/a
            $null = Invoke-ClientRun $package
            [IO.File]::WriteAllText((Join-Path $package.Share 'STOP'), '')
            $Machine.Now = $Machine.Now.AddHours(5)
            (Invoke-ClientRun $package).removalStarted | Should -BeFalse
            Get-CommandIndex 'cscript' | Should -Be -1
        }

        It 'does not start removing when the brake could not be checked for a day' {
            $null = New-TestMachine -Msi (New-Office2010) -With @{ Users = @($user) }
            $Machine.Answers.Enqueue(11)
            $package = New-TestPackage -Folder $dir/a
            $null = Invoke-ClientRun $package
            $Machine.ShareOnline = $false; $Machine.Users = @()
            $Machine.Now = $Machine.Now.AddHours(30)
            $state = Invoke-ClientRun $package
            $state.removalStarted | Should -BeFalse
            $state.message | Should -Match 'noodrem is niet te controleren'
            $Machine.ShareOnline = $true
            (Invoke-ClientUntilDone $package).status | Should -Be 'completed'
        }

        It 'waits for <Name>' -ForEach @(
            @{ Name = 'mains power'; With = @{ OnBattery = $true }; Message = 'netstroom' }
            @{ Name = 'another installation'; With = @{ InstallerBusy = $true }; Message = 'andere installatie' }
            @{ Name = 'an earlier restart'; With = @{ PendingReboot = $true }; Message = 'herstart' }
        ) {
            $null = New-TestMachine -Msi (New-Office2010) -With $With
            $state = Invoke-ClientRun (New-TestPackage -Folder $dir/a)
            $state.status | Should -Be 'waiting'
            $state.attempts | Should -Be 0
            $state.message | Should -Match $Message
            Get-CommandIndex 'cscript' | Should -Be -1
        }

        It 'stops after a limited number of attempts when the disk stays full' {
            $null = New-TestMachine -Msi (New-Office2010) -With @{ FreeGB = 3 }
            $start = $Machine.Now
            $state = Invoke-ClientUntilDone (New-TestPackage -Folder $dir/a)
            $state.status | Should -Be 'failed'
            $state.lastError.code | Should -Be 'DISK'
            # 15 minutes, 1 hour, 4 hours and 12 hours between the attempts.
            ($Machine.Now - $start).TotalHours | Should -BeGreaterThan 17
        }

        It 'does not call a laptop failed that is away for two weeks' {
            $null = New-TestMachine -Msi (New-Office2010) -With @{ CdnOnline = $false }
            $package = New-TestPackage -Folder $dir/a
            $Machine.ShareOnline = $false
            foreach ($day in 1..14) {
                $state = Invoke-ClientRun $package
                $state.status | Should -Be 'waiting'
                $Machine.Now = $Machine.Now.AddDays(1)
            }
            $state.attempts | Should -Be 0
            $state.message | Should -Match 'Geen verbinding'
            $Machine.ShareOnline = $true
            (Invoke-ClientUntilDone $package).status | Should -Be 'completed'
        }

        It 'counts attempts when the source is reachable but not complete' {
            $null = New-TestMachine -Msi (New-Office2010) -With @{ CdnOnline = $false }
            $package = New-TestPackage -Folder $dir/a
            Get-ChildItem (Join-Path $package.Share 'ODT/Office') -Recurse -File | Select-Object -Last 1 | Remove-Item
            $state = Invoke-ClientRun $package
            $state.attempts | Should -Be 1
            $state.lastError.code | Should -Be 'SOURCE'
        }

        It 'skips a machine without Office only when that was chosen' {
            $null = New-TestMachine
            $state = Invoke-ClientRun (New-TestPackage -Folder $dir/a -Settings (New-TestSettings -Install @{ onlyWhereOffice = $true }))
            $state.status | Should -Be 'attention'
            $state.finished | Should -BeTrue
            $state.message | Should -Match 'geen Office op deze machine'
            $Machine.Commands | Should -BeNullOrEmpty

            $null = New-TestMachine
            (Invoke-ClientRun (New-TestPackage -Folder $dir/b)).status | Should -Be 'completed'
            $Machine.ClickToRun.Count | Should -Be 1

            $null = New-TestMachine -Msi (New-Visio2016)
            (Invoke-ClientRun (New-TestPackage -Folder $dir/c -Settings (New-TestSettings -Install @{ onlyWhereOffice = $true }))).status | Should -Be 'completed'
        }

        It 'leaves the last window open for the user and cleans up later' {
            $null = New-TestMachine -Msi (New-Office2010) -With @{ WindowOpen = $true }
            $package = New-TestPackage -Folder $dir/a
            (Invoke-ClientRun $package).status | Should -Be 'completed'
            $Machine.TaskRemoved | Should -BeFalse
            $Machine.Now = $Machine.Now.AddHours(2)
            $null = Invoke-ClientRun $package
            $Machine.TaskRemoved | Should -BeTrue
        }

        It 'spreads the machines over time' {
            $null = New-TestMachine -Msi (New-Office2010)
            Mock -ModuleName YSOfficeMigrator Get-Random { 42 }
            $state = Invoke-ClientRun (New-TestPackage -Folder $dir/a -Settings (New-TestSettings -User @{ randomDelayMinutes = 60 }))
            $state.status | Should -Be 'waiting'
            ([DateTime]$state.notBeforeUtc).ToUniversalTime() | Should -Be $Machine.Now.AddMinutes(42)
        }

        It 'skips <Name> unless allowed' -ForEach @(
            @{ Name = 'a server'; With = @{ ProductType = 'server' }; Allow = 'allowServers' }
            @{ Name = 'a domain controller'; With = @{ ProductType = 'domainController' }; Allow = 'allowDomainControllers' }
            @{ Name = 'a session host'; With = @{ ProductType = 'server'; MultiSession = $true }; Allow = 'allowMultiSessionHosts' }
        ) {
            $null = New-TestMachine -Msi (New-Office2010) -With $With
            $state = Invoke-ClientRun (New-TestPackage -Folder $dir/a)
            $state.status | Should -Be 'attention'
            $state.finished | Should -BeTrue
            $Machine.Commands | Should -BeNullOrEmpty

            $null = New-TestMachine -Msi (New-Office2010) -With $With
            (Invoke-ClientRun (New-TestPackage -Folder $dir/b -Settings (New-TestSettings -Client @{ $Allow = $true }))).status | Should -Be 'completed'
        }

        It 'does nothing on an unsupported combination and looks again the next day' {
            $null = New-TestMachine -Msi (New-Visio2016)
            $package = New-TestPackage -Folder $dir/a -Settings (New-TestSettings -Removal @{ families = @('suite') })
            $state = Invoke-ClientRun $package
            $state.status | Should -Be 'attention'
            $state.finished | Should -BeFalse
            $state.message | Should -Match 'Visio Professional 2016'
            $Machine.Msi.Clear()
            $Machine.Now = $Machine.Now.AddDays(2)
            (Invoke-ClientRun $package).status | Should -Be 'completed'
        }
    }

    Context 'The user' {
        It 'may postpone a limited number of times and is never forced before the deadline' {
            $null = New-TestMachine -Msi (New-Office2010) -With @{ Users = @($user); Apps = @('winword') }
            foreach ($i in 1..10) { $Machine.Answers.Enqueue(11) }
            $package = New-TestPackage -Folder $dir/a
            $state = Invoke-ClientUntilDone $package -MaxRuns 8
            $state.removalStarted | Should -BeFalse
            $state.user.deferralsUsed | Should -Be 3
            $Machine.ClosedByForce | Should -Be 0
            $Machine.Dialogs | Should -Not -Contain 'Final'
            # After the deadline: a countdown, and then it happens.
            $Machine.Now = ([DateTime]'2027-01-25T17:00:00').ToUniversalTime().AddMinutes(1)
            $state = Invoke-ClientUntilDone $package
            $state.status | Should -Be 'completed'
            $Machine.Dialogs | Should -Contain 'Final'
            $Machine.ClosedByForce | Should -BeGreaterThan 0
        }

        It 'does not count an unanswered window as postponing' {
            $null = New-TestMachine -Msi (New-Office2010) -With @{ Users = @($user) }
            $state = Invoke-ClientRun (New-TestPackage -Folder $dir/a)
            $state.user.deferralsUsed | Should -Be 0
            $state.status | Should -Be 'waiting'
        }

        It 'waits until nobody is signed in when that was chosen' {
            $null = New-TestMachine -Msi (New-Office2010) -With @{ Users = @($user) }
            $package = New-TestPackage -Folder $dir/a -Settings (New-TestSettings -User @{ behaviour = 'noUser' })
            (Invoke-ClientRun $package).status | Should -Be 'waiting'
            $Machine.Dialogs | Should -BeNullOrEmpty
            $Machine.Users = @(); $Machine.Now = $Machine.Now.AddMinutes(20)
            (Invoke-ClientRun $package).status | Should -Be 'completed'
        }

        It 'makes a new plan when the machine changed while the user postponed' {
            $null = New-TestMachine -Msi (New-Office2010) -With @{ Users = @($user) }
            $Machine.Answers.Enqueue(11); $Machine.Answers.Enqueue(10); $Machine.Answers.Enqueue(10)
            $package = New-TestPackage -Folder $dir/a
            $null = Invoke-ClientRun $package
            $Machine.Msi.AddRange(@(New-Visio2016))
            $Machine.Now = $Machine.Now.AddHours(5)
            $state = Invoke-ClientUntilDone $package
            $state.status | Should -Be 'completed'
            $Machine.ClickToRun[0].ProductIds | Should -Contain 'VisioProRetail'
            @($Machine.Msi).Count | Should -Be 0
        }
    }

    Context 'Files made by the app' {
        # The reference files are exactly what the generator writes; its own tests guard that.
        BeforeAll {
            $script:golden = Join-Path (Split-Path $PSScriptRoot -Parent) 'YS.OfficeMigrator.Core.Tests/Golden'
            $script:generated = [IO.File]::ReadAllText((Join-Path $script:golden 'settings.golden.json')) | ConvertFrom-Json
            function Get-KeyPath($Value, [string] $Path = '') {
                if ($Value -is [Management.Automation.PSCustomObject]) { foreach ($p in $Value.PSObject.Properties) { "$Path.$($p.Name)"; Get-KeyPath $p.Value "$Path.$($p.Name)" } }
                elseif ($Value -is [object[]] -and $Value.Count -gt 0) { Get-KeyPath $Value[0] "$Path[]" }
            }
        }

        It 'has the same settings as the packages in these tests' {
            $used = New-TestSettings | ConvertTo-Json -Depth 8 | ConvertFrom-Json
            # The name and version of the app are only there for people.
            $made = @(Get-KeyPath $script:generated | Where-Object { $_ -notlike '.generator*' } | Sort-Object)
            $made | Should -Be @(Get-KeyPath $used | Sort-Object)
        }

        It 'gets a status file back that the dashboard can read' {
            # The tests of the dashboard read this reference. UPDATE_STATUS=1 renews it after a change of the format.
            $null = New-TestMachine -Msi (New-Office2010) -With @{ BrokenSetup = 99 }
            $package = New-TestPackage -Folder $dir/a
            $null = Invoke-ClientRun $package
            $written = Join-Path $package.Log 'PC-TEST01.json'
            $reference = Join-Path $script:golden 'status.client.json'
            if ($env:UPDATE_STATUS) { Copy-Item -LiteralPath $written -Destination $reference -Force }
            $status = Read-ReportedStatus $package
            $status.state | Should -Be 'Critical'
            $expected = [IO.File]::ReadAllText($reference) | ConvertFrom-Json
            @(Get-KeyPath $status | Sort-Object -Unique) | Should -Be @(Get-KeyPath $expected | Sort-Object -Unique)
        }

        It 'is enough for a complete migration' {
            $settings = @{}
            foreach ($part in $script:generated.PSObject.Properties) { $settings[$part.Name] = $part.Value }
            $null = New-TestMachine -Msi (@(New-Office2010) + @(New-Visio2016))
            $state = Invoke-ClientUntilDone (New-TestPackage -Folder $dir/a -Settings $settings -InstallFile (Join-Path $script:golden 'odt-install-default.golden.xml'))
            $state.status | Should -Be 'completed'
            @($Machine.Msi).Count | Should -Be 0
            $Machine.ClickToRun[0].ProductIds | Should -Be 'O365ProPlusRetail', 'VisioProRetail'
        }
    }

    Context 'Dry-run' {
        It 'walks through all nine phases and changes nothing' {
            $null = New-TestMachine -Msi (@(New-Office2010) + @(New-Visio2016)) -ClickToRun (New-ClickToRun -ProductIds 'O365HomePremRetail') -With @{ Users = @($user); Apps = @('winword') }
            $package = New-TestPackage -Folder $dir/a
            $before = $Machine | Select-Object Msi, ClickToRun, Apps | ConvertTo-Json -Depth 6
            $state = InModuleScope YSOfficeMigrator -Parameters @{ p = $package; work = "$dir/dry" } {
                $null = New-YSContext -Root $work -PackagePath $p.Package -ManifestHash $p.ManifestHash -DryRun
                Start-YSWorkflow 6>$null
            }
            $text = $state.timeline.message -join "`n"
            foreach ($phase in 1..9) { $text | Should -Match "(?m)^$phase\. " }
            $text | Should -Match 'OffScrub10.vbs CLIENTALL /QUIET'
            $text | Should -Match 'OffScrubc2r.vbs ALL /QUIET'
            $text | Should -Match 'setup.exe /configure'
            $text | Should -Match 'Er is niets gewijzigd'
            $Machine.Commands | Should -BeNullOrEmpty
            ($Machine | Select-Object Msi, ClickToRun, Apps | ConvertTo-Json -Depth 6) | Should -Be $before
            Get-ChildItem $package.Log | Should -BeNullOrEmpty
            Get-ChildItem $package.Root -Exclude packages | Should -BeNullOrEmpty
        }
    }
}
