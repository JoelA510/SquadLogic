# Observe the installed native host. A WebView2 child token cannot prove host isolation.
param(
    [Parameter(Mandatory)][string]$Msix,
    [Parameter(Mandatory)][string]$Publisher,
    [Parameter(Mandatory)][ValidatePattern('^[0-9A-F]{64}$')][string]$ExpectedSha256,
    [string]$Predecessor,
    [ValidatePattern('^[0-9A-F]{64}$')][string]$PriorSha256,
    [switch]$Windows11Probe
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
    public static bool HasTokenFlag(IntPtr process, int type) {
        SafeAccessTokenHandle token;
        if (!OpenProcessToken(process, 8 /* TOKEN_QUERY */, out token))
            throw new Win32Exception(Marshal.GetLastWin32Error());
        using (token) {
            int value, returned;
            if (!GetTokenInformation(token, type, out value, 4, out returned))
                throw new Win32Exception(Marshal.GetLastWin32Error());
            if (returned != 4) throw new InvalidOperationException("Unexpected token information.");
            return value == 1;
        }
    }
}
'@
$tokenIsAppContainer = 29
$tokenIsAppSilo = 48
if ([HostIsolation]::HasTokenFlag((Get-Process -Id $PID).Handle, $tokenIsAppContainer) -or
    [HostIsolation]::HasTokenFlag((Get-Process -Id $PID).Handle, $tokenIsAppSilo)) {
    throw 'Token check accepted the ordinary test process.'
}

function Wait-WorkspaceControl($App, [string]$Label, [Windows.Automation.ControlType]$Type) {
    $name = [Windows.Automation.PropertyCondition]::new(
        [Windows.Automation.AutomationElement]::NameProperty, $Label)
    $condition = $name
    if ($Type) {
        $role = [Windows.Automation.PropertyCondition]::new(
            [Windows.Automation.AutomationElement]::ControlTypeProperty, $Type)
        $condition = [Windows.Automation.AndCondition]::new($name, $role)
    }
    $limit = [DateTime]::UtcNow.AddSeconds(35)
    do {
        Start-Sleep -Milliseconds 300
        $App.Refresh()
        if ($App.HasExited) { throw "App exited while waiting for $Label ($($App.ExitCode))." }
        if ($App.MainWindowHandle -eq [IntPtr]::Zero) { continue }
        $window = [Windows.Automation.AutomationElement]::FromHandle($App.MainWindowHandle)
        $item = $window.FindFirst([Windows.Automation.TreeScope]::Descendants, $condition)
        if ($item -and $item.Current.IsEnabled) {
            if (!$item.Current.IsOffscreen) { return $item }
            $scroll = $null
            if ($item.TryGetCurrentPattern([Windows.Automation.ScrollItemPattern]::Pattern, [ref]$scroll)) {
                $scroll.ScrollIntoView()
            }
        }
    } until ([DateTime]::UtcNow -gt $limit)
    throw "Expected an enabled $Label control in the installed window (present $([bool]$item), enabled $([bool]$item.Current.IsEnabled), offscreen $([bool]$item.Current.IsOffscreen))."
}

function Invoke-WorkspaceButton($App, [string]$Label) {
    $button = Wait-WorkspaceControl $App $Label ([Windows.Automation.ControlType]::Button)
    $button.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
}

function Set-WorkspaceField($App, [string]$Label, [string]$Value) {
    $field = Wait-WorkspaceControl $App $Label ([Windows.Automation.ControlType]::Edit)
    $field.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).SetValue($Value)
}

function Select-ProfilePin($App) {
    $lock = Wait-WorkspaceControl $App 'Profile lock' ([Windows.Automation.ControlType]::ComboBox)
    $lock.SetFocus()
    $combo = $lock.GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern)
    $combo.Expand()
    $label = [Windows.Automation.PropertyCondition]::new(
        [Windows.Automation.AutomationElement]::NameProperty, 'PIN')
    $deadline = [DateTime]::UtcNow.AddSeconds(12)
    do {
        Start-Sleep -Milliseconds 200
        $window = [Windows.Automation.AutomationElement]::FromHandle($App.MainWindowHandle)
        $choices = $window.FindAll([Windows.Automation.TreeScope]::Descendants, $label)
        foreach ($choice in $choices) {
            if (!$choice.Current.IsEnabled -or $choice.Current.IsOffscreen) { continue }
            $action = $null
            if ($choice.TryGetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern, [ref]$action)) {
                $action.Select()
                if ($combo.Current.ExpandCollapseState -eq [Windows.Automation.ExpandCollapseState]::Expanded) {
                    $combo.Collapse()
                }
                return
            }
            if ($choice.TryGetCurrentPattern([Windows.Automation.InvokePattern]::Pattern, [ref]$action)) {
                $action.Invoke()
                return
            }
        }
    } until ([DateTime]::UtcNow -gt $deadline)
    throw 'Windows did not expose a selectable PIN option.'
}

