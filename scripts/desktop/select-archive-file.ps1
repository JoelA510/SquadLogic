# Drive the standard Windows file dialog belonging to the installed app under test.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][int]$ApplicationProcessId,
    [Parameter(Mandatory)][ValidateSet('Open','Save','SaveReport','SaveTemplate','OpenPermit','SavePermit')][string]$Mode,
    [Parameter(Mandatory)][string]$ArchivePath,
    [string]$SuggestedName,
    [switch]$Brokered,
    [switch]$CancelSave
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$extension = [IO.Path]::GetExtension($ArchivePath)
if ($Mode -eq 'SaveTemplate') {
    if ($extension -notin @('.csv','.xlsx') -or $SuggestedName -ne ('squadlogic-weekly-fields' + $extension)) {
        throw 'The template test needs the expected file type and suggested name.'
    }
    $title = 'Save weekly field template'
} elseif ($Mode -eq 'SaveReport') {
    if (!$SuggestedName -or [IO.Path]::GetFileName($SuggestedName) -ne $SuggestedName -or
        $extension -notin @('.csv','.ics') -or [IO.Path]::GetExtension($SuggestedName) -ne $extension) {
        throw 'The report test needs the suggested name and matching report extension.'
    }
    $title = 'Save league report'
} elseif ($Mode -in @('OpenPermit','SavePermit')) {
    if ($extension -ne '.png') { throw 'Expected a synthetic PNG permit.' }
    if ($Mode -eq 'SavePermit' -and (!$SuggestedName -or [IO.Path]::GetFileName($SuggestedName) -ne $SuggestedName -or
        [IO.Path]::GetExtension($SuggestedName) -ne $extension)) { throw 'Expected the original permit filename.' }
    $title = if ($Mode -eq 'OpenPermit') { 'Choose facility permit attachment' } else { 'Save facility permit attachment' }
    if ($Mode -eq 'OpenPermit') { $SuggestedName = '' }
} else {
    if ($extension -ne '.squadlogic') { throw 'The archive test needs a league file.' }
    $title = "$Mode encrypted league archive"
    $SuggestedName = if ($Mode -eq 'Save') { 'SquadLogic league.squadlogic' } else { '' }
}
if (![IO.Path]::IsPathFullyQualified($ArchivePath)) { throw 'Choose an absolute test output path.' }
if ($CancelSave -and (!$Brokered -or $Mode -ne 'Save')) { throw 'Expected a brokered Save dialog.' }
if ($Brokered) {
    if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or
        $env:GITHUB_REPOSITORY -ne 'JoelA510/SquadLogic' -or $Mode -notin @('Save','Open') -or
        [IO.Path]::GetDirectoryName($ArchivePath) -ne [Environment]::GetFolderPath('MyDocuments') -or
        [IO.Path]::GetFileName($ArchivePath) -notmatch '^Test-[a-f0-9-]{36}\.squadlogic$' -or
        (Get-Process -Id $ApplicationProcessId).ProcessName -ne 'SquadLogic') {
        throw 'The packaged picker check requires a disposable runner and its synthetic league file.'
    }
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
    [DllImport("user32")] private static extern IntPtr GetParent(IntPtr window);
    [DllImport("user32")] private static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32")] private static extern bool IsWindowEnabled(IntPtr window);
    [DllImport("user32", CharSet=CharSet.Unicode)] private static extern int GetWindowText(IntPtr window, StringBuilder text, int size);
    [DllImport("user32", CharSet=CharSet.Unicode)] private static extern int GetClassName(IntPtr window, StringBuilder text, int size);
    [DllImport("user32", EntryPoint="SendMessageTimeoutW", CharSet=CharSet.Unicode)]
    private static extern IntPtr SendControl(IntPtr window, uint message, IntPtr param, IntPtr value, uint flags, uint timeout, out IntPtr result);
    [DllImport("user32", EntryPoint="SendMessageTimeoutW", CharSet=CharSet.Unicode)]
    private static extern IntPtr ReadText(IntPtr window, uint message, IntPtr size, StringBuilder text, uint flags, uint timeout, out IntPtr result);
    [DllImport("user32")] private static extern bool PostMessage(IntPtr window, uint message, IntPtr param, IntPtr value);
    // The shell uses Edit/1001 for other controls, including search. The filename is
    // edt1 or an edit inside the documented cmb13 filename combo. Scope the entire walk
    // to this dialog so an unrelated control cannot supply a successful text readback.
    private static bool IsFilename(IntPtr edit, IntPtr dialog) {
        for (IntPtr control = edit; control != IntPtr.Zero && control != dialog; control = GetParent(control)) {
            int id = GetDlgCtrlID(control);
            if (id == 1148 || (control == edit && id == 1152)) return true;
        }
        // The modern common dialog hosts its filename in a shell combo with no numeric ID.
        IntPtr combo = GetParent(edit);
        var name = new StringBuilder(128);
        GetClassName(combo, name, name.Capacity);
        if (GetDlgCtrlID(edit) != 1001 || name.ToString() != "ComboBox") return false;
        GetClassName(GetParent(combo), name, name.Capacity);
        return name.ToString() == "FloatNotifySink";
    }
    public static bool Ready(IntPtr edit, string suggested) {
        if (String.IsNullOrEmpty(suggested)) return true;
        var text = new StringBuilder(260);
        IntPtr length;
        return ReadText(edit, 0x000D, (IntPtr)text.Capacity, text, 2, 3000, out length) != IntPtr.Zero
            && (text.ToString() == suggested || text.ToString() == System.IO.Path.GetFileNameWithoutExtension(suggested));
    }
    public static bool Select(IntPtr edit, IntPtr button, string path) {
        const uint wmNextDlgCtl = 0x0028, emSetSel = 0x00B1, wmChar = 0x0102;
        const uint wmGetText = 0x000D, bmClick = 0x00F5, abortIfHung = 2;
        IntPtr result;
        // Give the dialog's filename editor focus and type into its selection. Replacing
        // the window caption alone may leave the shell's selected filename unchanged.
        IntPtr dialog = GetParent(button);
        if (SendControl(dialog, wmNextDlgCtl, edit, (IntPtr)1, abortIfHung, 3000, out result) == IntPtr.Zero ||
            SendControl(edit, emSetSel, IntPtr.Zero, (IntPtr)(-1), abortIfHung, 3000, out result) == IntPtr.Zero) return false;
        foreach (char ch in path) {
            if (SendControl(edit, wmChar, (IntPtr)(int)ch, (IntPtr)1, abortIfHung, 3000, out result) == IntPtr.Zero) return false;
        }
        var expected = new StringBuilder(path.Length + 2);
        if (ReadText(edit, wmGetText, (IntPtr)expected.Capacity, expected, abortIfHung, 3000, out result) == IntPtr.Zero || expected.ToString() != path) return false;
        return PostMessage(button, bmClick, IntPtr.Zero, IntPtr.Zero);
    }
    [DllImport("user32")] private static extern IntPtr GetWindow(IntPtr hwnd, uint command);
    public static bool MatchesBroker(string process, string caption, string title) {
        // The app silo can use a separate system process for both the dialog and its owner.
        return (String.Equals(process, "FileDialogBroker", StringComparison.OrdinalIgnoreCase) ||
                String.Equals(process, "dllhost", StringComparison.OrdinalIgnoreCase)) && caption == title;
    }
    public static bool Cancel(IntPtr button) {
        return PostMessage(button, 0x00F5 /* BM_CLICK */, IntPtr.Zero, IntPtr.Zero);
    }
    public static IntPtr[] Find(int processId, string title, bool brokered, bool cancel) {
        var controls = new IntPtr[2];
        EnumWindows((window, unused) => {
            uint owner;
            GetWindowThreadProcessId(window, out owner);
            if (owner != processId && !brokered) return true;
            var name = new StringBuilder(256);
            var kind = new StringBuilder(128);
            GetClassName(window, kind, kind.Capacity);
            GetWindowText(window, name, name.Capacity);
            if (kind.ToString() != "#32770") return true;
            if (!brokered && name.ToString() != title) return true;
            if (brokered) {
                uint parent;
                GetWindowThreadProcessId(GetWindow(window, 4 /* GW_OWNER */), out parent);
                if (owner != processId && parent != processId) {
                    // An out-of-process common dialog can have a broker-owned parent.
                    string broker;
                    try {
                        using (var process = System.Diagnostics.Process.GetProcessById((int)owner)) {
                            broker = process.ProcessName;
                        }
                    } catch (ArgumentException) { return true; }
                    if (!MatchesBroker(broker, name.ToString(), title)) return true;
                }
            }
            EnumChildWindows(window, (child, ignored) => {
                int id = GetDlgCtrlID(child);
                GetClassName(child, kind, kind.Capacity);
                if (!IsWindowVisible(child) || !IsWindowEnabled(child)) return true;
                if (kind.ToString() == "Edit" && IsFilename(child, window)) controls[0] = child;
                if (kind.ToString() == "Button" && id == (cancel ? 2 : 1)) controls[1] = child;
                return true;
            }, IntPtr.Zero);
            if (controls[0] != IntPtr.Zero && controls[1] != IntPtr.Zero) return false;
            controls[0] = controls[1] = IntPtr.Zero;
            return true;
        }, IntPtr.Zero);
        return controls;
    }
}
'@
$until = [DateTime]::UtcNow.AddSeconds(30)
do {
    $controls = [SquadLogicFileDialog]::Find($ApplicationProcessId, $title, [bool]$Brokered, [bool]$CancelSave)
    $ready = $controls[0] -ne [IntPtr]::Zero -and $controls[1] -ne [IntPtr]::Zero -and
        [SquadLogicFileDialog]::Ready($controls[0], $SuggestedName)
    if ($ready) { break }
    Start-Sleep -Milliseconds 125
} while ([DateTime]::UtcNow -lt $until)
if (!$ready) {
    if ($Brokered) { exit 2 }
    throw "The $Mode file dialog did not expose its file name and confirmation controls."
}
if ($CancelSave) {
    if (![SquadLogicFileDialog]::Cancel($controls[1])) { throw 'The Windows dialog could not be canceled.' }
} elseif (![SquadLogicFileDialog]::Select($controls[0], $controls[1], $ArchivePath)) {
    throw 'The Windows dialog did not accept the exact chosen file.'
}
