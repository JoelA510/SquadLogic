# PowerShell 7, Windows x64. -TestOnly exercises the exact files from a decrypted pilot.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$BundleDirectory,
    [switch]$CiSmoke,
    [switch]$TestOnly,
    [switch]$VerifySecondUser
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$root = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '../..')).Path
$bundle = [IO.Path]::GetFullPath($BundleDirectory)
$receiptFile = Join-Path $bundle 'receipt.json'
$application = Join-Path $env:LOCALAPPDATA 'SquadLogic/squadlogic.exe'
$uninstaller = Join-Path (Split-Path $application) 'uninstall.exe'
$profileRoot = Join-Path $env:LOCALAPPDATA 'tech.secureyour.squadlogic'
$roamingProfile = Join-Path $env:APPDATA 'tech.secureyour.squadlogic'
$programs = [Environment]::GetFolderPath('Programs')
$shortcuts = @((Join-Path $programs 'SquadLogic.lnk'), (Join-Path $programs 'SquadLogic/SquadLogic.lnk'))
$desktopShortcut = Join-Path ([Environment]::GetFolderPath('DesktopDirectory')) 'SquadLogic.lnk'
$ownedInstallers = @{}
$uninstallKeys = @(
    'HKCU:/Software/Microsoft/Windows/CurrentVersion/Uninstall/*',
    'HKCU:/Software/WOW6432Node/Microsoft/Windows/CurrentVersion/Uninstall/*'
)

function Get-Registration {
    Get-ItemProperty -Path $uninstallKeys -ErrorAction SilentlyContinue |
        Where-Object { $_.PSObject.Properties['DisplayName'] -and $_.DisplayName -eq 'SquadLogic' }
}

function Get-PilotProcess {
    Get-Process -Name squadlogic -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $application }
}

function Wait-Until([scriptblock]$Condition, [string]$Failure, [scriptblock]$Details) {
    $end = [DateTime]::UtcNow.AddSeconds(45)
    do {
        if (& $Condition) { return }
        Start-Sleep -Milliseconds 300
    } while ([DateTime]::UtcNow -lt $end)
    if ($Details) { $Failure += ' ' + (& $Details) }
    throw $Failure
}

function Get-ProfileRootState([string]$Path) {
    try {
        $entry = Get-Item -Force -LiteralPath $Path -ErrorAction Stop
        if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) { return 'redirected' }
        if (!$entry.PSIsContainer) { return 'unexpected file' }
        if (@(Get-ChildItem -Force -LiteralPath $Path -ErrorAction Stop | Select-Object -First 1).Count) { return 'nonempty' }
        return 'empty'
    } catch [System.Management.Automation.ItemNotFoundException] { return 'missing' }
    catch [System.UnauthorizedAccessException] { return 'unreadable' }
}

function Get-ProfileRemovalDetails {
    "Local profile: $(Get-ProfileRootState $profileRoot). Roaming profile: $(Get-ProfileRootState $roamingProfile)."
}

function Invoke-Setup([string]$Path, [string[]]$Options) {
    $process = Start-Process -FilePath $Path -ArgumentList $Options -WindowStyle Hidden -PassThru
    if (!$process.WaitForExit(180000)) { throw 'The NSIS operation timed out.' }
    if ($process.ExitCode -ne 0) { throw "The NSIS operation exited with code $($process.ExitCode)." }
}

function Get-BinaryReceipt([string]$Path) {
    $version = (Get-Item -LiteralPath $Path).VersionInfo.ProductVersion
    if ($version -notmatch '^(\d+\.\d+\.\d+)(?:\.0)?$') { throw "Unexpected Windows product version $version." }
    $numericVersion = $Matches[1]
    $signature = Get-AuthenticodeSignature -LiteralPath $Path
    [ordered]@{
        version = $numericVersion
        sha256 = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
        signature = [string]$signature.Status
    }
}

