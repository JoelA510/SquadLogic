# Windows AppContainer migration

Feature · December 12, 2026 · SquadLogic owner · Pilot in progress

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

The pilot cannot replace a production package, install on a user's PC as part
of a test, move profiles, change the solver, publish, or change the hosted service.

## Against the rules

No departure from [AGENTS.md](../../AGENTS.md) or [ADR 0001](../adr/0001-local-league-storage.md).
Keep native commands local to the bundled main window. Require the active
unlocked profile and authorized league locally. Retain RLS and RPC enforcement
for shared data. Agree the storage design under §3 rule 14 before implementing
changes to persistence. Use only synthetic identities and records.

## Design

Use a separate MSIX identity, an exact offline payload digest, and the
[packagedClassicApp runtime with appContainer trust](https://learn.microsoft.com/windows/msix/msix-container).
Inspect both the extracted manifest and the running **host** token. A sandboxed
WebView2 renderer by itself proves nothing about its parent. Confirm that the
fresh profile screen renders on a disposable Windows runner. Keep package files,
signing material, profile contents and raw diagnostics off public artifacts.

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
- [ ] In `scripts/desktop/check-appcontainer.ps1`, use the installed controls to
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
