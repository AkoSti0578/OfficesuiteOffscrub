# Signing needs a real certificate store. Trusting a test certificate changes the computer, so this only runs in the build.
BeforeDiscovery { $skip = $env:GITHUB_ACTIONS -ne 'true' }

Describe 'Signing' -Skip:$skip {
    BeforeAll {
        $root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
        $shell = (Get-Process -Id $PID).Path
        $certificate = New-SelfSignedCertificate -Subject 'CN=YS signing test' -Type CodeSigningCert -CertStoreLocation Cert:\CurrentUser\My
        foreach ($name in 'Root', 'TrustedPublisher') {
            $store = New-Object System.Security.Cryptography.X509Certificates.X509Store $name, 'LocalMachine'
            $store.Open('ReadWrite'); $store.Add($certificate); $store.Close()
        }
        $signScripts = Join-Path $root 'src/YS.OfficeMigrator.App/Tools/Sign-Scripts.ps1'
        $script = Join-Path $TestDrive 'Zoön & Co.ps1'
        $list = Join-Path $TestDrive 'list.txt'
        [IO.File]::WriteAllText($script, "'hallo'`r`n", (New-Object Text.UTF8Encoding $true))
        [IO.File]::WriteAllText($list, $script, (New-Object Text.UTF8Encoding $true))
    }

    AfterAll {
        foreach ($name in 'Root', 'TrustedPublisher') {
            $store = New-Object System.Security.Cryptography.X509Certificates.X509Store $name, 'LocalMachine'
            $store.Open('ReadWrite'); $store.Remove($certificate); $store.Close()
        }
        Remove-Item -LiteralPath "Cert:\CurrentUser\My\$($certificate.Thumbprint)"
    }

    It 'signs the scripts of a package so they run under AllSigned' {
        $output = & $shell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $signScripts -ListPath $list -Thumbprint $certificate.Thumbprint 2>&1
        $LASTEXITCODE | Should -Be 0 -Because "$output"
        (Get-AuthenticodeSignature -LiteralPath $script).Status | Should -Be 'Valid'
        & $shell -NoProfile -NonInteractive -ExecutionPolicy AllSigned -File $script | Should -Be 'hallo'
    }

    It 'reports a certificate that does not exist' {
        $output = & $shell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $signScripts -ListPath $list -Thumbprint ('0' * 40) 2>&1
        $LASTEXITCODE | Should -Be 1
        "$output" | Should -Not -BeNullOrEmpty
    }

    It 'signs a program with a PFX from a secret' {
        # A library of our own: files of Windows itself are signed through a catalog, which would win.
        $program = Join-Path $TestDrive 'app.dll'
        Add-Type -TypeDefinition 'public class YSSigned { }' -OutputAssembly $program
        try {
            $env:SIGNING_PASSWORD = [guid]::NewGuid().ToString()
            $env:SIGNING_CERTIFICATE = [Convert]::ToBase64String($certificate.Export('Pfx', $env:SIGNING_PASSWORD))
            & (Join-Path $root 'installer/Sign-Files.ps1') -Path $program -TimestampServer ''
            (Get-AuthenticodeSignature -LiteralPath $program).SignerCertificate.Thumbprint | Should -Be $certificate.Thumbprint
            { & (Join-Path $root 'installer/Sign-Files.ps1') -Path (Join-Path $TestDrive 'niets*.dll') } | Should -Throw
        }
        finally { Remove-Item Env:SIGNING_PASSWORD, Env:SIGNING_CERTIFICATE }
    }
}
