<#
.SYNOPSIS
    Maakt de share en de logshare voor de Office-migratie, zet de rechten en kopieert het pakket.
.DESCRIPTION
    Voer dit uit op de fileserver, als administrator, vanuit de map 3_Setup van het pakket. Het script is te herhalen:
    na een ververst pakket voert u het opnieuw uit. Bestaande shares behouden hun sharerechten. Staan er in een map al
    andere bestanden, dan stopt het script zonder iets te wijzigen.

    Rechten op de pakketmap: computers lezen, alleen de beheergroep schrijft.
    Rechten op de logmap: elke computer maakt zijn eigen bestand en kan de bestanden van andere computers niet lezen.
.PARAMETER LocalPath
    Lokale map voor de share met het pakket. Wordt gevraagd als de share nog niet bestaat.
.PARAMETER LogLocalPath
    Lokale map voor de logshare. Standaard naast LocalPath.
.PARAMETER IgnoreServerName
    Slaat de controle op de servernaam over. Nodig bij DFS of een alias; het DFS-doel maakt u dan zelf aan.
.EXAMPLE
    .\New-YSOfficeShare.ps1 -WhatIf
.EXAMPLE
    .\New-YSOfficeShare.ps1 -LocalPath 'D:\OfficeMigratie'
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string] $LocalPath,
    [string] $LogLocalPath,
    [switch] $IgnoreServerName
)

$ErrorActionPreference = 'Stop'
$settings = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'share-settings.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$source = Join-Path (Split-Path $PSScriptRoot -Parent) '1_Share'

function Write-Step([string] $Text) { Write-Host "  - $Text" }

#region Names and accounts

function Split-Unc([string] $Path) {
    $parts = $Path.TrimStart('\').Split('\')
    if ($parts.Count -lt 2) { throw "$Path is geen volledig netwerkpad." }
    [pscustomobject]@{ Path = $Path; Server = $parts[0]; Share = $parts[1]; Sub = (@($parts | Select-Object -Skip 2) -join '\') }
}

function Get-DomainSid {
    # Via the domain itself: the names of built-in groups depend on the language of the domain controllers.
    $domain = [DirectoryServices.ActiveDirectory.Domain]::GetComputerDomain()
    if ($domain.Name -ne $settings.domain) { throw "Deze server hoort bij $($domain.Name), maar het pakket is gemaakt voor $($settings.domain)." }
    (New-Object Security.Principal.SecurityIdentifier($domain.GetDirectoryEntry().objectSid.Value, 0)).Value
}

function Resolve-Group([string] $Name, [string] $DomainSid) {
    try { return (New-Object Security.Principal.NTAccount($Name)).Translate([Security.Principal.SecurityIdentifier]) }
    catch {
        if ($Name -match '(^|\\)Domain Admins$') { return New-Object Security.Principal.SecurityIdentifier("$DomainSid-512") }
        throw "De beheergroep '$Name' bestaat niet in dit domein. Controleer de naam in de app bij Share en GPO."
    }
}

function Get-ForeignItem([string] $Folder, [string[]] $Known, [string] $Pattern) {
    # Files and folders that have nothing to do with this tool. Their rights and contents are none of our business.
    if (-not (Test-Path -LiteralPath $Folder)) { return }
    @(Get-ChildItem -LiteralPath $Folder -Force | Where-Object { $Known -notcontains $_.Name -and -not ($Pattern -and -not $_.PSIsContainer -and $_.Name -match $Pattern) } | ForEach-Object { $_.Name })
}

function Assert-OwnFolder([string] $Folder, [string] $Purpose, [string[]] $Known = @(), [string] $Pattern) {
    $foreign = @(Get-ForeignItem -Folder $Folder -Known $Known -Pattern $Pattern)
    if ($foreign.Count -eq 0) { return }
    $some = ($foreign | Select-Object -First 5) -join ', '
    throw "In $Folder staan $($foreign.Count) andere bestanden of mappen ($some). Dit script zet nieuwe rechten op de map voor $Purpose en mag daarom alleen een eigen map gebruiken. Er is niets gewijzigd. Kies een lege map, of pas het pad in de app aan naar een submap."
}

function Get-AccountName([Security.Principal.SecurityIdentifier] $Sid) { $Sid.Translate([Security.Principal.NTAccount]).Value }

#endregion

#region Rights

function Get-FolderSecurity([ValidateSet('Package', 'Log')] [string] $Kind, [Security.Principal.SecurityIdentifier] $Admins, [Security.Principal.SecurityIdentifier] $Computers) {
    $system = New-Object Security.Principal.SecurityIdentifier 'S-1-5-18'
    $administrators = New-Object Security.Principal.SecurityIdentifier 'S-1-5-32-544'
    $creatorOwner = New-Object Security.Principal.SecurityIdentifier 'S-1-3-0'
    $security = New-Object Security.AccessControl.DirectorySecurity
    $security.SetAccessRuleProtection($true, $false)
    $security.SetOwner($administrators)
    $add = {
        param($sid, $rights, $inherit = 'ContainerInherit, ObjectInherit', $propagate = 'None')
        $security.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule($sid, $rights, $inherit, $propagate, 'Allow')))
    }
    & $add $system 'FullControl'
    & $add $administrators 'FullControl'
    & $add $Admins 'Modify, Synchronize'
    if ($Kind -eq 'Package') { & $add $Computers 'ReadAndExecute, Synchronize' }
    else {
        # Create a file, but not list the folder or read what others wrote.
        & $add $Computers 'CreateFiles, ReadAttributes, ReadExtendedAttributes, Traverse, ReadPermissions, Synchronize' 'None'
        & $add $creatorOwner 'Modify, Synchronize' 'ObjectInherit' 'InheritOnly'
    }
    $security
}

function Get-BroadWriter([string] $Folder) {
    # Groups that contain ordinary users and may change something in this folder.
    $broad = '^(S-1-1-0|S-1-5-11|S-1-5-4|S-1-5-2|S-1-5-32-545|S-1-5-32-546|S-1-5-21-.+-51[34])$'
    $write = [Security.AccessControl.FileSystemRights]'CreateFiles, AppendData, Delete, DeleteSubdirectoriesAndFiles, ChangePermissions, TakeOwnership'
    $rules = (Get-Acl -LiteralPath $Folder).GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])
    @($rules | Where-Object { $_.AccessControlType -eq 'Allow' -and $_.IdentityReference.Value -match $broad -and ($_.FileSystemRights -band $write) } |
            ForEach-Object { try { Get-AccountName $_.IdentityReference } catch { $_.IdentityReference.Value } } | Sort-Object -Unique)
}

