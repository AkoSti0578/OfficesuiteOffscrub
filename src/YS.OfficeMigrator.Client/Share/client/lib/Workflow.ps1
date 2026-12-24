# The state machine. Every phase ends with an outcome; the state is saved after every step, so a power cut or restart at
# any moment continues where it stopped.

$script:PhaseHandlers = @{
    precheck = 'Invoke-YSPrecheckPhase'; inventory = 'Invoke-YSInventoryPhase'; stage = 'Invoke-YSStagePhase'; user = 'Invoke-YSUserPhase'
    remove = 'Invoke-YSRemovePhase'; reboot = 'Invoke-YSRebootPhase'; install = 'Invoke-YSInstallPhase'; verify = 'Invoke-YSVerifyPhase'; report = 'Invoke-YSReportPhase'
}

#region Outcomes

function New-YSOutcome {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Only builds an object in memory.')]
    param(
        [Parameter(Mandatory)] [ValidateSet('next', 'wait', 'retry', 'finish')] [string] $Type,
        [string] $Phase,
        [int] $Minutes = 15,
        [string] $Status,
        [string] $Code,
        [string] $Message = ''
    )
    [pscustomobject]@{ type = $Type; phase = $Phase; minutes = $Minutes; status = $Status; code = $Code; message = $Message }
}

function Get-YSRetryDelay {
    # Before the removal there is no hurry. Afterwards the user may be without Office.
    param([Parameter(Mandatory)] [int] $Attempt, [bool] $RemovalStarted)
    $steps = if ($RemovalStarted) { 5, 15, 30, 60 } else { 15, 60, 240, 720, 1440 }
    $steps[[math]::Min([math]::Max($Attempt, 1), $steps.Count) - 1]
}

function Test-YSStopFile {
    <#
    .SYNOPSIS
        Looks for the emergency brake on the share. Returns stop, clear or unreachable.
    #>
    $share = $script:Context.Settings.paths.share
    try {
        # Listing the folder proves that "no STOP file" is an answer and not a lost connection.
        $names = @(Get-ChildItem -LiteralPath $share -Force -ErrorAction Stop | ForEach-Object { $_.Name })
        if ($names -contains 'STOP' -or $names -contains 'STOP.txt') { return 'stop' }
        $script:Context.State.lastStopCheckUtc = Format-YSUtc (Get-YSUtcNow)
        'clear'
    }
    catch { 'unreachable' }
}

function Test-YSStopCheckFresh {
    $last = ConvertTo-YSUtc $script:Context.State.lastStopCheckUtc
    $last -and ((Get-YSUtcNow) - $last).TotalHours -lt 24
}

#endregion

#region Main loop

function Start-YSWorkflow {
    <#
    .SYNOPSIS
        Runs the migration until it has to wait for something, and returns the state.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Has its own dry-run that shows more than WhatIf can.')]
    param()
    $context = $script:Context
    if ($context.DryRun) {
        $context.State = New-YSState
        Show-YSDryRun
        Add-YSTimeline 'Dit was een dry-run. Er is niets gewijzigd.'
        return $context.State
    }

    $context.State = Read-YSState
    if (-not $context.State -or ($context.State.manifestHash -ne $context.ManifestHash -and ($context.State.finished -or -not $context.State.removalStarted))) {
        $context.State = New-YSState
        Add-YSTimeline "Gestart in modus $(@{ inventory = 'Inventariseren'; pilot = 'Pilot'; production = 'Productie' }[$context.Settings.mode])." -EventId 900
        Save-YSState
    }
    $state = $context.State

    if ($state.finished) {
        Complete-YSCleanup
        return $state
    }
    if (-not (Test-YSTimeToRun)) {
        if (-not $state.statusSent) { $state.statusSent = Copy-YSOutbox; Save-YSState }
        return $state
    }

    foreach ($round in 1..60) {
        if (-not $state.removalStarted) {
            $brake = Test-YSStopFile
            if ($brake -eq 'stop') {
                $null = Set-YSOutcome (New-YSOutcome -Type wait -Minutes 15 -Message 'Noodrem: er staat een STOP-bestand op de share. Er wordt niets gewijzigd.')
                break
            }
        }
        if ($state.removalStarted) { Set-YSStayAwake $true }
        $state.status = if ($state.removalStarted -and $state.status -eq 'critical') { 'critical' } else { 'running' }
        $phase = $state.phase
        try { $outcome = & $script:PhaseHandlers[$phase] }
        catch {
            Write-YSLog "Onverwachte fout in fase $($phase): $($_.Exception.Message) $($_.ScriptStackTrace)" -Level error
            $outcome = Get-YSErrorOutcome -Phase $phase -Message $_.Exception.Message
        }
        if (-not (Set-YSOutcome $outcome)) { break }
    }
    if ($state.removalStarted) { Set-YSStayAwake $false }
    if ($state.finished) { Complete-YSCleanup }
    $state
}

function Get-YSErrorOutcome {
    <#
    .SYNOPSIS
        What to do after an error nobody expected. After the removal has started, the same error must never keep the
        machine from reaching the installation.
    #>
    param([Parameter(Mandatory)] [string] $Phase, [string] $Message)
    $state = $script:Context.State
    $status = $null
    if ($state.removalStarted) {
        $state.unexpectedErrors = [int]$state.unexpectedErrors + 1
        if ($Phase -in 'remove', 'reboot' -and $state.unexpectedErrors -ge 3) {
            $state.unexpectedErrors = 0
            Add-YSTimeline "Onverwachte fout: $Message De migratie gaat verder met installeren." -Level warning
            return New-YSOutcome -Type next -Phase install
        }
        if ($script:Context.Settings.install.enabled -and -not $state.installed) { $status = 'critical' }
        elseif ($state.unexpectedErrors -ge 10) { return New-YSOutcome -Type finish -Status failed -Message "Gestopt na $($state.unexpectedErrors) onverwachte fouten: $Message" }
    }
    New-YSOutcome -Type retry -Status $status -Code ('ERROR-' + $Phase.ToUpperInvariant()) -Message $Message
}

