# Check that SquadLogic works offline

**Windows 11 x64 · Direct download** · [Installation guide](windows.md) · [Privacy policy](windows-privacy.md)

You can test the app without an online account, administrator access, a developer tool
or real league records. Do this at the PC itself. Disconnecting a remote session could
lock you out. Use a separate test account or spare PC if you already manage real leagues.
Keep your regular installation and profiles intact.

## Try a disconnected session

1. While online, save this page or print it. If you need the installer, follow the
   [download and checksum instructions](windows.md) first. The current direct download
   is unsigned. Follow your organization's software policy.
2. Quit SquadLogic. Turn off Wi-Fi and cellular service, unplug Ethernet and disconnect
   any tether or other internet connection. Check **Settings → Network & internet**.
   If you cannot confirm disconnection, stop here. For a fresh installation, run the
   verified installer now. Keep the PC disconnected through step 5.
3. Open SquadLogic. Choose **Create local profile**, use a test name and set a password.
   Choose **Create league**, enter a unique invented league and season, and save. Write
   down both names. Leave **Organization connections** unused.
4. Quit the app completely. Reopen it from Start, unlock the same profile and open the
   league. Compare both names. In **League file**, choose **Export league file**. Save
   a passphrase-protected copy in a local folder outside OneDrive or other synced folders.
5. Return to **All local leagues**. Choose **Open league file as a copy**, enter the
   passphrase, preview the file and create an independent copy. Quit and reopen again.
   Verify the original and the copy open separately and contain the expected season.
6. Close the test session and restore your usual connections. Record the app version,
   which steps you completed and whether you tested installation or an existing app.
   If a step required a connection or lost a change, record that step as failed.
   Keep names, screenshots, credentials and league files out of public reports.

**What this establishes.** Completing those steps shows the tested operations worked
without internet access on that PC. It cannot tell you whether a program tried to
connect, what it does when connectivity returns or how other versions behave.
Windows, WebView2 and file-sync software operate independently.

## Match the tested program

For the **v1.3.0 direct installer** at its default location, open PowerShell and
run this read-only check. It reads the installed executable's bytes locally.

```powershell
$app = Join-Path $env:LOCALAPPDATA 'SquadLogic\squadlogic.exe'
$expected = '413EC106807B195260401C432FDF55E4C4E99E2B9D4B5CDCAF497488A5026C57'
(Get-FileHash -LiteralPath $app -Algorithm SHA256 -ErrorAction Stop).Hash -eq $expected
```

Expect **True**. On **False** or an error, stop and check the file location, channel
and version before relying on this evidence. The installer and installed app have
different hashes. A match identifies the tested bytes and cannot verify publisher
identity. These hashes do not cover a Store installation.

## Inspect independent Windows test results

Open the [v1.3.0 Windows run](https://github.com/JoelA510/SquadLogic/actions/runs/48948260923).
In the job summary find **Tested Windows pilot**. Compare the following values in the
same successful run. The [test source](https://github.com/JoelA510/SquadLogic/blob/48a98cc918d7673668d872d0d90673874054e527/scripts/desktop/windows-pilot.ps1)
shows how the observations were collected.

| Field                                   | Recorded for the direct download                                                                    |
| --------------------------------------- | --------------------------------------------------------------------------------------------------- |
| `configuration` and `installedSmoke`    | `offline` and `passed`                                                                              |
| `candidate.installer.sha256`            | `B929360D1315A02FCD629761928CBC6DFB381238F67EFE6CA3E253EEFB3AAE5C`                                  |
| `candidate.squadlogic.sha256`           | `413EC106807B195260401C432FDF55E4C4E99E2B9D4B5CDCAF497488A5026C57`                                  |
| `offlineNetwork.nativeFirewall`         | `true` — outbound rules were enabled for the native program and installers                          |
| `offlineNetwork.defaultCold`            | Two denied WebView2 runtime configuration requests on the **predecessor** used for the upgrade test |
| `offlineNetwork.isolatedLeagueRequests` | Zero requests observed by the rejecting proxy during the instrumented league exercise               |

The league test suppresses WebView2 background networking and checks the proxy
settings on the launched WebView. The proxy counts HTTP and HTTPS tunnel attempts
that reach it. It does not measure all Windows traffic or count native firewall
blocks. The shortcut launch checks the window title separately.

The [updated test](../scripts/desktop/windows-pilot.ps1) adds
`offlineNetwork.candidateCold` for a clean start of the actual candidate with
WebView2 background networking allowed through the rejecting proxy. The v1.3.0
receipt has no such field. Never treat a missing measurement as zero or use a
pull request's `offline-smoke` build to identify a published installer.
