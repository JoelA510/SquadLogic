# Windows AppContainer migration

Feature · December 12, 2026 · SquadLogic owner · Migration in progress

## Why

A league administrator should be able to run the desktop workspace with Windows
limiting the application's access to the rest of the PC. This owner-requested
follow-up to [C20](2026-11-23-completion.md) starts with a disposable package.

## Behavior

- **Now.** Statically reviewed, [the packer](../../scripts/desktop/build-msix.ps1)
  uses a Windows.FullTrustApplication entry point. The installed Win32 app runs
  as its user. Removing the capability alone failed MakeAppx validation.
- **Target.** Run the native host and local workspace inside AppContainer. Allow
  outbound Internet access for optional connections. Require no administrator
  setup, broad file access, loopback exemption or full-trust helper.
- **Unchanged.** Offline first use, profile locks and recovery, encrypted league
  copies, imports, exports, permit previews, optional sign-in and organization
  sync must work. Keep the submitted MSIX and direct installer independent.

## Out of scope

Keep production available through qualification. No solver changes, automatic
profile moves, copying Windows credentials or enrolling real accounts in tests.

## Against the rules

No departure from [AGENTS.md](../../AGENTS.md) or [ADR 0001](../adr/0001-local-league-storage.md).
Keep native commands local to the bundled main window. Require the active
unlocked profile and authorized league locally. Retain RLS and RPC enforcement
for shared data. The owner approved following the migration plan autonomously.
Use only synthetic identities and records.

## Design

Use a separate MSIX identity, an exact offline payload digest, and the
[Win32 app isolation with appContainer trust](https://learn.microsoft.com/windows/win32/secauthz/app-isolation-packaging-with-vs).
Inspect both the extracted manifest and the running **host** token. A sandboxed
WebView2 renderer by itself proves nothing about its parent. Confirm that the
fresh profile screen renders on a disposable Windows runner. Keep package files,
signing material, profile contents and raw diagnostics off public artifacts.

### Execution order

1. Preserve the independent package profile root. Keep SQLCipher, DPAPI and the
   schema unchanged. Exercise reopening, lock protection and package updates.
   Move leagues by explicit encrypted export and preview as a copy. Keep the
   original for history, pending sync and rollback. Never infer an empty source
   or replay its pending operations in a different profile.
2. Detect isolation from the host token. Use Windows common dialogs and the
   selected item for bounded reads and safe writes. Preserve direct
   installer semantics. Refuse private destinations and failed writes.
3. Keep the registered OAuth redirect and PKCE exchange. Route only a marked
   state from the hosted consent page to the packaged protocol. Bind it to an
   outstanding attempt, handle cancellation and replay, and test an ordinary
   install alongside the package. No new service or database permissions.
4. Build the candidate from the reviewed source, exercise the installed MSIX
   on disposable Windows, then qualify Windows 11 and real browser consent.
   Deploy compatible consent first. Ship only the tested digest, with an
   incremented Store version and manual publication held through certification.
   Preserve the direct download and roll back independently if a check fails.

### File access decision, December 13

The [installed test](https://github.com/JoelA510/SquadLogic/actions/runs/49055127845)
reproduced access denied during WinRT Save picker setup, before a destination
was selected. The failing path is shared by reports, templates and attachments.
Removing encrypted transfers alone would not restore those flows. The owner
prefers keeping all features where possible. Retain encryption and try the
[Windows common dialog broker](https://learn.microsoft.com/windows/win32/secauthz/app-isolation-app-consent)
on Windows 11 24H2 or later. Require both the AppContainer and app silo flags
on the installed native process. Omit any downlevel full-trust entry point.
Keep the ordinary download independent for earlier Windows versions.

Open a selected input without following a reparse point. Create a new output
exclusively and mark its handle for deletion until flush and read-back succeed.
Use a transacted stream for an existing file. Never request access to the
surrounding directory or silently write an unencrypted league. Exercise both
the x64 upgrade and a separate build from the branch on Windows 11 Arm. The
latter has a pending, test-only receipt and cannot qualify a release digest.

## Risks and rollback

The existing WebView and vault use per-user locations. An empty profile list
can indicate a new storage view. Never infer that old records are gone or
initialize over them. The browser callback also depends on
[loopback access](https://learn.microsoft.com/windows/apps/develop/communication/interprocess-communication#loopback).
Stop at a failed probe and record the boundary. Do not add privileges to make
a test pass. Drop the test package to roll back the pilot. Before any Store
upgrade, test both recovery from an encrypted copy and rollback from an
interrupted upgrade with the original still readable.

## Tasks

- [x] Build a test-only package. In `tests/desktopMsix.Tests.ps1`, prove that
      the default package is unchanged, the pilot cannot use the release path
      and the extracted package has exactly the intended capability.
- [x] [Installed on Windows Server 2025](https://github.com/JoelA510/SquadLogic/actions/runs/49038640649).
      Fully validated the installed executable, native AppContainer token,
      enabled profile screen on two launches and removal.
- [x] [Verified on the disposable runner](https://github.com/JoelA510/SquadLogic/actions/runs/49039413151).
      In `scripts/desktop/check-appcontainer.ps1`, use the installed controls to
      create a synthetic league with the default Windows account protection.
      Check the database location, reject a plaintext SQLite header, restart
      and reopen the same uniquely named profile and league.
- [ ] Test protected keys and encrypted storage in the package's private data
      folder. Extend `tests/desktopProfileProof.Tests.ps1` and the installed
      workspace exercise with two accounts, lock changes, upgrade, interrupted
      restore and exact comparisons of populated leagues and pending queues.
- [ ] Use Windows-mediated item selection where path access is unavailable.
      Extend `scripts/desktop/installed-league-archive.mjs` and installed tests for
      cancellation, denied access, safe overwrite, backups both ways, CSV, XLSX,
      ICS, permit files and PDF previews. Check keyboard focus and both themes.
- [ ] Test browser authorization without exemptions. Evaluate a broker or a
      registered redirect with a one-use state and proof key. Extend
      `src-tauri/src/local_connections/callback.rs` tests for cancellation,
      replay, mismatched deployment and redirect. Exercise personal and official
      test deployments with revocation and conflicting edits.
- [ ] Qualify a private Windows 11 update with the real upgrade path, WebView2
      startup, accessibility, encrypted restore, uninstall, AppCert and clean
      second-user isolation before proposing any switch to the Store package.

## Done when

Require positive evidence at each milestone, failure controls, the repository
gates and current privacy, upgrade and recovery instructions. Release needs a
separate decision. A packaging or startup pass alone cannot qualify this migration.