function Build-Pilot([string]$Label) {
    $options = @('run', 'desktop:build', '--')
    if ($Label -eq 'predecessor') { $options += '--predecessor' }
    if ($CiSmoke) { $options += '--ci-smoke' }
    & npm.cmd @options | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "Failed to build the $Label package." }
    $release = Join-Path $root 'src-tauri/target/release'
    $app = Join-Path $release 'squadlogic.exe'
    $appInfo = Get-BinaryReceipt $app
    $installer = Join-Path $release "bundle/nsis/SquadLogic_$($appInfo.version)_x64-setup.exe"
    Copy-Item -LiteralPath $installer -Destination (Join-Path $bundle "$Label-installer.exe")
    $installerInfo = Get-BinaryReceipt $installer
    if ($installerInfo.version -ne $appInfo.version) { throw "The $Label installer and app versions differ." }
    [ordered]@{ installer = $installerInfo; standalone = $appInfo; squadlogic = $null }
}

function Install-Pilot([string]$Label) {
    $installer = Join-Path $bundle "$Label-installer.exe"
    if ((Get-FileHash -LiteralPath $installer -Algorithm SHA256).Hash -ne $receipt.$Label.installer.sha256) {
        throw "The $Label installer has changed."
    }
    Invoke-Setup $installer @('/S')
    $installed = Get-BinaryReceipt $application
    if ($installed.version -ne $receipt.$Label.installer.version -or (Get-Item -LiteralPath $application).VersionInfo.ProductName -ne 'SquadLogic') {
        throw 'NSIS installed a different application or product version.'
    }
    $retained = Join-Path $bundle "$Label-squadlogic.exe"
    if (!$TestOnly -and $null -eq $receipt.$Label.squadlogic) {
        # Tauri patches a bundle-type marker for NSIS. The installed executable is the exact
        # shipped payload; target/release/squadlogic.exe is a separate standalone artifact.
        Copy-Item -LiteralPath $application -Destination $retained
        $receipt.$Label.squadlogic = $installed
    }
    if ($installed.sha256 -ne $receipt.$Label.squadlogic.sha256 -or
        (Get-FileHash -LiteralPath $retained -Algorithm SHA256).Hash -ne $installed.sha256) {
        throw 'The installed executable differs from the retained pilot payload.'
    }
    $ownedInstallers[$installed.sha256] = (Get-FileHash -LiteralPath $uninstaller -Algorithm SHA256).Hash
}

