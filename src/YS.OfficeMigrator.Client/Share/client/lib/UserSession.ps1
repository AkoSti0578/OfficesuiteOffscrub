# Everything the user sees or decides. The windows run in the session of the user; SYSTEM only accepts fixed exit codes.

$script:DialogCode = @{ start = 10; postpone = 11; timeout = 12; noAnswer = 13 }

#region Decisions (pure logic)

function Get-YSWindowStart {
    <#
    .SYNOPSIS
        Returns the current time when it lies inside the maintenance window, otherwise the next start of the window.
        A window past midnight belongs to the day on which it starts.
    #>
    param([Parameter(Mandatory)] [DateTime] $Now)
    $user = $script:Context.Settings.user
    $start = [TimeSpan]::Parse($user.windowStart, [Globalization.CultureInfo]::InvariantCulture)
    $length = [TimeSpan]::Parse($user.windowEnd, [Globalization.CultureInfo]::InvariantCulture) - $start
    if ($length -le [TimeSpan]::Zero) { $length = $length.Add([TimeSpan]::FromDays(1)) }
    foreach ($offset in -1..7) {
        $opens = $Now.Date.AddDays($offset).Add($start)
        if (@($user.windowDays) -notcontains $opens.DayOfWeek.ToString()) { continue }
        if ($Now -ge $opens -and $Now -lt $opens.Add($length)) { return $Now }
        if ($opens -gt $Now) { return $opens }
    }
    $Now.AddDays(1)
}

function Get-YSUserDecision {
    <#
    .SYNOPSIS
        Decides whether to go on, ask, announce or wait.
    .OUTPUTS
        action: proceed, prompt (the user may refuse), final (countdown, then apps are closed) or wait (until).
    #>
    param(
        [Parameter(Mandatory)] [DateTime] $Now,
        [bool] $UserPresent,
        [bool] $AppsRunning,
        [int] $DeferralsUsed = 0,
        [Nullable[DateTime]] $NextPrompt = $null
    )
    $user = $script:Context.Settings.user
    $deadline = ConvertTo-YSLocal $user.deadline
    $overdue = $null -ne $deadline -and $Now -ge $deadline
    $left = [math]::Max(0, $user.maxDeferrals - $DeferralsUsed)
    $decide = {
        param($action, $until, $reason)
        # Never sleep past the deadline.
        if ($until -and $deadline -and -not $overdue -and $until -gt $deadline) { $until = $deadline }
        [pscustomobject]@{
            action = $action; until = $until; reason = $reason; overdue = $overdue
            canPostpone = $action -eq 'prompt' -and ($user.behaviour -ne 'notify' -or $left -gt 0)
            left = $left
        }
    }

    if ($user.behaviour -eq 'timeWindow' -and -not $overdue) {
        $opens = Get-YSWindowStart -Now $Now
        if ($opens -gt $Now) { return & $decide 'wait' $opens "Wacht op het tijdvenster van $($user.windowStart) tot $($user.windowEnd)." }
    }
    if (-not $UserPresent) {
        if ($AppsRunning -and -not $overdue) { return & $decide 'wait' $Now.AddMinutes(30) 'Er draait Office zonder dat iemand is aangemeld, bijvoorbeeld in een geplande taak.' }
        return & $decide 'proceed' $null 'Er is niemand aangemeld.'
    }
    if ($overdue) { return & $decide 'final' $null 'De uiterste datum is voorbij.' }
    if ($user.behaviour -eq 'noUser') { return & $decide 'wait' $Now.AddMinutes(15) 'Wacht tot niemand meer is aangemeld.' }
    if ($NextPrompt -and $Now -lt $NextPrompt) { return & $decide 'wait' $NextPrompt 'De gebruiker heeft uitgesteld.' }
    & $decide 'prompt' $null 'De gebruiker mag kiezen wanneer het begint.'
}

