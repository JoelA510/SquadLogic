# Verify what the finished NSIS contains, even on an image with WebView2 already
# registered (where application setup correctly skips the runtime installation).
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Installer,
    [Parameter(Mandatory)][string]$NsisScript
)
$ErrorActionPreference = 'Stop'
$source = Get-Content -LiteralPath $NsisScript -Raw
if ($source -notmatch '(?m)^!define INSTALLWEBVIEW2MODE "offlineInstaller"\s*$' -or
    $source -notmatch '(?m)^!define WEBVIEW2INSTALLERPATH "([^"]+)"\s*$') {
    throw 'The generated installer does not pack the standalone WebView2 Runtime.'
}
$vendorFile = Get-Item -LiteralPath $Matches[1]
$sevenZip = Join-Path $env:ProgramFiles '7-Zip/7z.exe'
if (!(Test-Path -LiteralPath $sevenZip)) { $sevenZip = (Get-Command 7z.exe -ErrorAction Stop).Source }
$scratch = Join-Path ([IO.Path]::GetTempPath()) ("squadlogic-webview-" + [guid]::NewGuid())
$name = 'MicrosoftEdgeWebView2RuntimeInstaller.exe'
$embedded = Join-Path $scratch $name
[void](New-Item -ItemType Directory -Path $scratch)
try {
    $null = & $sevenZip e '-y' ('-o' + $scratch) ('-ir!' + $name) '--' $Installer
    if ($LASTEXITCODE -ne 0 -or !(Test-Path -LiteralPath $embedded -PathType Leaf)) {
        throw 'The built installer is missing the offline WebView2 payload.'
    }
    $file = Get-Item -LiteralPath $embedded
    $hash = (Get-FileHash -LiteralPath $embedded -Algorithm SHA256).Hash
    $signature = Get-AuthenticodeSignature -LiteralPath $embedded
    if ($hash -ne (Get-FileHash -LiteralPath $vendorFile.FullName -Algorithm SHA256).Hash -or
        $signature.Status -ne 'Valid' -or
        $signature.SignerCertificate.GetNameInfo('SimpleName', $false) -ne 'Microsoft Corporation') {
        throw 'The packaged WebView2 Runtime does not match the signed Microsoft standalone installer.'
    }
    [ordered]@{ sha256 = $hash; bytes = $file.Length; signer = 'Microsoft Corporation'; mode = 'offlineInstaller' }
} finally {
    if (Test-Path -LiteralPath $embedded -PathType Leaf) { Remove-Item -LiteralPath $embedded }
    Remove-Item -LiteralPath $scratch
}
