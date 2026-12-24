# The chain of trust: GPO task -> bootstrap -> manifest -> every file. And the local task that does the work.

BeforeAll {
    . (Join-Path $PSScriptRoot 'TestMachine.ps1')
    $script:bootstrap = Join-Path $script:ClientRoot 'Share/bootstrap.ps1'
    # Functions win from cmdlets, so nothing here can register a real task.
    function global:Get-ScheduledTask { param($TaskPath, $TaskName, $ErrorAction) $global:Tasks[$TaskName] }
    function global:New-ScheduledTaskAction { param($Execute, $Argument) @{ Execute = $Execute; Argument = $Argument } }
    function global:New-ScheduledTaskTrigger { param([switch] $AtStartup, [switch] $Once, $At, $RepetitionInterval) @{ AtStartup = $AtStartup; Interval = $RepetitionInterval } }
    function global:New-ScheduledTaskPrincipal { param($UserId, $LogonType, $RunLevel) @{ UserId = $UserId; RunLevel = $RunLevel } }
    function global:New-ScheduledTaskSettingsSet { param([switch] $AllowStartIfOnBatteries, [switch] $DontStopIfGoingOnBatteries, [switch] $StartWhenAvailable, $MultipleInstances, $ExecutionTimeLimit) @{ Limit = $ExecutionTimeLimit; Multiple = $MultipleInstances } }
    function global:Register-ScheduledTask { param($TaskPath, $TaskName, $Action, $Trigger, $Principal, $Settings, [switch] $Force) $global:Tasks[$TaskName] = @{ Action = $Action; Trigger = $Trigger; Principal = $Principal; Settings = $Settings } }
    function global:Start-ScheduledTask { param($TaskPath, $TaskName) $global:Started++ }
    $script:onWindows = $PSVersionTable.PSEdition -eq 'Desktop' -or $IsWindows
}

AfterAll {
    foreach ($name in 'Get-ScheduledTask', 'New-ScheduledTaskAction', 'New-ScheduledTaskTrigger', 'New-ScheduledTaskPrincipal', 'New-ScheduledTaskSettingsSet', 'Register-ScheduledTask', 'Start-ScheduledTask') { Remove-Item "function:\$name" }
}