function Resolve-YSUserAnswer {
    <#
    .SYNOPSIS
        Turns the answer of the window into a next step. The answer comes from the user's session, so anything that does not
        fit the question counts as no answer.
    #>
    param(
        [Parameter(Mandatory)] $Decision,
        [Parameter(Mandatory)] [AllowNull()] $Code,
        [Parameter(Mandatory)] [DateTime] $Now,
        # Checked by SYSTEM after the window closed, not reported by the window.
        [bool] $AppsRunning
    )
    $user = $script:Context.Settings.user
    $result = { param($action, $next, $countDeferral, $reason) [pscustomobject]@{ action = $action; next = $next; countDeferral = $countDeferral; reason = $reason } }
    if ($Decision.action -eq 'final') {
        return & $result 'proceed' $null $false 'De gebruiker is gewaarschuwd en de aftelklok is afgelopen.'
    }
    if ($Code -eq $script:DialogCode.start) {
        if ($AppsRunning) { return & $result 'wait' $Now.AddMinutes(15) $false 'De gebruiker is akkoord, maar er zijn nog Office-programma''s open.' }
        return & $result 'proceed' $null $false 'De gebruiker is akkoord.'
    }
    if ($Code -eq $script:DialogCode.postpone -and $Decision.canPostpone) {
        return & $result 'wait' $Now.AddHours($user.deferralHours) ($user.behaviour -eq 'notify') 'De gebruiker heeft uitgesteld.'
    }
    # Inside the maintenance window an unattended machine without open Office programs may go ahead.
    if ($user.behaviour -eq 'timeWindow' -and -not $AppsRunning) {
        return & $result 'proceed' $null $false 'Geen antwoord, maar er zijn geen Office-programma''s open.'
    }
    & $result 'wait' $Now.AddHours(1) $false 'De melding is niet beantwoord.'
}

#endregion

#region Windows in the user's session

function Remove-YSUserFolder {
    <#
    .SYNOPSIS
        Removes the folder this client made earlier. Its name comes from the state file, which only SYSTEM can write, and
        users can only read in it. So there is never a link in it that would make SYSTEM delete something else.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Only touches the private folder for messages.')]
    param()
    $folder = $script:Context.State.uiFolder
    if ($folder -and (Test-Path -LiteralPath $folder)) { Remove-Item -LiteralPath $folder -Recurse -Force -ErrorAction SilentlyContinue }
    $script:Context.State.uiFolder = $null
}

function Initialize-YSUserFolder {
    <#
    .SYNOPSIS
        Prepares the only folder users can read. Users may create folders in ProgramData, so a fixed name could be taken
        or replaced by a link. A new name every time cannot.
    #>
    Remove-YSUserFolder
    $folder = Join-Path (Split-Path $script:Context.Root -Parent) ('OfficeMigrator.UI-' + [guid]::NewGuid().ToString('N').Substring(0, 12))
    $script:Context.State.uiFolder = $folder
    Save-YSState
    $null = New-Item -ItemType Directory -Path $folder -ErrorAction Stop
    $null = Set-YSUserFolderRight -Folder $folder
    if (@(Get-ChildItem -LiteralPath $folder -Force).Count -gt 0) { throw 'De map voor meldingen is niet leeg.' }
    Copy-Item -LiteralPath (Get-YSPackageFile 'client\Show-YSDialog.ps1') -Destination $folder
    if ($script:Context.Settings.brand.customerLogo) {
        Copy-Item -LiteralPath (Get-YSPackageFile $script:Context.Settings.brand.customerLogo) -Destination (Join-Path $folder 'logo.png')
    }
    $folder
}

function Set-YSUserFolderRight {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Only touches the private folder for messages.')]
    param([Parameter(Mandatory)] [string] $Folder)
    # SYSTEM and Administrators full control, Users read only.
    # The reset marks everything that came from the parent as inherited, so the second command really removes it.
    foreach ($arguments in '/reset /q', '/inheritance:r /grant:r *S-1-5-18:(OI)(CI)F *S-1-5-32-544:(OI)(CI)F *S-1-5-32-545:(OI)(CI)RX /q') {
        $result = Invoke-YSProcess -FilePath (Get-YSSystemTool 'icacls.exe') -Arguments ('"{0}" {1}' -f $Folder, $arguments) -TimeoutMinutes 1
        if ($result.ExitCode -ne 0) { throw 'De rechten op de map voor meldingen zijn niet in te stellen.' }
    }
}

