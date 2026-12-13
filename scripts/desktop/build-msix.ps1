# Package only the tested installed executable. Never copy a user's install or profile directory.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$BundleDirectory,
    [Parameter(Mandatory)][string]$IdentityFile,
    [Parameter(Mandatory)][ValidatePattern('^[a-fA-F0-9]{64}$')][string]$ExpectedSha256,
    [Parameter(Mandatory)][string]$OutputDirectory,
    [switch]$TestPackage,
    [switch]$AppContainerPilot,
    [switch]$Predecessor,
    [switch]$AppContainer
)
$ErrorActionPreference = 'Stop'
if ($AppContainerPilot -and !$TestPackage) { throw 'AppContainer pilot requires -TestPackage.' }
if ($Predecessor -and !$AppContainerPilot) { throw 'Predecessor requires the AppContainer pilot.' }
if ($AppContainer -and $TestPackage) { throw 'Use the pilot identity for test packages.' }
$root = (Resolve-Path "$PSScriptRoot/../..").Path
$version = (Get-Content "$root/package.json" -Raw | ConvertFrom-Json).version
$receipt = Get-Content -LiteralPath (Join-Path $BundleDirectory 'receipt.json') -Raw | ConvertFrom-Json
$exe = Join-Path $BundleDirectory 'candidate-squadlogic.exe'
$source = $receipt.candidate.squadlogic
if ($Predecessor) {
    $source = $receipt.predecessor.squadlogic
    if ([version]$source.version -ge [version]$version) { throw 'Expected an older installed build.' }
    $version = $source.version
    $exe = Join-Path $BundleDirectory 'predecessor-squadlogic.exe'
}
$probe = $TestPackage -and $AppContainerPilot -and !$Predecessor -and $receipt.configuration -ceq 'isolated-smoke'
if ($receipt.configuration -isnot [string] -or
    (!$probe -and $receipt.configuration -cne 'offline' -and !($TestPackage -and $receipt.configuration -ceq 'offline-smoke'))) {
    throw 'Expected an offline build. A smoke build is only valid for a test package.'
}
$requiredStatus = if ($probe) { 'pending' } else { 'passed' }
if ($receipt.installedSmoke -isnot [string] -or $receipt.installedSmoke -cne $requiredStatus -or
    $receipt.commit -isnot [string] -or $receipt.commit -cnotmatch '\A[a-f0-9]{40}\z' -or
    $receipt.tools.architecture -isnot [string] -or $source.version -isnot [string] -or
    $receipt.tools.architecture -ne 'x64' -or $source.version -ne $version -or
    $version -notmatch '^[1-9][0-9]*\.[0-9]+\.[0-9]+$') {
    throw 'Expected a tested x64 candidate matching the project version.'
}
if ($source.sha256 -isnot [string] -or $source.sha256 -ne $ExpectedSha256 -or
    (Get-FileHash -LiteralPath $exe).Hash -ne $ExpectedSha256) {
    throw 'Candidate digest mismatch.'
}
$info = (Get-Item -LiteralPath $exe).VersionInfo
if ($AppContainer -and ([version]$version -le [version]'1.3.0' -or
    $receipt.appContainer.installedSha256 -isnot [string] -or
    $receipt.appContainer.installedSha256 -ne $ExpectedSha256 -or
    $receipt.appContainer.upgrade -cne 'passed')) {
    throw 'AppContainer requires a newer release with the tested isolated upgrade digest.'
}
if ($info.ProductName -cne 'SquadLogic' -or $info.ProductVersion -notin @($version, "$version.0")) {
    throw 'The application product or version does not match the release.'
}

