# Inspect the actual window. A process-level result cannot distinguish PerMonitor from V2.
if (!('SquadLogicDpi' -as [type])) {
    Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class SquadLogicDpi {
    [DllImport("user32.dll")]
    private static extern IntPtr GetWindowDpiAwarenessContext(IntPtr window);
    [DllImport("user32.dll")]
    private static extern bool AreDpiAwarenessContextsEqual(IntPtr first, IntPtr second);
    public static bool PerMonitorV2(IntPtr window) {
        var context = GetWindowDpiAwarenessContext(window);
        return context != IntPtr.Zero && AreDpiAwarenessContextsEqual(context, new IntPtr(-4));
    }
}
"@
}

# Process-start events include short-lived children. Require positive evidence of the
# application and its WebView2 tree, even when no unexpected start was observed.
function Assert-WorkspaceRuntime {
    param(
        [Parameter(Mandatory)][int]$AppId,
        [Parameter(Mandatory)][object[]]$Starts,
        [Parameter(Mandatory)][bool]$PerMonitorV2
    )
    if (!$PerMonitorV2) { throw 'Runtime evidence: expected a PerMonitorV2 window.' }
    $roots = @($Starts | Where-Object { $_.ProcessID -eq $AppId })
    if ($roots.Count -ne 1 -or $roots[0].ProcessName -ne 'SquadLogic.exe') {
        throw 'Runtime evidence: missing or ambiguous app start.'
    }
    $tree = [Collections.Generic.HashSet[int]]::new()
    [void]$tree.Add($AppId)
    do {
        $before = $tree.Count
        foreach ($start in $Starts) {
            if (!$tree.Contains($start.ParentProcessID)) { continue }
            if ($start.ProcessName -ne 'msedgewebview2.exe' -or !$start.ProcessID) {
                throw 'Runtime evidence: unexpected process in the offline workspace tree.'
            }
            [void]$tree.Add($start.ProcessID)
        }
    } until ($tree.Count -eq $before)
    if ($tree.Count -lt 2) { throw 'Runtime evidence: missing browser process.' }
    Write-Host "Verified PerMonitorV2 and $($tree.Count - 1) WebView2 descendants in the offline trace."
}