function Set-FolderRight {
    [CmdletBinding(SupportsShouldProcess)]
    param([string] $Folder, [string] $Kind)
    $wanted = Get-FolderSecurity -Kind $Kind -Admins $adminSid -Computers $computersSid
    if ((Test-Path -LiteralPath $Folder) -and (Get-Acl -LiteralPath $Folder).GetSecurityDescriptorSddlForm('Access') -eq $wanted.GetSecurityDescriptorSddlForm('Access')) {
        Write-Step "Rechten op $Folder zijn al goed."
        return
    }
    if (-not $PSCmdlet.ShouldProcess($Folder, $(if ($Kind -eq 'Package') { 'Rechten zetten: computers lezen, beheergroep schrijft' } else { 'Rechten zetten: elke computer alleen zijn eigen bestand' }))) { return }
    if (-not (Test-Path -LiteralPath $Folder)) { $null = New-Item -ItemType Directory -Path $Folder }
    Set-Acl -LiteralPath $Folder -AclObject $wanted
    if ($Kind -eq 'Package') {
        # Rights set by hand on files deeper down would stay otherwise.
        foreach ($child in @(Get-ChildItem -LiteralPath $Folder -Force)) { $null = & "$env:SystemRoot\System32\icacls.exe" $child.FullName /reset /T /C /Q }
    }
    Write-Step "Rechten op $Folder gezet."
}

#endregion

#region Checks before anything changes

$identity = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $identity.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Start Windows PowerShell als administrator en voer het script opnieuw uit.' }

$manifestPath = Join-Path $source 'manifest.json'
if (-not (Test-Path -LiteralPath $manifestPath)) { throw "Het pakket ontbreekt: $manifestPath. Kopieer de hele map van het pakket naar deze server." }
if ((Get-FileHash -LiteralPath $manifestPath -Algorithm SHA256).Hash -ne $settings.manifestHash) { throw 'Het manifest hoort niet bij dit pakket. Kopieer de hele map opnieuw.' }
$manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json

$packageUnc = Split-Unc $settings.share
$logUnc = Split-Unc $settings.log
if (-not $IgnoreServerName) {
    $names = @($env:COMPUTERNAME, "$env:COMPUTERNAME.$($settings.domain)", [Net.Dns]::GetHostName())
    foreach ($unc in $packageUnc, $logUnc) {
        if ($names -notcontains $unc.Server) {
            throw "Het pad $($unc.Path) wijst naar $($unc.Server), maar dit is $env:COMPUTERNAME. Voer het script uit op de juiste server. Is het een alias of DFS-pad? Gebruik dan -IgnoreServerName."
        }
    }
}

