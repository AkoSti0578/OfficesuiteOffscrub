# The scripts an administrator runs: GPO and share. Every command that touches a domain or server is a stand-in.

BeforeAll {
    . (Join-Path $PSScriptRoot 'TestMachine.ps1')
    $script:gpoScripts = Join-Path $script:ClientRoot 'Gpo'
    $script:names = 'Import-GPO', 'Get-GPO', 'Get-GPOReport', 'Set-GPPermission', 'New-GPLink', 'Get-GPInheritance', 'Remove-GPO', 'Get-GPPermission'

    # Functions win from cmdlets. $global:Domain is the simulated domain; $global:Calls lists every change.
    function global:Get-GPO { param($Name, $Domain, $ErrorAction) $global:Domain.Gpos[$Name] }
    function global:Get-GPOReport { param($Name, $Domain, $ReportType) $global:Domain.Gpos[$Name].Report }
    function global:Import-GPO {
        param($BackupId, $Path, $TargetName, $Domain, [switch] $CreateIfNeeded)
        $global:Calls.Add("import $TargetName $BackupId")
        $global:Domain.Gpos[$TargetName] = [pscustomobject]@{ DisplayName = $TargetName; GpoStatus = 'AllSettingsEnabled'; Report = $global:Domain.ImportedReport }
        $global:Domain.Gpos[$TargetName]
    }
    function global:Set-GPPermission { param($Name, $Domain, $TargetName, $TargetType, $PermissionLevel, [switch] $Replace) $global:Calls.Add("permission $TargetName $PermissionLevel") }
    function global:Get-GPPermission { param($Name, $Domain, [switch] $All) $global:Domain.Apply | ForEach-Object { [pscustomobject]@{ Permission = 'GpoApply'; Trustee = [pscustomobject]@{ Name = $_.Name; Sid = [pscustomobject]@{ Value = $_.Sid } } } } }
    function global:Get-GPInheritance { param($Target, $Domain) if ($Target -notin $global:Domain.Ous) { throw 'niet gevonden' }; [pscustomobject]@{ GpoLinks = @($global:Domain.Links | Where-Object { $_.Target -eq $Target }) } }
    function global:New-GPLink { param($Name, $Domain, $Target, $LinkEnabled) $global:Calls.Add("link $Name $Target"); $global:Domain.Links += [pscustomobject]@{ DisplayName = $Name; Target = $Target } }
    function global:Remove-GPO { param($Name, $Domain) $global:Calls.Add("remove $Name"); $global:Domain.Gpos.Remove($Name) }
}

AfterAll { foreach ($name in $script:names) { Remove-Item "function:\$name" -ErrorAction SilentlyContinue } }

