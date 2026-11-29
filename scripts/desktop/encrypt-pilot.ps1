# Run after windows-pilot.ps1 on a disposable runner. The recipient keeps the private key.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$BundleDirectory,
    [Parameter(Mandatory)][string]$Destination
)
$ErrorActionPreference = 'Stop'
$certText = [Text.Encoding]::ASCII.GetString([Convert]::FromBase64String($env:PILOT_PUBLIC_CERT_B64))
if ($certText -cnotmatch '\A-----BEGIN CERTIFICATE-----\r?\n[A-Za-z0-9+/=\r\n]+\r?\n-----END CERTIFICATE-----\s*\z') {
    throw 'Expected exactly one public PEM certificate.'
}
$cert = [Security.Cryptography.X509Certificates.X509Certificate2]::CreateFromPem($certText)
if ($cert.NotBefore -gt (Get-Date) -or $cert.NotAfter -lt (Get-Date)) {
    throw 'The recipient certificate is outside its validity period.'
}
$destinationPath = [IO.Path]::GetFullPath($Destination)
if (Test-Path -LiteralPath $destinationPath) { throw 'Encryption output already exists.' }
$bundle = (Resolve-Path -LiteralPath $BundleDirectory).Path
$names = @('predecessor-installer.exe', 'predecessor-squadlogic.exe', 'candidate-installer.exe', 'candidate-squadlogic.exe', 'receipt.json')
$paths = $names | ForEach-Object { (Get-Item -LiteralPath (Join-Path $bundle $_)).FullName }
$receipt = Get-Content -LiteralPath $paths[-1] -Raw | ConvertFrom-Json
if ($receipt.installedSmoke -ne 'passed' -or $receipt.configuration -notin @('offline','hosted')) {
    throw 'Only a tested production pilot can be handed off.'
}
if ($receipt.configuration -eq 'offline' -and (
    $receipt.offlineNetwork.nativeFirewall -ne $true -or
    $receipt.offlineNetwork.isolatedLeagueRequests -ne 0 -or
    $receipt.runtimeInstall.observedStandalone -ne $true -or
    $receipt.runtimeInstall.sha256 -ne $receipt.predecessor.webViewPayload.sha256)) {
    throw 'The offline installer needs a verified disconnected league run and standalone runtime installation.'
}
foreach ($label in @('predecessor', 'candidate')) {
    foreach ($file in @('installer', 'squadlogic')) {
        $hash = (Get-FileHash -LiteralPath (Join-Path $bundle "$label-$file.exe") -Algorithm SHA256).Hash
        if ($hash -ne $receipt.$label.$file.sha256) { throw "Tested $label $file has changed." }
    }
}
$scratch = Join-Path ([IO.Path]::GetTempPath()) "squadlogic-cms-$([guid]::NewGuid())"
[void](New-Item -ItemType Directory -Path $scratch)
$zip = Join-Path $scratch 'pilot.zip'
$pem = Join-Path $scratch 'recipient.pem'
try {
    [IO.File]::WriteAllText($pem, $certText, [Text.Encoding]::ASCII)
    Compress-Archive -LiteralPath $paths -DestinationPath $zip -CompressionLevel NoCompression
    # Git for Windows includes OpenSSL with CMS AuthEnvelopedData support.
    $openssl = Join-Path $env:ProgramFiles 'Git/usr/bin/openssl.exe'
    & $openssl cms -encrypt -binary -outform DER -aes-256-gcm -in $zip -out $destinationPath $pem
    if ($LASTEXITCODE -ne 0 -or (Get-Item -LiteralPath $destinationPath).Length -eq 0) {
        throw 'CMS encryption failed.'
    }
    Write-Host "Encrypted pilot SHA-256 $((Get-FileHash -LiteralPath $destinationPath -Algorithm SHA256).Hash)"
} finally {
    foreach ($file in @($zip, $pem)) {
        if (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file }
    }
    Remove-Item -LiteralPath $scratch
    $cert.Dispose()
}
