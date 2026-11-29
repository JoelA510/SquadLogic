# Drive the standard Windows file dialog belonging to the installed app under test.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][int]$ApplicationProcessId,
    [Parameter(Mandatory)][ValidateSet('Open','Save')][string]$Mode,
    [Parameter(Mandatory)][string]$ArchivePath
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if (![IO.Path]::IsPathRooted($ArchivePath) -or [IO.Path]::GetExtension($ArchivePath) -ne '.squadlogic') {
    throw 'The installed archive test requires an absolute league archive path.'
}
# The picker is an owned Win32 dialog. Some Windows versions expose only its shell
# pane through the automation tree. Locate the native file-name edit first.
Add-Type @'
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class SquadLogicFileDialog {
    private delegate bool Visitor(IntPtr window, IntPtr unused);
    [DllImport("user32")] private static extern bool EnumWindows(Visitor visit, IntPtr unused);
    [DllImport("user32")] private static extern bool EnumChildWindows(IntPtr window, Visitor visit, IntPtr unused);
    [DllImport("user32")] private static extern uint GetWindowThreadProcessId(IntPtr window, out uint processId);
    [DllImport("user32")] private static extern int GetDlgCtrlID(IntPtr window);
    [DllImport("user32", CharSet=CharSet.Unicode)] private static extern int GetWindowText(IntPtr window, StringBuilder text, int size);
    [DllImport("user32", CharSet=CharSet.Unicode)] private static extern int GetClassName(IntPtr window, StringBuilder text, int size);
    [DllImport("user32", EntryPoint="SendMessageTimeoutW", CharSet=CharSet.Unicode)]
    private static extern IntPtr SetText(IntPtr window, uint message, IntPtr param, string text, uint flags, uint timeout, out IntPtr result);
    [DllImport("user32", EntryPoint="SendMessageTimeoutW", CharSet=CharSet.Unicode)]
    private static extern IntPtr ReadText(IntPtr window, uint message, IntPtr size, StringBuilder text, uint flags, uint timeout, out IntPtr result);
    [DllImport("user32")] private static extern bool PostMessage(IntPtr window, uint message, IntPtr param, IntPtr value);
    public static bool Select(IntPtr edit, IntPtr button, string path) {
        const uint wmSetText = 0x000C, wmGetText = 0x000D, bmClick = 0x00F5, abortIfHung = 2;
        IntPtr result;
        if (SetText(edit, wmSetText, IntPtr.Zero, path, abortIfHung, 3000, out result) == IntPtr.Zero || result == IntPtr.Zero) return false;
        var expected = new StringBuilder(path.Length + 2);
        if (ReadText(edit, wmGetText, (IntPtr)expected.Capacity, expected, abortIfHung, 3000, out result) == IntPtr.Zero || expected.ToString() != path) return false;
        return PostMessage(button, bmClick, IntPtr.Zero, IntPtr.Zero);
    }
    public static IntPtr[] Find(int processId, string title) {
        var controls = new IntPtr[2];
        EnumWindows((window, unused) => {
            uint owner;
            GetWindowThreadProcessId(window, out owner);
            if (owner != processId) return true;
            var name = new StringBuilder(256);
            var kind = new StringBuilder(128);
            GetClassName(window, kind, kind.Capacity);
            GetWindowText(window, name, name.Capacity);
            if (kind.ToString() != "#32770" || name.ToString() != title) return true;
            EnumChildWindows(window, (child, ignored) => {
                int id = GetDlgCtrlID(child);
                GetClassName(child, kind, kind.Capacity);
                if (kind.ToString() == "Edit" && (id == 1001 || id == 1148 || id == 1152)) controls[0] = child;
                if (kind.ToString() == "Button" && id == 1) controls[1] = child;
                return true;
            }, IntPtr.Zero);
            return false;
        }, IntPtr.Zero);
        return controls;
    }
}
'@
$until = [DateTime]::UtcNow.AddSeconds(30)
do {
    $controls = [SquadLogicFileDialog]::Find($ApplicationProcessId, "$Mode encrypted league archive")
    if ($controls[0] -ne [IntPtr]::Zero -and $controls[1] -ne [IntPtr]::Zero) { break }
    Start-Sleep -Milliseconds 125
} while ([DateTime]::UtcNow -lt $until)
if ($controls[0] -eq [IntPtr]::Zero -or $controls[1] -eq [IntPtr]::Zero) {
    throw "The $Mode file dialog did not expose its file name and confirmation controls."
}
if (![SquadLogicFileDialog]::Select($controls[0], $controls[1], $ArchivePath)) {
    throw 'The Windows dialog did not accept the exact archive file.'
}
