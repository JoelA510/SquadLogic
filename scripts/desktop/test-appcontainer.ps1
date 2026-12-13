# This test changes trust only on a disposable Windows VM. Never use a Store identity.
param([string]$BundleDirectory, [switch]$Windows11Probe)
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or
    $env:GITHUB_REPOSITORY -ne 'JoelA510/SquadLogic' -or $env:RUNNER_OS -ne 'Windows' -or !$env:RUNNER_TEMP) {
    throw 'Requires a disposable GitHub-hosted Windows runner.'
}
$root = (New-Item -ItemType Directory -Path "$env:RUNNER_TEMP/appcontainer").FullName
$direct = "$env:LOCALAPPDATA/SquadLogic/squadlogic.exe"
foreach ($path in (Split-Path $direct), "$env:LOCALAPPDATA/tech.secureyour.squadlogic", "$env:APPDATA/tech.secureyour.squadlogic") {
    if (Test-Path -LiteralPath $path) { throw 'Requires a fresh Windows account.' }
}

if ($Windows11Probe -and (!$BundleDirectory -or $env:RUNNER_ARCH -ne 'ARM64')) {
    throw 'The isolated build probe needs the Windows 11 Arm runner and its own bundle.'
}
if ($BundleDirectory) {
    $receipt = Get-Content (Join-Path $BundleDirectory 'receipt.json') -Raw | ConvertFrom-Json
    if ($receipt.commit -cne (git rev-parse HEAD)) { throw 'Expected a build from this checkout.' }
    if ([bool]$Windows11Probe -ne ($receipt.configuration -ceq 'isolated-smoke')) { throw 'Unexpected pilot mode.' }
    $hash = $receipt.candidate.squadlogic.sha256
    $bundle = $BundleDirectory
} else {
    # The historical control uses the public installer, never a build supplied by a fork.
    $setup = "$root/setup.exe"
    $hash = '413EC106807B195260401C432FDF55E4C4E99E2B9D4B5CDCAF497488A5026C57'
    curl.exe --fail --location --output $setup https://github.com/JoelA510/SquadLogic/releases/download/v1.3.0/SquadLogic_1.3.0_x64-setup.exe
    if ($LASTEXITCODE -or (Get-FileHash $setup).Hash -ne 'B929360D1315A02FCD629761928CBC6DFB381238F67EFE6CA3E253EEFB3AAE5C') {
        throw 'Unexpected release download.'
    }
    if ((Start-Process $setup -ArgumentList '/S' -PassThru -Wait).ExitCode -or
        (Get-FileHash $direct).Hash -ne $hash) { throw 'Expected the tested v1.3.0 x64 payload.' }
    Copy-Item -LiteralPath $direct -Destination "$root/candidate-squadlogic.exe"
    Copy-Item -LiteralPath "$PSScriptRoot/../store/receipt.json" -Destination $root
    & "$PSScriptRoot/../../tests/desktopMsix.Tests.ps1" -BundleDirectory $root
    $bundle = $root
}

$subject = 'CN=' + [guid]::NewGuid()
@{ Name = 'SquadLogic.AppContainerTest'; Publisher = $subject; PublisherDisplayName = 'Test publisher' } |
    ConvertTo-Json | Set-Content "$root/identity.json"
$result = & "$PSScriptRoot/build-msix.ps1" -BundleDirectory $bundle -IdentityFile "$root/identity.json" `
    -ExpectedSha256 $hash -OutputDirectory "$root/package" -TestPackage -AppContainerPilot
if (!$result.AppContainerPilot -or !$result.TestPackage -or $result.Publisher -cne $subject -or
    (Get-FileHash $result.Path).Hash -ne $result.PackageSha256) { throw 'Unexpected pilot receipt.' }
$sign = Join-Path ${env:ProgramFiles(x86)} "Windows Kits/10/bin/$($result.Sdk)/x64/signtool.exe"
$certificate = New-SelfSignedCertificate -Type CodeSigningCert -Subject $subject -KeyExportPolicy NonExportable `
    -CertStoreLocation Cert:\CurrentUser\My -NotAfter (Get-Date).AddDays(1)
& $sign sign /sha1 $certificate.Thumbprint /fd SHA256 $result.Path
if ($LASTEXITCODE) { throw 'Pilot signing failed.' }
$public = Export-Certificate -Cert $certificate -FilePath "$root/test.cer"
[void](Import-Certificate -FilePath $public.FullName -CertStoreLocation Cert:\LocalMachine\TrustedPeople)

# AppX and accessibility checks run in the native Windows PowerShell environment.
$upgrade = @()
if ($Windows11Probe) {
    $upgrade = @('-Windows11Probe')
} elseif ($BundleDirectory) {
    $prior = & "$PSScriptRoot/build-msix.ps1" -BundleDirectory $bundle -IdentityFile "$root/identity.json" `
        -ExpectedSha256 $receipt.predecessor.squadlogic.sha256 -OutputDirectory "$root/prior" -TestPackage -AppContainerPilot -Predecessor
    & $sign sign /sha1 $certificate.Thumbprint /fd SHA256 $prior.Path
    if ($LASTEXITCODE) { throw 'Predecessor signing failed.' }
    $upgrade = @('-Predecessor', $prior.Path, '-PriorSha256', $prior.ExecutableSha256)
}
powershell.exe -NoProfile -NonInteractive -File "$PSScriptRoot/check-appcontainer.ps1" `
    -Msix $result.Path -Publisher $subject -ExpectedSha256 $hash @upgrade
if ($LASTEXITCODE) { throw 'AppContainer activation or cleanup failed.' }
if ($BundleDirectory -and !$Windows11Probe) {
    $receipt | Add-Member -NotePropertyName appContainer -NotePropertyValue @{ installedSha256 = $hash; upgrade = 'passed' }
    $receipt | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $bundle 'receipt.json') -Encoding utf8
}
