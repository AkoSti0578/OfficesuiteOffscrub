<#
.SYNOPSIS
    Maakt in een testdomein een echte GPO-back-up als referentie voor de tests.
.DESCRIPTION
    Zonder -GpoName maakt het script een lege GPO en wacht tot u daarin met de hand een Immediate Task hebt gemaakt.
    Zo komt de referentie echt van Microsoft en niet van onze eigen generator. Voer dit alleen uit in een testdomein:
    in de back-up staan de domeinnaam en SID's.
.PARAMETER GpoName
    Een bestaande GPO met een Immediate Task (Windows 7 en hoger). Die wordt alleen gelezen.
.PARAMETER Destination
    Doelmap. Standaard tests\reference\gpo in deze repository; daar zoekt de test.
.EXAMPLE
    .\Export-GpoReference.ps1
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string] $GpoName,
    [string] $Destination
)

$ErrorActionPreference = 'Stop'
if (-not $Destination) { $Destination = Join-Path (Split-Path $PSScriptRoot -Parent) 'tests\reference\gpo' }
Import-Module GroupPolicy
$temporary = -not $GpoName
if ($temporary) { $GpoName = 'YS Office Migrator - referentie ' + (Get-Date -Format 'yyyyMMdd-HHmmss') }

if (-not $PSCmdlet.ShouldProcess($GpoName, "Back-up maken naar $Destination")) { return }
if (-not (Test-Path -LiteralPath $Destination)) { $null = New-Item -ItemType Directory -Path $Destination }
$old = @(Get-ChildItem -LiteralPath $Destination -Force | Where-Object { $_.Name -match '^\{[0-9A-F-]+\}$' -or $_.Name -eq 'manifest.xml' })
if ($old.Count -gt 0) { throw "In $Destination staat al een referentie. Verplaats die eerst." }

try {
    if ($temporary) {
        $null = New-GPO -Name $GpoName -Comment 'Tijdelijk, voor de tests van YS Office Migrator. Mag weg.'
        Write-Host "De lege GPO '$GpoName' staat klaar. Hij is nergens gekoppeld."
        Write-Host 'Doe nu in Groepsbeleidsbeheer het volgende:'
        Write-Host '  1. Bewerk de GPO: Computerconfiguratie > Voorkeuren > Instellingen van Configuratiescherm > Geplande taken.'
        Write-Host '  2. Nieuw > Onmiddellijke taak (ten minste Windows 7). Naam: test. Account: NT AUTHORITY\System, met de hoogste bevoegdheden.'
        Write-Host '  3. Actie: programma cmd.exe met argumenten /c exit. Klik op OK en sluit de editor.'
        $null = Read-Host 'Druk op Enter als dat klaar is'
    }
    $result = Backup-GPO -Name $GpoName -Path $Destination -Comment 'YS Office Migrator reference'
    $tasks = Get-ChildItem -LiteralPath $Destination -Recurse -Filter 'ScheduledTasks.xml'
    if (-not $tasks) { throw 'In de back-up staat geen ScheduledTasks.xml. Is de taak onder Computerconfiguratie gemaakt?' }
    if ((Get-Content -LiteralPath $tasks[0].FullName -Raw) -notmatch 'ImmediateTaskV2') { throw 'De taak is geen Onmiddellijke taak (ten minste Windows 7).' }
    Write-Host "Referentie gemaakt: $($result.Id). Voer nu 'dotnet test' uit; de vergelijking wordt dan niet meer overgeslagen."
}
finally {
    if ($temporary -and (Get-GPO -Name $GpoName -ErrorAction SilentlyContinue)) {
        Remove-GPO -Name $GpoName
        Write-Host 'De tijdelijke GPO is weer verwijderd.'
    }
}