function Test-YSTimeToRun {
    $state = $script:Context.State
    $notBefore = ConvertTo-YSUtc $state.notBeforeUtc
    if (-not $notBefore -or (Get-YSUtcNow) -ge $notBefore) { return $true }
    # Waiting for a restart ends with the restart, not with the clock.
    if ($state.reboot.bootTimeUtc -and (Test-YSRebooted)) { return $true }
    # A clock that was far ahead must not stop a machine for years.
    ($notBefore - (Get-YSUtcNow)).TotalDays -gt 8
}

function Set-YSOutcome {
    <#
    .SYNOPSIS
        Applies an outcome to the state, saves it and reports it. Returns true when the next phase can start right away.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Updates the state object.')]
    param([Parameter(Mandatory)] $Outcome)
    $state = $script:Context.State
    $now = Get-YSUtcNow
    $state.notBeforeUtc = $null
    $state.nextAttemptUtc = $null
    $continue = $false

    switch ($Outcome.type) {
        'next' {
            # The message is about the phase that just ended.
            if ($Outcome.message) { Add-YSTimeline $Outcome.message }
            $state.phase = $Outcome.phase
            $continue = $true
        }
        'wait' {
            if ($Outcome.phase) { $state.phase = $Outcome.phase }
            if ($state.status -ne 'critical') { $state.status = if ($Outcome.status) { $Outcome.status } else { 'waiting' } }
            $state.message = $Outcome.message
            Add-YSTimeline $Outcome.message -Level $(if ($state.status -eq 'attention') { 'warning' } else { 'info' })
            $state.notBeforeUtc = Format-YSUtc $now.AddMinutes($Outcome.minutes)
            $state.nextAttemptUtc = $state.notBeforeUtc
        }
        'retry' {
            $state.lastError = [pscustomobject]@{ code = $Outcome.code; message = $Outcome.message; phase = $state.phase }
            Add-YSTimeline $Outcome.message -Level error -EventId 930
            if ($Outcome.phase) { $state.phase = $Outcome.phase }
            $state.message = $Outcome.message
            if (-not $state.removalStarted) { $state.attempts = [int]$state.attempts + 1 }
            if (-not $state.removalStarted -and $state.attempts -ge $script:Context.Settings.client.maxAttempts) {
                Complete-YSMigration -Status failed -Message "Gestopt na $($state.attempts) pogingen: $($Outcome.message)"
                return $false
            }
            $attempt = if ($state.removalStarted) { [math]::Max([int]$state.installAttempts, [int]$state.removalRounds) } else { [int]$state.attempts }
            $delay = if ($Outcome.minutes -ne 15) { $Outcome.minutes } else { Get-YSRetryDelay -Attempt $attempt -RemovalStarted $state.removalStarted }
            if ($Outcome.status) { $state.status = $Outcome.status } elseif ($state.status -ne 'critical') { $state.status = 'waiting' }
            $state.notBeforeUtc = Format-YSUtc $now.AddMinutes($delay)
            $state.nextAttemptUtc = $state.notBeforeUtc
        }
        'finish' {
            Complete-YSMigration -Status $Outcome.status -Message $Outcome.message
            return $false
        }
    }
    Save-YSState
    $state.statusSent = [bool](Send-YSStatus)
    Save-YSState
    $continue
}

#endregion

#region Phases 1 to 4: nothing on the machine changes

function Invoke-YSPrecheckPhase {
    $settings = $script:Context.Settings
    $state = $script:Context.State
    $os = Get-YSOperatingSystem
    if ($settings.mode -eq 'inventory') { return New-YSOutcome -Type next -Phase inventory }

    $client = $settings.client
    if ($os.productType -eq 'domainController' -and -not $client.allowDomainControllers) {
        return New-YSOutcome -Type finish -Status attention -Message 'Overgeslagen: dit is een domeincontroller.'
    }
    if ($os.multiSession -and -not $client.allowMultiSessionHosts) {
        return New-YSOutcome -Type finish -Status attention -Message 'Overgeslagen: hier werken meerdere gebruikers tegelijk (RDS of AVD). Gebruik daarvoor een golden image.'
    }
    if ($os.productType -eq 'server' -and -not $os.multiSession -and -not $client.allowServers) {
        return New-YSOutcome -Type finish -Status attention -Message 'Overgeslagen: dit is een server.'
    }
    if ($settings.install.enabled) {
        if ([int]$os.build -lt 14393) { return New-YSOutcome -Type finish -Status attention -Message "Overgeslagen: Microsoft 365 Apps ondersteunt $($os.name) niet." }
        if (-not $os.is64Bit -and [int]$settings.install.architecture -eq 64) { return New-YSOutcome -Type finish -Status attention -Message 'Overgeslagen: 64-bits Office kan niet op een 32-bits Windows.' }
    }

    $needed = if ($settings.install.enabled) { 10 } else { 2 }
    if (Test-Path -LiteralPath $script:Context.SourceFolder) { $needed = 6 }
    $free = Get-YSFreeSpaceGB
    if ($free -lt $needed) { return New-YSOutcome -Type retry -Code 'DISK' -Message "Te weinig ruimte op de systeemschijf: $free GB vrij, $needed GB nodig." }

    if (Test-YSPendingReboot) {
        $waiting = ((Get-YSUtcNow) - (ConvertTo-YSUtc $state.startedUtc)).TotalDays
        if ($waiting -lt 3) { return New-YSOutcome -Type wait -Minutes 60 -Message 'Windows wacht nog op een herstart van eerdere updates.' }
        Add-YSTimeline 'De herstart voor eerdere updates blijft uit; de migratie gaat toch verder.' -Level warning
    }
    New-YSOutcome -Type next -Phase inventory
}