function Get-Toolchain {
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio/Installer/vswhere.exe'
    $vs = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    if (!$vs) { throw 'The x64 MSVC tools could not be identified.' }
    $msvc = (Get-Content -LiteralPath (Join-Path $vs 'VC/Auxiliary/Build/Microsoft.VCToolsVersion.default.txt') -Raw).Trim()
    $sdk = Get-ChildItem -Directory -Path (Join-Path ${env:ProgramFiles(x86)} 'Windows Kits/10/Lib/*') |
        Sort-Object { [version]$_.Name } -Descending | Select-Object -First 1 -ExpandProperty Name
    $nsis = & (Join-Path $env:LOCALAPPDATA 'tauri/NSIS/makensis.exe') /VERSION
    if ($LASTEXITCODE -ne 0 -or !$sdk -or !$nsis) { throw 'The Windows SDK or NSIS could not be identified.' }
    $webViewKeys = @('HKCU:/Software/Microsoft/EdgeUpdate/Clients/*', 'HKLM:/Software/Microsoft/EdgeUpdate/Clients/*', 'HKLM:/Software/WOW6432Node/Microsoft/EdgeUpdate/Clients/*')
    $webView = Get-ItemProperty -Path $webViewKeys -ErrorAction SilentlyContinue |
        Where-Object { $_.PSObject.Properties['name'] -and $_.name -eq 'Microsoft Edge WebView2 Runtime' } |
        Select-Object -First 1 -ExpandProperty pv
    if (!$webView) { throw 'The WebView2 runtime version could not be identified.' }
    Push-Location (Join-Path $root 'src-tauri')
    try {
        [ordered]@{
            windows = [Environment]::OSVersion.VersionString; image = $env:ImageOS
            imageVersion = $env:ImageVersion; architecture = [Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString()
            administratorToken = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
            node = (& node --version); npm = (& npm.cmd --version); rust = (& rustc --version)
            cargo = (& cargo --version); msvc = $msvc; installedSdk = $sdk; nsis = "$nsis"; webView = $webView
        }
    } finally { Pop-Location }
}

function Invoke-InstalledUi([string]$Label, [string]$Phase, [switch]$FromShortcut) {
    $expected = $receipt.$Label.squadlogic
    $link = @($shortcuts | Where-Object { Test-Path -LiteralPath $_ })
    if ($link.Count -ne 1) { throw 'Expected one per-user SquadLogic Start shortcut.' }
    $shell = New-Object -ComObject WScript.Shell
    $shortcut = $shell.CreateShortcut($link[0])
    if ($shortcut.TargetPath -ne $application) { throw 'Start points to an unexpected application.' }
    if ((Get-FileHash -LiteralPath $application -Algorithm SHA256).Hash -ne $expected.sha256) {
        throw 'The Start target differs from the packaged executable.'
    }
    $reg = @(Get-Registration)
    if ($reg.Count -ne 1 -or $reg[0].DisplayVersion -ne $expected.version) { throw 'The registered Windows version differs from the build.' }
    $browserPolicy = 'HKLM:/SOFTWARE/Policies/Microsoft/Edge/WebView2/AdditionalBrowserArguments'
    $policyName = [IO.Path]::GetFileName($application)
    $ownedPolicy = $null
    try {
        if ($FromShortcut) {
            Start-Process -FilePath $link[0]
            $title = "SquadLogic Desktop $($expected.version) ($($receipt.commit.Substring(0, 8)))"
            Wait-Until { @(Get-PilotProcess | Where-Object { $_.MainWindowTitle -eq $title }).Count -eq 1 } 'Start did not open the installed window with the expected build title.'
            return
        }
        $portProbe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
        $portProbe.Start()
        try { $port = $portProbe.LocalEndpoint.Port } finally { $portProbe.Stop() }
        # Shell activation of a shortcut can run under Explorer's environment. Launch its
        # verified target with an explicit child environment for WebView automation.
        $launch = [Diagnostics.ProcessStartInfo]::new($shortcut.TargetPath)
        $launch.UseShellExecute = $false
        $launch.WorkingDirectory = Split-Path $application
        $flags = "--remote-debugging-port=$port --remote-debugging-address=127.0.0.1"
        $principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
        if ($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
            if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted') {
                throw 'Run the workstation acceptance in an unelevated PowerShell.'
            }
            # Elevated WebView2 hosts ignore child-environment overrides. Use the documented
            # per-executable policy only on the disposable hosted runner, for this launch.
            if (!(Test-Path -LiteralPath $browserPolicy)) {
                [void](New-Item -Path $browserPolicy -Force)
            }
            if ((Get-Item -LiteralPath $browserPolicy).GetValueNames() -contains $policyName) {
                throw 'The runner already configures browser arguments for SquadLogic.'
            }
            [void](New-ItemProperty -LiteralPath $browserPolicy -Name $policyName -PropertyType String -Value $flags)
            $ownedPolicy = $flags
        } else {
            $launch.Environment['WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS'] = $flags
        }
        $launched = [Diagnostics.Process]::Start($launch)
        Wait-Until { @(Get-PilotProcess | Where-Object Id -eq $launched.Id).Count -eq 1 } 'The installed Start target did not launch.'
        & node (Join-Path $PSScriptRoot 'installed-client-smoke.mjs') $port $expected.version $receipt.commit.Substring(0, 8) $Phase $marker $receipt.configuration
        if ($LASTEXITCODE -ne 0) {
            $children = @(Get-CimInstance Win32_Process -Filter "ParentProcessId=$($launched.Id) AND Name='msedgewebview2.exe'")
            $withPort = @($children | Where-Object { $_.CommandLine -like "*--remote-debugging-port=$port*" })
            throw "Installed WebView2 verification failed on $Phase (session $($launched.SessionId), $($children.Count) WebView processes, $($withPort.Count) with the requested port)."
        }
    } finally {
        if ($ownedPolicy -and (Get-Item -LiteralPath $browserPolicy).GetValue($policyName) -eq $ownedPolicy) {
            Remove-ItemProperty -LiteralPath $browserPolicy -Name $policyName
        }
        foreach ($app in @(Get-PilotProcess)) {
            [void]$app.CloseMainWindow()
            if (!$app.WaitForExit(15000)) { throw 'SquadLogic did not exit when its window closed.' }
        }
    }
}

