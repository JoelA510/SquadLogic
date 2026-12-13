# Run against the retained installed payload on a Windows SDK machine.
param([Parameter(Mandatory)][string]$BundleDirectory)
$ErrorActionPreference = 'Stop'
$builder = Join-Path $PSScriptRoot '../scripts/desktop/build-msix.ps1'
$work = New-Item -ItemType Directory -Path (Join-Path $env:TEMP "squadlogic-msix-$([guid]::NewGuid())")
$identity = Join-Path $work 'test.json'
$fields = @{
    Name = 'Example.SquadLogic'
    Publisher = 'CN=11111111-2222-3333-4444-555555555555'
    PublisherDisplayName = 'Example & Test'
}
$fields | ConvertTo-Json | Set-Content -LiteralPath $identity
$hash = (Get-FileHash -LiteralPath (Join-Path $BundleDirectory 'candidate-squadlogic.exe')).Hash
$params = @{
    BundleDirectory = $BundleDirectory
    IdentityFile = $identity
    ExpectedSha256 = $hash
    OutputDirectory = Join-Path $work 'output'
    TestPackage = $true
}

function Assert-PackageRejected([string]$Message) {
    try { & $builder @params }
    catch {
        if (!$_.Exception.Message.Contains($Message)) { throw }
        return
    }
    throw "Expected a rejection for $Message."
}

$params.ExpectedSha256 = ('0' * 64)
Assert-PackageRejected 'digest mismatch'
$params.ExpectedSha256 = $hash
$changed = New-Item -ItemType Directory -Path (Join-Path $work 'changed')
Copy-Item -LiteralPath (Join-Path $BundleDirectory 'receipt.json') -Destination $changed.FullName
[IO.File]::WriteAllBytes((Join-Path $changed 'candidate-squadlogic.exe'), [byte[]]@(1))
$params.BundleDirectory = $changed.FullName
Assert-PackageRejected 'digest mismatch'
$params.BundleDirectory = $BundleDirectory
if ((Get-Content (Join-Path $BundleDirectory 'receipt.json') -Raw | ConvertFrom-Json).configuration -eq 'offline-smoke') {
    $params.TestPackage = $false
    Assert-PackageRejected 'Expected an offline build'
    $params.TestPackage = $true
}
$fields.Name = '../wrong'
$fields | ConvertTo-Json | Set-Content -LiteralPath $identity
Assert-PackageRejected 'Invalid Store identity'
$fields.Name = 'Example.SquadLogic'
$fields | ConvertTo-Json | Set-Content -LiteralPath $identity
$result = & $builder @params
if ($result.Name -cne $fields.Name -or $result.Publisher -cne $fields.Publisher -or
    $result.PublisherDisplayName -cne $fields.PublisherDisplayName -or $result.ExecutableSha256 -ne $hash -or
    $result.Version -ne "$((Get-Content "$PSScriptRoot/../package.json" -Raw | ConvertFrom-Json).version).0" -or
    (Get-FileHash -LiteralPath $result.Path).Hash -ne $result.PackageSha256) {
    throw 'Unpacked identity, version or digest mismatch.'
}
Assert-PackageRejected 'already exists'
$params.Predecessor = $true
Assert-PackageRejected 'requires the AppContainer pilot'
$params.Predecessor = $false
$params.AppContainer = $true
Assert-PackageRejected 'Use the pilot identity'
if ((Get-Content (Join-Path $BundleDirectory 'receipt.json') -Raw | ConvertFrom-Json).configuration -eq 'offline') {
    $params.TestPackage = $false
    Assert-PackageRejected 'newer release with the tested isolated upgrade digest'
    $params.TestPackage = $true
}
$params.AppContainer = $false
$uap18 = 'http://schemas.microsoft.com/appx/manifest/uap/windows10/18'
$desktop7 = 'http://schemas.microsoft.com/appx/manifest/desktop/windows10/7'
[xml]$control = Get-Content -LiteralPath "$($params.OutputDirectory)/unpacked/AppxManifest.xml" -Raw
$standard = $control.Package.Applications.Application
if ($standard.EntryPoint -cne 'Windows.FullTrustApplication' -or
    $standard.HasAttribute('TrustLevel', $uap18) -or
    $control.Package.Dependencies.TargetDeviceFamily.MinVersion -cne '10.0.22000.0' -or
    $control.Package.Capabilities.ChildNodes.Count -ne 1 -or
    $control.Package.Capabilities.Capability.Name -cne 'runFullTrust') {
    throw 'Default packaging changed its desktop activation contract.'
}

