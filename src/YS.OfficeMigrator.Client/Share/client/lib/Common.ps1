# Context, logging, state and small helpers. Runs on Windows PowerShell 5.1.

$script:Context = $null

function New-YSContext {
    <#
    .SYNOPSIS
        Creates the context every other function works with: folders, settings, catalog and state.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Only builds an object in memory.')]
    param(
        [Parameter(Mandatory)] [string] $Root,
        [Parameter(Mandatory)] [string] $PackagePath,
        [string] $ManifestHash = '',
        [switch] $DryRun
    )

    $settings = Read-YSJson (Join-Path $PackagePath 'settings.json')
    if (-not $settings -or $settings.schemaVersion -ne 1) {
        throw 'settings.json ontbreekt of hoort bij een andere versie van het clientscript.'
    }

    $script:Context = [pscustomobject]@{
        Root         = $Root
        PackagePath  = $PackagePath
        ManifestHash = $ManifestHash
        DryRun       = [bool]$DryRun
        Settings     = $settings
        Catalog      = Read-YSJson (Join-Path (Join-Path $PackagePath 'client') 'catalog.json')
        Manifest     = Read-YSJson (Join-Path $PackagePath 'manifest.json')
        LogFolder    = Join-Path $Root 'logs'
        StateFolder  = Join-Path $Root 'state'
        SourceFolder = Join-Path $Root 'source'
        State        = $null
    }
    foreach ($folder in $script:Context.LogFolder, $script:Context.StateFolder) {
        if (-not (Test-Path -LiteralPath $folder)) {
            $null = New-Item -ItemType Directory -Path $folder -Force
        }
    }
    $script:Context
}

#region Time

# Wrapped so tests can move the clock.
function Get-YSUtcNow { [DateTime]::UtcNow }
function Get-YSLocalNow { [DateTime]::Now }

function ConvertTo-YSUtc {
    # PowerShell 7 turns ISO dates in JSON into DateTime, Windows PowerShell 5.1 leaves them as text. Accept both.
    param($Value)
    if ($null -eq $Value -or $Value -eq '') { return $null }
    if ($Value -is [DateTime]) {
        if ($Value.Kind -eq [DateTimeKind]::Local) { return $Value.ToUniversalTime() }
        return [DateTime]::SpecifyKind($Value, [DateTimeKind]::Utc)
    }
    [DateTime]::Parse([string]$Value, [Globalization.CultureInfo]::InvariantCulture,
        [Globalization.DateTimeStyles]::AssumeUniversal -bor [Globalization.DateTimeStyles]::AdjustToUniversal)
}

function ConvertTo-YSLocal {
    # For the deadline, which is written without a time zone and means the clock of this machine.
    param($Value)
    if ($null -eq $Value -or $Value -eq '') { return $null }
    if ($Value -is [DateTime]) { return [DateTime]::SpecifyKind($Value, [DateTimeKind]::Local) }
    [DateTime]::Parse([string]$Value, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeLocal)
}

function Format-YSUtc {
    param([Nullable[DateTime]] $Value)
    if ($null -eq $Value) { return $null }
    $Value.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [Globalization.CultureInfo]::InvariantCulture)
}

#endregion

#region Files

