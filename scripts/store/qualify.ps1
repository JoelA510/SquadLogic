# Isolated release exercise only. The runner and its non-exportable test key die together.
param([string]$Recipient)
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or
    $env:GITHUB_REPOSITORY -ne 'JoelA510/SquadLogic' -or $env:RUNNER_OS -ne 'Windows' -or !$env:RUNNER_TEMP) {
    throw 'Requires a disposable GitHub-hosted Windows runner.'
}
$qa = (New-Item -ItemType Directory -Path "$env:RUNNER_TEMP/store-qa").FullName
$direct = "$env:LOCALAPPDATA\SquadLogic\squadlogic.exe"
$hash = '413EC106807B195260401C432FDF55E4C4E99E2B9D4B5CDCAF497488A5026C57'
$policy = 'HKLM:/SOFTWARE/Policies/Microsoft/Edge/WebView2/AdditionalBrowserArguments'
foreach ($path in (Split-Path $direct), "$env:LOCALAPPDATA/tech.secureyour.squadlogic", "$env:APPDATA/tech.secureyour.squadlogic") {
    if (Test-Path -LiteralPath $path) { throw 'Requires a fresh profile.' }
}

. "$PSScriptRoot/runtime.ps1"

function Invoke-Workspace([string]$Phase, $Package) {
    Write-Host "Testing $Phase"
    $target = if ($Package) { Join-Path $Package.InstallLocation 'SquadLogic.exe' } else { $direct }
    if ((Get-FileHash -LiteralPath $target).Hash -ne $hash) { throw 'Installed executable mismatch.' }
    if (Get-Process -Name SquadLogic -ErrorAction SilentlyContinue) { throw 'Already running.' }
    $probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
    $probe.Start()
    try { $port = $probe.LocalEndpoint.Port } finally { $probe.Stop() }
    if (!(Test-Path $policy)) { [void](New-Item -Path $policy -Force) }
    $flags = "--remote-debugging-port=$port --remote-debugging-address=127.0.0.1 --disable-background-networking"
    [void](New-ItemProperty -LiteralPath $policy -Name 'squadlogic.exe' -PropertyType String -Value $flags)
    $trace = "workspace-$Phase"
    $app = $null
    try {
        Register-CimIndicationEvent -Query 'SELECT * FROM Win32_ProcessStartTrace' -SourceIdentifier $trace
        if ($Package) {
            Start-Process explorer.exe -ArgumentList "shell:AppsFolder\$($Package.PackageFamilyName)!SquadLogic"
        } else {
            Start-Process -FilePath $direct
        }
        $deadline = [DateTime]::UtcNow.AddSeconds(45)
        do {
            Start-Sleep -Milliseconds 300
            $app = Get-Process -Name SquadLogic -ErrorAction SilentlyContinue |
                Where-Object { $_.Path -eq $target -and $_.MainWindowHandle -ne 0 }
        } until ($app -or [DateTime]::UtcNow -gt $deadline)
        if (@($app).Count -ne 1) { throw "Expected one window for $Phase." }
        $perMonitorV2 = [SquadLogicDpi]::PerMonitorV2($app.MainWindowHandle)
        node "$PSScriptRoot/workspace.mjs" $Phase $port $app.Id $qa
        if ($LASTEXITCODE) { throw "Workspace check failed for $Phase." }
    } finally {
        Remove-ItemProperty -LiteralPath $policy -Name 'squadlogic.exe'
        try {
            if ($app) {
                [void]$app.CloseMainWindow()
                if (!$app.WaitForExit(15000)) { throw 'Window did not close.' }
                Start-Sleep -Seconds 2
                $starts = @(Get-Event -SourceIdentifier $trace | ForEach-Object { $_.SourceEventArgs.NewEvent })
            }
        } finally {
            if (Get-EventSubscriber | Where-Object SourceIdentifier -eq $trace) { Unregister-Event -SourceIdentifier $trace }
            if (Get-Event | Where-Object SourceIdentifier -eq $trace) { Remove-Event -SourceIdentifier $trace }
        }
    }
    Assert-WorkspaceRuntime -AppId $app.Id -Starts $starts -PerMonitorV2 $perMonitorV2
}

