# Gets the Microsoft 365 installation files on the local disk and proves that they are complete.

# Real sizes are over 2 GB and over 100 MB; these limits only catch truncated or placeholder files.
$script:SourceMinimum = @{ base = 500MB; language = 10MB }

function Get-YSConfigTemplate {
    $path = Get-YSPackageFile 'ODT\install.xml'
    $xml = New-Object Xml.XmlDocument
    $xml.XmlResolver = $null
    $xml.Load($path)
    $xml
}

function Get-YSTemplateProduct {
    # Product IDs that are always installed according to the template.
    $xml = Get-YSConfigTemplate
    @($xml.SelectNodes('/Configuration/Add/Product') | ForEach-Object { $_.GetAttribute('ID') })
}

function New-YSConfiguration {
    <#
    .SYNOPSIS
        Builds the ODT configuration for this machine from the template and the plan.
    .PARAMETER Purpose
        Configure installs; Download only fetches files and therefore leaves out everything else.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Only builds text in memory.')]
    param(
        [Parameter(Mandatory)] $InstallPlan,
        [Parameter(Mandatory)] [ValidateSet('Configure', 'Download')] [string] $Purpose,
        [string] $SourcePath,
        [string] $Version,
        [switch] $WithoutRemoveMsi
    )
    $xml = Get-YSConfigTemplate
    $add = $xml.SelectSingleNode('/Configuration/Add')
    $suite = $xml.SelectSingleNode('/Configuration/Add/Product')

    foreach ($id in @($InstallPlan.products)) {
        if ($xml.SelectSingleNode("/Configuration/Add/Product[@ID='$id']")) { continue }
        # Visio and Project take over the excluded apps of the suite.
        $extra = $suite.CloneNode($true)
        $extra.SetAttribute('ID', $id)
        $null = $add.InsertAfter($extra, @($add.SelectNodes('Product'))[-1])
    }

    foreach ($product in @($xml.SelectNodes('/Configuration/Add/Product'))) {
        foreach ($old in @($product.SelectNodes('Language'))) { $null = $product.RemoveChild($old) }
        $languages = @($InstallPlan.languages)
        if ($product.GetAttribute('ID') -match '^(Visio|Project)') { $languages = @(Get-YSVisioProjectLanguage $languages) }
        # PrependChild keeps the languages before the excluded apps; go backwards to keep their order.
        for ($i = $languages.Count - 1; $i -ge 0; $i--) {
            $element = $xml.CreateElement('Language')
            $element.SetAttribute('ID', $languages[$i])
            $null = $product.PrependChild($element)
        }
    }

    if ($SourcePath) { $add.SetAttribute('SourcePath', $SourcePath) } else { $add.RemoveAttribute('SourcePath') }
    if ($Version) { $add.SetAttribute('Version', $Version) }
    if ($InstallPlan.migrateArch -and $Purpose -eq 'Configure') { $add.SetAttribute('MigrateArch', 'TRUE') }

    if ($Purpose -eq 'Download') {
        $add.RemoveAttribute('AllowCdnFallback')
        foreach ($node in @($xml.DocumentElement.ChildNodes)) {
            if ($node -ne $add) { $null = $xml.DocumentElement.RemoveChild($node) }
        }
    }
    else {
        $removeMsi = $xml.SelectSingleNode('/Configuration/RemoveMSI')
        if ($WithoutRemoveMsi -and $removeMsi) { $null = $xml.DocumentElement.RemoveChild($removeMsi) }
        $logging = $xml.CreateElement('Logging')
        $logging.SetAttribute('Level', 'Standard')
        $logging.SetAttribute('Path', $script:Context.LogFolder)
        $null = $xml.DocumentElement.AppendChild($logging)
    }
    $xml.OuterXml
}