function Read-YSJson {
    param([Parameter(Mandatory)] [string] $Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    $text = [IO.File]::ReadAllText($Path)
    if ([string]::IsNullOrWhiteSpace($text)) { return $null }
    $text | ConvertFrom-Json
}

function Write-YSFileAtomic {
    <#
    .SYNOPSIS
        Replaces a file in one step and forces it to disk first, so power loss leaves either the old or the new version.
    #>
    param([Parameter(Mandatory)] [string] $Path, [Parameter(Mandatory)] [string] $Text)
    $temporary = $Path + '.tmp'
    $bytes = (New-Object Text.UTF8Encoding($false)).GetBytes($Text)
    $stream = New-Object IO.FileStream($temporary, [IO.FileMode]::Create, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try {
        $stream.Write($bytes, 0, $bytes.Length)
        $stream.Flush($true)
    }
    finally {
        $stream.Dispose()
    }
    if ([IO.File]::Exists($Path)) {
        [IO.File]::Replace($temporary, $Path, $Path + '.bak')
    }
    else {
        [IO.File]::Move($temporary, $Path)
    }
}

function Get-YSFileHash {
    param([Parameter(Mandatory)] [string] $Path)
    (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}

function Join-YSPath {
    # Paths in the manifest use backslashes; the tests also run where the separator is a slash.
    param([Parameter(Mandatory)] [string] $Root, [Parameter(Mandatory)] [string] $Relative)
    if ($Relative -match '(^|[\\/])\.\.([\\/]|$)' -or $Relative -match '^[\\/]' -or $Relative.Contains(':')) {
        throw "Onveilig pad in het manifest: $Relative"
    }
    Join-Path $Root $Relative.Replace('\', [string][IO.Path]::DirectorySeparatorChar)
}

function Get-YSPackageFile {
    # Returns the local path of a package file, but only when its contents are exactly what the manifest promises.
    param([Parameter(Mandatory)] [string] $Relative)
    $entry = $script:Context.Manifest.files | Where-Object { $_.path -eq $Relative } | Select-Object -First 1
    if (-not $entry) { throw "$Relative staat niet in het manifest." }
    $path = Join-YSPath $script:Context.PackagePath $Relative
    if (-not (Test-Path -LiteralPath $path)) { throw "$Relative ontbreekt in het lokale pakket." }
    if ((Get-YSFileHash $path) -ne $entry.sha256) { throw "$Relative is gewijzigd: het controlegetal klopt niet." }
    $path
}

#endregion

#region Log and timeline

function Write-YSLog {
    param(
        [Parameter(Mandatory)] [AllowEmptyString()] [string] $Message,
        [ValidateSet('info', 'warning', 'error')] [string] $Level = 'info',
        # Also write to the Windows event log.
        [int] $EventId = 0
    )

    $clean = $Message -replace '[\r\n]+', ' | '
    $line = '{0} {1,-7} {2}' -f (Get-YSLocalNow).ToString('yyyy-MM-dd HH:mm:ss'), $Level.ToUpperInvariant(), $clean
    if ($script:Context) {
        $file = Join-Path $script:Context.LogFolder 'migration.log'
        try {
            if ((Test-Path -LiteralPath $file) -and (Get-Item -LiteralPath $file).Length -gt 5MB) {
                Move-Item -LiteralPath $file -Destination ($file + '.1') -Force
            }
            [IO.File]::AppendAllText($file, $line + "`r`n", (New-Object Text.UTF8Encoding($false)))
        }
        catch {
            # A full disk or a locked log must never stop a migration that is halfway.
            Write-Verbose "Log niet geschreven: $($_.Exception.Message)"
        }
        if ($script:Context.DryRun) {
            Write-Information $line -InformationAction Continue
        }
    }
    if ($EventId -gt 0) {
        Write-YSEvent -Message $Message -Level $Level -EventId $EventId
    }
}

function Add-YSTimeline {
    # The timeline is what the engineer sees in the dashboard: only milestones, in plain Dutch.
    param(
        [Parameter(Mandatory)] [string] $Message,
        [ValidateSet('info', 'warning', 'error')] [string] $Level = 'info',
        [int] $EventId = 0
    )
    Write-YSLog -Message $Message -Level $Level -EventId $EventId
    $state = $script:Context.State
    if (-not $state) { return }
    $last = @($state.timeline) | Select-Object -Last 1
    if ($last -and $last.message -eq $Message -and $last.phase -eq $state.phase) {
        # The same wait every fifteen minutes would bury the interesting lines.
        $last.utc = Format-YSUtc (Get-YSUtcNow)
        return
    }
    $entry = [pscustomobject]@{ utc = Format-YSUtc (Get-YSUtcNow); phase = $state.phase; level = $Level; message = $Message }
    $state.timeline = @(@($state.timeline) + $entry | Select-Object -Last 150)
}

#endregion

#region State

function New-YSState {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Only builds an object in memory.')]
    param()
    [pscustomobject]@{
        schemaVersion      = 1
        packageId          = $script:Context.Settings.packageId
        manifestHash       = $script:Context.ManifestHash
        phase              = 'precheck'
        # running, waiting, completed, inventoried, attention, failed, critical
        status             = 'running'
        message            = ''
        finished           = $false
        startedUtc         = Format-YSUtc (Get-YSUtcNow)
        completedUtc       = $null
        notBeforeUtc       = $null
        nextAttemptUtc     = $null
        attempts           = 0
        lastError          = $null
        # Set before the first destructive command and never reset: from then on the machine always finishes.
        removalStarted     = $false
        removalDone        = $false
        removalRounds      = 0
        installAttempts    = 0
        installerWaits     = 0
        # Unexpected errors after the removal started, so the same error can never keep a machine without Office.
        unexpectedErrors   = 0
        installed          = $false
        lastStopCheckUtc   = $null
        plan               = $null
        source             = $null
        stageDelayed       = $false
        finalRebootDone    = $false
        user               = [pscustomobject]@{ deferralsUsed = 0; nextPromptUtc = $null; approvedUtc = $null; forced = $false }
        # The folder with the window for the user; its name is different every time.
        uiFolder           = $null
        reboot             = [pscustomobject]@{ needed = $false; requests = 0; requestedUtc = $null; bootTimeUtc = $null; next = $null }
        before             = @()
        after              = @()
        addIns32           = @()
        hasPublisher       = $false
        timeline           = @()
        statusSent         = $false
    }
}

function Read-YSState {
    $path = Join-Path $script:Context.StateFolder 'state.json'
    foreach ($candidate in $path, ($path + '.bak')) {
        try {
            $state = Read-YSJson $candidate
            if ($state -and $state.schemaVersion -eq 1) {
                # A newer script may know fields an older state file does not have.
                foreach ($property in (New-YSState).PSObject.Properties) {
                    if (-not $state.PSObject.Properties[$property.Name]) {
                        $state | Add-Member -NotePropertyName $property.Name -NotePropertyValue $property.Value
                    }
                }
                return $state
            }
        }
        catch {
            Write-YSLog "$candidate is beschadigd: $($_.Exception.Message)" -Level warning
        }
    }
    $null
}

function Save-YSState {
    $path = Join-Path $script:Context.StateFolder 'state.json'
    Write-YSFileAtomic -Path $path -Text ($script:Context.State | ConvertTo-Json -Depth 12)
}

#endregion
