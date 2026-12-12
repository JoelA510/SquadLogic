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

function Wait-WorkspaceControl($App, [string]$Label, [Windows.Automation.ControlType]$Type) {
    $name = [Windows.Automation.PropertyCondition]::new(
        [Windows.Automation.AutomationElement]::NameProperty, $Label)
    $role = [Windows.Automation.PropertyCondition]::new(
        [Windows.Automation.AutomationElement]::ControlTypeProperty, $Type)
    $condition = [Windows.Automation.AndCondition]::new($name, $role)
    $limit = [DateTime]::UtcNow.AddSeconds(35)
    do {
        Start-Sleep -Milliseconds 300
        $App.Refresh()
        if ($App.HasExited) { throw "App exited while waiting for $Label ($($App.ExitCode))." }
        if ($App.MainWindowHandle -eq [IntPtr]::Zero) { continue }
        $window = [Windows.Automation.AutomationElement]::FromHandle($App.MainWindowHandle)
        $item = $window.FindFirst([Windows.Automation.TreeScope]::Descendants, $condition)
        if ($item -and $item.Current.IsEnabled -and !$item.Current.IsOffscreen) { return $item }
    } until ([DateTime]::UtcNow -gt $limit)
    throw "Expected an enabled $Label control in the installed window."
}

function Invoke-WorkspaceButton($App, [string]$Label) {
    $button = Wait-WorkspaceControl $App $Label ([Windows.Automation.ControlType]::Button)
    $button.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
}

function Set-WorkspaceField($App, [string]$Label, [string]$Value) {
    $field = Wait-WorkspaceControl $App $Label ([Windows.Automation.ControlType]::Edit)
    $field.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).SetValue($Value)
}

function Test-IsolatedWindow($Package, [switch]$Reopen) {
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
    if ($Reopen) {
        Invoke-WorkspaceButton $app $profileName
        Invoke-WorkspaceButton $app $leagueName
    } else {
        Invoke-WorkspaceButton $app 'Create local profile'
        Set-WorkspaceField $app 'Profile name' $profileName
        Invoke-WorkspaceButton $app 'Create profile'
        Invoke-WorkspaceButton $app 'Create league'
        Set-WorkspaceField $app 'League name' $leagueName
        Set-WorkspaceField $app 'Season name' 'Autumn'
        Invoke-WorkspaceButton $app 'Save league'
    }
    [void](Wait-WorkspaceControl $app "Active League: $leagueName" ([Windows.Automation.ControlType]::Button))
    Write-Host "Verified the active synthetic league. Reopened = $([bool]$Reopen)"
    if (!$app.CloseMainWindow() -or !$app.WaitForExit(20000) -or $app.ExitCode -ne 0) {
        throw 'App did not exit cleanly.'
    }
}

$profileName = 'Test office ' + [guid]::NewGuid().ToString('N').Substring(0, 8)
$leagueName = 'Test league ' + [guid]::NewGuid().ToString('N').Substring(0, 8)
$name = 'SquadLogic.AppContainerTest'
if (Get-AppxPackage -Name $name) { throw 'Pilot identity already registered.' }
Add-AppxPackage -Path $Msix
$package = Get-AppxPackage -Name $name
if (@($package).Count -ne 1 -or $package.Publisher -ne $Publisher) { throw 'Unexpected package identity.' }
try {
    Test-IsolatedWindow $package
    $data = Join-Path $env:LOCALAPPDATA "Packages\$($package.PackageFamilyName)"
    $databases = @(Get-ChildItem -LiteralPath $data -Recurse -File -Filter league.sqlite3 -Force)
    if ($databases.Count -ne 1 -or $databases[0].Length -lt 16 -or
        (Test-Path -LiteralPath "$env:LOCALAPPDATA\tech.secureyour.squadlogic\profiles")) {
        throw 'Expected a single database within package storage and no direct profile directory.'
    }
    [byte[]]$header = Get-Content -LiteralPath $databases[0].FullName -Encoding Byte -TotalCount 16
    if ($header.Length -ne 16) { throw 'Incomplete database header.' }
    if ([Text.Encoding]::ASCII.GetString($header).StartsWith('SQLite format 3')) {
        throw 'Unexpected plaintext SQLite header.'
    }
    Write-Host 'Verified the database location and absence of the plaintext SQLite header.'
    Test-IsolatedWindow $package -Reopen
} finally {
    Remove-AppxPackage -Package $package.PackageFullName
    if (Get-AppxPackage -Name $name) { throw 'Pilot still registered.' }
    Write-Host 'Verified pilot removal.'
}
