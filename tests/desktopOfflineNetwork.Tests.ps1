$ErrorActionPreference = 'Stop'
$validator = Join-Path $PSScriptRoot '../scripts/desktop/confirm-offline-network.ps1'
$evidence = @{
    nativeFirewall = $true
    isolatedLeagueRequests = 0
    defaultCold = @{ requests = 2; runtimeConfiguration = 2 }
    candidateCold = @{ requests = 0; runtimeConfiguration = 0 }
}

function Assert-InvalidNetwork($Name, [scriptblock]$Change) {
    $copy = $evidence | ConvertTo-Json | ConvertFrom-Json -AsHashtable
    & $Change $copy
    try {
        & $validator -Network $copy
    } catch {
        if ($_.Exception.Message -match 'firewall evidence|proxy requests|proxy traffic' -or
            $_.FullyQualifiedErrorId -like 'PropertyNotFoundStrict*') { return }
        throw
    }
    throw "Accepted invalid network evidence for $Name."
}

& $validator -Network $evidence
& $validator -Network ($evidence | ConvertTo-Json | ConvertFrom-Json)
Assert-InvalidNetwork 'absent firewall' { param($n) $n.nativeFirewall = $false }
Assert-InvalidNetwork 'string flag' { param($n) $n.nativeFirewall = 'false' }
Assert-InvalidNetwork 'unobserved league' { param($n) $n.isolatedLeagueRequests = '' }
Assert-InvalidNetwork 'league request' { param($n) $n.isolatedLeagueRequests = 1 }
Assert-InvalidNetwork 'missing candidate' { param($n) $n.Remove('candidateCold') }
Assert-InvalidNetwork 'missing predecessor' { param($n) $n.Remove('defaultCold') }
Assert-InvalidNetwork 'unexpected destination' { param($n) $n.candidateCold.requests = 1 }
Assert-InvalidNetwork 'more runtime requests than total' { param($n) $n.defaultCold.requests = 1 }
Assert-InvalidNetwork 'negative counters' { param($n) $n.candidateCold = @{ requests = -1; runtimeConfiguration = -1 } }
Assert-InvalidNetwork 'empty counters' { param($n) $n.candidateCold = @{ requests = $null; runtimeConfiguration = $null } }
Write-Host 'Verified both startup counters, league request count and native firewall evidence.'