$params.OutputDirectory = Join-Path $work 'pilot'
$params.AppContainerPilot = $true
Assert-PackageRejected 'pilot identity'
$fields.Name = 'SquadLogic.AppContainerTest'
$fields | ConvertTo-Json | Set-Content -LiteralPath $identity
$params.TestPackage = $false
Assert-PackageRejected 'requires -TestPackage'
$params.TestPackage = $true
$pilot = & $builder @params
[xml]$xml = Get-Content -LiteralPath "$($params.OutputDirectory)/unpacked/AppxManifest.xml" -Raw
$app = $xml.Package.Applications.Application
$capabilities = $xml.Package.Capabilities
if ($app.Extensions.ChildNodes.Count -ne 1 -or $app.Extensions.Extension.Category -cne 'windows.protocol' -or
    $app.Extensions.Extension.GetAttribute('Scope', $desktop7) -cne 'user' -or
    $app.Extensions.Extension.Protocol.Name -cne 'tech.secureyour.squadlogic' -or
    $app.Extensions.Extension.HasAttribute('Executable') -or $standard.Extensions) {
    throw 'Expected only the packaged return protocol on the isolated app.'
}
if ($pilot.TestPackage -ne $true -or $pilot.AppContainerPilot -ne $true -or
    $pilot.Path -cnotlike '*_appcontainer-test.msix' -or $pilot.ExecutableSha256 -ne $hash -or
    $xml.Package.Identity.Name -cne 'SquadLogic.AppContainerTest' -or
    $xml.Package.Applications.ChildNodes.Count -ne 1 -or $app.HasAttribute('EntryPoint') -or
    $xml.Package.Dependencies.TargetDeviceFamily.MinVersion -cne '10.0.26100.0' -or
    $xml.Package.Dependencies.TargetDeviceFamily.MaxVersionTested -cne '10.0.26226.0' -or
    $app.GetAttribute('EntryPoint', $uap18) -cne 'Isolated.App' -or
    $app.GetAttribute('RuntimeBehavior', $uap18) -cne 'appSilo' -or
    $app.GetAttribute('TrustLevel', $uap18) -cne 'appContainer' -or
    $capabilities.ChildNodes.Count -ne 1 -or $capabilities.FirstChild.LocalName -cne 'Capability' -or
    $capabilities.FirstChild.NamespaceURI -cne $xml.Package.NamespaceURI -or
    $capabilities.FirstChild.GetAttribute('Name') -cne 'internetClient' -or
    $xml.OuterXml -match 'runFullTrust|FullTrustApplication|mediumIL|restrictedcapabilities') {
    throw 'AppContainer pilot has unexpected identity, trust level, payload or capabilities.'
}
Write-Host 'Verified default desktop packaging and isolated AppContainer test package.'
# An executable built directly on the Windows 11 runner still needs installation.
# Only a disposable pilot can consume that input. Never certify its upgrade.
$probe = New-Item -ItemType Directory -Path (Join-Path $work 'probe')
Copy-Item (Join-Path $BundleDirectory 'candidate-squadlogic.exe') -Destination $probe.FullName
$pending = Get-Content (Join-Path $BundleDirectory 'receipt.json') -Raw | ConvertFrom-Json
$pending.configuration = 'isolated-smoke'
$pending.installedSmoke = 'pending'
$pending | ConvertTo-Json -Depth 8 | Set-Content (Join-Path $probe.FullName 'receipt.json')
$params.BundleDirectory = $probe.FullName
$params.OutputDirectory = Join-Path $work 'probe-package'
$params.AppContainerPilot = $false
Assert-PackageRejected 'Expected an offline build'
$params.TestPackage = $false
$params.AppContainer = $true
Assert-PackageRejected 'Expected an offline build'
$params.AppContainer = $false
$params.TestPackage = $true
$params.AppContainerPilot = $true
$testOnly = & $builder @params
if (!$testOnly.AppContainerPilot -or !$testOnly.TestPackage -or $testOnly.ExecutableSha256 -ne $hash) {
    throw 'Expected an isolated, test-only Windows 11 probe.'
}
Write-Host 'MSIX pack, extraction, identity, digest, invalid input and overwrite checks passed.'
# Only the unique synthetic packaging tree created by this invocation is disposable.
$scratch = Get-Item -LiteralPath $work.FullName -Force
if ($scratch.Parent.FullName -ne (Get-Item -LiteralPath $env:TEMP).FullName -or
    $scratch.Name -notmatch '^squadlogic-msix-[0-9a-f-]{36}$' -or $scratch.LinkType) {
    throw 'Unexpected temporary packaging path.'
}
Remove-Item -LiteralPath $scratch.FullName -Recurse -Force