function Copy-YSFileResumable {
    <#
    .SYNOPSIS
        Copies a large file in blocks and continues where it stopped after a lost connection or restart.
    #>
    param([Parameter(Mandatory)] [string] $Source, [Parameter(Mandatory)] [string] $Destination, [int] $BlockSize = 4MB)
    $partial = $Destination + '.partial'
    $folder = Split-Path $Destination -Parent
    if (-not (Test-Path -LiteralPath $folder)) { $null = New-Item -ItemType Directory -Path $folder -Force }
    $read = New-Object IO.FileStream($Source, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
    try {
        $write = New-Object IO.FileStream($partial, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::Write, [IO.FileShare]::None)
        try {
            if ($write.Length -gt $read.Length) { $write.SetLength(0) }
            $null = $read.Seek($write.Length, [IO.SeekOrigin]::Begin)
            $null = $write.Seek(0, [IO.SeekOrigin]::End)
            $buffer = New-Object byte[] $BlockSize
            while (($count = $read.Read($buffer, 0, $buffer.Length)) -gt 0) { $write.Write($buffer, 0, $count) }
            $write.Flush($true)
        }
        finally { $write.Dispose() }
    }
    finally { $read.Dispose() }
    if (Test-Path -LiteralPath $Destination) { Remove-Item -LiteralPath $Destination -Force }
    [IO.File]::Move($partial, $Destination)
}

function Get-YSShareSourceFile {
    <#
    .SYNOPSIS
        Office files from the manifest that this machine needs. Large language files of other languages are skipped.
    #>
    param([Parameter(Mandatory)] [string[]] $Languages)
    foreach ($file in @($script:Context.Manifest.files | Where-Object { $_.group -eq 'source' })) {
        if ($file.path -match '\\stream\.x(86|64)\.([a-z]{2,3}(-[a-z]+)+)\.dat$' -and $Matches[2] -ne 'x-none' -and $Languages -notcontains $Matches[2]) { continue }
        $file
    }
}

function Get-YSNeededLanguage {
    param([Parameter(Mandatory)] $InstallPlan)
    $languages = @($InstallPlan.languages)
    if (@($InstallPlan.products | Where-Object { $_ -match '^(Visio|Project)' }).Count -gt 0) {
        $languages += @(Get-YSVisioProjectLanguage $languages)
    }
    @($languages | Select-Object -Unique)
}

function Test-YSOfficeSource {
    <#
    .SYNOPSIS
        Proves that the local source is complete enough to install from without any network.
    .DESCRIPTION
        Files from the share are compared with the manifest, whose hash is in the GPO. Files from the CDN have no known
        hash; for those the structure, the sizes and Microsoft's signature on the cabinet files are checked.
        Returns an object with ok, version and reason.
    #>
    param([Parameter(Mandatory)] $InstallPlan, [Parameter(Mandatory)] [ValidateSet('share', 'cdn')] [string] $Kind)
    $fail = { param($reason) [pscustomobject]@{ ok = $false; version = $null; reason = $reason } }
    $root = Get-YSSourcePath -Kind $Kind
    $data = Join-Path (Join-Path $root 'Office') 'Data'
    $bits = if ($InstallPlan.architecture -eq 'x86') { '32' } else { '64' }
    $platform = $InstallPlan.architecture
    $languages = @(Get-YSNeededLanguage $InstallPlan)

    if (-not (Test-Path -LiteralPath $data)) { return & $fail 'De Office-bestanden staan nog niet op deze machine.' }
    $index = Join-Path $data "v$bits.cab"
    if (-not (Test-Path -LiteralPath $index)) { return & $fail "v$bits.cab ontbreekt." }

    $folder = @(Get-ChildItem -LiteralPath $data -Directory | Where-Object { $_.Name -match '^16\.0\.\d+\.\d+$' } |
            Sort-Object { [version]$_.Name } -Descending) | Select-Object -First 1
    if (-not $folder) { return & $fail 'De map met de Office-versie ontbreekt.' }

    $streams = @{ 'x-none' = $script:SourceMinimum.base }
    foreach ($language in $languages) { $streams[$language] = $script:SourceMinimum.language }
    foreach ($language in $streams.Keys) {
        $stream = Join-Path $folder.FullName "stream.$platform.$language.dat"
        if (-not (Test-Path -LiteralPath $stream)) { return & $fail "Het bestand voor $language ontbreekt in versie $($folder.Name)." }
        if ((Get-Item -LiteralPath $stream).Length -lt $streams[$language]) { return & $fail "Het bestand voor $language is niet compleet." }
    }

    if ($Kind -eq 'share') {
        foreach ($file in @(Get-YSShareSourceFile -Languages $languages)) {
            $path = Join-YSPath $root ($file.path -replace '^ODT\\', '')
            if (-not (Test-Path -LiteralPath $path)) { return & $fail "$($file.path) ontbreekt." }
            if ((Get-Item -LiteralPath $path).Length -ne $file.size -or (Get-YSFileHash $path) -ne $file.sha256) { return & $fail "$($file.path) is beschadigd." }
        }
    }
    else {
        foreach ($cabinet in @($index) + @(Get-ChildItem -LiteralPath $folder.FullName -Filter '*.cab' | ForEach-Object { $_.FullName })) {
            if (-not (Test-YSMicrosoftSignature $cabinet)) { return & $fail "$([IO.Path]::GetFileName($cabinet)) heeft geen geldige handtekening van Microsoft." }
        }
    }
    [pscustomobject]@{ ok = $true; version = $folder.Name; reason = '' }
}

function Get-YSSourceOrder {
    # After a failure the other source gets its turn, so one bad source can never keep a machine waiting.
    param([int] $Attempt = 0)
    $sources = @(switch ($script:Context.Settings.install.source) { 'share' { 'share' } 'cdn' { 'cdn' } default { 'share'; 'cdn' } })
    if (-not $script:Context.Settings.install.sourceVersion) { $sources = @($sources | Where-Object { $_ -ne 'share' }) }
    if ($sources.Count -gt 1 -and $Attempt % 2 -eq 1) { [array]::Reverse($sources) }
    $sources
}

function Get-YSSourcePath {
    <#
    .SYNOPSIS
        Every source has its own folder. When an installation fails and the other source is tried, the files that are
        already here stay available: after the removal they may be the only way to a working Office.
    #>
    param([Parameter(Mandatory)] [ValidateSet('share', 'cdn')] [string] $Kind)
    Join-Path $script:Context.SourceFolder $(if ($Kind -eq 'share') { 'share-' + $script:Context.Settings.install.sourceVersion } else { 'cdn' })
}

function Copy-YSSourceFromShare {
    param([Parameter(Mandatory)] $InstallPlan)
    $available = @($script:Context.Settings.install.sourceLanguages)
    $missing = @(Get-YSNeededLanguage $InstallPlan | Where-Object { $available -notcontains $_ })
    if ($missing.Count -gt 0) { throw "Op de share staat geen Office in deze taal: $($missing -join ', ')." }
    if (-not (Test-Path -LiteralPath $script:Context.Settings.paths.share)) { throw 'De share is niet bereikbaar.' }
    foreach ($file in @(Get-YSShareSourceFile -Languages (Get-YSNeededLanguage $InstallPlan))) {
        $target = Join-YSPath (Get-YSSourcePath -Kind share) ($file.path -replace '^ODT\\', '')
        if ((Test-Path -LiteralPath $target) -and (Get-Item -LiteralPath $target).Length -eq $file.size -and (Get-YSFileHash $target) -eq $file.sha256) { continue }
        Write-YSLog "Kopiëren van de share: $($file.path)"
        Copy-YSFileResumable -Source (Join-YSPath $script:Context.Settings.paths.share $file.path) -Destination $target
        if ((Get-YSFileHash $target) -ne $file.sha256) {
            Remove-Item -LiteralPath $target -Force
            throw "$($file.path) is op de share gewijzigd of onderweg beschadigd."
        }
    }
}

function Save-YSSourceFromCdn {
    param([Parameter(Mandatory)] $InstallPlan)
    $setup = Get-YSPackageFile 'ODT\setup.exe'
    $folder = Get-YSSourcePath -Kind cdn
    if (-not (Test-Path -LiteralPath $folder)) { $null = New-Item -ItemType Directory -Path $folder -Force }
    $configuration = Join-Path $script:Context.StateFolder 'download.xml'
    [IO.File]::WriteAllText($configuration, (New-YSConfiguration -InstallPlan $InstallPlan -Purpose Download -SourcePath $folder))
    $result = Invoke-YSProcess -FilePath $setup -Arguments ('/download "{0}"' -f $configuration) -TimeoutMinutes 360 -WorkingDirectory $folder
    if ($result.ExitCode -ne 0) { throw "Downloaden van het Office CDN is mislukt (code $($result.ExitCode))." }
}

function Test-YSSourceReachable {
    # Away from the office or without internet, waiting helps and counting attempts does not.
    foreach ($kind in @(Get-YSSourceOrder)) {
        if ($kind -eq 'share') { if (Test-Path -LiteralPath $script:Context.Settings.paths.share) { return $true } }
        elseif (Test-YSInternet) { return $true }
    }
    $false
}

function Invoke-YSStaging {
    <#
    .SYNOPSIS
        Tries the allowed sources until one of them is complete. Returns the source, or throws with every reason.
    #>
    param([Parameter(Mandatory)] $InstallPlan, [int] $Attempt = 0)
    $problems = @()
    foreach ($kind in @(Get-YSSourceOrder -Attempt $Attempt)) {
        try {
            $check = Test-YSOfficeSource -InstallPlan $InstallPlan -Kind $kind
            if (-not $check.ok) {
                if ($kind -eq 'share') { Copy-YSSourceFromShare -InstallPlan $InstallPlan } else { Save-YSSourceFromCdn -InstallPlan $InstallPlan }
                $check = Test-YSOfficeSource -InstallPlan $InstallPlan -Kind $kind
            }
            if ($check.ok) {
                return [pscustomobject]@{ kind = $kind; version = $check.version; path = (Get-YSSourcePath -Kind $kind); verifiedUtc = Format-YSUtc (Get-YSUtcNow) }
            }
            $problems += "$($kind): $($check.reason)"
        }
        catch { $problems += "$($kind): $($_.Exception.Message)" }
        Write-YSLog $problems[-1] -Level warning
    }
    if ($problems.Count -eq 0) { $problems = @('Er is geen bruikbare bron ingesteld.') }
    throw ($problems -join ' ')
}
