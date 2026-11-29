# Exercise NSIS's unregistered-runtime path on GitHub's disposable Windows image.
# Runtime binaries already present on that image remain installed.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ExpectedSha256,
    [Parameter(Mandatory)][scriptblock]$Install
)
$ErrorActionPreference = 'Stop'
$principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or
    !$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'The runtime registration fixture requires a disposable elevated GitHub-hosted Windows runner.'
}
if ($ExpectedSha256 -notmatch '^[a-fA-F0-9]{64}$') { throw 'Missing verified Microsoft installer hash.' }
$runtimeName = 'MicrosoftEdgeWebView2RuntimeInstaller.exe'
$runtimePath = Join-Path $env:TEMP $runtimeName
if (Test-Path -LiteralPath $runtimePath) { throw 'The runner already has a runtime installer in the NSIS staging location.' }
$id = '{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}'
$keys = @("HKLM:/SOFTWARE/WOW6432Node/Microsoft/EdgeUpdate/Clients/$id", "HKLM:/SOFTWARE/Microsoft/EdgeUpdate/Clients/$id", "HKCU:/SOFTWARE/Microsoft/EdgeUpdate/Clients/$id")
$restore = @{}
$watch = 'SquadLogicRuntime-' + [guid]::NewGuid()
try {
    Register-CimIndicationEvent -Query "SELECT * FROM Win32_ProcessStartTrace WHERE ProcessName='$runtimeName'" -SourceIdentifier $watch | Out-Null
    foreach ($path in $keys) {
        if (!(Test-Path -LiteralPath $path)) { continue }
        $key = Get-Item -LiteralPath $path
        $previous = $key.GetValue('pv')
        if ($null -eq $previous -or $previous -ceq '') { continue }
        if ($key.GetValueKind('pv') -ne 'String' -or $previous -notmatch '^\d+\.\d+\.\d+\.\d+$') {
            throw 'The existing WebView2 version registration has an unexpected shape.'
        }
        $restore[$path] = $previous
        Set-ItemProperty -LiteralPath $path -Name pv -Value ''
    }
    foreach ($path in $keys) {
        if ((Test-Path -LiteralPath $path) -and (Get-Item -LiteralPath $path).GetValue('pv')) {
            throw 'The missing-runtime test precondition did not hold.'
        }
    }
    & $Install
    $event = Wait-Event -SourceIdentifier $watch -Timeout 10
    if (!$event -or $event.SourceEventArgs.NewEvent.ProcessName -ine $runtimeName) {
        throw 'NSIS did not launch the packaged standalone runtime.'
    }
    if (!(Test-Path -LiteralPath $runtimePath -PathType Leaf) -or
        (Get-FileHash -LiteralPath $runtimePath -Algorithm SHA256).Hash -ne $ExpectedSha256) {
        throw 'The runtime executable staged by NSIS differs from the verified payload.'
    }
    [ordered]@{ originalVersionEntries = $restore.Count; observedStandalone = $true; sha256 = $ExpectedSha256 }
} finally {
    try {
        # Keep a valid version written by the real Microsoft installer. Restore any
        # registration still blank from our fixture, including after an early failure.
        foreach ($path in $restore.Keys) {
            $current = (Get-Item -LiteralPath $path).GetValue('pv')
            if (!$current) { Set-ItemProperty -LiteralPath $path -Name pv -Value $restore[$path] }
        }
    } finally {
        if (Get-EventSubscriber -SourceIdentifier $watch -ErrorAction SilentlyContinue) {
            Unregister-Event -SourceIdentifier $watch
        }
        foreach ($queued in @(Get-Event -SourceIdentifier $watch -ErrorAction SilentlyContinue)) {
            Remove-Event -EventIdentifier $queued.EventIdentifier
        }
        if (Test-Path -LiteralPath $runtimePath -PathType Leaf) {
            if ((Get-FileHash -LiteralPath $runtimePath -Algorithm SHA256).Hash -eq $ExpectedSha256) {
                Remove-Item -LiteralPath $runtimePath
            }
        }
    }
}
