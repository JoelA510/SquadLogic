# Prepare a Windows Store package

December 12, 2026 · Windows 11 x64 · Microsoft Store preparation

The Store product name is reserved. This is a separate distribution path from the
[direct installer](../windows.md). No Store release is claimed. The product owner
controls submission, release timing and signing approvals.

## Packaging decision

Package the exact installed offline executable from the Windows test run. The Tauri
builder marks the NSIS payload, so the standalone build has a different hash. Keep
the source installer, its retained payload and their build evidence together. Do
not capture the contents of an installed profile or convert the uninstaller.

Use a single x64 desktop application with `runFullTrust` because the existing Win32
executable hosts WebView2, uses native Windows file dialogs, protects local keys
and reads and writes the local database and user-selected files. This does not
request elevation. The package relies on an existing WebView2 runtime. The direct
installer bundles its own runtime installer. Check runtime availability separately
for the Store channel.

## Build from an approved receipt

Use PowerShell 7 on Windows with the x64 [Windows SDK packaging tools](https://learn.microsoft.com/en-us/windows/msix/package/create-app-package-with-makeappx-tool).
Use the tested Windows bundle with `receipt.json` and `candidate-squadlogic.exe`.
Verify the commit, offline configuration and **installed application** SHA-256 against
the independent workflow log. Keep a local JSON file outside the checkout with three
string fields taken from Partner Center under **Product management → Product identity**.

| JSON field             | Partner Center field                        |
| ---------------------- | ------------------------------------------- |
| `Name`                 | Package/Identity/Name                       |
| `Publisher`            | Package/Identity/Publisher, including `CN=` |
| `PublisherDisplayName` | Package/Properties/PublisherDisplayName     |

For [v1.3.0 build 48948260923](https://github.com/JoelA510/SquadLogic/actions/runs/48948260923)
the tested source is `48a98cc918d7673668d872d0d90673874054e527`. From the repository
root, with the verified bundle and identity file in the paths you supply, run

```powershell
$bundle = Read-Host 'Path to the verified Windows bundle'
$identity = Read-Host 'Path to the local Partner Center JSON'
$destination = Read-Host 'New output folder outside the repository'
./tests/desktopMsix.Tests.ps1 -BundleDirectory $bundle
./scripts/desktop/build-msix.ps1 -BundleDirectory $bundle -IdentityFile $identity `
  -ExpectedSha256 '413EC106807B195260401C432FDF55E4C4E99E2B9D4B5CDCAF497488A5026C57' `
  -OutputDirectory $destination
```

The script creates a new directory, makes the three tile assets from the existing
logo and runs MakeAppx with validation enabled. It unpacks the result, compares the
file list, executable hash and manifest to the supplied identity, and writes
`package-receipt.json`. The four-part Store version adds a final zero. Keep the
receipt, staging directory and extracted files private. Only the unsigned `.msix`
is a submission candidate. CI uses a synthetic identity with `-TestPackage` on PRs
and uploads no package.

## AppContainer qualification

The [migration plan](../changes/2026-12-12-appcontainer.md) tracks compatibility
separately from the current Store package. The packer accepts
`-TestPackage -AppContainerPilot` only with the synthetic package name
`SquadLogic.AppContainerTest`. Use a disposable publisher. The output ends in
`_appcontainer-test.msix` and must stay out of Partner Center. The only declared
capability is `internetClient` for optional connections. The isolated candidate
targets Windows 11 24H2 or later and needs Windows SDK 26100 or later. It uses
[Win32 app isolation](https://learn.microsoft.com/windows/win32/secauthz/app-isolation-packaging-with-vs)
for common file dialogs. The manifest has no full-trust fallback. Earlier
versions of Windows retain the separate [direct download](https://github.com/JoelA510/SquadLogic/releases).

Run `tests/desktopMsix.Tests.ps1` as above for packaging tests. The desktop
workflow tests both installed executables from its own offline build under a
temporary identity. It checks the host token, creates a Windows account profile
and league, checks the database location and header, reopens the league after
restart and package update, and exercises encrypted save and restore. A
separate Windows 11 Arm control verifies PIN creation and unlock after restart
with the pinned x64 installer from run 48948260923 under emulation. It cannot
qualify the new executable. The second Windows 11 job builds an offline x64
candidate in that job, then tests a PIN, restart and encrypted export and
restore under emulation. Its `isolated-smoke` input stays pending and cannot
be packaged for release. No job publishes the package.

For a release after 1.3.0, use `-AppContainer` with the production identity,
the offline handoff and its reviewed executable hash. The packer requires
an upgrade receipt for that digest. Before changing the Store submission,
finish the checklist below and the [migration plan](../changes/2026-12-12-appcontainer.md).
Deploy the matching web consent page first on each deployment. Keep the
registered loopback address. The packaged app requests an isolated return
through the fixed `tech.secureyour.squadlogic` protocol. The initiating profile
retains its proof key. Never log the callback. Cancel stale attempts and restart
from the desktop. The direct desktop installer continues to use loopback.

For a move from the direct installation, finish pending sync in the source
workspace. Keep that installation intact. Export each league to an encrypted
`.squadlogic` file outside the app, keep its passphrase separately, then open
it as a copy in a fresh package profile. Compare the preview digest, rosters,
schedules and permits. Reopen after restart before retiring anything. The
copy has independent identifiers. Retain the original for history and
connections. Never copy credentials or database files between package roots.

## Before submitting

- Compare the package family, x64 architecture, version and publisher with Partner
  Center. Check the [privacy policy](../windows-privacy.md) and
  [code signing policy](../code-signing.md) against the tested release.
- On a disposable Windows 11 machine, test an appropriately signed test build or a
  private Store flight. Run the Windows App Certification Kit. Exercise launch and
  recovery on a PC without WebView2. Confirm offline first launch with WebView2 present.
- Use synthetic records to test save, lock, restart, optional authentication and reviewed
  transfers, encrypted export and restore, upgrade, second-user isolation and uninstall.
  Verify coexistence with the direct installer and where Windows redirects app data.
  Do not assume profiles migrate or that uninstall preserves them. Check an encrypted
  backup restores before switching formats.
- Prepare accurate screenshots, a support contact, privacy URL, age rating, free pricing,
  desktop capability justification and reviewer instructions. Resolve licensing and
  certification findings before public distribution. Use the
  [MSIX submission checklist](https://learn.microsoft.com/en-us/windows/apps/publish/publish-your-app/create-app-submission?pivots=store-installer-msix).
- After approval, check the Store-delivered package and its signature on a clean
  account. Advertise the Store link only after that check. If it fails, hold the
  listing and keep the existing direct download independent.
