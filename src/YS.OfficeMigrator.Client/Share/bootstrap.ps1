<#
.SYNOPSIS
    Brings the migration package to this machine and registers the local task that does the work.
.DESCRIPTION
    Started by the GPO task, which has already checked the SHA256 of this file. This script checks the SHA256 of the
    manifest, and with the manifest every other file. Files are copied first and checked on the local disk, so nobody can
    swap them on the share between checking and running. Errors are thrown; the GPO task reports them.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $SharePath,
    [Parameter(Mandatory)] [string] $LogPath,
    [Parameter(Mandatory)] [ValidatePattern('^[0-9A-Fa-f]{64}$')] [string] $ManifestHash,
    # Only for the tests.
    [string] $Root = "$env:ProgramData\YellowSpring\OfficeMigrator"
)

$ErrorActionPreference = 'Stop'
if ($ExecutionContext.SessionState.LanguageMode -ne 'FullLanguage') {
    throw "PowerShell draait hier in $($ExecutionContext.SessionState.LanguageMode). Laat de scripts van deze share toe in AppLocker of App Control, of onderteken het pakket."
}
$separator = [string][IO.Path]::DirectorySeparatorChar
$taskPath = '\YellowSpring\'
$taskName = 'OfficeMigrator'

function Read-Json([string] $Path) {
    if (Test-Path -LiteralPath $Path) { [IO.File]::ReadAllText($Path) | ConvertFrom-Json }
}

function Get-Hash([string] $Path) { (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash }

function Get-SafePath([string] $Folder, [string] $Relative) {
    if ($Relative -match '(^|[\\/])\.\.([\\/]|$)' -or $Relative -match '^[\\/]' -or $Relative.Contains(':')) { throw "Onveilig pad in het manifest: $Relative" }
    Join-Path $Folder $Relative.Replace('\', $separator)
}

function Register-MigrationTask([string] $Package) {
    $script = Join-Path (Join-Path $Package 'client') 'Start-YSMigration.ps1'
    $arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}" -ManifestHash {1}' -f $script, $ManifestHash
    $action = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -Argument $arguments
    $triggers = @(
        (New-ScheduledTaskTrigger -AtStartup),
        (New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 15))
    )
    $principal = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest
    # No time limit: a download over a slow line may take hours. A second start is ignored while one is running.
    $options = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit ([TimeSpan]::Zero)
    $null = Register-ScheduledTask -TaskPath $taskPath -TaskName $taskName -Action $action -Trigger $triggers -Principal $principal -Settings $options -Force
}

# The migration holds this mutex while it works. Never replace a package under its feet.
$mutex = New-Object Threading.Mutex($false, 'Global\YSOfficeMigrator')
$owned = $false
try {
    try { $owned = $mutex.WaitOne(0) }
    catch [Threading.AbandonedMutexException] { $owned = $true }
    if (-not $owned) { return }

    if (Test-Path -LiteralPath (Join-Path (Join-Path $Root 'done') $ManifestHash)) { return }

    $current = Read-Json (Join-Path $Root 'current.json')
    $state = Read-Json (Join-Path (Join-Path $Root 'state') 'state.json')
    $busy = $state -and $state.removalStarted -and -not $state.finished
    $task = Get-ScheduledTask -TaskPath $taskPath -TaskName $taskName -ErrorAction SilentlyContinue
    if ($current -and $task -and ($current.manifestHash -eq $ManifestHash -or $busy)) {
        # Already prepared, or halfway with an earlier package: that one is finished first.
        return
    }
    if ($busy) {
        # Halfway, but the task is gone. Finish with the package it started with.
        $ManifestHash = $state.manifestHash
        Register-MigrationTask -Package (Join-Path (Join-Path $Root 'packages') $ManifestHash.Substring(0, 16))
        Start-ScheduledTask -TaskPath $taskPath -TaskName $taskName
        return
    }

    # Emergency brake: no new starts.
    if ((Test-Path -LiteralPath (Join-Path $SharePath 'STOP')) -or (Test-Path -LiteralPath (Join-Path $SharePath 'STOP.txt'))) { return }

    # Away from the network: quietly try again at the next policy refresh.
    if (-not (Test-Path -LiteralPath (Join-Path $SharePath 'manifest.json')) -and -not (Test-Path -LiteralPath (Join-Path $SharePath 'bootstrap.ps1'))) { return }

    $package = Join-Path (Join-Path $Root 'packages') $ManifestHash.Substring(0, 16)
    if (-not (Test-Path -LiteralPath $package)) { $null = New-Item -ItemType Directory -Path $package -Force }
    $manifestFile = Join-Path $package 'manifest.json'
    Copy-Item -LiteralPath (Join-Path $SharePath 'manifest.json') -Destination $manifestFile -Force
    if ((Get-Hash $manifestFile) -ne $ManifestHash) {
        Remove-Item -LiteralPath $manifestFile -Force
        throw 'Het pakket op de share hoort niet bij deze GPO. Importeer de bijgewerkte GPO opnieuw of controleer wie het pakket heeft gewijzigd.'
    }

    foreach ($file in (Read-Json $manifestFile).files) {
        # Validate every path, also of files that are not copied now.
        $target = Get-SafePath $package $file.path
        if ($file.group -eq 'source') { continue }
        if (-not (Test-Path -LiteralPath $target) -or (Get-Hash $target) -ne $file.sha256) {
            $folder = Split-Path $target -Parent
            if (-not (Test-Path -LiteralPath $folder)) { $null = New-Item -ItemType Directory -Path $folder -Force }
            Copy-Item -LiteralPath (Get-SafePath $SharePath $file.path) -Destination $target -Force
            if ((Get-Hash $target) -ne $file.sha256) {
                Remove-Item -LiteralPath $target -Force
                throw "$($file.path) op de share is gewijzigd: het controlegetal klopt niet."
            }
        }
        # Get Help stops working 90 days after its creation date, and copying would change that date.
        if ($file.PSObject.Properties['createdUtc'] -and $file.createdUtc) { [IO.File]::SetCreationTimeUtc($target, ([DateTime]$file.createdUtc).ToUniversalTime()) }
        if ($file.PSObject.Properties['modifiedUtc'] -and $file.modifiedUtc) { [IO.File]::SetLastWriteTimeUtc($target, ([DateTime]$file.modifiedUtc).ToUniversalTime()) }
    }

    $content = [pscustomobject]@{ manifestHash = $ManifestHash; package = $package; share = $SharePath; log = $LogPath; preparedUtc = [DateTime]::UtcNow.ToString('o') } | ConvertTo-Json
    [IO.File]::WriteAllText((Join-Path $Root 'current.json'), $content)
    Register-MigrationTask -Package $package

    # Packages of earlier imports are no longer needed.
    Get-ChildItem -LiteralPath (Join-Path $Root 'packages') -Directory | Where-Object { $_.FullName -ne $package } |
        Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
}
finally {
    if ($owned) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
}
# After releasing the mutex, otherwise the first start would see it taken and stop.
if (Get-ScheduledTask -TaskPath $taskPath -TaskName $taskName -ErrorAction SilentlyContinue) {
    Start-ScheduledTask -TaskPath $taskPath -TaskName $taskName
}
