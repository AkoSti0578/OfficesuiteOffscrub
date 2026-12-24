# Signs the scripts in the list with a certificate from the personal store. The timestamp keeps the signature valid
# after the certificate expires.
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $ListPath,
    [Parameter(Mandatory)] [ValidatePattern('^[0-9A-Fa-f]{40}$')] [string] $Thumbprint,
    [string] $TimestampServer = 'http://timestamp.digicert.com'
)

$ErrorActionPreference = 'Stop'
try {
    $certificate = Get-Item -LiteralPath "Cert:\CurrentUser\My\$Thumbprint"
    foreach ($path in Get-Content -LiteralPath $ListPath -Encoding UTF8) {
        $result = Set-AuthenticodeSignature -LiteralPath $path -Certificate $certificate -HashAlgorithm SHA256 -TimestampServer $TimestampServer
        if (-not $result.SignerCertificate -or $result.Status -in 'NotSigned', 'HashMismatch', 'UnknownError') { throw "$(Split-Path $path -Leaf): $($result.StatusMessage)" }
    }
    exit 0
}
catch {
    Write-Output $_.Exception.Message
    exit 1
}
