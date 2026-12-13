# Validate the same counters before reporting CI success and handing off the tested files.
param([Parameter(Mandatory)]$Network)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function Test-RequestCount($Value) {
    return ($Value -is [long] -or $Value -is [int]) -and $Value -ge 0
}

if ($Network.nativeFirewall -isnot [bool] -or !$Network.nativeFirewall) {
    throw 'Missing native firewall evidence.'
}
if (!(Test-RequestCount $Network.isolatedLeagueRequests) -or $Network.isolatedLeagueRequests -ne 0) {
    throw 'Expected zero proxy requests during the instrumented league test.'
}
foreach ($phase in @('defaultCold','candidateCold')) {
    $counts = $Network.$phase
    if (!(Test-RequestCount $counts.requests) -or !(Test-RequestCount $counts.runtimeConfiguration) -or
        $counts.requests -ne $counts.runtimeConfiguration) {
        throw "Incomplete or unexpected proxy traffic during $phase."
    }
}
