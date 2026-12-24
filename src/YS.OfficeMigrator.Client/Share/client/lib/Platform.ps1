# Everything that touches Windows itself. Each function is small and returns plain objects, so the tests replace this
# file with mocks and the rest of the client can be tested on any machine.

#region Registry

function Get-YSRegistryKey {
    <#
    .SYNOPSIS
        Returns the subkeys or values of a HKLM key in the 64-bit or 32-bit view, or nothing when it does not exist.
    #>
    param(
        [Parameter(Mandatory)] [string] $Path,
        [ValidateSet('x64', 'x86')] [string] $View = 'x64',
        [switch] $SubKeyNames
    )
    $registryView = if ($View -eq 'x64') { [Microsoft.Win32.RegistryView]::Registry64 } else { [Microsoft.Win32.RegistryView]::Registry32 }
    $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, $registryView)
    try {
        $key = $base.OpenSubKey($Path)
        if (-not $key) { return }
        try {
            if ($SubKeyNames) { return $key.GetSubKeyNames() }
            $values = @{}
            foreach ($name in $key.GetValueNames()) { $values[$name] = $key.GetValue($name) }
            return $values
        }
        finally { $key.Dispose() }
    }
    finally { $base.Dispose() }
}

function Get-YSUninstallEntry {
    # All entries of Programs and Features, including the hidden MSI components.
    $root = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'
    $views = if ([Environment]::Is64BitOperatingSystem) { 'x64', 'x86' } else { , 'x64' }
    foreach ($view in $views) {
        foreach ($name in @(Get-YSRegistryKey -Path $root -View $view -SubKeyNames)) {
            $values = Get-YSRegistryKey -Path "$root\$name" -View $view
            if (-not $values -or -not ($values['DisplayName'] -or $values['UninstallString'])) { continue }
            [pscustomobject]@{
                Key             = $name
                View            = $view
                DisplayName     = [string]$values['DisplayName']
                DisplayVersion  = [string]$values['DisplayVersion']
                UninstallString = [string]$values['UninstallString']
                Hidden          = $values['SystemComponent'] -eq 1
            }
        }
    }
}

function Get-YSClickToRunConfiguration {
    # Office 2013 keeps its configuration in its own key; 2016 and later share one.
    foreach ($location in @(
            @{ Major = 16; Path = 'SOFTWARE\Microsoft\Office\ClickToRun' },
            @{ Major = 15; Path = 'SOFTWARE\Microsoft\Office\15.0\ClickToRun' })) {
        foreach ($view in 'x64', 'x86') {
            $configuration = Get-YSRegistryKey -Path ($location.Path + '\Configuration') -View $view
            if (-not $configuration) { continue }
            # Microsoft documents the Inventory key as the reliable place for product and version.
            $inventory = Get-YSRegistryKey -Path ($location.Path + '\Inventory\Office\16.0') -View $view
            $products = [string]$configuration['ProductReleaseIds']
            $version = [string]$configuration['VersionToReport']
            if ($inventory) {
                if ($inventory['OfficeProductReleaseIds']) { $products = [string]$inventory['OfficeProductReleaseIds'] }
                if ($inventory['OfficePackageVersion']) { $version = [string]$inventory['OfficePackageVersion'] }
            }
            if (-not $products) { continue }
            [pscustomobject]@{
                Major         = $location.Major
                ProductIds    = @($products -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
                Platform      = [string]$configuration['Platform']
                Version       = $version
                CdnBaseUrl    = [string]$configuration['CDNBaseUrl']
                UpdateChannel = [string]$configuration['UpdateChannel']
                InstallPath   = [string](Get-YSRegistryKey -Path $location.Path -View $view)['InstallPath']
            }
            break
        }
    }
}

function Get-YSStorePackage {
    try {
        Get-AppxPackage -AllUsers -Name 'Microsoft.Office.Desktop*' -ErrorAction Stop |
            ForEach-Object { [pscustomobject]@{ Name = $_.Name; FullName = $_.PackageFullName; Version = [string]$_.Version; Architecture = [string]$_.Architecture } }
    }
    catch {
        # Not present on Windows Server without the desktop experience.
        Write-YSLog "Store-apps niet te lezen: $($_.Exception.Message)"
    }
}

function Remove-YSStorePackage {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'The caller holds a removal permit; dry-run never gets here.')]
    param([Parameter(Mandatory)] [string[]] $FullNames)
    if ($script:Context.DryRun) { throw 'Dry-run: Store-pakketten worden niet verwijderd.' }
    # First the copy Windows gives to every new user, otherwise the app comes back.
    Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -like 'Microsoft.Office.Desktop*' } |
        ForEach-Object { $null = Remove-AppxProvisionedPackage -Online -PackageName $_.PackageName -ErrorAction SilentlyContinue }
    foreach ($name in $FullNames) { Remove-AppxPackage -Package $name -AllUsers -ErrorAction Stop }
}