function Write-YSDialogData {
    param([Parameter(Mandatory)] [string] $Folder, [Parameter(Mandatory)] [string] $Mode, [hashtable] $Data = @{})
    $settings = $script:Context.Settings
    $content = [ordered]@{
        mode      = $Mode
        customer  = $settings.brand.customer
        company   = $settings.brand.company
        slogan    = $settings.brand.slogan
        title     = $settings.user.title
        text      = $settings.user.text
        support   = $settings.user.support
        processes = @($script:Context.Catalog.officeProcesses)
        apps      = @($script:Context.Catalog.apps | Where-Object { $_.exe } | ForEach-Object { @{ process = [IO.Path]::GetFileNameWithoutExtension($_.exe).ToLowerInvariant(); name = $_.name } })
    }
    foreach ($key in $Data.Keys) { $content[$key] = $Data[$key] }
    Write-YSFileAtomic -Path (Join-Path $Folder 'dialog.json') -Text ([pscustomobject]$content | ConvertTo-Json -Depth 6)
}

function Start-YSUserTask {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Shows a window; dry-run never gets here.')]
    param([Parameter(Mandatory)] $User, [Parameter(Mandatory)] [string] $Folder, [Parameter(Mandatory)] [string] $Mode)
    $name = 'OfficeMigrator melding {0}' -f $User.SessionId
    $arguments = '-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -STA -File "{0}" -Mode {1}' -f (Join-Path $Folder 'Show-YSDialog.ps1'), $Mode
    $action = New-ScheduledTaskAction -Execute (Join-Path (Get-YSSystemTool 'WindowsPowerShell\v1.0') 'powershell.exe') -Argument $arguments
    $principal = New-ScheduledTaskPrincipal -UserId $User.Sid -LogonType Interactive -RunLevel Limited
    $options = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 12) -MultipleInstances IgnoreNew
    $null = Register-ScheduledTask -TaskPath '\YellowSpring\' -TaskName $name -Action $action -Principal $principal -Settings $options -Force
    Start-ScheduledTask -TaskPath '\YellowSpring\' -TaskName $name
    $name
}

