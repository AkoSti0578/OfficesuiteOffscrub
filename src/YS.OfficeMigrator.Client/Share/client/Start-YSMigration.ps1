<#
.SYNOPSIS
    Runs the Office migration on this machine. Started by the local scheduled task; the bootstrap registers that task.
.DESCRIPTION
    Every start continues where the previous one stopped. When there is nothing to do yet, it stops within a second.
.PARAMETER DryRun
    Shows for all nine phases what would happen on this machine, with the real inventory. Changes nothing and sends nothing.
.PARAMETER Reset
    Forgets the result of a finished or stopped migration, so the GPO starts it again. Refused while Office is being replaced.
.EXAMPLE
    .\Start-YSMigration.ps1 -DryRun
#>
[CmdletBinding()]
param(
    [string] $ManifestHash = '',
    [string] $PackagePath,
    [string] $WorkFolder,
    [switch] $DryRun,
    [switch] $Reset
)

$ErrorActionPreference = 'Stop'
if ($ExecutionContext.SessionState.LanguageMode -ne 'FullLanguage') {
    throw "PowerShell draait hier in $($ExecutionContext.SessionState.LanguageMode). Laat de scripts toe in AppLocker of App Control, of onderteken het pakket."
}

# Only the modules of Windows itself. A wrong or writable folder in the variable of the machine must not matter to SYSTEM.
$modulePath = $env:PSModulePath
$env:PSModulePath = Join-Path $PSHOME 'Modules'

# Not as a default value: with -File, Windows PowerShell 5.1 fills in the parameters before it knows $PSScriptRoot.
if (-not $PackagePath) { $PackagePath = Split-Path $PSScriptRoot -Parent }
if (-not $WorkFolder) {
    $WorkFolder = if ($DryRun) { Join-Path ([IO.Path]::GetTempPath()) ('YSOfficeMigrator-' + [guid]::NewGuid().ToString('N')) }
    else { Join-Path (Join-Path $env:ProgramData 'YellowSpring') 'OfficeMigrator' }
}

# One migration at a time, also when somebody starts the script by hand next to the task.
$mutex = New-Object Threading.Mutex($false, $(if ($DryRun) { 'YSOfficeMigratorDryRun' } else { 'Global\YSOfficeMigrator' }))
$owned = $false
try {
    try { $owned = $mutex.WaitOne(0) }
    catch [Threading.AbandonedMutexException] { $owned = $true }
    if (-not $owned) {
        Write-Verbose 'De migratie loopt al op deze machine.'
        exit 0
    }

    if ($Reset) {
        $stateFile = Join-Path (Join-Path $WorkFolder 'state') 'state.json'
        if (Test-Path -LiteralPath $stateFile) {
            $state = Get-Content -LiteralPath $stateFile -Raw | ConvertFrom-Json
            if ($state.removalStarted -and -not $state.finished) { throw 'Deze machine is bezig met vervangen. Laat dat eerst afmaken.' }
        }
        foreach ($name in 'state', 'done', 'current.json') {
            $path = Join-Path $WorkFolder $name
            if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Recurse -Force }
        }
        Write-Output 'Gereed. Bij de volgende verversing van de GPO begint de migratie opnieuw (gpupdate /target:computer).'
        exit 0
    }

    Import-Module (Join-Path $PSScriptRoot 'YSOfficeMigrator.psm1') -Force
    $null = New-YSContext -Root $WorkFolder -PackagePath $PackagePath -ManifestHash $ManifestHash -DryRun:$DryRun
    $result = Start-YSWorkflow
    if ($DryRun) {
        Remove-Item -LiteralPath $WorkFolder -Recurse -Force -ErrorAction SilentlyContinue
        $result
    }
}
finally {
    if ($owned) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
    $env:PSModulePath = $modulePath
}