function Test-YSProgramFile {
    param([Parameter(Mandatory)] [string] $Path)
    Test-Path -LiteralPath $Path
}

function Test-YSPublisherInstalled {
    foreach ($view in 'x64', 'x86') {
        $values = Get-YSRegistryKey -Path 'SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\MSPUB.EXE' -View $view
        if ($values -and $values[''] -and (Test-Path -LiteralPath $values[''].Trim('"'))) { return $true }
    }
    $false
}

function Get-YSAddIn32 {
    # COM add-ins whose library is only registered for 32-bit programs. They do not load in 64-bit Office.
    $names = @{}
    foreach ($view in 'x64', 'x86') {
        foreach ($app in 'Word', 'Excel', 'Outlook', 'PowerPoint', 'Access') {
            $path = "SOFTWARE\Microsoft\Office\$app\Addins"
            foreach ($progId in @(Get-YSRegistryKey -Path $path -View $view -SubKeyNames)) {
                if (-not $progId) { continue }
                $values = Get-YSRegistryKey -Path "$path\$progId" -View $view
                if ($values -and $values['Manifest']) { continue } # Office add-ins built with VSTO are not tied to a bitness.
                $names[$progId] = if ($values -and $values['FriendlyName']) { [string]$values['FriendlyName'] } else { $progId }
            }
        }
    }
    foreach ($progId in $names.Keys) {
        $classId = Get-YSRegistryKey -Path "SOFTWARE\Classes\$progId\CLSID" -View x64
        if (-not $classId) { $classId = Get-YSRegistryKey -Path "SOFTWARE\Classes\$progId\CLSID" -View x86 }
        if (-not $classId -or -not $classId['']) { continue }
        $server = "SOFTWARE\Classes\CLSID\$($classId[''])\InprocServer32"
        if ((Get-YSRegistryKey -Path $server -View x86) -and -not (Get-YSRegistryKey -Path $server -View x64)) {
            $names[$progId]
        }
    }
}

#endregion

#region Machine

function Get-YSOperatingSystem {
    $os = Get-CimInstance -ClassName Win32_OperatingSystem
    $type = switch ([int]$os.ProductType) { 1 { 'workstation' } 2 { 'domainController' } default { 'server' } }
    $multiSession = $false
    if ($type -eq 'server') {
        # Windows Enterprise multi-session (AVD) reports itself as a server.
        $edition = [string](Get-YSRegistryKey -Path 'SOFTWARE\Microsoft\Windows NT\CurrentVersion')['EditionID']
        if ($edition -eq 'ServerRdsh' -or $os.Caption -match 'multi-session') {
            $multiSession = $true
        }
        else {
            try {
                $terminal = Get-CimInstance -Namespace 'root/cimv2/TerminalServices' -ClassName Win32_TerminalServiceSetting -ErrorAction Stop
                $multiSession = $terminal.TerminalServerMode -eq 1
            }
            catch { Write-YSLog "RDS-rol niet te bepalen: $($_.Exception.Message)" }
        }
    }
    [pscustomobject]@{
        name         = [string]$os.Caption
        build        = [string]$os.BuildNumber
        productType  = $type
        multiSession = $multiSession
        is64Bit      = [Environment]::Is64BitOperatingSystem
        arm64        = $env:PROCESSOR_ARCHITECTURE -eq 'ARM64' -or $env:PROCESSOR_ARCHITEW6432 -eq 'ARM64'
    }
}

function Get-YSBootTime {
    (Get-CimInstance -ClassName Win32_OperatingSystem).LastBootUpTime.ToUniversalTime()
}

function Get-YSSystemLanguage {
    # The display language of Windows. SYSTEM has no user profile, so ask for the machine setting.
    try {
        $preferred = Get-YSCommand 'Get-SystemPreferredUILanguage'
        if ($preferred) { return ([string](& $preferred)).ToLowerInvariant() }
    }
    catch { Write-YSLog "Voorkeurstaal van Windows niet te lezen: $($_.Exception.Message)" }
    [Globalization.CultureInfo]::InstalledUICulture.Name.ToLowerInvariant()
}

function Get-YSCommand {
    param([Parameter(Mandatory)] [string] $Name)
    Get-Command -Name $Name -ErrorAction SilentlyContinue
}