$identity = Get-Content -LiteralPath $IdentityFile -Raw | ConvertFrom-Json
if ($identity -is [array] -or $identity.Name -isnot [string] -or $identity.Publisher -isnot [string] -or
    $identity.PublisherDisplayName -isnot [string] -or
    $identity.Name -cnotmatch '\A[A-Za-z0-9.-]{3,50}\z' -or
    $identity.Publisher -notmatch '\ACN=[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}\z' -or
    !$identity.PublisherDisplayName.Trim() -or $identity.PublisherDisplayName -match '[\x00-\x1f]') {
    throw 'Invalid Store identity. Copy the three fields from Partner Center.'
}
if ($AppContainerPilot -and $identity.Name -cne 'SquadLogic.AppContainerTest') {
    throw 'Expected the dedicated AppContainer pilot identity.'
}
if (!$TestPackage -and $identity.Name -eq 'SquadLogic.AppContainerTest') { throw 'A pilot identity cannot be released.' }
$display = [Security.SecurityElement]::Escape($identity.PublisherDisplayName)
$sdk = Get-ChildItem -LiteralPath (Join-Path ${env:ProgramFiles(x86)} 'Windows Kits/10/bin') -Directory |
    Where-Object { $_.Name -match '^10\.0\.\d+\.\d+$' -and (Test-Path "$($_.FullName)/x64/makeappx.exe") } |
    Sort-Object { [version]$_.Name } -Descending | Select-Object -First 1
if (!$sdk) { throw 'The Windows SDK x64 MakeAppx tool is required.' }
$makeappx = Join-Path $sdk.FullName 'x64/makeappx.exe'
if (Test-Path -LiteralPath $OutputDirectory) { throw 'The output directory already exists.' }
$output = (New-Item -ItemType Directory -Path $OutputDirectory).FullName
$stage = (New-Item -ItemType Directory -Path "$output/staging").FullName
$assets = (New-Item -ItemType Directory -Path "$stage/Assets").FullName
Copy-Item -LiteralPath $exe -Destination "$stage/SquadLogic.exe"
Add-Type -AssemblyName System.Drawing
$logo = [Drawing.Image]::FromFile("$root/frontend/public/SL-Logo.png")
try {
    foreach ($size in 44, 50, 150) {
        $bitmap = [Drawing.Bitmap]::new($logo, $size, $size)
        try { $bitmap.Save("$assets/Logo$size.png", [Drawing.Imaging.ImageFormat]::Png) }
        finally { $bitmap.Dispose() }
    }
} finally { $logo.Dispose() }

if ($AppContainerPilot -or $AppContainer) {
    # Require the brokered Win32 file dialogs on Windows 11 24H2. No downlevel full-trust entry point.
    if ([version]$sdk.Name -lt [version]'10.0.26100.0') { throw 'App isolation requires Windows SDK 26100 or later.' }
    $minimum = '10.0.26100.0'
    $tested = '10.0.26226.0'
    $namespace = 'xmlns:uap18="http://schemas.microsoft.com/appx/manifest/uap/windows10/18" xmlns:desktop7="http://schemas.microsoft.com/appx/manifest/desktop/windows10/7"'
    $ignorable = 'uap uap18 desktop7'
    $activation = 'uap18:EntryPoint="Isolated.App" uap18:RuntimeBehavior="appSilo" uap18:TrustLevel="appContainer"'
    $capability = '<Capability Name="internetClient"/>'
    $extensions = '<Extensions><uap:Extension Category="windows.protocol" desktop7:Scope="user"><uap:Protocol Name="tech.secureyour.squadlogic"/></uap:Extension></Extensions>'
} else {
    $minimum = '10.0.22000.0'
    $tested = '10.0.26100.0'
    $extensions = ''
    $namespace = 'xmlns:rescap="http://schemas.microsoft.com/appx/manifest/foundation/windows10/restrictedcapabilities"'
    $ignorable = 'uap rescap'
    $activation = 'EntryPoint="Windows.FullTrustApplication"'
    $capability = '<rescap:Capability Name="runFullTrust"/>'
}
$manifest = @"
<?xml version="1.0" encoding="utf-8"?>
<Package xmlns="http://schemas.microsoft.com/appx/manifest/foundation/windows10"
    xmlns:uap="http://schemas.microsoft.com/appx/manifest/uap/windows10"
    $namespace
    IgnorableNamespaces="$ignorable">
  <Identity Name="$($identity.Name)" Publisher="$($identity.Publisher)" Version="$version.0" ProcessorArchitecture="x64"/>
  <Properties>
    <DisplayName>SquadLogic</DisplayName>
    <PublisherDisplayName>$display</PublisherDisplayName>
    <Logo>Assets\Logo50.png</Logo>
  </Properties>
  <Dependencies>
    <TargetDeviceFamily Name="Windows.Desktop" MinVersion="$minimum" MaxVersionTested="$tested"/>
  </Dependencies>
  <Resources><Resource Language="en-US"/></Resources>
  <Applications>
    <Application Id="SquadLogic" Executable="SquadLogic.exe" $activation>
      <uap:VisualElements DisplayName="SquadLogic" Description="Plan league rosters, practices and games."
          BackgroundColor="transparent" Square150x150Logo="Assets\Logo150.png" Square44x44Logo="Assets\Logo44.png"/>
      $extensions
    </Application>
  </Applications>
  <Capabilities>$capability</Capabilities>