function Invoke-CertificationProbe($Package) {
    $kit = Join-Path ${env:ProgramFiles(x86)} 'Windows Kits/10/App Certification Kit/appcert.exe'
    if (!(Test-Path $kit)) {
        Write-Warning 'Certification kit unavailable. Windows 11 qualification remains open.'
        return
    }
    $report = "$qa/appcert.xml"
    $reset = Start-Process $kit -ArgumentList 'reset' -PassThru -Wait
    if ($reset.ExitCode) { throw "AppCert reset failed ($($reset.ExitCode))." }
    $test = Start-Process $kit -ArgumentList "test -packagefullname $($Package.PackageFullName) -reportoutputpath ""$report""" -PassThru
    if (!$test.WaitForExit(600000)) { throw 'AppCert timed out.' }
    Write-Host "AppCert on Windows Server exited with $($test.ExitCode)"
    if ($Recipient -and (Test-Path -LiteralPath $report)) {
        & "$PSScriptRoot/protect-report.ps1" -Report $report -Recipient $Recipient
        Add-Content -LiteralPath $env:GITHUB_OUTPUT -Value 'encrypted=true'
    }
    if ($test.ExitCode) { throw 'AppCert process failed.' }
    & "$PSScriptRoot/check-report.ps1" -Report (Get-Content -LiteralPath $report -Raw)
}

& "$PSScriptRoot/runtime.Tests.ps1"
& "$PSScriptRoot/check-report.Tests.ps1"
$setup = "$qa/setup.exe"
curl.exe --fail --location --output $setup https://github.com/JoelA510/SquadLogic/releases/download/v1.3.0/SquadLogic_1.3.0_x64-setup.exe
if ($LASTEXITCODE -or (Get-FileHash $setup).Hash -ne 'B929360D1315A02FCD629761928CBC6DFB381238F67EFE6CA3E253EEFB3AAE5C') {
    throw 'Release installer did not match the reviewed download.'
}
if ((Start-Process $setup -ArgumentList '/S' -PassThru -Wait).ExitCode) { throw 'Setup failed.' }
Invoke-Workspace 'original' $null

Copy-Item $direct "$qa/candidate-squadlogic.exe"
Copy-Item "$PSScriptRoot/receipt.json" $qa
$subject = 'CN=' + [guid]::NewGuid()
$name = 'SquadLogic.StoreTest'
@{ Name = $name; Publisher = $subject; PublisherDisplayName = 'Test publisher' } |
    ConvertTo-Json | Set-Content "$qa/identity.json"
& "$PSScriptRoot/../desktop/build-msix.ps1" -BundleDirectory $qa -IdentityFile "$qa/identity.json" `
    -ExpectedSha256 $hash -OutputDirectory "$qa/package" -TestPackage
$file = "$qa/package/SquadLogic_1.3.0.0_x64_test.msix"
$sign = Get-ChildItem (Join-Path ${env:ProgramFiles(x86)} 'Windows Kits/10/bin/*/x64/signtool.exe') |
    Sort-Object FullName -Descending | Select-Object -First 1
$cert = New-SelfSignedCertificate -Type CodeSigningCert -Subject $subject -KeyExportPolicy NonExportable `
    -CertStoreLocation Cert:\CurrentUser\My -NotAfter (Get-Date).AddDays(1)
& $sign.FullName sign /sha1 $cert.Thumbprint /fd SHA256 $file
if ($LASTEXITCODE) { throw 'Test signing failed.' }
$public = Export-Certificate -Cert $cert -FilePath "$qa/test.cer"
[void](Import-Certificate -FilePath $public.FullName -CertStoreLocation Cert:\LocalMachine\TrustedPeople)
# The native AppX cmdlets require Windows PowerShell on the hosted image.
$env:STORE_TEST_FILE = $file
$install = powershell.exe -NoProfile -NonInteractive -Command {
    $ErrorActionPreference = 'Stop'
    if (Get-AppxPackage -Name SquadLogic.StoreTest) { throw 'Test identity in use.' }
    Add-AppxPackage -Path $env:STORE_TEST_FILE
    Get-AppxPackage -Name SquadLogic.StoreTest |
        Select-Object Name, Publisher, PackageFullName, PackageFamilyName, InstallLocation | ConvertTo-Json -Compress
}
if ($LASTEXITCODE) { throw 'MSIX installation failed.' }
$package = $install | ConvertFrom-Json
if ($package.Name -cne $name -or $package.Publisher -ne $subject) { throw 'Unexpected package identity.' }
Write-Host 'Verified installation under the test identity.'
try {
    Invoke-Workspace 'packaged' $package
    Invoke-Workspace 'restart' $package
    if (!(Test-Path -LiteralPath "$qa/Return.squadlogic" -PathType Leaf)) { throw 'Missing return archive.' }
    Invoke-CertificationProbe $package
} finally {
    $env:STORE_TEST_NAME = $package.PackageFullName
    powershell.exe -NoProfile -NonInteractive -Command {
        $ErrorActionPreference = 'Stop'
        Remove-AppxPackage -Package $env:STORE_TEST_NAME
        if (Get-AppxPackage -Name SquadLogic.StoreTest) { throw 'Package still registered.' }
    }
    if ($LASTEXITCODE) { throw 'Removal failed.' }
    Write-Host 'Verified removal from the test account.'
    if (Test-Path "$qa/Return.squadlogic") { Invoke-Workspace 'return' $null }
}