$domainSid = Get-DomainSid
$computersSid = New-Object Security.Principal.SecurityIdentifier("$domainSid-515")
$adminSid = Resolve-Group -Name $settings.adminGroup -DomainSid $domainSid
$adminName = Get-AccountName $adminSid
$computersName = Get-AccountName $computersSid

$packageShare = Get-SmbShare -Name $packageUnc.Share -ErrorAction SilentlyContinue
$logShare = Get-SmbShare -Name $logUnc.Share -ErrorAction SilentlyContinue
if ($packageShare) { $LocalPath = $packageShare.Path }
elseif (-not $LocalPath) {
    $LocalPath = Read-Host "Lokale map voor de share $($packageUnc.Share), bijvoorbeeld D:\OfficeMigratie"
    if (-not $LocalPath) { throw 'Zonder lokale map kan het script niet verder.' }
}
if ($LocalPath -notmatch '^[A-Za-z]:\\.+') { throw "Geef een volledige lokale map op, bijvoorbeeld D:\OfficeMigratie. '$LocalPath' kan niet." }
if ($logShare) { $LogLocalPath = $logShare.Path }
elseif ($logUnc.Share -eq $packageUnc.Share) { $LogLocalPath = $LocalPath }
elseif (-not $LogLocalPath) { $LogLocalPath = $LocalPath.TrimEnd('\') + 'Log' }

$packageFolder = if ($packageUnc.Sub) { Join-Path $LocalPath $packageUnc.Sub } else { $LocalPath }
$logFolder = if ($logUnc.Sub) { Join-Path $LogLocalPath $logUnc.Sub } else { $LogLocalPath }

# Never take over a folder that holds anything else. New rights would lock people out of their own files.
$previous = $null
if (Test-Path -LiteralPath (Join-Path $packageFolder 'manifest.json')) {
    try { $previous = Get-Content -LiteralPath (Join-Path $packageFolder 'manifest.json') -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $previous = $null }
}
$ownNames = @('manifest.json', 'bootstrap.ps1', 'STOP', 'STOP.txt') + @(@($manifest.files) + @($previous.files) | Where-Object { $_ } | ForEach-Object { ([string]$_.path).Split('\')[0] }) | Select-Object -Unique
Assert-OwnFolder -Folder $packageFolder -Purpose 'het pakket' -Known $ownNames
Assert-OwnFolder -Folder $logFolder -Purpose 'de log' -Pattern '\.json$'
if ($packageUnc.Sub -and -not $packageShare) { Assert-OwnFolder -Folder $LocalPath -Purpose 'de share' -Known @($packageUnc.Sub.Split('\')[0], $logUnc.Sub.Split('\')[0]) }
if ($logUnc.Sub -and -not $logShare) { Assert-OwnFolder -Folder $LogLocalPath -Purpose 'de logshare' -Known @($packageUnc.Sub.Split('\')[0], $logUnc.Sub.Split('\')[0]) }

$size = ($manifest.files | Measure-Object -Property size -Sum).Sum
$drive = New-Object IO.DriveInfo($LocalPath.Substring(0, 1))
if ($drive.AvailableFreeSpace -lt $size * 1.1) { throw ('Te weinig ruimte op {0}: het pakket is {1:N1} GB en er is {2:N1} GB vrij.' -f $drive.Name, ($size / 1GB), ($drive.AvailableFreeSpace / 1GB)) }

#endregion

Write-Host ''
Write-Host "Shares voor de Office-migratie van $($settings.customer)"
Write-Step ("Pakket: {0} in {1} ({2} bestanden, {3:N1} GB)" -f $settings.share, $packageFolder, @($manifest.files).Count, ($size / 1GB))
Write-Step "Log:    $($settings.log) in $logFolder"
Write-Step "Schrijven in het pakket: alleen $adminName en de administrators van deze server"
Write-Step "Computers: $computersName leest het pakket en maakt eigen logbestanden"
Write-Host ''

foreach ($share in @(@{ Name = $packageUnc.Share; Path = $LocalPath; Existing = $packageShare }, @{ Name = $logUnc.Share; Path = $LogLocalPath; Existing = $logShare }) | Sort-Object { $_.Name } -Unique) {
    if ($share.Existing) {
        Write-Step "Share $($share.Name) bestaat al in $($share.Path); de sharerechten blijven zoals ze zijn."
        continue
    }
    if (-not $PSCmdlet.ShouldProcess($share.Name, "Share maken voor $($share.Path)")) { continue }
    if (-not (Test-Path -LiteralPath $share.Path)) {
        $null = New-Item -ItemType Directory -Path $share.Path
        # Nobody but administrators may use the folder until its real rights are set below.
        $null = & "$env:SystemRoot\System32\icacls.exe" $share.Path /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' /q
    }
    $access = @{ FullAccess = Get-AccountName (New-Object Security.Principal.SecurityIdentifier 'S-1-5-32-544') }
    # Rights on the share are the outer limit; the folder rights below decide who may do what.
    if ($share.Name -eq $logUnc.Share) { $access.ChangeAccess = @($adminName, $computersName) } else { $access.ChangeAccess = @($adminName); $access.ReadAccess = @($computersName) }
    $null = New-SmbShare -Name $share.Name -Path $share.Path -CachingMode None -FolderEnumerationMode AccessBased -Description "YS Office Migrator - $($settings.customer)" @access
    Write-Step "Share $($share.Name) gemaakt."
}

# A new share that only holds subfolders: computers must be able to walk through its root.
foreach ($root in @(@{ Folder = $LocalPath; Sub = $packageUnc.Sub; Existing = $packageShare }, @{ Folder = $LogLocalPath; Sub = $logUnc.Sub; Existing = $logShare })) {
    if ($root.Sub -and -not $root.Existing) { Set-FolderRight -Folder $root.Folder -Kind Package }
}
Set-FolderRight -Folder $packageFolder -Kind Package
Set-FolderRight -Folder $logFolder -Kind Log

if ($PSCmdlet.ShouldProcess($packageFolder, 'Pakket kopiëren')) {
    # /COPY:DT keeps the dates: Get Help stops working 90 days after its creation date.
    & "$env:SystemRoot\System32\robocopy.exe" $source $packageFolder /E /COPY:DT /DCOPY:T /R:2 /W:5 /NP /NFL /NDL /NJH /NJS
    if ($LASTEXITCODE -ge 8) { throw "Kopiëren is mislukt (robocopy gaf code $LASTEXITCODE)." }

    $keep = @{ 'manifest.json' = $true; 'bootstrap.ps1' = $true }
    foreach ($file in $manifest.files) {
        $keep[$file.path] = $true
        if ((Get-FileHash -LiteralPath (Join-Path $packageFolder $file.path) -Algorithm SHA256).Hash -ne $file.sha256) { throw "$($file.path) is niet goed gekopieerd. Voer het script opnieuw uit." }
    }
    Write-Step "Pakket gekopieerd; alle $(@($manifest.files).Count) controlegetallen kloppen."

    # Only what the previous manifest names. Anything else in this folder was put there by a person.
    $old = @($previous.files | Where-Object { $_ -and $_.path -and -not $keep.ContainsKey($_.path) -and $_.path -notmatch '(^|\\)\.\.(\\|$)|^\\|:' } |
            ForEach-Object { Join-Path $packageFolder $_.path } | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf })
    if ($old.Count -gt 0 -and $PSCmdlet.ShouldProcess($packageFolder, "$($old.Count) bestanden van een eerder pakket verwijderen")) {
        foreach ($path in $old) { Remove-Item -LiteralPath $path -Force }
        Write-Step "$($old.Count) bestanden van een eerder pakket verwijderd."
    }
}

if (-not $WhatIfPreference) {
    $folder = $packageFolder
    while ($folder -and $folder.Length -ge $LocalPath.TrimEnd('\').Length) {
        $writers = @(Get-BroadWriter $folder)
        if ($writers.Count -gt 0) { Write-Warning "$($writers -join ', ') kan schrijven in $folder. Wie dat kan, bepaalt wat er als SYSTEM op alle machines draait. Haal dit recht weg voordat u de GPO koppelt." }
        $folder = Split-Path $folder -Parent
    }
    foreach ($name in 'STOP', 'STOP.txt') {
        if (Test-Path -LiteralPath (Join-Path $packageFolder $name)) { Write-Warning "De noodrem staat aan: verwijder $name uit $packageFolder om te beginnen." }
    }
}

Write-Host ''
Write-Host $(if ($WhatIfPreference) { 'Er is niets gewijzigd (-WhatIf).' } else { 'Klaar. Ga verder met stap 2 in LEESMIJ.html: de GPO importeren.' })
