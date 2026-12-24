<#
.SYNOPSIS
    Verwijdert de GPO van de Office-migratie met al zijn koppelingen.
.DESCRIPTION
    Machines die al bezig zijn, maken hun migratie af: die hebben een eigen lokale taak. Nieuwe machines beginnen niet meer.
.PARAMETER Force
    Verwijdert zonder extra bevestiging. Bedoeld voor automatisering.
.EXAMPLE
    .\Remove-YSOfficeGpo.ps1 -WhatIf
#>
[CmdletBinding(SupportsShouldProcess)]
param([switch] $Force)

$ErrorActionPreference = 'Stop'
$settings = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'gpo-settings.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$name = $settings.gpoName
$domain = $settings.domain

if (-not (Get-Module GroupPolicy -ListAvailable) -and -not (Get-Command Get-GPO -ErrorAction SilentlyContinue)) {
    throw "De module GroupPolicy ontbreekt. Op een server: Install-WindowsFeature GPMC. Op een werkplek: Add-WindowsCapability -Online -Name 'Rsat.GroupPolicy.Management.Tools~~~~0.0.1.0'."
}
$gpo = Get-GPO -Name $name -Domain $domain -ErrorAction SilentlyContinue
if (-not $gpo) {
    Write-Host "De GPO '$name' bestaat niet (meer) in $domain. Er is niets te doen."
    return
}

$report = Get-GPOReport -Name $name -Domain $domain -ReportType Xml
if (-not $report.Contains($settings.taskName)) {
    throw "In de GPO '$name' staat de taak '$($settings.taskName)' niet. Dit is waarschijnlijk een andere GPO; er is niets verwijderd."
}
$links = @(([xml]$report).GPO.LinksTo | Where-Object { $_ } | ForEach-Object { $_.SOMPath })

Write-Host ''
Write-Host "GPO '$name' in $domain voor $($settings.customer)"
Write-Host $(if ($links.Count -gt 0) { "  - Nu gekoppeld aan: $($links -join '; ')" } else { '  - Nergens gekoppeld.' })
Write-Host '  - Machines die al bezig zijn, maken de migratie zelf af.'
Write-Host ''

if ($PSCmdlet.ShouldProcess($name, 'GPO en koppelingen verwijderen')) {
    if ($Force -or $PSCmdlet.ShouldContinue('De GPO en alle koppelingen worden verwijderd.', "GPO '$name' verwijderen")) {
        Remove-GPO -Name $name -Domain $domain
        Write-Host 'Verwijderd. Vergeet de share niet als alle machines klaar zijn.'
    }
    else { Write-Host 'Er is niets verwijderd.' }
}
