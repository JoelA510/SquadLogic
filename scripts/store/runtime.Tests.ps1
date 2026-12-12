$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/runtime.ps1"
$parent = [pscustomobject]@{ ProcessID = 42; ParentProcessID = 1; ProcessName = 'SquadLogic.exe' }
$browser = [pscustomobject]@{ ProcessID = 43; ParentProcessID = 42; ProcessName = 'msedgewebview2.exe' }
$renderer = [pscustomobject]@{ ProcessID = 44; ParentProcessID = 43; ProcessName = 'msedgewebview2.exe' }
$other = [pscustomobject]@{ ProcessID = 45; ParentProcessID = 44; ProcessName = 'unexpected.exe' }
$valid = @($parent, $browser, $renderer)
Assert-WorkspaceRuntime -AppId 42 -Starts $valid -PerMonitorV2 $true
foreach ($case in @(
    @{ Starts = $valid; PerMonitorV2 = $false },
    @{ Starts = @($parent); PerMonitorV2 = $true },
    @{ Starts = @($browser, $renderer); PerMonitorV2 = $true },
    @{ Starts = @($parent, $renderer); PerMonitorV2 = $true },
    @{ Starts = @($other, $renderer, $browser, $parent); PerMonitorV2 = $true }
)) {
    try { Assert-WorkspaceRuntime -AppId 42 @case }
    catch {
        if ($_.Exception.Message -notlike 'Runtime evidence:*') { throw }
        continue
    }
    throw 'Accepted invalid Windows runtime evidence.'
}
Write-Host 'Rejected five incorrect or incomplete runtime observations.'