function Wait-YSUserTask {
    # Returns the exit code of each window, or nothing for a window that did not answer in time.
    param([Parameter(Mandatory)] [AllowEmptyCollection()] [string[]] $Names, [Parameter(Mandatory)] [int] $TimeoutMinutes)
    $until = (Get-YSUtcNow).AddMinutes($TimeoutMinutes)
    foreach ($name in $Names) {
        $code = $null
        do {
            Start-Sleep -Seconds 2
            $task = Get-ScheduledTask -TaskPath '\YellowSpring\' -TaskName $name -ErrorAction SilentlyContinue
            $running = $task -and $task.State -in 'Running', 'Queued'
        } while ($running -and (Get-YSUtcNow) -lt $until)
        if ($task -and -not $running) { $code = [int](Get-ScheduledTaskInfo -TaskPath '\YellowSpring\' -TaskName $name).LastTaskResult }
        if ($task) {
            Stop-ScheduledTask -TaskPath '\YellowSpring\' -TaskName $name -ErrorAction SilentlyContinue
            Unregister-ScheduledTask -TaskPath '\YellowSpring\' -TaskName $name -Confirm:$false -ErrorAction SilentlyContinue
        }
        [pscustomobject]@{ name = $name; code = $code }
    }
}

function Show-YSUserDialog {
    <#
    .SYNOPSIS
        Shows one question to everyone who is signed in and waits for the answer.
    .OUTPUTS
        One of the fixed codes. When people disagree, "postpone" wins.
    #>
    param([Parameter(Mandatory)] [ValidateSet('Prompt', 'Final', 'Restart')] [string] $Mode, [Parameter(Mandatory)] [object[]] $Users, [hashtable] $Data = @{}, [Parameter(Mandatory)] [int] $TimeoutMinutes)
    $started = Get-YSUtcNow
    $codes = @()
    try {
        Stop-YSProgress
        $folder = Initialize-YSUserFolder
        Write-YSDialogData -Folder $folder -Mode $Mode -Data $Data
        $names = @($Users | ForEach-Object { Start-YSUserTask -User $_ -Folder $folder -Mode $Mode })
        $codes = @(Wait-YSUserTask -Names $names -TimeoutMinutes $TimeoutMinutes | ForEach-Object { $_.code })
    }
    catch { Write-YSLog "Melding niet getoond: $($_.Exception.Message)" -Level warning }
    Write-YSLog ("Melding {0}: antwoord {1}" -f $Mode, ($codes -join ', '))

    $valid = @($codes | Where-Object { $script:DialogCode.Values -contains $_ })
    $strange = @($codes | Where-Object { $null -ne $_ -and $script:DialogCode.Values -notcontains $_ })
    if ($valid.Count -eq 0 -and $strange.Count -gt 0) {
        Add-YSTimeline "Het venster kon niet getoond worden (code $($strange[0])). Houdt AppLocker of App Control scripts van gebruikers tegen?" -Level warning
    }
    if ($Mode -ne 'Prompt') {
        # No window means no warning. Use the plain Windows message instead and still give people the promised time.
        if ($valid.Count -eq 0) { Send-YSPlainMessage -Mode $Mode -Minutes $Data['countdownMinutes'] }
        if ($codes -notcontains $script:DialogCode.start -or $codes.Count -gt 1) {
            $remaining = $started.AddMinutes([int]$Data['countdownMinutes']) - (Get-YSUtcNow)
            if ($remaining -gt [TimeSpan]::Zero -and $valid -notcontains $script:DialogCode.timeout) { Start-Sleep -Seconds ([int]$remaining.TotalSeconds) }
        }
    }
    foreach ($answer in 'postpone', 'noAnswer', 'timeout', 'start') {
        if ($codes -contains $script:DialogCode[$answer]) { return $script:DialogCode[$answer] }
    }
    $script:DialogCode.noAnswer
}

function Send-YSPlainMessage {
    param([Parameter(Mandatory)] [string] $Mode, [int] $Minutes)
    $user = $script:Context.Settings.user
    $text = if ($Mode -eq 'Restart') { "Deze computer start over $Minutes minuten opnieuw op. Sla uw werk op." }
    else { "$($user.title). Over $Minutes minuten worden Office-programma's gesloten. Sla uw werk op." }
    $tool = Get-YSSystemTool 'msg.exe'
    if (Test-Path -LiteralPath $tool) {
        try { $null = Invoke-YSProcess -FilePath $tool -Arguments ('* /TIME:{0} "{1}"' -f ($Minutes * 60), ($text -replace '"', "'")) -TimeoutMinutes 1 }
        catch { Write-YSLog "Ook het gewone Windows-bericht lukte niet: $($_.Exception.Message)" -Level warning }
    }
}

function Show-YSProgress {
    <#
    .SYNOPSIS
        Keeps signed-in users informed while Office is being replaced. Never lets a failing window stop the migration.
    #>
    param([Parameter(Mandatory)] [string] $Text, [int] $Step = 0, [switch] $Finished)
    if ($script:Context.DryRun) { return }
    try {
        $users = @(Get-YSSignedInUser)
        if ($users.Count -eq 0) { return }
        $folder = $script:Context.State.uiFolder
        $data = @{ message = $Text; step = $Step; finished = [bool]$Finished; updatedUtc = Format-YSUtc (Get-YSUtcNow) }
        $running = @(Get-ScheduledTask -TaskPath '\YellowSpring\' -TaskName 'OfficeMigrator melding *' -ErrorAction SilentlyContinue | Where-Object { $_.State -eq 'Running' })
        if ($running.Count -eq 0 -or -not $folder) {
            $folder = Initialize-YSUserFolder
            Write-YSDialogData -Folder $folder -Mode 'Progress' -Data $data
            foreach ($user in $users) { $null = Start-YSUserTask -User $user -Folder $folder -Mode 'Progress' }
        }
        else { Write-YSDialogData -Folder $folder -Mode 'Progress' -Data $data }
    }
    catch { Write-YSLog "Voortgang niet getoond: $($_.Exception.Message)" }
}

function Test-YSWindowOpen {
    @(Get-ScheduledTask -TaskPath '\YellowSpring\' -TaskName 'OfficeMigrator melding *' -ErrorAction SilentlyContinue | Where-Object { $_.State -eq 'Running' }).Count -gt 0
}

function Stop-YSProgress {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Closes our own window.')]
    param()
    foreach ($task in @(Get-ScheduledTask -TaskPath '\YellowSpring\' -TaskName 'OfficeMigrator melding *' -ErrorAction SilentlyContinue)) {
        Stop-ScheduledTask -InputObject $task -ErrorAction SilentlyContinue
        Unregister-ScheduledTask -InputObject $task -Confirm:$false -ErrorAction SilentlyContinue
    }
}

#endregion