function Get-YSCapability {
    # Which engines work on this machine, and why not.
    $engines = $script:Context.Settings.engines
    $removal = $script:Context.Settings.removal
    $result = [pscustomobject]@{ offScrub = $false; offScrubReason = ''; getHelp = $false; getHelpReason = ''; getHelpSelectsVersion = [bool]$engines.getHelpSelectsVersion; withoutUninstaller = @() }
    if (-not $removal.enabled) { return $result }
    if (-not $engines.offScrub) { $result.offScrubReason = 'de OffScrub-scripts zitten niet in dit pakket' }
    elseif (-not (Test-YSVBScript)) { $result.offScrubReason = 'VBScript werkt niet op deze machine' }
    else { $result.offScrub = $true }
    $expires = ConvertTo-YSUtc $engines.getHelpExpiresUtc
    if (-not $engines.getHelp) { $result.getHelpReason = 'Get Help zit niet in dit pakket' }
    elseif ($expires -and (Get-YSUtcNow) -ge $expires) { $result.getHelpReason = "Get Help is verlopen op $($expires.ToString('d-M-yyyy')); ververs het pakket" }
    # Without a restart its work in the background could still be going on and take the new Office along.
    elseif (-not $engines.getHelpSelectsVersion -and $script:Context.Settings.user.restart -eq 'never') { $result.getHelpReason = 'Get Help heeft een herstart nodig en herstarten staat uit' }
    else { $result.getHelp = $true }
    $result
}

