<#
.SYNOPSIS
    Installs, upgrades, starts and removes the MSI on a build agent and checks what is left behind.
.DESCRIPTION
    Changes the computer it runs on, so it refuses to run outside the build pipeline.
#>
param(
    [Parameter(Mandatory)] [string] $Msi,
    # An installer with a lower version, to prove that the new one replaces it.
    [Parameter(Mandatory)] [string] $OlderMsi,
    [string] $ProductName = 'YS Office Migrator',
    [string] $Company = 'Yellow Spring'
)

$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true') { throw 'This script installs software. It only runs in the build pipeline.' }

$folder = Join-Path $env:ProgramFiles "$Company\$ProductName"
$exe = Join-Path $folder 'YS.OfficeMigrator.exe'
$shortcut = Join-Path $env:ProgramData "Microsoft\Windows\Start Menu\Programs\$ProductName.lnk"

function Assert-That([bool] $Condition, [string] $What) {
    if (-not $Condition) { throw "Not true: $What" }
    Write-Output "ok: $What"
}

function Invoke-Msi([string] $Action, [string] $Path) {
    $log = Join-Path $env:RUNNER_TEMP "msi-$([IO.Path]::GetRandomFileName()).log"
    $process = Start-Process msiexec.exe -ArgumentList $Action, "`"$Path`"", '/qn', '/norestart', '/l*v', "`"$log`"" -Wait -PassThru
    if ($process.ExitCode -ne 0) {
        Get-Content -LiteralPath $log -Tail 60
        throw "msiexec $Action returned $($process.ExitCode)"
    }
}

function Get-Entry {
    @(Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*' | Where-Object { $_.PSObject.Properties['DisplayName'] -and $_.DisplayName -eq $ProductName })
}

Invoke-Msi '/i' $OlderMsi
$older = Get-Entry
Assert-That ($older.Count -eq 1) 'the older version is installed silently'

Invoke-Msi '/i' $Msi
$entry = Get-Entry
Assert-That ($entry.Count -eq 1) 'the new version replaced the older one'
Assert-That ([version] $entry[0].DisplayVersion -gt [version] $older[0].DisplayVersion) "version $($entry[0].DisplayVersion) is newer than $($older[0].DisplayVersion)"
Assert-That ($entry[0].Publisher -eq $Company) 'the publisher is filled in'
Assert-That (Test-Path -LiteralPath $exe) 'the program is in Program Files'
Assert-That (Test-Path -LiteralPath $shortcut) 'the start menu has a shortcut'
foreach ($file in 'Payload\Share\bootstrap.ps1', 'Payload\Share\client\catalog.json', 'Payload\Gpo\Deploy-YSOfficeGpo.ps1', 'Payload\Setup\New-YSOfficeShare.ps1', 'Tools\Sign-Scripts.ps1', 'Licenties\Microsoft.NETCore.App.Runtime.win-x64.txt') {
    Assert-That (Test-Path -LiteralPath (Join-Path $folder $file)) "$file travels with the program"
}

$app = Start-Process $exe -PassThru
try {
    $watch = [Diagnostics.Stopwatch]::StartNew()
    while ($app.MainWindowHandle -eq 0 -and -not $app.HasExited -and $watch.Elapsed.TotalSeconds -lt 60) {
        Start-Sleep -Milliseconds 250
        $app.Refresh()
    }
    Assert-That (-not $app.HasExited) 'the program keeps running'
    Assert-That ($app.MainWindowTitle -like "*$ProductName*") "the window '$($app.MainWindowTitle)' appears after $([int] $watch.Elapsed.TotalSeconds) s"
    [void] $app.CloseMainWindow()
    Assert-That ($app.WaitForExit(20000)) 'the program closes without questions when nothing was changed'
    Assert-That ($app.ExitCode -eq 0) 'the program ends normally'
}
finally {
    if (-not $app.HasExited) { $app.Kill() }
}
$errors = Join-Path $env:LOCALAPPDATA "YellowSpring\OfficeMigrator\fouten.log"
if (Test-Path -LiteralPath $errors) { Get-Content -LiteralPath $errors; throw 'The program logged an error.' }

Invoke-Msi '/x' $Msi
Assert-That ((Get-Entry).Count -eq 0) 'the program is gone from the list of installed programs'
Assert-That (-not (Test-Path -LiteralPath $folder)) 'the program folder is gone'
Assert-That (-not (Test-Path -LiteralPath $shortcut)) 'the shortcut is gone'
