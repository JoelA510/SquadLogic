# Windows AppContainer investigation

December 13, 2026 · C21 · Deferred by the owner

Keep the standard desktop trust model for the current release. Retain encrypted
backups and the direct download. The [pilot PR](https://github.com/JoelA510/SquadLogic/pull/833)
and [original plan at c5bfad14](https://github.com/JoelA510/SquadLogic/blob/c5bfad14/docs/changes/2026-12-12-appcontainer.md)
preserve the work. None of that branch's application, workflow, consent or
packaging changes belongs in the current release. This decision leaves the
existing submission and manual publication hold alone.

## Tradeoffs

- **Benefit.** Windows could limit the native process's access to unrelated
  files and resources even after an application error. A user could grant
  access to a selected item without opening its whole directory.
- **Limits.** The candidate still permits outbound Internet connections.
  Isolation alone cannot demonstrate offline operation, constrain an authorized
  transfer to the right records or protect an exported spreadsheet. The separate
  installer would still run with ordinary desktop permissions.
- **Costs.** Our [Win32 app isolation](https://learn.microsoft.com/en-us/windows/win32/secauthz/app-isolation-overview)
  design requires Windows 11 24H2 or later. Supporting both channels adds file
  handling, browser return, upgrade, recovery and support work. The existing
  MSIX requests [standard desktop access](https://learn.microsoft.com/en-us/windows/msix/msix-containerization-overview)
  without requesting elevation. Keep explaining its broader access.

## What we tried

| Evidence                     | Result and lesson                                                                                                                                                                                                                                                                                                                                                                                                                                                                                               |
| ---------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Packaging and activation     | Removing the capability alone failed package validation. The [first installed test](https://github.com/JoelA510/SquadLogic/actions/runs/49039413151) verified the native host's AppContainer token and reopened a synthetic league. A sandboxed WebView2 child says nothing about the parent.                                                                                                                                                                                                                   |
| File selection               | [WinRT Save setup](https://github.com/JoelA510/SquadLogic/actions/runs/49055127845) returned access denied before selecting a destination. Picker construction in isolation missed this. We tried [Windows-mediated common dialogs](https://learn.microsoft.com/windows/win32/secauthz/app-isolation-app-consent) with app silo isolation and no full-trust helper. Reports, weekly templates, permits and archives share this path. Dropping encrypted backup alone would leave the other features unverified. |
| First comparison             | [Windows 11 Arm running x64](https://github.com/JoelA510/SquadLogic/actions/runs/49087433106) reopened a PIN-protected league. [Server x64](https://github.com/JoelA510/SquadLogic/actions/runs/49087437185) reopened one through a synthetic package update. Neither driver completed Save.                                                                                                                                                                                                                    |
| Second comparison            | Looking for the separate broker process found [native Save controls](https://github.com/JoelA510/SquadLogic/actions/runs/49090328209). The entered name matched, but no populated archive was observed. [Server](https://github.com/JoelA510/SquadLogic/actions/runs/49090332719) stopped at league selection after restart.                                                                                                                                                                                    |
| Final comparison             | [Windows 11](https://github.com/JoelA510/SquadLogic/actions/runs/49092856847) verified both native isolation flags. The pinned control closed the dialog on cancellation but lost sight of the form. The candidate driver missed the PIN field after restart. [Server](https://github.com/JoelA510/SquadLogic/actions/runs/49092859526) reopened after update but could not verify an enabled button named Save, so it stopped before invoking it. These failures leave interactive behavior unresolved.        |
| Native and hosted boundaries | Local tests passed for interrupted writes, digest checks and callback validation. The prototype kept the direct installer's loopback return and tried a package protocol bound to a single consent attempt and proof key. Simulated consent cannot establish installed sign-in. Existing hosted consent stays unchanged.                                                                                                                                                                                        |

## If a customer or certification requirement warrants reopening

1. Start from current main and review the pinned experiment selectively. Use
   a clean, interactive Windows 11 24H2+ x64 VM, synthetic data, a disposable
   package identity and certificate. Keep test trust and profiles off real PCs.
   Never submit the pilot. Check the installed digest and both native flags.
2. Compare visible controls with the automation tree at PIN unlock, restart
   and cancel. Try a report before an archive. Check denial, safe overwrite,
   interrupted creation and replacement, all file types and PDF previews.
   A selected file gives no reason to assume sibling access.
3. Verify encrypted export, independent digest, preview, restore and restart.
   Keep the original readable with its history and pending changes. Package
   storage can present an empty profile list. Never infer data loss or copy
   keys. A synthetic two-version test cannot establish real upgrade safety.
4. Test rollback, second-user isolation, installed browser consent on official
   and personal deployments, replay rejection, reconnection and pending sync.
   Qualify compatible web consent before rollout. Require green installed checks
   and AppCert on the intended build. Revisit the [Store checklist](../operations/windows-store.md)
   and [local storage decision](../adr/0001-local-league-storage.md).
