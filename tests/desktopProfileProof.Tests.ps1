$ErrorActionPreference = 'Stop'
$validator = Join-Path $PSScriptRoot '../scripts/desktop/confirm-profile-proof.ps1'
$firstMarker = [guid]::NewGuid()
$secondMarker = [guid]::NewGuid().ToString()
$challenge = [guid]::NewGuid().ToString() + '/S-1-5-21-123-1001'
$receipt = @{
    configuration = 'hosted'
    commit = '12345678abcdef0123456789abcdef0123456789'
    predecessor = @{ installer = @{ version = '1.1.99' } }
    candidate = @{ installer = @{ version = '1.2.0' } }
}
$phases = @('initial', 'relaunch', 'upgraded', 'relaunch', 'relaunch', 'clean')
$observations = @(for ($i = 0; $i -lt $phases.Count; $i++) {
    $saved = if ($i -gt 0 -and $i -lt 5) { $secondMarker } else { $null }
    $version = if ($i -lt 2) { '1.1.99' } else { '1.2.0' }
    @{
        proof = $challenge
        version = $version
        revision = '12345678'
        phase = $phases[$i]
        marker = $secondMarker
        storage = @{ bundled = $saved; hosted = $saved }
    }
})

function Format-Observation($Items) {
    $Items | ForEach-Object { 'SquadLogic-Profile: ' + ($_ | ConvertTo-Json -Compress) }
}

function Assert-Refused($Lines, [string]$Reason) {
    try {
        & $validator -Lines $Lines -Expected $challenge -FirstMarker $firstMarker -Receipt $receipt
    } catch {
        if (!$_.Exception.Message.Contains($Reason)) { throw }
        return
    }
    throw "The validator accepted a case expected to fail with '$Reason'."
}

& $validator -Lines (Format-Observation $observations) -Expected $challenge -FirstMarker $firstMarker -Receipt $receipt
Assert-Refused @() 'every installed'
Assert-Refused (Format-Observation $observations[0..4]) 'every installed'

$observations[2].proof = 'other-run/other-SID'
Assert-Refused (Format-Observation $observations) 'unexpected'
$observations[2].proof = $challenge

$observations[2].storage.hosted = $firstMarker.ToString()
Assert-Refused (Format-Observation $observations) 'hosted profile'
$observations[2].storage.hosted = $secondMarker

$observations[0].marker = $firstMarker.ToString()
Assert-Refused (Format-Observation $observations) 'independent markers'
$observations[0].marker = $secondMarker

$observations[5].storage.Remove('bundled')
Assert-Refused (Format-Observation $observations) 'bundled profile'
$receipt.configuration = 'offline'
for ($i = 0; $i -lt $observations.Count; $i++) {
    $observations[$i].storage = @{ league = if ($i -gt 0 -and $i -lt 5) { $secondMarker } else { $null } }
}
& $validator -Lines (Format-Observation $observations) -Expected $challenge -FirstMarker $firstMarker -Receipt $receipt
$observations[2].storage.league = $firstMarker.ToString()
Assert-Refused (Format-Observation $observations) 'league profile'
$observations[2].storage = @{ bundled = $secondMarker }
Assert-Refused (Format-Observation $observations) 'league profile'
Write-Host 'Verified the hosted and local observations and eight refusal cases.'
