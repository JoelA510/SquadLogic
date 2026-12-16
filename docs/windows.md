[Documentation](README.md)

# Use SquadLogic on one Windows PC

[Windows privacy policy](windows-privacy.md) · [Check offline operation](windows-offline-check.md) · [Code signing policy](code-signing.md)

**Already have a local league?** Before upgrading or switching installations, export an
encrypted league file and test recovery with **Open league file as a copy**. Keep the
original installation until you can reopen your league. Profiles may not transfer automatically.

## Install from the Microsoft Store (recommended)

[Get SquadLogic for Windows 11 x64](https://apps.microsoft.com/detail/9NVJVN0CZ8CP).
Microsoft signs the Store package (version 1.3.0.0). This version requires the
[Microsoft Edge WebView2 Runtime](https://developer.microsoft.com/en-us/microsoft-edge/webview2/)
on the PC. Once installed, [set up your local league](#keep-league-records-local).

## Alternative GitHub installer

**Windows 11 x64 · Version 1.3.0 · Unsigned.** The direct installer and the app it installs
have no publisher signature. Windows may show an unknown publisher or block the installation.
Follow your organization's software policy. This installer includes the WebView2 setup program.

[Download the Windows installer](https://github.com/JoelA510/SquadLogic/releases/download/v1.3.0/SquadLogic_1.3.0_x64-setup.exe) · [SHA-256 file](https://github.com/JoelA510/SquadLogic/releases/download/v1.3.0/SquadLogic_1.3.0_x64-setup.exe.sha256) · [Build and installation tests](https://github.com/JoelA510/SquadLogic/actions/runs/48948260923)

Before opening the installer, open PowerShell in the folder where you saved it and run

```powershell
Get-FileHash -Algorithm SHA256 -LiteralPath .\SquadLogic_1.3.0_x64-setup.exe
```

Compare the full hash with the value below. Stop if they differ. A match confirms that
the file matches the tested build. It cannot establish who published it.

```text
B929360D1315A02FCD629761928CBC6DFB381238F67EFE6CA3E253EEFB3AAE5C
```

## Keep league records local

SquadLogic runs with your standard Windows permissions and can access files your
Windows account can access. Use a separate standard account for league work on a
shared PC. Try the [disconnected restart and recovery check](windows-offline-check.md)
with invented records before importing registration data.

The desktop app can run a season without a web account, a server or an internet connection.
The web app uses a hosted workspace. Installing the desktop app does not move or remove any
records already held online.

1. Open **SquadLogic** from Start. Choose **Create local profile**. Under **Profile lock**,
   choose **Password** and keep the password safe. Give each person their own Windows login on
   a shared PC.
2. Choose **Create league** and enter the first season. Leave **Organization connections**
   unused. A local league shows **Local league · Saved on this PC**.
3. In **Registration and teams**, preview the registration file, check the proposed changes,
   then confirm. You can manage rosters, fields, practices, games and reports on this PC.
4. In **League file**, choose **Export league file**. Give the encrypted `.squadlogic` copy a
   separate passphrase. Store a backup off the PC and keep its passphrase separately.
   Test recovery with **Open league file as a copy** before removing local data.
5. Use **Lock profile** in the account menu when you leave the computer.

The app encrypts its [local database](adr/0001-local-league-storage.md). That protection does
not extend to original spreadsheets, CSV reports or files you place in a cloud-synced folder.
Choose storage locations and recipients carefully. Windows and its WebView2 runtime can still
check for configuration or updates. An optional organization connection lets an administrator
review and transfer records. Leave it disconnected for local-only use.

## For release maintainers

The [Store packaging guide](operations/windows-store.md) covers the separate MSIX build.

Use the [Windows acceptance plan](changes/2026-11-28-windows-desktop.md#pilot-release-and-recovery-decisions).
The owner authorized unsigned v1.3.0 from commit `48a98cc9`. The public download matched
the installer tested in [run 48948260923](https://github.com/JoelA510/SquadLogic/actions/runs/48948260923).
Keep the unsigned notice on the release and in the web app for that build.

For a signed direct download, update the signature notice and its tests with the new asset.
Build the local workspace from the selected tag. Sign and timestamp the executable before
packaging and the final installer before acceptance. Verify both signatures and publisher
identities on Windows. Run the disconnected install, upgrade, restart, second-account and
removal checks on those exact files. A later change to either file requires fresh evidence.

Publish only the tested installer as `SquadLogic_<version>_x64-setup.exe` on the matching
GitHub release. Download it without a login and verify its signature and SHA-256 against the
tested file. Set `publishedInstaller` in
[`WindowsDownload.jsx`](../frontend/src/components/chrome/WindowsDownload.jsx) to the verified
version and SHA-256, update this availability notice and test the link from a fresh browser.
Update the [offline check](windows-offline-check.md) with the same run's installed app
hash and separate startup and league observations. Verify the command on the exact build.
To withdraw the link, reset the entry to `null`, update the availability tests and remove
direct links from this guide and the release notes. Web releases do not advance this entry.