Describe 'GPO scripts' {
    BeforeEach {
        $folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $share = Join-Path $folder 'share'
        $id = '{11111111-2222-3333-4444-555555555555}'
        $null = New-Item -ItemType Directory $share, (Join-Path $folder "2_GPO/Backup/$id")
        Copy-Item (Join-Path $script:gpoScripts '*.ps1') (Join-Path $folder '2_GPO')
        [IO.File]::WriteAllText((Join-Path $folder "2_GPO/Backup/$id/Backup.xml"), '<x/>')
        foreach ($name in 'bootstrap.ps1', 'manifest.json') { [IO.File]::WriteAllText((Join-Path $share $name), $name) }
        $settings = [ordered]@{
            customer = 'Bakkerij Jansen & Zoön'; mode = 'pilot'; domain = 'bakkerij.local'; gpoName = 'YS Office'; backupId = $id; taskName = 'YS Office Migrator - start'
            bootstrapHash = (Get-FileHash (Join-Path $share 'bootstrap.ps1')).Hash; manifestHash = (Get-FileHash (Join-Path $share 'manifest.json')).Hash
            share = $share; filterGroup = 'GG_Pilot'; targetOu = $null
        }
        function Save-Settings { [IO.File]::WriteAllText((Join-Path $folder '2_GPO/gpo-settings.json'), ($settings | ConvertTo-Json)) }
        Save-Settings
        $ours = "<GPO><Computer><ExtensionData><Task name='$($settings.taskName)' args='$($settings.bootstrapHash) $($settings.manifestHash)'/></ExtensionData></Computer><User/><LinksTo><SOMPath>bakkerij.local/Pilot</SOMPath></LinksTo></GPO>"
        $global:Calls = New-Object Collections.Generic.List[string]
        $global:Domain = @{ Gpos = @{}; Ous = @('OU=Pilot,DC=bakkerij,DC=local'); Links = @(); ImportedReport = $ours; Apply = @(@{ Name = 'Authenticated Users'; Sid = 'S-1-5-11' }) }
        $deploy = Join-Path $folder '2_GPO/Deploy-YSOfficeGpo.ps1'
        $remove = Join-Path $folder '2_GPO/Remove-YSOfficeGpo.ps1'
    }

    It 'imports, filters, keeps read access for everybody and does not link' {
        & $deploy *> $null
        $global:Calls[0] | Should -Be "import YS Office $id"
        $global:Calls | Should -Contain 'permission GG_Pilot GpoApply'
        @($global:Calls -match 'GpoRead$').Count | Should -Be 1
        @($global:Calls -match '^link').Count | Should -Be 0
        $global:Domain.Gpos['YS Office'].GpoStatus | Should -Be 'UserSettingsDisabled'
    } -Skip:(-not ($PSVersionTable.PSEdition -eq 'Desktop' -or $IsWindows))

    It 'does not touch the filter without a group' {
        $settings.filterGroup = $null; Save-Settings
        & $deploy *> $null
        $global:Calls | Should -Be "import YS Office $id"
    }

    It 'widens the filter of an earlier pilot when the package has no group' {
        $settings.filterGroup = $null; Save-Settings
        $global:Domain.Gpos['YS Office'] = [pscustomobject]@{ DisplayName = 'YS Office'; GpoStatus = ''; Report = $ours }
        $global:Domain.Apply = @(@{ Name = 'GG_Pilot'; Sid = 'S-1-5-21-1-2-3-1200' })
        $output = & $deploy -Force 6>&1 | Out-String
        $output | Should -Match 'alleen voor: GG_Pilot'
        @($global:Calls -match '^permission .* GpoApply$').Count | Should -Be 1
    } -Skip:(-not ($PSVersionTable.PSEdition -eq 'Desktop' -or $IsWindows))

    It 'names other groups that still apply the GPO' {
        $global:Domain.Apply = @(@{ Name = 'GG_Pilot'; Sid = 'S-1-5-21-1-2-3-1200' }, @{ Name = 'GG_Oud'; Sid = 'S-1-5-21-1-2-3-1201' })
        $output = & $deploy 3>&1 6>$null | Out-String
        $output | Should -Match 'GG_Oud'
        $output | Should -Not -Match 'GG_Pilot'
    } -Skip:(-not ($PSVersionTable.PSEdition -eq 'Desktop' -or $IsWindows))

    It 'does not replace its own GPO when somebody added other settings' {
        $global:Domain.Gpos['YS Office'] = [pscustomobject]@{ DisplayName = 'YS Office'; Report = $ours.Replace('</Computer>', '<ExtensionData><Other/></ExtensionData></Computer>') }
        { & $deploy *> $null } | Should -Throw '*andere instellingen*'
        $global:Calls | Should -BeNullOrEmpty
    }

    It 'changes nothing with -WhatIf, also with a link' {
        & $deploy -LinkTo 'OU=Pilot,DC=bakkerij,DC=local' -WhatIf *> $null
        $global:Calls | Should -BeNullOrEmpty
        $global:Domain.Gpos['YS Office'] = [pscustomobject]@{ DisplayName = 'YS Office'; Report = $ours }
        & $remove -WhatIf *> $null
        $global:Calls | Should -BeNullOrEmpty
    }

    It 'links once, also when it runs again' {
        $settings.filterGroup = $null; Save-Settings
        & $deploy -LinkTo 'OU=Pilot,DC=bakkerij,DC=local' -Force *> $null
        & $deploy -LinkTo 'OU=Pilot,DC=bakkerij,DC=local' -Force *> $null
        @($global:Calls -match '^link').Count | Should -Be 1
        @($global:Calls -match '^import').Count | Should -Be 2
    }

    It 'refuses to link to <Target>' -ForEach @(
        @{ Target = 'DC=bakkerij,DC=local'; Message = '*hele domein*' }, @{ Target = 'OU=X,DC=ander,DC=local'; Message = '*niet in het domein*' }
        @{ Target = 'OU=Bestaatniet,DC=bakkerij,DC=local'; Message = '*niet gevonden*' }, @{ Target = 'CN=Computers,DC=bakkerij,DC=local'; Message = '*Geef een OU op*' }
    ) {
        { & $deploy -LinkTo $Target -Force *> $null } | Should -Throw $Message
        $global:Calls | Should -BeNullOrEmpty
    }

    It 'refuses when another package is on the share' {
        [IO.File]::WriteAllText((Join-Path $share 'manifest.json'), 'nieuwer')
        { & $deploy *> $null } | Should -Throw '*ander pakket*'
        $global:Calls | Should -BeNullOrEmpty
    }

    It 'never overwrites somebody else''s GPO' {
        $global:Domain.Gpos['YS Office'] = [pscustomobject]@{ DisplayName = 'YS Office'; Report = '<GPO><Computer><ExtensionData><Other/></ExtensionData></Computer><User/></GPO>' }
        { & $deploy *> $null } | Should -Throw '*andere instellingen*'
        { & $remove -Force *> $null } | Should -Throw '*andere GPO*'
        $global:Calls | Should -BeNullOrEmpty
    }

    It 'may fill an existing empty GPO' {
        $settings.filterGroup = $null; Save-Settings
        $global:Domain.Gpos['YS Office'] = [pscustomobject]@{ DisplayName = 'YS Office'; GpoStatus = ''; Report = '<GPO><Computer><Enabled>true</Enabled></Computer><User><Enabled>true</Enabled></User></GPO>' }
        & $deploy *> $null
        $global:Calls | Should -Be "import YS Office $id"
    }

    It 'says so when the task did not arrive in the GPO, and does not link it' {
        $settings.filterGroup = $null; Save-Settings
        $global:Domain.ImportedReport = '<GPO><Computer/><User/></GPO>'
        { & $deploy -LinkTo 'OU=Pilot,DC=bakkerij,DC=local' -Force *> $null } | Should -Throw '*staat er niet in*'
        @($global:Calls -match '^link').Count | Should -Be 0
    }

    It 'removes only its own GPO, and twice is no problem' {
        $global:Domain.Gpos['YS Office'] = [pscustomobject]@{ DisplayName = 'YS Office'; Report = $ours }
        & $remove -Force *> $null
        & $remove -Force *> $null
        $global:Calls | Should -Be 'remove YS Office'
    }
}