function Get-YSCurrentPlan {
    param([Parameter(Mandatory)] $Inventory)
    $installing = $script:Context.Settings.install.enabled
    $capabilities = Get-YSCapability
    $capabilities.withoutUninstaller = @(Get-YSTargetWithoutUninstaller -Products @($Inventory.products))
    New-YSPlan -Products @($Inventory.products) -Capabilities $capabilities `
        -SystemLanguage $(if ($installing) { Get-YSSystemLanguage } else { '' }) -TemplateProducts $(if ($installing) { @(Get-YSTemplateProduct) } else { @() })
}

function Invoke-YSInventoryPhase {
    $settings = $script:Context.Settings
    $state = $script:Context.State
    $inventory = Get-YSInventory
    $state.before = @($inventory.products)
    $state.addIns32 = @($inventory.addIns32)
    $state.hasPublisher = $inventory.hasPublisher
    $found = Format-YSProductList $inventory.products
    Write-YSFileAtomic -Path (Join-Path $script:Context.StateFolder 'inventory.json') -Text ($inventory | ConvertTo-Json -Depth 6)
    Add-YSTimeline "Gevonden: $found."
    if ($settings.mode -eq 'inventory') { return New-YSOutcome -Type finish -Status inventoried -Message "Gevonden: $found." }

    if ($inventory.hasPublisher -and $settings.install.enabled) {
        Add-YSTimeline 'Publisher staat op deze machine en werkt niet meer binnen Microsoft 365. Voor .pub-bestanden is een andere oplossing nodig.' -Level warning
    }
    if ($inventory.addIns32.Count -gt 0 -and $settings.install.enabled -and [int]$settings.install.architecture -eq 64) {
        Add-YSTimeline "Deze invoegtoepassingen zijn alleen 32-bits en laden niet in 64-bits Office: $($inventory.addIns32 -join ', ')." -Level warning
    }

    $plan = Get-YSCurrentPlan -Inventory $inventory
    $state.plan = $plan
    foreach ($note in $plan.notes) { Add-YSTimeline $note }
    if ($plan.action -eq 'migrate' -and (Test-YSNoOfficeToReplace $inventory.products)) {
        return New-YSOutcome -Type finish -Status attention -Message 'Overgeslagen: er staat geen Office op deze machine, en het pakket vervangt alleen bestaande Office.'
    }
    switch ($plan.action) {
        'none' {
            $state.after = $state.before
            return New-YSOutcome -Type finish -Status completed -Message 'Er hoeft niets te gebeuren: deze machine voldoet al.'
        }
        # Nothing was changed yet. Look again tomorrow; the engineer may have solved it by then.
        'blocked' { return New-YSOutcome -Type wait -Phase precheck -Minutes 1440 -Status attention -Message ($plan.blocked -join ' ') }
    }
    $phase = if ($plan.install -and $plan.install.needed) { 'stage' } else { 'user' }
    New-YSOutcome -Type next -Phase $phase -Message ('Plan: ' + (Format-YSPlan $plan))
}

function Test-YSNoOfficeToReplace {
    # A choice of the engineer: machines that never had Office do not get it now either.
    param([AllowEmptyCollection()] [object[]] $Products)
    $install = $script:Context.Settings.install
    [bool]$install.onlyWhereOffice -and $install.enabled -and @($Products | Where-Object { $_.family -in 'suite', 'visio', 'project' }).Count -eq 0
}

function Format-YSPlan {
    param([Parameter(Mandatory)] $Plan)
    $parts = @()
    foreach ($step in @($Plan.remove)) { $parts += "$($step.title) verwijderen" }
    if ($Plan.install -and $Plan.install.needed) { $parts += "$($Plan.install.products -join ' en ') installeren ($($Plan.install.architecture), $($Plan.install.languages -join ', '))" }
    ($parts -join ', ') + '.'
}

function Get-YSPlanFingerprint {
    param([Parameter(Mandatory)] $Plan)
    $install = if ($Plan.install) { '{0};{1};{2};{3};{4}' -f $Plan.install.needed, ($Plan.install.products -join ','), ($Plan.install.languages -join ','), $Plan.install.architecture, $Plan.install.migrateArch }
    '{0}#{1}#{2}' -f $Plan.action, (@($Plan.remove | ForEach-Object { $engines = $_.engines -join '+'; $_.targets | ForEach-Object { "$_ $engines" } } | Sort-Object) -join ','), $install
}

function Invoke-YSStagePhase {
    $state = $script:Context.State
    $delay = [int]$script:Context.Settings.user.randomDelayMinutes
    if ($delay -gt 0 -and -not $state.stageDelayed) {
        $state.stageDelayed = $true
        $minutes = Get-Random -Minimum 0 -Maximum ($delay + 1)
        if ($minutes -gt 0) { return New-YSOutcome -Type wait -Minutes $minutes -Message 'Wacht even met kopiëren, zodat niet alle machines tegelijk beginnen.' }
    }
    if ($script:Context.Settings.client.requireAcPower -and (Test-YSOnBattery)) { return New-YSOutcome -Type wait -Minutes 30 -Message 'Wacht op netstroom.' }
    try { $state.source = Invoke-YSStaging -InstallPlan $state.plan.install -Attempt ([int]$state.attempts) }
    catch {
        $state.source = $null
        $problem = $_.Exception.Message
        # A laptop that is away for weeks is not a failed machine. What was already copied stays.
        if (-not (Test-YSSourceReachable) -and ((Get-YSUtcNow) - (ConvertTo-YSUtc $state.startedUtc)).TotalDays -lt 30) {
            return New-YSOutcome -Type wait -Minutes 60 -Message 'Geen verbinding met de share of het internet. De installatiebestanden komen later.'
        }
        return New-YSOutcome -Type retry -Code 'SOURCE' -Message "De installatiebestanden zijn nog niet compleet. $problem"
    }
    New-YSOutcome -Type next -Phase user -Message "Microsoft 365 versie $($state.source.version) staat klaar en is gecontroleerd."
}

function Invoke-YSUserPhase {
    $state = $script:Context.State
    $settings = $script:Context.Settings
    $wait = Get-YSReadiness
    if ($wait) { return $wait }

    $approved = ConvertTo-YSUtc $state.user.approvedUtc
    $users = @(Get-YSSignedInUser)
    $apps = @(Get-YSOfficeProcess)
    if ($approved -and ((Get-YSUtcNow) - $approved).TotalHours -lt 4 -and ($apps.Count -eq 0 -or $state.user.forced)) {
        return New-YSOutcome -Type next -Phase remove
    }

    $now = Get-YSLocalNow
    $next = ConvertTo-YSUtc $state.user.nextPromptUtc
    $nextLocal = if ($next) { $next.ToLocalTime() } else { $null }
    $decision = Get-YSUserDecision -Now $now -UserPresent ($users.Count -gt 0) -AppsRunning ($apps.Count -gt 0) -DeferralsUsed $state.user.deferralsUsed -NextPrompt $nextLocal
    Write-YSLog "Gebruiker: $($decision.action) - $($decision.reason)"

    switch ($decision.action) {
        'wait' { return New-YSOutcome -Type wait -Minutes ([math]::Max(5, [math]::Min(1440, [math]::Ceiling(($decision.until - $now).TotalMinutes)))) -Message $decision.reason }
        'proceed' {
            $state.user.approvedUtc = Format-YSUtc (Get-YSUtcNow)
            $state.user.forced = $decision.overdue
            return New-YSOutcome -Type next -Phase remove -Message $decision.reason
        }
    }

    $deadline = ConvertTo-YSLocal $settings.user.deadline
    $data = @{
        canPostpone = $decision.canPostpone; left = $decision.left; deferralHours = $settings.user.deferralHours
        countsDeferrals = $settings.user.behaviour -eq 'notify'; countdownMinutes = $settings.user.closeAppsCountdownMinutes
        deadline = if ($deadline) { $deadline.ToString('yyyy-MM-ddTHH:mm:ss') } else { $null }
    }
    if ($decision.action -eq 'final') {
        Add-YSTimeline 'De uiterste datum is voorbij; de gebruiker krijgt een laatste waarschuwing met aftelklok.'
        $null = Show-YSUserDialog -Mode Final -Users $users -Data $data -TimeoutMinutes ($settings.user.closeAppsCountdownMinutes + 2)
        $answer = Resolve-YSUserAnswer -Decision $decision -Code $null -Now (Get-YSLocalNow) -AppsRunning $false
    }
    else {
        $code = Show-YSUserDialog -Mode Prompt -Users $users -Data $data -TimeoutMinutes 60
        $answer = Resolve-YSUserAnswer -Decision $decision -Code $code -Now (Get-YSLocalNow) -AppsRunning (@(Get-YSOfficeProcess).Count -gt 0)
    }

    if ($answer.countDeferral) { $state.user.deferralsUsed = [int]$state.user.deferralsUsed + 1 }
    if ($answer.action -eq 'proceed') {
        $state.user.approvedUtc = Format-YSUtc (Get-YSUtcNow)
        $state.user.forced = $decision.overdue
        $state.user.nextPromptUtc = $null
        return New-YSOutcome -Type next -Phase remove -Message $answer.reason
    }
    $until = $answer.next
    if ($deadline -and $until -gt $deadline) { $until = $deadline }
    $state.user.nextPromptUtc = Format-YSUtc $until.ToUniversalTime()
    New-YSOutcome -Type wait -Minutes ([math]::Max(1, [math]::Ceiling(($until - (Get-YSLocalNow)).TotalMinutes))) -Message $answer.reason
}

function Get-YSReadiness {
    # Conditions that can change at any moment and therefore are checked again right before the work starts.
    if ($script:Context.Settings.client.requireAcPower -and (Test-YSOnBattery)) { return New-YSOutcome -Type wait -Minutes 15 -Message 'Wacht op netstroom.' }
    if (Test-YSInstallerBusy) { return New-YSOutcome -Type wait -Minutes 10 -Message 'Er loopt een andere installatie.' }
    $free = Get-YSFreeSpaceGB
    if ($script:Context.Settings.install.enabled -and $free -lt 4) { return New-YSOutcome -Type retry -Code 'DISK' -Message "Te weinig ruimte op de systeemschijf: $free GB vrij, 4 GB nodig." }
}

#endregion

#region Phases 5 to 9

function Invoke-YSRemovePhase {
    $state = $script:Context.State
    $settings = $script:Context.Settings

    if (-not $state.removalStarted) {
        # Days may have passed since the inventory. Look again before doing anything that cannot be undone.
        $inventory = Get-YSInventory
        $fresh = Get-YSCurrentPlan -Inventory $inventory
        if ((Get-YSPlanFingerprint $fresh) -ne (Get-YSPlanFingerprint $state.plan)) {
            $state.source = $null
            return New-YSOutcome -Type next -Phase inventory -Message 'De machine is intussen veranderd; het plan wordt opnieuw gemaakt.'
        }
        $wait = Get-YSReadiness
        if ($wait) { $wait.phase = 'user'; return $wait }
        if (-not (Test-YSStopCheckFresh)) { return New-YSOutcome -Type wait -Phase user -Minutes 30 -Message 'De share was vandaag niet bereikbaar, dus de noodrem is niet te controleren. Er wordt nog niets gewijzigd.' }
        if (@(Get-YSOfficeProcess).Count -gt 0 -and -not $state.user.forced) {
            $state.user.approvedUtc = $null
            return New-YSOutcome -Type next -Phase user
        }
        $needsInternet = @($fresh.remove | Where-Object { @($_.engines).Count -gt 0 -and $_.engines[0] -eq 'gethelp' }).Count -gt 0
        if ($needsInternet -and -not (Test-YSInternet)) { return New-YSOutcome -Type wait -Phase user -Minutes 60 -Message 'Get Help heeft internet nodig en dat is er nu niet. Er wordt nog niets gewijzigd.' }
    }
    if (@($state.plan.remove).Count -eq 0) { return New-YSOutcome -Type next -Phase install }

    try { $permit = Request-YSRemovalPermit }
    catch {
        $state.source = $null
        if ($state.removalStarted) {
            Add-YSTimeline $_.Exception.Message -Level warning
            return New-YSOutcome -Type next -Phase install
        }
        return New-YSOutcome -Type retry -Phase stage -Code 'SOURCE' -Message $_.Exception.Message
    }

    if (-not $state.removalStarted) {
        $state.removalStarted = $true
        Add-YSTimeline 'Verwijderen van oude Office begint. Vanaf nu maakt deze machine de migratie altijd af.' -EventId 901
        Save-YSState
        $null = Send-YSStatus
    }
    $state.removalRounds = [int]$state.removalRounds + 1
    $total = @($state.plan.remove).Count
    $number = 0
    foreach ($step in @($state.plan.remove)) {
        $number++
        if ($step.done) { continue }
        Show-YSProgress -Text "Oude versie verwijderen: $($step.title) ($number van $total)" -Step 1
        $result = Invoke-YSRemovalStep -Step $step -Permit $permit
        $step.done = [bool]$result.done
        if ($result.reboot) { $state.reboot.needed = $true }
        if ($result.done) { Add-YSTimeline "$($step.title) is verwijderd. $($result.text)" }
        else { Add-YSTimeline "$($step.title) is nog niet weg. $($result.text)" -Level warning }
        Save-YSState
    }

    $open = @($state.plan.remove | Where-Object { -not $_.done })
    $rebootAllowed = $settings.user.restart -ne 'never'
    if ($open.Count -eq 0) {
        $state.removalDone = $true
        if ($state.reboot.needed -and $rebootAllowed) { return Request-YSReboot -Next 'install' }
        return New-YSOutcome -Type next -Phase install
    }
    if ($state.removalRounds -lt 3) {
        if ($state.reboot.needed -and $rebootAllowed) { return Request-YSReboot -Next 'remove' }
        if (-not $state.reboot.needed) { return New-YSOutcome -Type retry -Code 'REMOVE' -Message "$(@($open | ForEach-Object { $_.title }) -join ', ') kon niet verwijderd worden. Nieuwe poging volgt." }
    }
    # A user without Office is worse than an old remnant.
    Add-YSTimeline 'Niet alles kon verwijderd worden. De migratie gaat verder met installeren.' -Level warning
    New-YSOutcome -Type next -Phase install
}

function Request-YSReboot {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Updates the state object.')]
    param([Parameter(Mandatory)] [string] $Next)
    $state = $script:Context.State
    $state.reboot.next = $Next
    $state.reboot.requestedUtc = $null
    $state.reboot.bootTimeUtc = Format-YSUtc (Get-YSBootTime)
    $state.reboot.requests = 0
    New-YSOutcome -Type next -Phase reboot
}

function Test-YSRebooted {
    $before = ConvertTo-YSUtc $script:Context.State.reboot.bootTimeUtc
    # The boot time is calculated from the clock and shifts a little when the clock is corrected.
    $before -and ((Get-YSBootTime) - $before).TotalSeconds -gt 90
}

function Invoke-YSRebootPhase {
    $state = $script:Context.State
    $settings = $script:Context.Settings
    if (Test-YSRebooted) {
        $state.reboot.needed = $false
        $state.reboot.bootTimeUtc = $null
        return New-YSOutcome -Type next -Phase $state.reboot.next -Message 'De computer is opnieuw gestart.'
    }
    if ([int]$state.reboot.requests -ge 3) {
        $state.reboot.bootTimeUtc = $null
        # Asking again at the end would only bother the user.
        $state.finalRebootDone = $true
        Add-YSTimeline 'De computer start niet opnieuw op. De migratie gaat zonder herstart verder.' -Level warning
        return New-YSOutcome -Type next -Phase $state.reboot.next
    }
    $state.reboot.requests = [int]$state.reboot.requests + 1
    $state.reboot.requestedUtc = Format-YSUtc (Get-YSUtcNow)
    $users = @(Get-YSSignedInUser)
    if ($users.Count -gt 0) {
        $minutes = [int]$settings.user.restartCountdownMinutes
        $null = Show-YSUserDialog -Mode Restart -Users $users -Data @{ countdownMinutes = $minutes; resumes = $state.reboot.next -ne 'report' } -TimeoutMinutes ($minutes + 2)
    }
    Add-YSTimeline 'De computer start opnieuw op.'
    Save-YSState
    Restart-YSComputer -Reason 'Office wordt vernieuwd. De computer start opnieuw op.'
    New-YSOutcome -Type wait -Minutes 10 -Message 'Wacht op de herstart.'
}

function Invoke-YSInstallPhase {
    $state = $script:Context.State
    $plan = $state.plan.install
    if (-not $plan -or -not $plan.needed) { return New-YSOutcome -Type next -Phase verify }
    if (Test-YSInstallerBusy) {
        # An installation that hangs must not keep a user without Office.
        $state.installerWaits = [int]$state.installerWaits + 1
        if (-not $state.removalStarted -or $state.installerWaits -le 12) { return New-YSOutcome -Type wait -Minutes 5 -Message 'Er loopt een andere installatie; daarna gaat het verder.' }
        Add-YSTimeline 'Een andere installatie blijft al een uur hangen. Microsoft 365 wordt toch geïnstalleerd.' -Level warning
    }

    # Changing the bitness removes the current installation first, so this is a point of no return as well.
    if ($plan.migrateArch -and -not $state.removalStarted) {
        if (-not $state.source) { return New-YSOutcome -Type next -Phase stage }
        $check = Test-YSOfficeSource -InstallPlan $plan -Kind $state.source.kind
        if (-not $check.ok) { $state.source = $null; return New-YSOutcome -Type retry -Phase stage -Code 'SOURCE' -Message $check.reason }
        $state.removalStarted = $true
        Save-YSState
    }

    $state.installAttempts = [int]$state.installAttempts + 1
    Show-YSProgress -Text 'Microsoft 365 installeren' -Step 2
    try {
        # Two attempts per source: when the files are fine but the installation is not, the other source gets its turn.
        if ($state.installAttempts -gt 2 -and $state.installAttempts % 2 -eq 1) { $state.source = $null }
        if (-not $state.source) { $state.source = Invoke-YSStaging -InstallPlan $plan -Attempt ([math]::Floor(([int]$state.installAttempts - 1) / 2)) }
        Save-YSState
        $result = Invoke-YSOfficeSetup -InstallPlan $plan -Source $state.source -Attempt ([int]$state.installAttempts)
        if ($result.reboot) { $state.reboot.needed = $true }
        Add-YSTimeline "Installatie van Microsoft 365: $($result.text)." -Level $(if ($result.outcome -eq 'failed') { 'warning' } else { 'info' })
    }
    catch {
        $state.source = $null
        return New-YSInstallFailure -Message "Installeren is niet gelukt. $($_.Exception.Message)"
    }
    # The exit code is not proof. The next phase looks at what is really installed.
    New-YSOutcome -Type next -Phase verify
}

function New-YSInstallFailure {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Only builds an object in memory.')]
    param([Parameter(Mandatory)] [string] $Message)
    $state = $script:Context.State
    $status = $null
    $products = @((Get-YSInventory).products)
    $state.after = $products
    if ($state.removalStarted) {
        if (Test-YSWorkingOffice -Products $products) {
            $state.status = 'waiting'
            # Office still works, so trying forever helps nobody.
            if ([int]$state.installAttempts -ge 10) { return New-YSOutcome -Type finish -Status failed -Message "Gestopt na $($state.installAttempts) pogingen; er staat nog wel een werkende Office. $Message" }
        }
        else {
            $status = 'critical'
            Write-YSEvent -Message "Deze machine heeft op dit moment geen Office. $Message" -Level error -EventId 940
        }
        Show-YSProgress -Text 'Het installeren duurt langer dan verwacht. We proberen het automatisch opnieuw.' -Step 2
    }
    New-YSOutcome -Type retry -Phase install -Status $status -Code 'INSTALL' -Message $Message
}

function Invoke-YSVerifyPhase {
    $state = $script:Context.State
    Show-YSProgress -Text 'Controleren of alles goed staat' -Step 3
    $products = @((Get-YSInventory).products)
    $state.after = $products
    $install = $state.plan.install
    if ($install) {
        $check = Test-YSInstallation -InstallPlan $install -Products $products -ExpectedVersion $(if ($install.needed -and $state.source) { $state.source.version })
        if (-not $check.ok) { return New-YSInstallFailure -Message ('De controle is niet goed. ' + ($check.problems -join ' ')) }
        foreach ($warning in $check.warnings) { Add-YSTimeline $warning -Level warning }
        $state.installed = $true
        $state.status = 'running'
    }
    # With a clean reinstall the new installation has the same product ID as the one that was removed.
    $new = if ($install) { @($install.products) } else { @() }
    $old = @($products | Where-Object { -not ($_.technology -eq 'C2R' -and $_.major -eq 16 -and $new -contains $_.productId) })
    foreach ($step in @($state.plan.remove)) { $step.done = @(Get-YSRemainingTarget -Step $step -Products $old).Count -eq 0 }
    New-YSOutcome -Type next -Phase report
}

function Invoke-YSReportPhase {
    $state = $script:Context.State
    $restart = $script:Context.Settings.user.restart
    if (($restart -eq 'always' -or ($restart -eq 'ifNeeded' -and $state.reboot.needed)) -and -not $state.finalRebootDone) {
        $state.finalRebootDone = $true
        Show-YSProgress -Text 'Klaar. De computer moet nog opnieuw opstarten.' -Step 4
        return Request-YSReboot -Next 'report'
    }
    if ($state.reboot.needed -and $restart -ne 'always') { Add-YSTimeline 'Bij de volgende herstart ruimt Windows de laatste bestanden op.' }

    $left = @($state.plan.remove | Where-Object { -not $_.done } | ForEach-Object { $_.title })
    $now = Format-YSProductList $state.after
    if ($left.Count -eq 0) { return New-YSOutcome -Type finish -Status completed -Message "Klaar. Nu geïnstalleerd: $now." }
    if ($state.plan.install) { return New-YSOutcome -Type finish -Status attention -Message "Microsoft 365 werkt, maar $($left -join ', ') kon niet verwijderd worden." }
    New-YSOutcome -Type finish -Status failed -Message "$($left -join ', ') kon niet verwijderd worden."
}

function Complete-YSMigration {
    param([Parameter(Mandatory)] [string] $Status, [Parameter(Mandatory)] [string] $Message)
    $state = $script:Context.State
    $state.status = $Status
    $state.message = $Message
    $state.finished = $true
    $state.notBeforeUtc = $null
    $state.nextAttemptUtc = $null
    $state.completedUtc = Format-YSUtc (Get-YSUtcNow)
    if ($Status -ne 'failed') { $state.lastError = $null }
    $level = @{ failed = 'error'; attention = 'warning' }[$Status]
    if (-not $level) { $level = 'info' }
    Add-YSTimeline $Message -Level $level -EventId $(if ($Status -eq 'failed') { 930 } else { 902 })
    if ($state.removalStarted) { Show-YSProgress -Text $(if ($Status -eq 'failed') { 'Het is niet helemaal gelukt. De beheerder weet ervan.' } else { 'Klaar. U kunt Office weer gebruiken.' }) -Step 4 -Finished }
    Save-YSState
    $state.statusSent = [bool](Send-YSStatus)
    Save-YSState
}

function Complete-YSCleanup {
    <#
    .SYNOPSIS
        Removes everything that is no longer needed, but only after the result has reached the log share or two weeks passed.
    #>
    $state = $script:Context.State
    if (-not $state.statusSent) { $state.statusSent = Copy-YSOutbox; Save-YSState }
    $completed = ConvertTo-YSUtc $state.completedUtc
    if (-not $state.statusSent -and $completed -and ((Get-YSUtcNow) - $completed).TotalDays -lt 14) { return }

    # Leave the user the time to read that it is finished.
    if ($completed -and ((Get-YSUtcNow) - $completed).TotalMinutes -lt 60 -and (Test-YSWindowOpen)) { return }
    Stop-YSProgress
    Remove-YSUserFolder
    Save-YSState

    $done = Join-Path $script:Context.Root 'done'
    if (-not (Test-Path -LiteralPath $done)) { $null = New-Item -ItemType Directory -Path $done -Force }
    if ($state.manifestHash) { Write-YSFileAtomic -Path (Join-Path $done $state.manifestHash) -Text "$($state.status) $($state.completedUtc)" }
    Write-YSLog 'Opruimen: de tijdelijke bestanden en de lokale taak worden verwijderd.'
    foreach ($folder in $script:Context.SourceFolder, (Join-Path $script:Context.Root 'packages')) {
        if (Test-Path -LiteralPath $folder) { Remove-Item -LiteralPath $folder -Recurse -Force -ErrorAction SilentlyContinue }
    }
    Unregister-YSClientTask
}

function Unregister-YSClientTask {
    Unregister-ScheduledTask -TaskPath '\YellowSpring\' -TaskName 'OfficeMigrator' -Confirm:$false -ErrorAction SilentlyContinue
}

#endregion

#region Dry-run

function Show-YSDryRun {
    <#
    .SYNOPSIS
        Walks through all nine phases with the real inventory of this machine and tells what would happen. Changes nothing.
    #>
    $context = $script:Context
    $settings = $context.Settings
    $state = $context.State
    $say = { param($phase, $text) $state.phase = $phase; Add-YSTimeline $text }

    & $say 'precheck' '1. Voorcontrole'
    $outcome = Invoke-YSPrecheckPhase
    if ($outcome.type -ne 'next') { & $say 'precheck' "Zou hier stoppen of wachten: $($outcome.message)" }
    & $say 'precheck' "Noodrem: $(@{ stop = 'AAN, er zou niets gebeuren'; clear = 'uit'; unreachable = 'niet te controleren, de share is niet bereikbaar' }[(Test-YSStopFile)])."

    & $say 'inventory' '2. Inventarisatie'
    $inventory = Get-YSInventory
    $state.before = @($inventory.products)
    $state.addIns32 = @($inventory.addIns32)
    $state.hasPublisher = $inventory.hasPublisher
    & $say 'inventory' "Gevonden: $(Format-YSProductList $inventory.products)."
    if ($settings.mode -eq 'inventory') {
        $state.status = 'inventoried'; $state.finished = $true
        & $say 'report' 'Zou nu het resultaat naar de logshare sturen en stoppen (modus Inventariseren).'
        return
    }
    $capabilities = Get-YSCapability
    & $say 'inventory' "OffScrub: $(if ($capabilities.offScrub) { 'bruikbaar' } else { $capabilities.offScrubReason }). Get Help: $(if ($capabilities.getHelp) { 'bruikbaar' } else { $capabilities.getHelpReason })."
    $plan = Get-YSCurrentPlan -Inventory $inventory
    $state.plan = $plan
    foreach ($note in $plan.notes) { & $say 'inventory' $note }
    if ($plan.action -eq 'blocked') { $state.status = 'attention'; & $say 'inventory' "Zou NIET beginnen: $($plan.blocked -join ' ')"; return }
    if ($plan.action -eq 'none') { $state.status = 'completed'; $state.finished = $true; & $say 'inventory' 'Er hoeft niets te gebeuren: deze machine voldoet al.'; return }
    if (Test-YSNoOfficeToReplace $inventory.products) { $state.status = 'attention'; $state.finished = $true; & $say 'inventory' 'Zou deze machine overslaan: er staat geen Office.'; return }
    & $say 'inventory' "Plan: $(Format-YSPlan $plan)"

    & $say 'stage' '3. Klaarzetten'
    if ($plan.install -and $plan.install.needed) {
        foreach ($kind in @(Get-YSSourceOrder)) {
            if ($kind -eq 'share') {
                $files = @(Get-YSShareSourceFile -Languages (Get-YSNeededLanguage $plan.install))
                $size = ($files | Measure-Object -Property size -Sum).Sum / 1GB
                & $say 'stage' ("Zou {0} bestanden ({1:N1} GB) van de share kopiëren en elk controlegetal vergelijken." -f $files.Count, $size)
            }
            else { & $say 'stage' "Zou de bestanden van het Office CDN downloaden met: setup.exe /download. Configuratie: $(New-YSConfiguration -InstallPlan $plan.install -Purpose Download -SourcePath (Get-YSSourcePath -Kind cdn))" }
        }
    }
    else { & $say 'stage' 'Er hoeft niets geïnstalleerd te worden.' }

    & $say 'user' '4. Gebruiker'
    $users = @(Get-YSSignedInUser)
    $apps = @(Get-YSOfficeProcess | ForEach-Object { $_.Name } | Sort-Object -Unique)
    $decision = Get-YSUserDecision -Now (Get-YSLocalNow) -UserPresent ($users.Count -gt 0) -AppsRunning ($apps.Count -gt 0)
    & $say 'user' "Aangemeld: $($users.Count). Open Office-programma's: $(if ($apps) { $apps -join ', ' } else { 'geen' }). Beslissing: $(@{ proceed = 'doorgaan'; prompt = 'vragen'; final = 'laatste waarschuwing met aftelklok'; wait = 'wachten' }[$decision.action]). $($decision.reason)"

    & $say 'remove' '5. Verwijderen'
    if (@($plan.remove).Count -eq 0) { & $say 'remove' 'Er hoeft niets verwijderd te worden.' }
    foreach ($step in @($plan.remove)) { & $say 'remove' "Zou $($step.title) verwijderen ($($step.products -join ', ')) met: $(Get-YSCommandPreview -Step $step)" }

    & $say 'reboot' "6. Herstart: $(@{ never = 'nooit, volgens de instellingen'; ifNeeded = 'alleen als het verwijderen of installeren daarom vraagt'; always = 'altijd aan het einde' }[$settings.user.restart])."

    & $say 'install' '7. Installeren'
    if ($plan.install -and $plan.install.needed) { & $say 'install' "Zou setup.exe /configure starten met: $(New-YSConfiguration -InstallPlan $plan.install -Purpose Configure -SourcePath (Get-YSSourcePath -Kind (@(Get-YSSourceOrder)[0])))" }
    & $say 'verify' "8. Controleren: product, versie, bitversie, talen, kanaal en $(if ($plan.install) { "deze programma's: $(@(Get-YSExpectedApp -Products @($plan.install.products)) -join ', ')" } else { 'of alles weg is' })."
    & $say 'report' "9. Rapporteren naar $($settings.paths.log) en opruimen."
    $state.status = 'completed'
    $state.finished = $true
}

function Get-YSCommandPreview {
    param([Parameter(Mandatory)] $Step)
    $texts = foreach ($engine in @($Step.engines)) {
        try {
            switch ($engine) {
                'offscrub' { "cscript.exe $($Step.script) $(Get-YSOffScrubArgument -ScriptText ([IO.File]::ReadAllText((Get-YSPackageFile ('OffScrub\' + $Step.script)))) -Step $Step -LogFolder 'logs')" }
                'gethelp' { @($Step.getHelp | ForEach-Object { "GetHelpCmd.exe -S OfficeScrubScenario -AcceptEula -OfficeVersion $_" }) -join ' en ' }
                'msiexec' { @($Step.products | ForEach-Object { "msiexec.exe /x $_ /qn /norestart" }) -join ' en ' }
                'odt' { "setup.exe /configure met $(New-YSRemoveConfiguration -Products @($Step.products))" }
                'appx' { 'Remove-AppxPackage -AllUsers' }
            }
        }
        catch { "$engine (niet mogelijk: $($_.Exception.Message))" }
    }
    @($texts) -join ', en als dat niet lukt '
}

#endregion
