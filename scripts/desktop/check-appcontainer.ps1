# Observe the installed native host. A WebView2 child token cannot prove host isolation.
param(
    [Parameter(Mandatory)][string]$Msix,
    [Parameter(Mandatory)][string]$Publisher,
    [Parameter(Mandatory)][ValidatePattern('^[0-9A-F]{64}$')][string]$ExpectedSha256
)
$ErrorActionPreference = 'Stop'
if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:GITHUB_ACTIONS -ne 'true' -or
    $env:GITHUB_REPOSITORY -ne 'JoelA510/SquadLogic' -or !$env:RUNNER_TEMP -or $env:RUNNER_OS -ne 'Windows') {
    throw 'Requires a disposable GitHub-hosted Windows runner.'
}
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
public static class HostIsolation {
    [DllImport("advapi32.dll", SetLastError = true)]
    static extern bool OpenProcessToken(IntPtr process, uint access, out SafeAccessTokenHandle token);
    [DllImport("advapi32.dll", SetLastError = true)]
    static extern bool GetTokenInformation(SafeAccessTokenHandle token, int type,
        out int value, int length, out int returned);
    public static bool IsAppContainer(IntPtr process) {
        SafeAccessTokenHandle token;
        if (!OpenProcessToken(process, 8 /* TOKEN_QUERY */, out token))
            throw new Win32Exception(Marshal.GetLastWin32Error());
        using (token) {
            int value, returned;
            if (!GetTokenInformation(token, 29 /* TokenIsAppContainer */, out value, 4, out returned))
                throw new Win32Exception(Marshal.GetLastWin32Error());
            if (returned != 4) throw new InvalidOperationException("Unexpected token information.");
            return value == 1;
        }
    }
}
'@
if ([HostIsolation]::IsAppContainer((Get-Process -Id $PID).Handle)) {
    throw 'Token check accepted the ordinary test process.'
}

function Test-IsolatedWindow($Package) {
    $target = Join-Path $Package.InstallLocation 'SquadLogic.exe'
    if ((Get-FileHash -LiteralPath $target).Hash -ne $ExpectedSha256) { throw 'Installed payload mismatch.' }
    if (Get-Process -Name SquadLogic -ErrorAction SilentlyContinue) { throw 'App already running.' }
    Start-Process explorer.exe -ArgumentList "shell:AppsFolder\$($Package.PackageFamilyName)!SquadLogic"
    $limit = [DateTime]::UtcNow.AddSeconds(45)
    do {
        Start-Sleep -Milliseconds 250
        $app = Get-Process -Name SquadLogic -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $target }
    } until ($app -or [DateTime]::UtcNow -gt $limit)
    if (@($app).Count -ne 1) { throw 'Expected exactly one packaged SquadLogic host.' }
    if (![HostIsolation]::IsAppContainer($app.Handle)) { throw 'Native host is outside AppContainer.' }
    Write-Host 'Verified the installed SquadLogic executable and its AppContainer token.'
    $name = [Windows.Automation.PropertyCondition]::new(
        [Windows.Automation.AutomationElement]::NameProperty, 'Create local profile')
    $role = [Windows.Automation.PropertyCondition]::new(
        [Windows.Automation.AutomationElement]::ControlTypeProperty, [Windows.Automation.ControlType]::Button)
    $condition = [Windows.Automation.AndCondition]::new($name, $role)
    $ready = $false
    do {
        Start-Sleep -Milliseconds 500
        $app.Refresh()
        if ($app.HasExited) { throw "App exited during startup ($($app.ExitCode))." }
        if ($app.MainWindowHandle -eq [IntPtr]::Zero) { continue }
        $window = [Windows.Automation.AutomationElement]::FromHandle($app.MainWindowHandle)
        $button = $window.FindFirst([Windows.Automation.TreeScope]::Descendants, $condition)
        $ready = $button -and $button.Current.IsEnabled -and !$button.Current.IsOffscreen
    } until ($ready -or [DateTime]::UtcNow -gt $limit)
    if (!$ready) { throw 'Did not find an enabled Create local profile button in the installed window.' }
    Write-Host 'The bundled workspace loaded its profile list.'
    if (!$app.CloseMainWindow() -or !$app.WaitForExit(20000) -or $app.ExitCode -ne 0) {
        throw 'App did not exit cleanly.'
    }
}

$name = 'SquadLogic.AppContainerTest'
if (Get-AppxPackage -Name $name) { throw 'Pilot identity already registered.' }
Add-AppxPackage -Path $Msix
$package = Get-AppxPackage -Name $name
if (@($package).Count -ne 1 -or $package.Publisher -ne $Publisher) { throw 'Unexpected package identity.' }
try {
    Test-IsolatedWindow $package
    Test-IsolatedWindow $package
} finally {
    Remove-AppxPackage -Package $package.PackageFullName
    if (Get-AppxPackage -Name $name) { throw 'Pilot still registered.' }
    Write-Host 'Verified pilot removal.'
}
