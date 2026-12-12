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

The [Windows capability rules](https://learn.microsoft.com/windows/apps/package-and-deploy/app-capability-declarations)
require that capability for the current entry point. MakeAppx rejected a copy
without it. A separate AppContainer manifest passed packaging, which says nothing
about compatibility. Browser sign-in receives a local callback from the default
browser. The [loopback rules](https://learn.microsoft.com/windows/apps/develop/communication/interprocess-communication#loopback)
prevent assuming that an arbitrary browser can reach an isolated app. Changing
the trust model requires a sign-in design and verified access to existing encrypted
profiles, file selections, backups and connected deployments. Do not require users
to change firewall rules or grant broad file access.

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

## Exercise the two distribution channels

Run **Windows Store qualification** from the Actions tab on the reviewed release
branch. The job also runs on PRs that change its workflow or `scripts/store/`.
It is pinned to v1.3.0. For a new release, refresh the download URL, digests,
version and revision checks and the minimal fields in `scripts/store/receipt.json`
from the verified handoff (currently run 48948260923). Keep the full receipt private.

Only a fresh GitHub-hosted Windows runner may run this test. It installs the public
download, creates an invented season, then packages the checked executable with a
temporary publisher. It trusts a one-day test certificate on that runner only.
It checks wrong passphrases, restored rosters and a game, restart, removal and
restore back into the original installation. Review the profile visibility message
and inspect the synthetic PNGs before using them. The job never uploads league
archives, private keys, installers or unencrypted certification reports.

To investigate AppCert findings privately, put an `AppCert-Recipient` trailer on
the test branch's tip commit with a short-lived RSA public certificate encoded as
single-line base64 DER. Keep the private key outside the checkout. The workflow
reads the PR head commit or dispatched tip and retains a CMS-encrypted XML file
for one day. Without the trailer, only the summary counts leave the runner.
Decrypt locally with Git for Windows OpenSSL (`cms -decrypt -binary -inform DER`).
Never include the report or its diagnostic details in public review comments.

The offline exercise compares each real window with the PerMonitorV2 context
and traces process starts through shutdown. It requires the app start and a
WebView2 child and rejects unexpected descendant names. No process arguments
are recorded. This covers offline use only. Review browser sign-in separately.
Keep the original AppCert verdict. Review [required and optional tests](https://learn.microsoft.com/windows/uwp/debug-test-perf/windows-desktop-bridge-app-tests)
alongside the runtime evidence before deciding whether to submit.

Windows Server can exercise packaging. It cannot establish Windows 11 compatibility
or Microsoft certification. Look for the separate AppCert results or an explicit
warning when the runner lacks the kit. Retain the Windows 11 checks below.

In the [v1.3.0 exercise](https://github.com/JoelA510/SquadLogic/actions/runs/49024563244)
the packaged app could see the direct installation's profile. The original league
still opened after MSIX removal. Treat the profiles as potentially shared. Close
one app before opening the other and restore a verified encrypted backup into a
new profile. The exercise used a test publisher on Windows Server. Repeat on
Windows 11 before relying on any particular file location or removal behavior.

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
