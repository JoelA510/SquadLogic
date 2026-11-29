# NSIS normally delegates to a temporary worker. Its documented copied-worker form
# returns the actual uninstall result and still lets it remove the installed uninstaller.
param(
    [Parameter(Mandatory)][string]$Uninstaller,
    [Parameter(Mandatory)][string]$Scratch,
    [Parameter(Mandatory)][string]$LocalProfile,
    [Parameter(Mandatory)][string]$RoamingProfile,
    [Parameter(Mandatory)][scriptblock]$InstallationIsIntact
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$worker = Join-Path $Scratch 'squadlogic-test-uninstall.exe'
Copy-Item -LiteralPath $Uninstaller -Destination $worker
if ((Get-FileHash -LiteralPath $worker).Hash -ne (Get-FileHash -LiteralPath $Uninstaller).Hash) { throw 'The test worker differs from the installed uninstaller.' }
$arguments = '/S /DELETEAPPDATA _?=' + (Split-Path $Uninstaller)
$lockedFile = Join-Path $LocalProfile ('squadlogic-test-' + [guid]::NewGuid())
$held = [IO.File]::Open($lockedFile,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::Read)
$active = $null
$failure = $null
try {
    $active = Start-Process -FilePath $worker -ArgumentList $arguments -PassThru -WindowStyle Hidden
    if (!$active.WaitForExit(30000)) { throw 'The uninstall worker timed out while a persistent lock remained.' }
    if ($active.ExitCode -ne 2 -or !(& $InstallationIsIntact) -or !(Test-Path -LiteralPath $Uninstaller) -or !(Test-Path -LiteralPath $lockedFile)) {
        throw 'Explicit removal did not refuse a persistent lock while leaving the uninstaller available to retry.'
    }
    # A separate roaming marker shows this same worker has reached cleanup while the
    # local handle is still held. Releasing it must allow the in-flight retry to finish.
    [void][IO.Directory]::CreateDirectory($RoamingProfile)
    $marker = Join-Path $RoamingProfile ('squadlogic-test-' + [guid]::NewGuid())
    [IO.File]::WriteAllText($marker, 'Synthetic uninstall marker')
    $active = Start-Process -FilePath $worker -ArgumentList $arguments -PassThru -WindowStyle Hidden
    $end = [DateTime]::UtcNow.AddSeconds(20)
    while ((Test-Path -LiteralPath $marker) -and !$active.HasExited -and [DateTime]::UtcNow -lt $end) { Start-Sleep -Milliseconds 50 }
    if ((Test-Path -LiteralPath $marker) -or $active.HasExited) { throw 'The uninstall worker did not retry while the temporary lock remained.' }
    $held.Dispose()
    $held = $null
    if (!$active.WaitForExit(30000) -or $active.ExitCode -ne 0) { throw 'Explicit removal did not recover after the temporary lock was released.' }
} catch {
    $failure = $_.Exception
    throw
} finally {
    if ($held) { $held.Dispose() }
    if ($active -and !$active.HasExited -and !$active.WaitForExit(5000)) {
        $failure.Data['SquadLogicUninstallInProgress'] = $true
        Write-Warning 'The test uninstaller is still running. Its verified copy was retained for inspection.'
    } else { Remove-Item -LiteralPath $worker }
}
