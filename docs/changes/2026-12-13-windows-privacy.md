# Windows permissions and offline checks

December 13, 2026 · C22 · Owner-requested follow-up to the
[AppContainer decision](2026-12-13-appcontainer-retrospective.md)

## Behavior and limits

An administrator can understand local access before downloading or unlocking,
recognize the first outgoing disclosure before requesting a comparison, and
repeat a disconnected test with invented records. Statically reviewed, the
existing Windows pilot measures default startup on the predecessor. Measure
the candidate separately. A working offline session cannot prove perpetual
network silence.

## Design and rules

Keep the original desktop permissions, data model, authorization, manual
publication hold and [local store contract](../adr/0001-local-league-storage.md).
No departure from [AGENTS.md](../../AGENTS.md). Use keyboard-accessible, bundled
help without new requests. Describe the chosen recipient before outbound review.
Exercise the actual installer and WebView in disposable CI. Fail on missing
evidence, an unobserved control request or unexpected proxy traffic. Report
counts and build hashes only. Preserve the prior release's evidence as measured.

## Tasks and acceptance

1. Match the guide's installer and installed file hashes against the [release
   run](https://github.com/JoelA510/SquadLogic/actions/runs/48948260923). Check
   the local executable independently with PowerShell. Document a manual
   disconnected restart and restore check that does not require our tooling.
2. Prove the permission text and links are reachable on both themes in
   `tests/e2e/steps/desktop_access.ts`. Exercise the bundled help before unlock
   in `tests/desktopProfileGate.test.jsx` and the installed workspace check.
   In `tests/desktopLeagueSync.test.jsx`, check new, resumed and refreshed
   outgoing reviews and distinguish already confirmed transfers.
3. Exercise the loopback control in `tests/desktopPackaging.test.js` and
   measure the clean candidate in `scripts/desktop/windows-pilot.ps1`.
   Check the Windows run's separate startup observations and league count.
   Reject incomplete evidence before production handoff.

## Rollback

Revert the disclosure and test changes together if necessary. Preserve the
last verified download, its checksums and the historical findings. No change
to existing profiles, production credentials or the Store submission is needed.
