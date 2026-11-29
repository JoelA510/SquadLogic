# Verify the observations emitted by the second account's actual installed WebView tests.
param(
    [AllowEmptyCollection()][string[]]$Lines,
    [Parameter(Mandatory)][string]$Expected,
    [Parameter(Mandatory)][guid]$FirstMarker,
    [Parameter(Mandatory)]$Receipt
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$prefix = 'SquadLogic-Profile: '
$events = @(
    $Lines | Where-Object { $_ -and $_.StartsWith($prefix) } |
        ForEach-Object { $_.Substring($prefix.Length) | ConvertFrom-Json }
)
$phases = @('initial', 'relaunch', 'upgraded', 'relaunch', 'relaunch', 'clean')
if ($events.Count -ne $phases.Count) { throw 'The second account did not report every installed WebView check.' }
$marker = [guid]$events[0].marker
if ($marker -eq [guid]::Empty -or $marker -eq $FirstMarker) { throw 'The two Windows accounts must use independent markers.' }
$origins = if ($Receipt.configuration -eq 'hosted') { @('bundled', 'hosted') } elseif ($Receipt.configuration -in @('offline','offline-smoke')) { @('league') } else { @('bundled') }
for ($i = 0; $i -lt $events.Count; $i++) {
    $event = $events[$i]
    $version = if ($i -lt 2) { $Receipt.predecessor.installer.version } else { $Receipt.candidate.installer.version }
    $saved = if ($i -gt 0 -and $i -lt $events.Count - 1) { $marker.ToString() } else { $null }
    if ($event.proof -cne $Expected -or $event.phase -cne $phases[$i] -or $event.version -cne $version -or
        $event.revision -cne $Receipt.commit.Substring(0,8) -or $event.marker -cne $marker.ToString()) {
        throw "The second account reported an unexpected WebView result for $($phases[$i])."
    }
    foreach ($origin in $origins) {
        if (!$event.storage.PSObject.Properties[$origin] -or $saved -cne $event.storage.$origin) {
            throw "The $origin profile did not match its expected state at $($phases[$i])."
        }
    }
}
