<#
.SYNOPSIS
    Maakt of vernieuwt de GPO voor de Office-migratie. Koppelt hem alleen als u een OU opgeeft en bevestigt.
.DESCRIPTION
    Leest gpo-settings.json en de map Backup naast dit script. Import-GPO regelt de versienummers en extensies.
    Het script is veilig te herhalen: na een ververst pakket voert u het gewoon opnieuw uit.
.PARAMETER LinkTo
    Distinguished name van de OU, bijvoorbeeld 'OU=Werkplekken,DC=bedrijf,DC=local'. Het hele domein wordt geweigerd.
.PARAMETER Force
    Koppelt zonder extra bevestiging. Bedoeld voor automatisering.
.EXAMPLE
    .\Deploy-YSOfficeGpo.ps1 -WhatIf
.EXAMPLE
    .\Deploy-YSOfficeGpo.ps1 -LinkTo 'OU=Pilot,DC=bedrijf,DC=local'
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string] $LinkTo,
    [switch] $Force
)

$ErrorActionPreference = 'Stop'
$settings = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'gpo-settings.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$backup = Join-Path $PSScriptRoot 'Backup'
$name = $settings.gpoName
$domain = $settings.domain

function Write-Step([string] $Text) { Write-Host "  - $Text" }

function Test-Hash([string] $Path, [string] $Expected) { (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash -eq $Expected }

function Test-OwnGpo([string] $Report) {
    # Import-GPO replaces every setting. Only allow that for an empty GPO or one this tool made.
    [xml] $xml = $Report
    $extensions = @($xml.GPO.Computer.ExtensionData) + @($xml.GPO.User.ExtensionData) | Where-Object { $_ }
    @($extensions).Count -eq 0 -or $Report.Contains($settings.taskName)
}

function Get-ComputerCount([string] $Ou) {
    try {
        $searcher = New-Object DirectoryServices.DirectorySearcher((New-Object DirectoryServices.DirectoryEntry("LDAP://$domain/$Ou")), '(objectCategory=computer)')
        $searcher.PageSize = 500
        @($searcher.FindAll()).Count
    }
    catch { $null }
}

#region Check everything before changing anything

if (-not (Get-Module GroupPolicy -ListAvailable) -and -not (Get-Command Import-GPO -ErrorAction SilentlyContinue)) {
    throw "De module GroupPolicy ontbreekt. Op een server: Install-WindowsFeature GPMC. Op een werkplek: Add-WindowsCapability -Online -Name 'Rsat.GroupPolicy.Management.Tools~~~~0.0.1.0'."
}
if (-not (Test-Path -LiteralPath (Join-Path (Join-Path $backup $settings.backupId) 'Backup.xml'))) {
    throw "De GPO-back-up ontbreekt in $backup. Kopieer de hele map 2_GPO opnieuw uit het pakket."
}
if ($LinkTo) {
    if ($LinkTo -notmatch '^OU=.+,DC=') { throw "Geef een OU op, bijvoorbeeld 'OU=Werkplekken,DC=$($domain.Replace('.', ',DC='))'. Koppelen aan het hele domein doet dit script niet." }
    if ($LinkTo -notmatch ([regex]::Escape(',DC=' + $domain.Replace('.', ',DC=')) + '$')) { throw "$LinkTo ligt niet in het domein $domain." }
    try { $null = Get-GPInheritance -Target $LinkTo -Domain $domain }
    catch { throw "De OU $LinkTo is niet gevonden. $($_.Exception.Message)" }
}

$bootstrap = Join-Path $settings.share 'bootstrap.ps1'
$manifest = Join-Path $settings.share 'manifest.json'
if ((Test-Path -LiteralPath $bootstrap) -and (Test-Path -LiteralPath $manifest)) {
    if (-not (Test-Hash $bootstrap $settings.bootstrapHash) -or -not (Test-Hash $manifest $settings.manifestHash)) {
        throw "Op $($settings.share) staat een ander pakket dan bij deze GPO hoort. Zet eerst de map 1_Share uit dit pakket op de share (3_Setup\New-YSOfficeShare.ps1)."
    }
    $shareText = "Het pakket op $($settings.share) hoort bij deze GPO."
}
else {
    $shareText = $null
    Write-Warning "De share $($settings.share) is hiervandaan niet te lezen. Controleer zelf of het pakket er staat; anders doen de machines niets."
}

$gpo = Get-GPO -Name $name -Domain $domain -ErrorAction SilentlyContinue
if ($gpo -and -not (Test-OwnGpo (Get-GPOReport -Name $name -Domain $domain -ReportType Xml))) {
    throw "Er bestaat al een GPO '$name' met andere instellingen. Importeren zou die wissen. Kies in de app een andere naam of hernoem de bestaande GPO."
}

#endregion

Write-Host ''
Write-Host "GPO '$name' in $domain voor $($settings.customer)"
if ($shareText) { Write-Step $shareText }
Write-Step $(if ($gpo) { 'De GPO bestaat al en wordt bijgewerkt.' } else { 'De GPO wordt nieuw gemaakt.' })
Write-Step $(if ($settings.filterGroup) { "Alleen computers in de groep '$($settings.filterGroup)' passen hem toe. Alle andere computers houden leesrecht." } else { 'Geldt voor alle computers in de gekoppelde OU.' })
Write-Step $(if ($LinkTo) { "Daarna koppelen aan $LinkTo, na uw bevestiging." } else { 'Wordt niet gekoppeld. De GPO is dus nog nergens actief.' })
Write-Host ''

if ($PSCmdlet.ShouldProcess($name, 'GPO importeren uit de back-up')) {
    $gpo = Import-GPO -BackupId $settings.backupId -Path $backup -TargetName $name -Domain $domain -CreateIfNeeded
    $gpo.GpoStatus = 'UserSettingsDisabled'
    Write-Step 'Geïmporteerd.'
}

if ($settings.filterGroup -and $PSCmdlet.ShouldProcess($name, "Beveiligingsfilter instellen op $($settings.filterGroup)")) {
    # MS16-072: the computer reads the GPO, so it needs Read even when it does not apply it. The name depends on the language.
    $authenticated = (New-Object Security.Principal.SecurityIdentifier 'S-1-5-11').Translate([Security.Principal.NTAccount]).Value.Split('\')[-1]
    $null = Set-GPPermission -Name $name -Domain $domain -TargetName $settings.filterGroup -TargetType Group -PermissionLevel GpoApply
    $null = Set-GPPermission -Name $name -Domain $domain -TargetName $authenticated -TargetType Group -PermissionLevel GpoRead -Replace
    Write-Step "Filter ingesteld op '$($settings.filterGroup)'."
}

if (-not $WhatIfPreference) {
    # Do not trust the import; read back what the domain has now.
    $report = Get-GPOReport -Name $name -Domain $domain -ReportType Xml
    foreach ($check in @(@('de taak', $settings.taskName), @('het controlegetal van de bootstrap', $settings.bootstrapHash), @('het controlegetal van het manifest', $settings.manifestHash))) {
        if (-not $report.Contains($check[1])) {
            throw "De GPO is geïmporteerd, maar $($check[0]) staat er niet in. Koppel hem niet. Gebruik de handmatige route uit LEESMIJ.html."
        }
    }
    Write-Step 'Gecontroleerd: de taak en de controlegetallen staan in de GPO.'
}

if ($LinkTo) {
    $links = @((Get-GPInheritance -Target $LinkTo -Domain $domain).GpoLinks | Where-Object { $_.DisplayName -eq $name })
    if ($links.Count -gt 0) { Write-Step "Was al gekoppeld aan $LinkTo." }
    elseif ($PSCmdlet.ShouldProcess($LinkTo, "GPO '$name' koppelen")) {
        $count = Get-ComputerCount $LinkTo
        $scope = if ($null -eq $count) { 'Het aantal computers in deze OU is niet te bepalen.' } else { "In deze OU staan $count computers." }
        $filter = if ($settings.filterGroup) { " Alleen leden van '$($settings.filterGroup)' doen mee." } else { ' Ze doen allemaal mee.' }
        $effect = if ($settings.mode -eq 'inventory') { 'Er wordt alleen geïnventariseerd.' } else { 'Vanaf dat moment begint daar de migratie van Office.' }
        if ($Force -or $PSCmdlet.ShouldContinue("$scope$filter $effect", "GPO koppelen aan $LinkTo")) {
            $null = New-GPLink -Name $name -Domain $domain -Target $LinkTo -LinkEnabled Yes
            Write-Step "Gekoppeld aan $LinkTo."
        }
        else { Write-Step 'Niet gekoppeld.' }
    }
}

Write-Host ''
Write-Host $(if ($WhatIfPreference) { 'Er is niets gewijzigd (-WhatIf).' } else { 'Klaar.' })