</Package>
"@
[IO.File]::WriteAllText("$stage/AppxManifest.xml", $manifest)
$suffix = if ($AppContainerPilot) { 'appcontainer-test' } elseif ($TestPackage) { 'test' } else { 'unsigned' }
$file = "$output/SquadLogic_$version.0_x64_$suffix.msix"
& $makeappx pack /d $stage /p $file /h SHA256 /no | Out-Host
if ($LASTEXITCODE -ne 0) { throw 'MakeAppx could not validate and pack the desktop app.' }
$check = "$output/unpacked"
& $makeappx unpack /p $file /d $check /no | Out-Host
if ($LASTEXITCODE -ne 0) { throw 'MakeAppx could not unpack the result.' }
$expected = @('AppxBlockMap.xml', 'AppxManifest.xml', 'SquadLogic.exe',
    'Assets\Logo44.png', 'Assets\Logo50.png', 'Assets\Logo150.png')
$actual = @(Get-ChildItem -LiteralPath $check -File -Force -Recurse | ForEach-Object {
    [IO.Path]::GetRelativePath($check, $_.FullName)
})
if (Compare-Object $expected $actual -CaseSensitive) { throw 'Unexpected files in the MSIX.' }
$extracted = Get-Content -LiteralPath "$check/AppxManifest.xml" -Raw
if ($extracted -cne $manifest) { throw 'Packaged manifest differs from the requested manifest.' }
[xml]$xml = $extracted
$pkg = $xml.Package
$hash = (Get-FileHash -LiteralPath "$check/SquadLogic.exe").Hash
if ($hash -ne $ExpectedSha256 -or $pkg.Identity.Name -cne $identity.Name -or
    $pkg.Identity.Publisher -cne $identity.Publisher -or $pkg.Properties.PublisherDisplayName -cne $identity.PublisherDisplayName -or
    $pkg.Identity.Version -ne "$version.0" -or $pkg.Identity.ProcessorArchitecture -ne 'x64' -or
    $pkg.Applications.Application.Executable -cne 'SquadLogic.exe') {
    throw 'Unpacked package does not match its inputs.'
}
$result = [ordered]@{
    Path = $file
    Name = $pkg.Identity.Name
    Publisher = $pkg.Identity.Publisher
    PublisherDisplayName = $pkg.Properties.PublisherDisplayName
    Version = $pkg.Identity.Version
    SourceCommit = $receipt.commit
    ExecutableSha256 = $hash
    PackageSha256 = (Get-FileHash -LiteralPath $file).Hash
    Sdk = $sdk.Name
    TestPackage = [bool]$TestPackage
}
if ($AppContainerPilot) { $result.AppContainerPilot = $true }
if ($AppContainer) { $result.AppContainer = $true }
$result | ConvertTo-Json | Set-Content -LiteralPath "$output/package-receipt.json" -Encoding utf8
[pscustomobject]$result