function Get-YSFreeSpaceGB {
    $drive = New-Object IO.DriveInfo($env:SystemDrive)
    [math]::Round($drive.AvailableFreeSpace / 1GB, 1)
}

function Test-YSOnBattery {
    $batteries = @(Get-CimInstance -ClassName Win32_Battery -ErrorAction SilentlyContinue)
    # 1 = discharging. Desktops have no battery at all.
    $batteries.Count -gt 0 -and @($batteries | Where-Object { $_.BatteryStatus -eq 1 }).Count -gt 0
}

function Test-YSInternet {
    # The opinion of Windows itself, so it also holds behind a proxy. When in doubt: yes, then a failure counts as one.
    try { @(Get-NetConnectionProfile -ErrorAction Stop | Where-Object { $_.IPv4Connectivity -eq 'Internet' -or $_.IPv6Connectivity -eq 'Internet' }).Count -gt 0 }
    catch { $true }
}

function Set-YSStayAwake {
    <#
    .SYNOPSIS
        Asks Windows not to go to sleep while Office is being replaced. Ends by itself together with this process.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Only holds for this process.')]
    param([Parameter(Mandatory)] [bool] $Awake)
    if ($script:Context.DryRun) { return }
    try {
        if (-not ('YellowSpring.Power' -as [type])) {
            Add-Type -Namespace YellowSpring -Name Power -MemberDefinition '[DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint state);'
        }
        # ES_CONTINUOUS, with or without ES_SYSTEM_REQUIRED
        $null = [YellowSpring.Power]::SetThreadExecutionState([uint32]$(if ($Awake) { 2147483649 } else { 2147483648 }))
    }
    catch { Write-YSLog "Slaapstand niet tegen te houden: $($_.Exception.Message)" }
}

function Test-YSInstallerBusy {
    # Windows Installer holds this mutex while an MSI is being installed.
    $mutex = $null
    try {
        if ([Threading.Mutex]::TryOpenExisting('Global\_MSIExecute', [ref]$mutex)) {
            $mutex.Dispose()
            return $true
        }
        return $false
    }
    catch { return $true }
}

function Test-YSPendingReboot {
    [bool](Get-YSRegistryKey -Path 'SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') -or
    [bool](Get-YSRegistryKey -Path 'SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired')
}

function Test-YSVBScript {
    <#
    .SYNOPSIS
        Runs a harmless script with cscript. That proves more than checking for vbscript.dll: Windows Script Host can be
        disabled, and AppLocker or App Control can block it.
    #>
    $file = Join-Path $script:Context.StateFolder 'vbscript-test.vbs'
    [IO.File]::WriteAllText($file, "WScript.Quit 42`r`n")
    try {
        $result = Invoke-YSProcess -FilePath (Get-YSSystemTool 'cscript.exe') -Arguments ('//nologo //B "{0}"' -f $file) -TimeoutMinutes 1 -ReadOnly
        return $result.ExitCode -eq 42
    }
    catch {
        Write-YSLog "VBScript-test mislukt: $($_.Exception.Message)" -Level warning
        return $false
    }
    finally { Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue }
}

function Get-YSSystemTool {
    param([Parameter(Mandatory)] [string] $Name)
    Join-Path (Join-Path $env:SystemRoot 'System32') $Name
}

function Restart-YSComputer {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Only called after the user was warned; dry-run is handled by the caller.')]
    param([Parameter(Mandatory)] [string] $Reason)
    # 30 seconds, so the status can still reach the log share.
    $null = Invoke-YSProcess -FilePath (Get-YSSystemTool 'shutdown.exe') -Arguments ('/r /f /t 30 /d p:4:2 /c "{0}"' -f ($Reason -replace '"', "'")) -TimeoutMinutes 1
}

function Write-YSEvent {
    param([Parameter(Mandatory)] [string] $Message, [string] $Level = 'info', [Parameter(Mandatory)] [int] $EventId)
    $source = $script:Context.Settings.brand.product
    $type = switch ($Level) { 'error' { 'Error' } 'warning' { 'Warning' } default { 'Information' } }
    try {
        if (-not [Diagnostics.EventLog]::SourceExists($source)) {
            [Diagnostics.EventLog]::CreateEventSource($source, 'Application')
        }
        [Diagnostics.EventLog]::WriteEntry($source, $Message, [Diagnostics.EventLogEntryType]$type, $EventId)
    }
    catch { Write-YSLog "Gebeurtenis niet geschreven: $($_.Exception.Message)" }
}

#endregion

#region Processes and users