Describe 'Bootstrap' {
    BeforeEach {
        $global:Tasks = @{}; $global:Started = 0
        $package = New-TestPackage -Folder (Join-Path $TestDrive ([guid]::NewGuid().ToString('N')))
        Remove-Item (Join-Path $package.Root 'packages') -Recurse -Force
        $run = { & $script:bootstrap -SharePath $package.Share -LogPath $package.Log -ManifestHash $package.ManifestHash -Root $package.Root }
    }

    It 'copies and checks the package, and registers the local task as SYSTEM' {
        & $run
        Test-Path (Join-Path $package.Package 'client/Start-YSMigration.ps1') | Should -BeTrue
        Test-Path (Join-Path $package.Package 'ODT/setup.exe') | Should -BeTrue
        # The Office files are large; the migration copies those later and only what it needs.
        Test-Path (Join-Path $package.Package 'ODT/Office') | Should -BeFalse
        $task = $global:Tasks['OfficeMigrator']
        $task.Principal.UserId | Should -Be 'S-1-5-18'
        $task.Principal.RunLevel | Should -Be 'Highest'
        $task.Settings.Multiple | Should -Be 'IgnoreNew'
        $task.Action.Argument | Should -Match "-ManifestHash $($package.ManifestHash)$"
        $task.Action.Argument | Should -Not -Match 'EncodedCommand'
        @($task.Trigger | Where-Object { $_.AtStartup }).Count | Should -Be 1
        $global:Started | Should -Be 1
    }

    It 'does nothing the second time' {
        & $run; & $run
        $global:Started | Should -Be 1
    }

    It 'does nothing after this package was finished' {
        $null = New-Item -ItemType Directory (Join-Path $package.Root 'done')
        [IO.File]::WriteAllText((Join-Path $package.Root "done/$($package.ManifestHash)"), 'completed')
        & $run
        $global:Tasks.Count | Should -Be 0
    }

    It 'refuses a manifest that does not belong to the GPO' {
        Add-Content (Join-Path $package.Share 'manifest.json') ' '
        $run | Should -Throw '*hoort niet bij deze GPO*'
        $global:Tasks.Count | Should -Be 0
        Test-Path (Join-Path $package.Package 'manifest.json') | Should -BeFalse
    }

    It 'refuses a changed file: <File>' -ForEach @(@{ File = 'client/Start-YSMigration.ps1' }, @{ File = 'settings.json' }, @{ File = 'OffScrub/OffScrub10.vbs' }) {
        Add-Content (Join-Path $package.Share $File) 'extra'
        $run | Should -Throw '*controlegetal klopt niet*'
        $global:Tasks.Count | Should -Be 0
        Test-Path (Join-Path $package.Package $File) | Should -BeFalse
    }

    It 'refuses a manifest that wants to write outside its folder' {
        $path = Join-Path $package.Share 'manifest.json'
        $manifest = Get-Content $path -Raw | ConvertFrom-Json
        $manifest.files[0].path = '..\..\evil.ps1'
        $manifest | ConvertTo-Json -Depth 5 | Set-Content $path
        $package.ManifestHash = (Get-FileHash $path).Hash
        $run | Should -Throw '*Onveilig pad*'
        $global:Tasks.Count | Should -Be 0
    }

    It 'is quiet when the network is gone' {
        Rename-Item $package.Share ($package.Share + '.away')
        { & $run } | Should -Not -Throw
        $global:Tasks.Count | Should -Be 0
        Join-Path $package.Root 'current.json' | Should -Not -Exist
    }

    It 'respects the emergency brake' {
        [IO.File]::WriteAllText((Join-Path $package.Share 'STOP'), '')
        & $run
        $global:Tasks.Count | Should -Be 0
    }

    It 'switches to a new package, but not halfway a migration' {
        & $run
        $first = $package.ManifestHash
        Add-Content (Join-Path $package.Share 'settings.json') ' '
        $package.ManifestHash = Update-TestManifest $package.Share
        $null = New-Item -ItemType Directory (Join-Path $package.Root 'state')
        $stateFile = Join-Path $package.Root 'state/state.json'
        @{ removalStarted = $true; finished = $false; manifestHash = $first } | ConvertTo-Json | Set-Content $stateFile
        & $run
        $global:Tasks['OfficeMigrator'].Action.Argument | Should -Match $first
        # The task disappeared: finish with the package it started with.
        $global:Tasks.Clear()
        & $run
        $global:Tasks['OfficeMigrator'].Action.Argument | Should -Match $first
        @{ removalStarted = $true; finished = $true; manifestHash = $first } | ConvertTo-Json | Set-Content $stateFile
        & $run
        $global:Tasks['OfficeMigrator'].Action.Argument | Should -Match $package.ManifestHash
        @(Get-ChildItem (Join-Path $package.Root 'packages')).Count | Should -Be 1
    }

    It 'gives Get Help its original creation date back' -Skip:(-not ($PSVersionTable.PSEdition -eq 'Desktop' -or $IsWindows)) {
        & $run
        (Get-Item (Join-Path $package.Package 'GetHelp/GetHelpCmd.exe')).CreationTimeUtc | Should -Be ([DateTime]::SpecifyKind([DateTime]'2026-12-20T08:00:00', 'Utc'))
    }
}

