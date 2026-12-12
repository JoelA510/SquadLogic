# A one-run public certificate is sufficient. Never send a private key to the runner.
param(
    [Parameter(Mandatory)][string]$Report,
    [Parameter(Mandatory)][ValidatePattern('\A[A-Za-z0-9+/]{1,8192}={0,2}\z')][string]$Recipient
)
$ErrorActionPreference = 'Stop'
$cert = [Security.Cryptography.X509Certificates.X509Certificate2]::CreateFromPem(
    "-----BEGIN CERTIFICATE-----`n$Recipient`n-----END CERTIFICATE-----"
)
try {
    $key = [Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPublicKey($cert)
    if (!$key -or $key.KeySize -lt 3072 -or $cert.NotBefore -gt (Get-Date) -or $cert.NotAfter -lt (Get-Date)) {
        throw 'Expected a current RSA certificate with at least 3072 bits.'
    }
    $pem = "$Report.recipient.pem"
    $output = "$Report.cms"
    if ((Test-Path -LiteralPath $pem) -or (Test-Path -LiteralPath $output)) { throw 'Output already exists.' }
    [IO.File]::WriteAllText($pem, $cert.ExportCertificatePem(), [Text.Encoding]::ASCII)
    $openssl = Join-Path $env:ProgramFiles 'Git/usr/bin/openssl.exe'
    & $openssl cms -encrypt -binary -outform DER -aes-256-gcm -in $Report -out $output $pem
    if ($LASTEXITCODE -or !(Get-Item -LiteralPath $output).Length) { throw 'AppCert report encryption failed.' }
    Write-Host "Encrypted report SHA-256 $((Get-FileHash -LiteralPath $output).Hash)"
} finally {
    if ($key) { $key.Dispose() }
    $cert.Dispose()
}