function Invoke-YSProcess {
    <#
    .SYNOPSIS
        Runs a program hidden, collects its output and stops the whole process tree when it takes too long.
    #>
    param(
        [Parameter(Mandatory)] [string] $FilePath,
        [string] $Arguments = '',
        [int] $TimeoutMinutes = 60,
        [string] $WorkingDirectory,
        # Only for commands that change nothing. Everything else is refused during a dry-run.
        [switch] $ReadOnly
    )
    if ($script:Context.DryRun -and -not $ReadOnly) { throw "Dry-run: $FilePath mag niet starten." }
    $info = New-Object Diagnostics.ProcessStartInfo($FilePath, $Arguments)
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    if ($WorkingDirectory) { $info.WorkingDirectory = $WorkingDirectory }
    Write-YSLog "Start: $FilePath $Arguments"
    $process = [Diagnostics.Process]::Start($info)
    try {
        $output = $process.StandardOutput.ReadToEndAsync()
        $errors = $process.StandardError.ReadToEndAsync()
        $timedOut = -not $process.WaitForExit($TimeoutMinutes * 60000)
        if ($timedOut) {
            Write-YSLog "$FilePath duurt langer dan $TimeoutMinutes minuten en wordt gestopt." -Level warning
            & (Get-YSSystemTool 'taskkill.exe') /PID $process.Id /T /F 2>&1 | Out-Null
            $null = $process.WaitForExit(30000)
        }
        # A child process can keep the pipe open after its parent stopped, so do not wait forever for the output.
        $text = ''
        if ([Threading.Tasks.Task]::WaitAll([Threading.Tasks.Task[]]@($output, $errors), 15000)) {
            $text = ($output.Result + "`n" + $errors.Result).Trim()
        }
        $code = if ($timedOut) { -1 } else { $process.ExitCode }
        Write-YSLog "Klaar: $([IO.Path]::GetFileName($FilePath)) met code $code"
        if ($text) { Write-YSLog ('Uitvoer: ' + $text.Substring(0, [math]::Min(2000, $text.Length))) }
        [pscustomobject]@{ ExitCode = $code; TimedOut = $timedOut; Output = $text }
    }
    finally { $process.Dispose() }
}

function Wait-YSMinute {
    param([Parameter(Mandatory)] [int] $Count)
    Start-Sleep -Seconds (60 * $Count)
}

function Get-YSOfficeProcess {
    param([string[]] $Extra = @())
    $names = @($script:Context.Catalog.officeProcesses) + $Extra
    @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $names -contains $_.ProcessName } |
            ForEach-Object { [pscustomobject]@{ Name = $_.ProcessName; Id = $_.Id; SessionId = $_.SessionId } })
}

function Stop-YSOfficeProcess {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Dry-run is handled by the caller.')]
    param([string[]] $Extra = @())
    if ($script:Context.DryRun) { throw 'Dry-run: programma''s worden niet afgesloten.' }
    foreach ($attempt in 1..3) {
        $running = @(Get-YSOfficeProcess -Extra $Extra)
        if ($running.Count -eq 0) { return $true }
        Write-YSLog ('Afsluiten: ' + (@($running | ForEach-Object { $_.Name } | Sort-Object -Unique) -join ', '))
        foreach ($process in $running) { Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue }
        Start-Sleep -Seconds (2 * $attempt)
    }
    @(Get-YSOfficeProcess -Extra $Extra).Count -eq 0
}

function Get-YSSignedInUser {
    # Everyone with a desktop, also in a locked or disconnected session.
    $users = @{}
    foreach ($process in @(Get-CimInstance -ClassName Win32_Process -Filter "Name='explorer.exe'")) {
        $owner = Invoke-CimMethod -InputObject $process -MethodName GetOwner -ErrorAction SilentlyContinue
        $sid = Invoke-CimMethod -InputObject $process -MethodName GetOwnerSid -ErrorAction SilentlyContinue
        if ($owner -and $owner.User -and $sid -and $sid.Sid) {
            $users[$sid.Sid] = [pscustomobject]@{ Account = '{0}\{1}' -f $owner.Domain, $owner.User; Sid = $sid.Sid; SessionId = [int]$process.SessionId }
        }
    }
    @($users.Values)
}

#endregion

#region Trust

function Test-YSMicrosoftSignature {
    param([Parameter(Mandatory)] [string] $Path)
    $signature = Get-AuthenticodeSignature -LiteralPath $Path
    if ($signature.Status -ne 'Valid') {
        Write-YSLog "Handtekening van $Path is niet geldig: $($signature.Status)" -Level warning
        return $false
    }
    $signature.SignerCertificate.Subject -match '(^|,\s*)O="?Microsoft Corporation"?(,|$)'
}

#endregion