Describe 'Folders of the share' {
    BeforeAll {
        $ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $script:ClientRoot 'Setup/New-YSOfficeShare.ps1'), [ref]$null, [ref]$null)
        foreach ($definition in $ast.FindAll({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] }, $false)) { . ([scriptblock]::Create($definition.Extent.Text)) }
        $known = 'manifest.json', 'bootstrap.ps1', 'client', 'ODT'
    }

    It 'accepts <Name>' -ForEach @(
        @{ Name = 'a folder that does not exist yet'; Items = $null }, @{ Name = 'an empty folder'; Items = @() }
        @{ Name = 'an earlier package'; Items = 'manifest.json', 'client/', 'ODT/' }
    ) {
        $folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        if ($null -ne $Items) { $null = New-Item -ItemType Directory $folder; foreach ($item in $Items) { $null = New-Item (Join-Path $folder $item) -ItemType $(if ($item.EndsWith('/')) { 'Directory' } else { 'File' }) } }
        { Assert-OwnFolder -Folder $folder -Purpose 'het pakket' -Known $known } | Should -Not -Throw
    }

    It 'refuses a folder with files of somebody else' {
        $folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory $folder, (Join-Path $folder 'Boekhouding'), (Join-Path $folder 'client')
        { Assert-OwnFolder -Folder $folder -Purpose 'het pakket' -Known $known } | Should -Throw '*Boekhouding*niets gewijzigd*'
    }

    It 'accepts status files in the log folder, and nothing else' {
        $folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory $folder
        [IO.File]::WriteAllText((Join-Path $folder 'PC-01.json'), 'x')
        { Assert-OwnFolder -Folder $folder -Purpose 'de log' -Pattern '\.json$' } | Should -Not -Throw
        [IO.File]::WriteAllText((Join-Path $folder 'IIS.log'), 'x')
        { Assert-OwnFolder -Folder $folder -Purpose 'de log' -Pattern '\.json$' } | Should -Throw '*IIS.log*'
    }

    It 'checks the folders before it changes anything' {
        $text = [IO.File]::ReadAllText((Join-Path $script:ClientRoot 'Setup/New-YSOfficeShare.ps1'))
        $check = $text.LastIndexOf('Assert-OwnFolder -Folder')
        foreach ($change in '$null = New-SmbShare', 'Set-FolderRight -Folder $packageFolder', 'robocopy.exe" $source') { $text.IndexOf($change) | Should -BeGreaterThan $check }
    }
}