function Select-BrokeredArchive($App, [string]$Path, [ValidateSet('Open','Save')]$Mode, [switch]$CancelSave) {
    # The file name edit can be absent from the UI Automation tree. Use the
    # same native controls as the direct build before trying a modern picker.
    $extra = @()
    if ($CancelSave) { $extra += '-CancelSave' }
    pwsh.exe -NoProfile -NonInteractive -File "$PSScriptRoot/select-archive-file.ps1" `
        -ApplicationProcessId $App.Id -Mode $Mode -ArchivePath $Path -Brokered @extra
    if ($LASTEXITCODE -eq 0) {
        Write-Host "Verified native $Mode controls. Canceled = $([bool]$CancelSave)"
        return
    }
    if ($LASTEXITCODE -ne 2) { throw "The native $Mode dialog rejected the selection." }
    $limit = [DateTime]::UtcNow.AddSeconds(10)
    $state = 'no broker dialog'
    $action = if ($CancelSave) { 'Cancel' } else { $Mode }
    $name = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ControlTypeProperty,
            [Windows.Automation.ControlType]::Edit)
    $button = [Windows.Automation.AndCondition]::new(
        [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty, $action),
        [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ControlTypeProperty,
            [Windows.Automation.ControlType]::Button))
    do {
        Start-Sleep -Milliseconds 250
        $desktop = [Windows.Automation.AutomationElement]::RootElement
        $windows = $desktop.FindAll([Windows.Automation.TreeScope]::Children, [Windows.Automation.Condition]::TrueCondition)
        foreach ($dialog in $windows) {
            if ($dialog.Current.NativeWindowHandle -eq $App.MainWindowHandle.ToInt32()) { continue }
            $owner = Get-Process -Id $dialog.Current.ProcessId -ErrorAction SilentlyContinue
            if ($owner.ProcessName -notin @('FileDialogBroker','dllhost','SquadLogic')) { continue }
            $defaultTitle = if ($Mode -eq 'Save') { 'Save As' } else { 'Open' }
            if ($dialog.Current.Name -notin @("$Mode encrypted league archive", $defaultTitle)) { continue }
            $state = 'file dialog found'
            $confirm = $dialog.FindFirst([Windows.Automation.TreeScope]::Descendants, $button)
            if (!$confirm) { continue }
            $state = 'confirmation button found'
            $fields = @($dialog.FindAll([Windows.Automation.TreeScope]::Descendants, $name) |
                Where-Object { $_.Current.IsEnabled -and $_.Current.Name -match '^File name:?$' })
            if ($fields.Count -ne 1) { continue }
            $edit = $fields[0].GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern)
            if (!$CancelSave) {
                $edit.SetValue($Path)
                if ($edit.Current.Value -cne $Path) { throw 'Windows changed the selected archive path.' }
            }
            $confirm.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
            return
        }
    } until ([DateTime]::UtcNow -gt $limit)
    $hostWindow = [Windows.Automation.AutomationElement]::FromHandle($App.MainWindowHandle)
    $labels = $hostWindow.FindAll([Windows.Automation.TreeScope]::Descendants,
        [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ControlTypeProperty,
            [Windows.Automation.ControlType]::Text))
    if ($labels | Where-Object { $_.Current.Name -match 'Windows could not|FILE_DIALOG|ARCHIVE_DIALOG' }) {
        $state = 'workspace reported a Windows dialog error'
    }
    $brokerCount = @(Get-Process -Name FileDialogBroker -ErrorAction SilentlyContinue).Count
    $matching = @($windows | Where-Object { $_.Current.Name -eq "$Mode encrypted league archive" }).Count
    $dialogs = @($windows | Where-Object { $_.Current.ClassName -eq '#32770' }).Count
    $select = if ($Mode -eq 'Save') { 'Choose where to save' } else { 'Choose file to preview' }
    $field = $hostWindow.FindFirst([Windows.Automation.TreeScope]::Descendants,
        [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty, $select))
    $state += ", matching titles $matching, common dialogs $dialogs, selection enabled $([bool]$field.Current.IsEnabled)"
    throw "Windows could not complete the brokered $Mode selection ($state, picker processes $brokerCount)."
}

function Test-ArchiveRoundTrip($App, [switch]$CancelOnly) {
    $archive = Join-Path ([Environment]::GetFolderPath('MyDocuments')) ("Test-" + [guid]::NewGuid() + ".squadlogic")
    if (Test-Path -LiteralPath $archive) { throw 'Archive location already in use.' }
    $secret = [guid]::NewGuid().ToString('N')
    $link = Wait-WorkspaceControl $App 'League file' ([Windows.Automation.ControlType]::Hyperlink)
    $link.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
    Invoke-WorkspaceButton $App 'Export league file'
    Set-WorkspaceField $App 'Archive passphrase' $secret
    Set-WorkspaceField $App 'Confirm archive passphrase' $secret
    Invoke-WorkspaceButton $App 'Choose where to save'
    if ($CancelOnly) {
        Select-BrokeredArchive $App $archive 'Save' -CancelSave
        [void](Wait-WorkspaceControl $App 'Choose where to save' ([Windows.Automation.ControlType]::Button))
        Invoke-WorkspaceButton $App 'Cancel'
        [void](Wait-WorkspaceControl $App 'Export league file' ([Windows.Automation.ControlType]::Button))
        Write-Host 'Verified cancel and return to the installed workspace.'
        return
    }
    Select-BrokeredArchive $App $archive 'Save'
    $limit = [DateTime]::UtcNow.AddSeconds(40)
    do {
        Start-Sleep -Milliseconds 300
        $saved = Get-Item -LiteralPath $archive -ErrorAction SilentlyContinue
    } until ($saved.Length -gt 54 -or [DateTime]::UtcNow -gt $limit)
    if ($saved.Length -le 54) {
        $window = [Windows.Automation.AutomationElement]::FromHandle($App.MainWindowHandle)
        $labels = $window.FindAll([Windows.Automation.TreeScope]::Descendants,
            [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ControlTypeProperty,
                [Windows.Automation.ControlType]::Text))
        foreach ($label in $labels) {
            if ($label.Current.Name -match 'private application folder') { throw 'Save refused a private destination.' }
            if ($label.Current.Name -match 'selected file operation') { throw 'The selected file could not be written.' }
        }
        $selection = $window.FindFirst([Windows.Automation.TreeScope]::Descendants,
            [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty,
                'Choose where to save'))
        throw "Expected a populated league archive (present $([bool]$saved), selection enabled $([bool]$selection.Current.IsEnabled))."
    }
    # New outputs are held exclusively until the receipt is ready.
    [void](Wait-WorkspaceControl $App 'Export league file' ([Windows.Automation.ControlType]::Button))
    $header = Get-Content -LiteralPath $archive -Encoding Byte -TotalCount 8
    if ([Text.Encoding]::ASCII.GetString($header) -cne 'SQUADARC') { throw 'Expected an encrypted archive.' }
    $digest = (Get-FileHash -LiteralPath $archive).Hash.ToLowerInvariant()
    Write-Host 'Verified the encrypted archive header in Documents.'
    Invoke-WorkspaceButton $App "Active League: $leagueName"
    $all = Wait-WorkspaceControl $App 'All local leagues' ([Windows.Automation.ControlType]::MenuItem)
    $all.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
    Invoke-WorkspaceButton $App 'Open league file as a copy'
    Set-WorkspaceField $App 'Archive passphrase' $secret
    Invoke-WorkspaceButton $App 'Choose file to preview'
    Select-BrokeredArchive $App $archive 'Open'
    # The review hides its digest inside <details>. Expand it before checking the actual bytes.
    $summary = Wait-WorkspaceControl $App 'File digest'
    $expand = $null
    if ($summary.TryGetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern, [ref]$expand)) {
        $expand.Expand()
    } else {
        $summary.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
    }
    [void](Wait-WorkspaceControl $App $digest ([Windows.Automation.ControlType]::Text))
    Invoke-WorkspaceButton $App 'Create independent copy'
    [void](Wait-WorkspaceControl $App "Active League: $leagueName (copy)" ([Windows.Automation.ControlType]::Button))
    if ((Get-FileHash -LiteralPath $archive).Hash -ne $digest) { throw 'Import changed the backup.' }
    Remove-Item -LiteralPath $archive
    Write-Host 'Verified encrypted file save, preview digest and independent copy via Windows pickers.'
}

function Test-IsolatedWindow($Package, [string]$Digest, [switch]$Reopen, [switch]$Archive) {
    $target = Join-Path $Package.InstallLocation 'SquadLogic.exe'
    if ((Get-FileHash -LiteralPath $target).Hash -ne $Digest) { throw 'Installed payload mismatch.' }
    if (Get-Process -Name SquadLogic -ErrorAction SilentlyContinue) { throw 'App already running.' }
    Start-Process explorer.exe -ArgumentList "shell:AppsFolder\$($Package.PackageFamilyName)!SquadLogic"
    $limit = [DateTime]::UtcNow.AddSeconds(45)
    do {
        Start-Sleep -Milliseconds 250
        $app = Get-Process -Name SquadLogic -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $target }
    } until ($app -or [DateTime]::UtcNow -gt $limit)
    if (@($app).Count -ne 1) { throw 'Expected exactly one packaged SquadLogic host.' }
    if (![HostIsolation]::HasTokenFlag($app.Handle, $tokenIsAppContainer)) { throw 'Native host is outside AppContainer.' }
    if (![HostIsolation]::HasTokenFlag($app.Handle, $tokenIsAppSilo)) { throw 'Native host is missing Win32 app isolation.' }
    Write-Host 'Verified the installed SquadLogic executable, AppContainer and Win32 app isolation.'
    if ($Reopen) {
        Invoke-WorkspaceButton $app $profileName
        if ($pin) {
            Set-WorkspaceField $app 'PIN or password' $pin
            Invoke-WorkspaceButton $app 'Unlock profile'
        }
        Invoke-WorkspaceButton $app $leagueName
    } else {
        Invoke-WorkspaceButton $app 'Create local profile'
        Set-WorkspaceField $app 'Profile name' $profileName
        if ($pin) {
            Select-ProfilePin $app
            Set-WorkspaceField $app 'PIN (at least 6 digits)' $pin
        }
        Invoke-WorkspaceButton $app 'Create profile'
        Invoke-WorkspaceButton $app 'Create league'
        Set-WorkspaceField $app 'League name' $leagueName
        Set-WorkspaceField $app 'Season name' 'Autumn'
        Invoke-WorkspaceButton $app 'Save league'
    }
    [void](Wait-WorkspaceControl $app "Active League: $leagueName" ([Windows.Automation.ControlType]::Button))
    Write-Host "Verified the active synthetic league. Reopened = $([bool]$Reopen)"
    if ($Archive) { Test-ArchiveRoundTrip $app }
    elseif ($Reopen -and !$Predecessor) { Test-ArchiveRoundTrip $app -CancelOnly }
    if (!$app.CloseMainWindow() -or !$app.WaitForExit(20000) -or $app.ExitCode -ne 0) {
        throw 'App did not exit cleanly.'
    }
}

$profileName = 'Test office ' + [guid]::NewGuid().ToString('N').Substring(0, 8)
# The Windows 11 control proves PIN protection. Exercise the default Windows
# account protection through a two-version upgrade on Windows Server.
$pin = if (!$Predecessor) { [string](Get-Random -Minimum 100000 -Maximum 1000000) }
$leagueName = 'Test league ' + [guid]::NewGuid().ToString('N').Substring(0, 8)
$name = 'SquadLogic.AppContainerTest'
if (Get-AppxPackage -Name $name) { throw 'Pilot identity already registered.' }
$first = if ($Predecessor) { $Predecessor } else { $Msix }
$firstHash = if ($Predecessor) { $PriorSha256 } else { $ExpectedSha256 }
Add-AppxPackage -Path $first
$package = Get-AppxPackage -Name $name
if (@($package).Count -ne 1 -or $package.Publisher -ne $Publisher) { throw 'Unexpected package identity.' }
try {
    Test-IsolatedWindow $package $firstHash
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
    Test-IsolatedWindow $package $firstHash -Reopen -Archive:$Windows11Probe
    if ($Predecessor) {
        $before = $package
        Add-AppxPackage -Path $Msix
        $package = Get-AppxPackage -Name $name
        if (@($package).Count -ne 1 -or $package.PackageFamilyName -cne $before.PackageFamilyName -or
            [version]$package.Version -le [version]$before.Version) {
            throw 'Expected a newer package in the same family.'
        }
        Test-IsolatedWindow $package $ExpectedSha256 -Reopen -Archive
        if (!(Test-Path -LiteralPath $databases[0].FullName -PathType Leaf) -or
            @(Get-ChildItem -LiteralPath $data -Recurse -File -Filter league.sqlite3 -Force).Count -ne 1) {
            throw 'Upgrade changed the profile location.'
        }
        Write-Host 'Reopened the same Windows account profile and league after the installed package update.'
    }
} finally {
    Remove-AppxPackage -Package $package.PackageFullName
    if (Get-AppxPackage -Name $name) { throw 'Pilot still registered.' }
    Write-Host 'Verified pilot removal.'
}