function Confirm-PilotRemoval([switch]$DeleteAppData) {
    Wait-Until {
        !(Test-Path -LiteralPath $application) -and !(Test-Path -LiteralPath $uninstaller) -and
            !(Test-Path -LiteralPath $desktopShortcut) -and
            !(@(Get-Registration).Count) -and !(@($shortcuts | Where-Object { Test-Path -LiteralPath $_ }).Count)
    } 'Removal left an installed app, registration or shortcut behind.' { Get-ProfileRemovalDetails }
    if ($DeleteAppData) {
        Wait-Until { (Get-ProfileRootState $profileRoot) -eq 'missing' -and (Get-ProfileRootState $roamingProfile) -eq 'missing' } 'Explicit removal left an app-owned profile.' { Get-ProfileRemovalDetails }
    } elseif (!(Test-Path -LiteralPath $profileRoot)) {
        throw 'Uninstall without explicit data removal deleted the app-owned profile.'
    }
}

function Remove-Pilot([switch]$DeleteAppData, [switch]$CheckSimilarOption) {
    $options = @('/S')
    if ($DeleteAppData) { $options += '/DELETEAPPDATA' }
    if ($CheckSimilarOption) { $options += '/DELETEAPPDATA-KEEP' }
    Invoke-Setup $uninstaller $options
    Confirm-PilotRemoval -DeleteAppData:$DeleteAppData
}