Describe 'Rights on the share' -Skip:(-not ($PSVersionTable.PSEdition -eq 'Desktop' -or $IsWindows)) {
    # The real function from the script, on a real NTFS folder of the build server.
    BeforeAll {
        $ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $script:ClientRoot 'Setup/New-YSOfficeShare.ps1'), [ref]$null, [ref]$null)
        foreach ($definition in $ast.FindAll({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] }, $false)) { . ([scriptblock]::Create($definition.Extent.Text)) }
        $script:admins = New-Object Security.Principal.SecurityIdentifier 'S-1-5-21-1-2-3-1105'
        $script:computers = New-Object Security.Principal.SecurityIdentifier 'S-1-5-21-1-2-3-515'
        function Get-Rights([string] $Path, [string] $Sid) {
            $total = 0
            foreach ($rule in (Get-Acl -LiteralPath $Path).GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])) { if ($rule.IdentityReference.Value -eq $Sid -and $rule.PropagationFlags -notmatch 'InheritOnly') { $total = $total -bor [int]$rule.FileSystemRights } }
            [Security.AccessControl.FileSystemRights]$total
        }
    }

    It 'computers read the package and cannot change it' {
        $folder = Join-Path $TestDrive 'package'; $null = New-Item -ItemType Directory $folder
        Set-Acl -LiteralPath $folder -AclObject (Get-FolderSecurity -Kind Package -Admins $script:admins -Computers $script:computers)
        [IO.File]::WriteAllText("$folder\file.txt", 'x')
        foreach ($path in $folder, "$folder\file.txt") {
            $rights = Get-Rights $path 'S-1-5-21-1-2-3-515'
            $rights -band [Security.AccessControl.FileSystemRights]::Read | Should -Be ([Security.AccessControl.FileSystemRights]::Read)
            $rights -band [Security.AccessControl.FileSystemRights]'Write, Delete, DeleteSubdirectoriesAndFiles, ChangePermissions, TakeOwnership' | Should -Be 0
        }
        Get-BroadWriter $folder | Should -BeNullOrEmpty
        (Get-Acl $folder).AreAccessRulesProtected | Should -BeTrue
    }

    It 'computers create their own log file and cannot read or list others' {
        $folder = Join-Path $TestDrive 'log'; $null = New-Item -ItemType Directory $folder
        Set-Acl -LiteralPath $folder -AclObject (Get-FolderSecurity -Kind Log -Admins $script:admins -Computers $script:computers)
        $rights = Get-Rights $folder 'S-1-5-21-1-2-3-515'
        $rights -band [Security.AccessControl.FileSystemRights]::CreateFiles | Should -Be ([Security.AccessControl.FileSystemRights]::CreateFiles)
        # On a folder ReadData means: list its files.
        $rights -band [Security.AccessControl.FileSystemRights]'ReadData, Delete, DeleteSubdirectoriesAndFiles, ChangePermissions, TakeOwnership' | Should -Be 0
        [IO.File]::WriteAllText("$folder\other.json", 'x')
        Get-Rights "$folder\other.json" 'S-1-5-21-1-2-3-515' | Should -Be 0
        # The creator (here the build account or its Administrators group) got rights on its own file only.
        $owner = (Get-Acl "$folder\other.json").GetOwner([Security.Principal.SecurityIdentifier]).Value
        Get-Rights "$folder\other.json" $owner | Should -Not -Be 0
    }

    It 'warns about folders where every user can write' {
        $folder = Join-Path $TestDrive 'open'; $null = New-Item -ItemType Directory $folder
        $null = & "$env:SystemRoot\System32\icacls.exe" $folder /grant '*S-1-5-11:(OI)(CI)M' /q
        @(Get-BroadWriter $folder).Count | Should -Be 1
    }

    It 'reads network paths' {
        $parts = Split-Unc '\\fs01\Uitrol$\Office\Pakket'
        $parts.Server, $parts.Share, $parts.Sub | Should -Be 'fs01', 'Uitrol$', 'Office\Pakket'
        (Split-Unc '\\fs01\Office$').Sub | Should -Be ''
    }
}
