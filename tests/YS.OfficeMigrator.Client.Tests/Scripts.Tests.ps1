# Rules every script that leaves this repository has to follow, and a real (read-only) run on Windows.

BeforeDiscovery {
    $root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
    $files = @(Get-ChildItem (@('src/YS.OfficeMigrator.Client', 'src/YS.OfficeMigrator.App/Tools', 'installer', 'tools') | ForEach-Object { Join-Path $root $_ }) -Recurse -Include *.ps1, *.psm1 | ForEach-Object { @{ Name = $_.FullName.Substring($root.Length + 1); Path = $_.FullName } })
}

BeforeAll { . (Join-Path $PSScriptRoot 'TestMachine.ps1') }

Describe '<Name>' -ForEach $files {
    It 'is UTF-8 with a byte order mark' {
        $bytes = [IO.File]::ReadAllBytes($Path)
        $bytes[0..2] | Should -Be 0xEF, 0xBB, 0xBF
        # Strict decoding: throws on anything that is not UTF-8.
        { [Text.UTF8Encoding]::new($false, $true).GetString($bytes) } | Should -Not -Throw
    }

    It 'has no syntax errors' {
        $errors = $null
        $null = [Management.Automation.Language.Parser]::ParseFile($Path, [ref]$null, [ref]$errors)
        $errors | Should -BeNullOrEmpty
    }

    # The scripts in installer/ only run on the build agent.
    It 'does nothing that security software distrusts' -Skip:($Name -like 'installer*') {
        $text = [IO.File]::ReadAllText($Path)
        $text | Should -Not -Match 'EncodedCommand|Invoke-Expression|\biex\b|FromBase64String|DownloadString'
    }

    It 'uses nothing that Windows PowerShell 5.1 does not have' {
        $tokens = $null; $errors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
        $kinds = @($tokens | ForEach-Object { [string]$_.Kind })
        foreach ($kind in 'QuestionQuestion', 'QuestionQuestionEquals', 'QuestionDot', 'QuestionLBracket', 'AndAnd', 'OrOr') { $kinds | Should -Not -Contain $kind }
        $ast.FindAll({ param($node) $node.GetType().Name -eq 'TernaryExpressionAst' }, $true) | Should -BeNullOrEmpty
        # Empty there when the script is started with -File.
        [string]$ast.ParamBlock | Should -Not -Match 'PSScriptRoot'
    }
}

Describe 'Constants' {
    It 'the dialog and the client agree about the exit codes' {
        $dialog = [IO.File]::ReadAllText((Join-Path $script:ClientRoot 'Share/client/Show-YSDialog.ps1'))
        Import-Module (Join-Path $script:ClientRoot 'Share/client/YSOfficeMigrator.psm1') -Force
        $codes = InModuleScope YSOfficeMigrator { $script:DialogCode }
        $dialog | Should -Match "$($codes.start) start, $($codes.postpone) postpone, $($codes.timeout) countdown finished, $($codes.noAnswer) no answer"
    }
}

Describe 'On a real Windows machine' -Skip:(-not ($PSVersionTable.PSEdition -eq 'Desktop' -or $IsWindows)) {
    BeforeAll { Import-Module (Join-Path $script:ClientRoot 'Share/client/YSOfficeMigrator.psm1') -Force }

    It 'the complete client runs with -DryRun and changes nothing' {
        $package = New-TestPackage -Folder (Join-Path $TestDrive 'dry')
        # A build server is a Windows Server; allow it, so that the run goes through all phases.
        $output = & "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File (Join-Path $package.Package 'client\Start-YSMigration.ps1') -DryRun 2>&1 | Out-String
        Write-Host $output
        $LASTEXITCODE | Should -Be 0
        foreach ($phase in 1, 2, 9) { $output | Should -Match "$phase\. " }
        $output | Should -Match 'Er is niets gewijzigd'
        Get-ChildItem $package.Log | Should -BeNullOrEmpty
        Get-ScheduledTask -TaskPath '\YellowSpring\' -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
    }

    It 'reads this machine without errors' {
        $package = New-TestPackage -Folder (Join-Path $TestDrive 'read')
        InModuleScope YSOfficeMigrator -Parameters @{ p = $package } {
            $null = New-YSContext -Root $p.Root -PackagePath $p.Package -ManifestHash $p.ManifestHash -DryRun
            (Get-YSOperatingSystem).productType | Should -BeIn 'workstation', 'server'
            [int](Get-YSOperatingSystem).build | Should -BeGreaterThan 14000
            Get-YSBootTime | Should -BeLessThan ([DateTime]::UtcNow)
            Get-YSFreeSpaceGB | Should -BeGreaterThan 0
            Test-YSOnBattery | Should -BeOfType [bool]
            Test-YSInstallerBusy | Should -BeOfType [bool]
            Test-YSPendingReboot | Should -BeOfType [bool]
            Test-YSVBScript | Should -BeTrue
            Get-YSSystemLanguage | Should -Match '^[a-z]{2,3}(-[a-z]+)+$'
            @(Get-YSUninstallEntry).Count | Should -BeGreaterThan 10
            { Get-YSInventory } | Should -Not -Throw
            { Get-YSSignedInUser } | Should -Not -Throw
            Test-YSMicrosoftSignature "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" | Should -BeTrue
            Test-YSMicrosoftSignature (Join-Path $p.Package 'ODT\setup.exe') | Should -BeFalse
        }
    }

    It 'collects output and exit codes, and stops programs that hang' {
        $package = New-TestPackage -Folder (Join-Path $TestDrive 'run')
        InModuleScope YSOfficeMigrator -Parameters @{ p = $package } {
            $null = New-YSContext -Root $p.Root -PackagePath $p.Package -ManifestHash $p.ManifestHash
            $result = Invoke-YSProcess -FilePath "$env:SystemRoot\System32\cmd.exe" -Arguments '/c echo hallo & exit 7'
            $result.ExitCode | Should -Be 7
            $result.Output | Should -Match 'hallo'
            $script:Context.DryRun = $true
            { Invoke-YSProcess -FilePath "$env:SystemRoot\System32\cmd.exe" } | Should -Throw '*Dry-run*'
        }
    }

    It 'draws every window: <Mode>' -ForEach @(@{ Mode = 'Prompt' }, @{ Mode = 'Final' }, @{ Mode = 'Restart' }, @{ Mode = 'Progress' }) {
        $folder = Join-Path $TestDrive "dialog-$Mode"
        $null = New-Item -ItemType Directory $folder
        Copy-Item (Join-Path $script:ClientRoot 'Share/client/Show-YSDialog.ps1') $folder
        @{ mode = $Mode; customer = 'Bakkerij Jansen & Zoön'; company = 'Yellow Spring'; slogan = 'ICT kan slimmer. Het kan.'; title = 'Office wordt vernieuwd'; text = 'Sla uw werk op.'; support = 'Bel 020-1234567'; processes = @('winword'); apps = @(@{ process = 'winword'; name = 'Word' })
            canPostpone = $true; left = 2; countsDeferrals = $true; countdownMinutes = 15; deadline = '2027-01-25T17:00:00'; resumes = $true; message = 'Bezig'; finished = $false; updatedUtc = '2027-01-11T10:00:00Z' } |
            ConvertTo-Json -Depth 4 | Set-Content (Join-Path $folder 'dialog.json') -Encoding UTF8
        & "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -STA -ExecutionPolicy Bypass -File (Join-Path $folder 'Show-YSDialog.ps1') -Mode $Mode -SelfTest
        $LASTEXITCODE | Should -Be 10
    }
}