if (!$IsWindows -or [Runtime.InteropServices.RuntimeInformation]::OSArchitecture -ne 'X64') { throw 'Use Windows x64.' }
# An existing installation, profile or registration belongs to the user. Never adopt or remove it.
$reserved = @((Split-Path $application), $profileRoot, $roamingProfile, $desktopShortcut, 'HKCU:/Software/SquadLogic/SquadLogic') + $shortcuts
if (@($reserved | Where-Object { Test-Path -LiteralPath $_ }).Count -or @(Get-Registration).Count -or @(Get-PilotProcess).Count) {
    throw 'This Windows account already has a SquadLogic installation or profile. Use a clean test account.'
}
Push-Location $root
$userFiles = $null
$exports = @{}
try {
    if ($TestOnly) {
        $receipt = Get-Content -LiteralPath $receiptFile -Raw | ConvertFrom-Json
    } else {
        if (Test-Path -LiteralPath $bundle) { throw 'Use a new private pilot bundle directory.' }
        [void](New-Item -ItemType Directory -Path $bundle)
        $previous = Build-Pilot 'predecessor'
        $current = Build-Pilot 'candidate'
        $receipt = [ordered]@{
            commit = (git rev-parse HEAD); runId = $env:GITHUB_RUN_ID
            configuration = $(if ($CiSmoke) { 'ci-smoke' } else { 'hosted' }); tools = Get-Toolchain
            predecessor = $previous; candidate = $current; installedSmoke = 'pending'
        }
    }
    $packageVersion = (Get-Content -LiteralPath (Join-Path $root 'package.json') -Raw | ConvertFrom-Json).version
    if ($receipt.commit -notmatch '^[a-f0-9]{40}$' -or $receipt.candidate.installer.version -ne $packageVersion -or
        [version]$receipt.predecessor.installer.version -ge [version]$packageVersion) {
        throw 'The build receipt has an invalid revision or upgrade order.'
    }
    if ($TestOnly) {
        foreach ($label in @('predecessor', 'candidate')) {
            foreach ($file in @('squadlogic', 'installer')) {
                $actual = Get-BinaryReceipt (Join-Path $bundle "$label-$file.exe")
                $expected = $receipt.$label.$file
                if ($actual.sha256 -ne $expected.sha256 -or $actual.version -ne $receipt.$label.installer.version) {
                    throw "The $label $file does not match the tested hash and version."
                }
            }
        }
    }
    $marker = [guid]::NewGuid().ToString()
    $userFiles = Join-Path ([IO.Path]::GetTempPath()) "squadlogic-user-exports-$marker"
    [void](New-Item -ItemType Directory -Path $userFiles)
    foreach ($team in @('Amber','Green')) {
        $file = Join-Path $userFiles "$team.csv"
        [IO.File]::WriteAllText($file, "Team,Season`n$team,$marker")
        $exports[$file] = (Get-FileHash -LiteralPath $file).Hash
    }
    Install-Pilot 'predecessor'
    Invoke-InstalledUi 'predecessor' 'initial'
    Invoke-InstalledUi 'predecessor' 'relaunch'
    Install-Pilot 'candidate'
    Invoke-InstalledUi 'candidate' 'upgraded'
    if ($VerifySecondUser) {
        & (Join-Path $PSScriptRoot 'test-second-user.ps1') -BundleDirectory $bundle -Receipt $receipt -FirstMarker $marker
        # The other user installed and uninstalled independently. The first user's
        # shortcut, registration, exact payload and original UI marker must survive.
        Invoke-InstalledUi 'candidate' 'relaunch'
    }
    Remove-Pilot
    Install-Pilot 'candidate'
    Invoke-InstalledUi 'candidate' 'relaunch'
    Remove-Pilot -CheckSimilarOption
    Install-Pilot 'candidate'
    Invoke-InstalledUi 'candidate' 'relaunch'
    Remove-Pilot -DeleteAppData
    Install-Pilot 'candidate'
    Invoke-InstalledUi 'candidate' 'clean'
    Invoke-InstalledUi 'candidate' 'clean' -FromShortcut
    & (Join-Path $PSScriptRoot 'test-removal-worker.ps1') -Uninstaller $uninstaller -Scratch $userFiles -LocalProfile $profileRoot -RoamingProfile $roamingProfile -InstallationIsIntact {
        (Test-Path -LiteralPath $application) -and @(Get-Registration).Count -eq 1
    }
    Confirm-PilotRemoval -DeleteAppData
    foreach ($file in $exports.Keys) {
        if ((Get-FileHash -LiteralPath $file).Hash -ne $exports[$file]) { throw 'A user-owned export changed.' }
    }
    if (!$TestOnly) {
        $receipt.installedSmoke = 'passed'
        $json = $receipt | ConvertTo-Json -Depth 6
        [IO.File]::WriteAllText($receiptFile, $json)
        Write-Host $json
        if ($env:GITHUB_STEP_SUMMARY) {
            Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Value @('### Tested Windows pilot', '```json', $json, '```')
        }
    }
    # Only the two synthetic files created by this smoke are removed after verifying their hashes.
    foreach ($file in $exports.Keys) { Remove-Item -LiteralPath $file }
    Remove-Item -LiteralPath $userFiles
} catch {
    # The preflight required an empty account. Only undo an installation whose payload and
    # uninstaller we both verified in this invocation. Keep changed evidence for inspection.
    try {
        if (!$_.Exception.Data['SquadLogicUninstallInProgress'] -and (Test-Path -LiteralPath $application) -and (Test-Path -LiteralPath $uninstaller)) {
            $appHash = (Get-FileHash -LiteralPath $application -Algorithm SHA256).Hash
            if ($ownedInstallers[$appHash] -eq (Get-FileHash -LiteralPath $uninstaller -Algorithm SHA256).Hash) {
                Remove-Pilot -DeleteAppData
            } else {
                Write-Warning "Inspect the unverified test installation at $application before retrying."
            }
        }
        foreach ($file in $exports.Keys) {
            if ((Test-Path -LiteralPath $file) -and (Get-FileHash -LiteralPath $file).Hash -eq $exports[$file]) {
                Remove-Item -LiteralPath $file
            }
        }
        if ($userFiles -and (Test-Path -LiteralPath $userFiles)) {
            if (@(Get-ChildItem -Force -LiteralPath $userFiles).Count) {
                Write-Warning "Changed synthetic export evidence is in $userFiles."
            } else {
                Remove-Item -LiteralPath $userFiles
            }
        }
    } catch {
        Write-Warning "Test cleanup needs attention at $application or $userFiles. $($_.Exception.Message)"
    }
    throw
} finally { Pop-Location }
