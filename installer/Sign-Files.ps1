<#
.SYNOPSIS
    Signs programs, libraries and the MSI with a certificate from a PFX file.
.DESCRIPTION
    Used by the build when the secrets SIGNING_CERTIFICATE (PFX in base64) and SIGNING_PASSWORD exist. It reads both
    from the environment, so they never appear on a command line, and keeps the certificate in memory only.
#>
param(
    [Parameter(Mandatory)] [string[]] $Path,
    # Empty only in tests. Without a timestamp the signature ends together with the certificate.
    [string] $TimestampServer = 'http://timestamp.digicert.com'
)

$ErrorActionPreference = 'Stop'
$certificate = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2 @([Convert]::FromBase64String($env:SIGNING_CERTIFICATE), $env:SIGNING_PASSWORD)
if (-not $certificate.HasPrivateKey) { throw 'The certificate has no private key.' }

$files = @(Get-Item -Path $Path)
if (-not $files) { throw "Nothing to sign: $Path" }
foreach ($file in $files) {
    $parameters = @{ LiteralPath = $file.FullName; Certificate = $certificate; HashAlgorithm = 'SHA256' }
    if ($TimestampServer) { $parameters.TimestampServer = $TimestampServer }
    $signature = Set-AuthenticodeSignature @parameters
    if (-not $signature.SignerCertificate) { throw "$($file.Name): $($signature.StatusMessage)" }
    Write-Output "signed: $($file.Name)"
}
