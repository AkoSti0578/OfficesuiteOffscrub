# Reports to the log share. The share may be unreachable for days; the last status waits in the outbox until then.

function ConvertTo-YSStatus {
    param([Parameter(Mandatory)] $State, $OperatingSystem)
    $export = {
        param($products)
        @($products | Where-Object { $_ } | ForEach-Object {
                [ordered]@{
                    name = $_.name; technology = $_.technology; release = $_.release; family = $_.family; productId = $_.productId
                    version = $_.version; architecture = $_.architecture; channel = $_.channel; languages = @($_.languages)
                }
            })
    }
    $names = @{ running = 'Running'; waiting = 'Waiting'; completed = 'Completed'; inventoried = 'Inventoried'; attention = 'Attention'; failed = 'Failed'; critical = 'Critical' }
    $phase = { param($value) if ($value) { $value.Substring(0, 1).ToUpperInvariant() + $value.Substring(1) } }
    $lastError = if ($State.lastError) { [ordered]@{ code = $State.lastError.code; message = $State.lastError.message; phase = & $phase $State.lastError.phase } } else { $null }
    $os = if ($OperatingSystem) { [ordered]@{ name = $OperatingSystem.name; build = $OperatingSystem.build; productType = $OperatingSystem.productType } } else { $null }
    [pscustomobject][ordered]@{
        schemaVersion  = 1
        computer       = $env:COMPUTERNAME
        packageId      = $State.packageId
        mode           = $script:Context.Settings.mode
        state          = $names[$State.status]
        phase          = & $phase $State.phase
        message        = $State.message
        lastError      = $lastError
        updatedUtc     = Format-YSUtc (Get-YSUtcNow)
        startedUtc     = Format-YSUtc (ConvertTo-YSUtc $State.startedUtc)
        completedUtc   = Format-YSUtc (ConvertTo-YSUtc $State.completedUtc)
        nextAttemptUtc = Format-YSUtc (ConvertTo-YSUtc $State.nextAttemptUtc)
        attempts       = [int]$State.attempts + [int]$State.installAttempts
        deferralsUsed  = [int]$State.user.deferralsUsed
        removalStarted = [bool]$State.removalStarted
        dryRun         = [bool]$script:Context.DryRun
        os             = $os
        before         = @(& $export $State.before)
        after          = @(& $export $State.after)
        addIns32       = @($State.addIns32)
        hasPublisher   = [bool]$State.hasPublisher
        timeline       = @($State.timeline | ForEach-Object { [ordered]@{ utc = Format-YSUtc (ConvertTo-YSUtc $_.utc); phase = & $phase $_.phase; level = $_.level; message = $_.message } })
    }
}

function Send-YSStatus {
    <#
    .SYNOPSIS
        Writes the current status to the outbox and tries to deliver it. Never throws.
    .OUTPUTS
        True when the log share has the latest status.
    #>
    param($OperatingSystem)
    if ($script:Context.DryRun) { return $true }
    try {
        if (-not $OperatingSystem) { $OperatingSystem = Get-YSOperatingSystem }
        $outbox = Join-Path $script:Context.Root 'outbox'
        if (-not (Test-Path -LiteralPath $outbox)) { $null = New-Item -ItemType Directory -Path $outbox -Force }
        $file = Join-Path $outbox ($env:COMPUTERNAME + '.json')
        Write-YSFileAtomic -Path $file -Text (ConvertTo-YSStatus -State $script:Context.State -OperatingSystem $OperatingSystem | ConvertTo-Json -Depth 8)
        Copy-YSOutbox
    }
    catch {
        Write-YSLog "Status niet verstuurd: $($_.Exception.Message)" -Level warning
        $false
    }
}

function Copy-YSOutbox {
    $file = Join-Path (Join-Path $script:Context.Root 'outbox') ($env:COMPUTERNAME + '.json')
    if (-not (Test-Path -LiteralPath $file)) { return $true }
    $log = $script:Context.Settings.paths.log
    if (-not (Test-Path -LiteralPath $log)) { return $false }
    # A machine that was reinstalled with a new computer account may not replace the file of its predecessor. The second
    # name is for that case; the dashboard uses the most recent of the two.
    foreach ($name in ($env:COMPUTERNAME + '.json'), ($env:COMPUTERNAME + '.2.json')) {
        try {
            Copy-Item -LiteralPath $file -Destination (Join-Path $log $name) -Force -ErrorAction Stop
            Remove-Item -LiteralPath $file -Force
            return $true
        }
        catch { Write-YSLog "Status niet geschreven naar $($name): $($_.Exception.Message)" -Level warning }
    }
    $false
}