Describe 'Command in the GPO task' -Skip:(-not ($PSVersionTable.PSEdition -eq 'Desktop' -or $IsWindows)) {
    # Runs the real command in a separate Windows PowerShell with its own ProgramData. Only on the build server.
    BeforeEach {
        $folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $share = Join-Path $folder 'share'; $log = Join-Path $folder 'log'; $data = Join-Path $folder 'data'
        foreach ($path in $share, $log, $data) { $null = New-Item -ItemType Directory $path }
        # The rights of the real ProgramData: users may create files and folders in it, and nothing more.
        $null = & "$env:SystemRoot\System32\icacls.exe" $data /inheritance:r /grant '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' '*S-1-3-0:(OI)(CI)(IO)F' '*S-1-5-32-545:(OI)(CI)RX' '*S-1-5-32-545:(CI)(WD,AD,WEA,WA)' /q
        [IO.File]::WriteAllText((Join-Path $share 'bootstrap.ps1'), 'param($SharePath, $LogPath, $ManifestHash) [IO.File]::WriteAllText("$LogPath\started.txt", "$SharePath|$ManifestHash")')
        $hash = (Get-FileHash (Join-Path $share 'bootstrap.ps1')).Hash
        $modulePath = $env:PSModulePath
        function Invoke-Stub([string] $BootstrapHash = $hash) {
            $lines = Get-Content (Join-Path $script:ClientRoot 'Gpo/TaskStub.ps1') | Where-Object { $_ -notmatch '^\s*#' }
            $command = ($lines -join '').Replace('__SHARE__', $share).Replace('__LOG__', $log).Replace('__BOOTSTRAPHASH__', $BootstrapHash).Replace('__MANIFESTHASH__', 'B' * 64)
            $info = New-Object Diagnostics.ProcessStartInfo("$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe", "-NoProfile -NonInteractive -ExecutionPolicy Bypass -Command `"$command`"")
            $info.UseShellExecute = $false; $info.EnvironmentVariables['ProgramData'] = $data; $info.EnvironmentVariables['PSModulePath'] = $modulePath
            $process = [Diagnostics.Process]::Start($info); $process.WaitForExit(); $process.ExitCode
        }
    }

    It 'locks its folder, checks the bootstrap and starts it' {
        Invoke-Stub | Should -Be 0
        Get-Content "$log\started.txt" | Should -Be "$share|$('B' * 64)"
        $acl = (Get-Acl "$data\YellowSpring\OfficeMigrator").Sddl
        $acl | Should -Match '^O:(SY|BA)'
        $acl | Should -Match 'D:PAI?'
        ([regex]::Matches($acl, '\(A;')).Count | Should -Be 2
        Invoke-Stub | Should -Be 0
    }

    It 'does not depend on the module path of the machine' {
        # Some software overwrites this variable, and PowerShell 7 passes on its own.
        $modulePath = Join-Path $folder 'modules'
        $null = New-Item -ItemType Directory "$modulePath\Microsoft.PowerShell.Utility"
        [IO.File]::WriteAllText("$modulePath\Microsoft.PowerShell.Utility\Microsoft.PowerShell.Utility.psm1", "[IO.File]::WriteAllText('$log\planted.txt', 'x')")
        Invoke-Stub | Should -Be 0
        Test-Path "$log\started.txt" | Should -BeTrue
        Test-Path "$log\planted.txt" | Should -BeFalse
    }

    It 'does not start a bootstrap that was changed' {
        Invoke-Stub -BootstrapHash ('A' * 64) | Should -Be 1
        Test-Path "$log\started.txt" | Should -BeFalse
        (Get-Content "$log\$env:COMPUTERNAME.start.json" -Raw | ConvertFrom-Json).message | Should -Match 'hoort niet bij deze GPO'
        Get-ChildItem "$data\YellowSpring\OfficeMigrator" -Filter *.ps1 | Should -BeNullOrEmpty
    }

    It 'is quiet when the share is out of reach' {
        Remove-Item $share -Recurse
        Invoke-Stub | Should -Be 0
        Get-ChildItem $log | Should -BeNullOrEmpty
    }

    It 'refuses an existing folder that others have rights on' {
        $folder = "$data\YellowSpring\OfficeMigrator"
        $null = New-Item -ItemType Directory $folder -Force
        $null = & "$env:SystemRoot\System32\icacls.exe" $folder /grant '*S-1-5-32-545:(OI)(CI)M' /q
        Invoke-Stub | Should -Be 1
        (Get-Content "$log\$env:COMPUTERNAME.start.json" -Raw | ConvertFrom-Json).message | Should -Match 'afwijkende rechten'
        Test-Path "$log\started.txt" | Should -BeFalse
    }

    It 'refuses when users may rename the folder above it: <Rights>' -ForEach @(@{ Rights = '(OI)(CI)M' }, @{ Rights = '(DC)' }, @{ Rights = '(WDAC)' }) {
        $null = New-Item -ItemType Directory "$data\YellowSpring"
        $null = & "$env:SystemRoot\System32\icacls.exe" "$data\YellowSpring" /grant "*S-1-5-32-545:$Rights" /q
        $LASTEXITCODE | Should -Be 0
        Invoke-Stub | Should -Be 1
        (Get-Content "$log\$env:COMPUTERNAME.start.json" -Raw | ConvertFrom-Json).message | Should -Match 'wijzigen of hernoemen'
        Test-Path "$data\YellowSpring\OfficeMigrator" | Should -BeFalse
        Test-Path "$log\started.txt" | Should -BeFalse
    }
}
