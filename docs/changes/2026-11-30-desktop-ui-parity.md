# Bring the offline desktop screens up to the web workspace

Kind: PLAN (an order of work; no code, migration or test is written by this change).
Drawn up: 2026-11-30 against `origin/main` `c4dd1bf4` (#806). Owner: the repository owner.
Status: **APPROVED 2026-11-30** by the owner, with the four defaults under "Decisions". This is item C18 in [the completion plan](2026-11-23-completion.md).

## How to use this file

This file is the handover. Any agent can pick the work up from it without the conversation that produced it.

1. Read AGENTS.md, then "Rules for the run" in [the completion plan](2026-11-23-completion.md). Both bind this work.
2. Read "Progress" below. Start at the first row that is not `done`. If a row is `in progress`, read "Log" for where it stopped and open its pull request before writing anything.
3. Each item gives its evidence, its tasks, the tests that prove it and what done means. Line numbers move: search by name.
4. Every pull request for this work updates, in the same change: the item's row in "Progress", a dated line in "Log", and the C18 row in the completion plan's status table.
5. Write to "Log" whenever you stop, including mid-item: what is finished, what is half done, the branch, and the next step. Label each claim _read_, _executed_ or _fully validated_ and say plainly what was not run.
6. Something worth doing that is not listed here goes in the pull request description under "Found, not done", not into the code.
7. This repository is public. No real player, coach or league data, and no league or organization name, goes into this file, a test, a commit or a pull request. Reproduce with synthetic data.

## Handoff, 2026-11-30

Claude Code built D0 and D1 and stops there; Codex continues from D2. Read this before "Progress".

1. **D1 is not closed.** Its second part is #809, merged. The installed-build scripts (`scripts/desktop/installed-*.mjs`, through `installed-shell.mjs`) have never run; their first run is the next Windows pilot build. If that run fails on navigation, fixing it is D1 work and comes before D2.
2. **Merging.** The owner decided on 2026-11-30 that the completion plan's standing merge rule applies: an agent merges its own pull request when every condition holds, without a separate approval. AGENTS.md section 3 still says otherwise until it is reworded; the plan's rule holds meanwhile. The merge is a squash with the expected head named. #781 to #809 landed as merge commits, a departure from the rule; the repository now allows squash merges only.
3. **Review of class (c) items.** D5, D6, D7 and D10 are class (c) under rule 14. AGENTS.md names Codex's review followed by Claude Code's `/code-review high`. The automated pull-request reviewer has posted only usage-limit notices since 2026-11-29. The owner decided on 2026-11-30 that the adversarial review is `$review-change` run in a fresh session that is given the diff and not the author's reasoning; the pull request says so.
4. **A known flaky test.** A focus assertion in `tests/desktopTerminalOperations.test.jsx` fails now and then in a full run and passes alone. It renders a component D1 did not touch. Rerun it alone before treating a failure as yours; fixing it is "Found, not done" unless an item touches that component.
5. **Owner go-ahead.** D5, D6, D7 and D10 each start with a short design note to the owner and wait for a yes. D2, D3, D4, D8 and D9 do not.
6. **What lives outside the repository.** The owner keeps private notes for this machine (the local gate script, the installed-build QA scripts, owner-only items). Ask the owner for them; never copy anything from them into this repository.

## Labels

_Read_ means a file was read at `c4dd1bf4`. _Executed_ means a command was run and its output seen. _Fully validated_ means the behaviour was seen on an installed build. Everything in "What is there today" is _read_; nothing in this plan has been executed.

## What is there today

- **The offline desktop build is a separate front end.** `vite.config.js` swaps the entry to `frontend/src/desktopMain.jsx` when `SQUADLOGIC_DESKTOP_LOCAL_WORKSPACE` is set. The chain is `DesktopProfileGate` → `DesktopLocalWorkspace` → `DesktopLeaguePicker` or `DesktopLeagueSeason`. `frontend/src/components/desktop/` holds 38 files, about 9,500 lines, styled by `frontend/src/styles/desktop.css` (122 lines).
- **Its navigation is a row of buttons.** `DesktopLeagueSeason.jsx` switches sections with `useState`; there is no router. The theme toggle in `desktopMain.jsx` does not persist.
- **It reuses little of the web workspace:** `ui/Button`, `ui/Modal` and a few teaming components. It does not use `SideNav`, `TopBar`, `Page`, `PageHeader`, `ThemeContext`, `ToastHost`, `Tabs` or `Badge`.
- **The web pages cannot run offline as they are.** 23 pages and 36 hooks import `lib/supabaseClient.js` directly. The desktop has its own data layer (`lib/local*.js`, `lib/desktop*.js`, through `lib/desktopNative.js` to Rust commands). No shared adapter exists.
- **Team sizing help exists and the desktop does not call it.** `packages/core/src/rosterSizing.js` has `assessTeamCount` (recommended team count, fit range, smallest and largest team, warnings), `parsePlayableCount` and `calculateMaxRosterSize` (twice the on-field count, minus two). The hosted `TeamingConfiguration.jsx` shows "Recommended: N teams"; the max-roster functions are called only by tests. The desktop defaults the team count to 2 (`DesktopRosterEditor.jsx`).
- **Balance is shown only on the hosted side:** `BalanceBoard.jsx` over `teamBalanceMetrics` in `balanceSignals.js`, and `TeamSizeOutcomeList`. The desktop shows a player count per team.
- **An unplaced player is listed with a reason and no action.** `prepareLocalTeams` in `lib/localLeagueTeaming.js` returns `unplaced` with reason codes; `PlacementReviewList` renders them. A player with no division is filtered out before generation and appears nowhere.
- **Eligibility** is `min_age`, `max_age`, `gender_policy` and a birthdate range on `local_divisions`, edited in `DesktopSeasonSettings.jsx` and judged by `applyPlayUpEligibility` in `packages/core/src/playUp.js`. With no `gender_policy`, gender is parsed from the division name. The only per-player exception is the play-up flag.
- **A division cannot be renamed** anywhere: no desktop action, no hosted function. Desktop tables reference a division by id. The name is used by re-import (which creates a missing name), generated team names, the gender parse, season rollover and schedule file import. The hosted `admin_upsert_division_settings` finds a division by name.
- **Local roster limits** are JSON on `local_divisions.roster_limits` (`minRosterSize`, `maxRosterSize`, `targetTeamSize`; Rust `division_rules.rs`, `deny_unknown_fields`). There is no play format locally; hosted has `divisions.play_format`.
- **Imports.** `DesktopRegistrationImport.jsx` and `DesktopPeopleImport.jsx` use a bare file input; the second has no help text. `DesktopLeagueFiles.jsx` (export and update from a league file) is always on screen rather than a section. The web drop area lives inside `components/ImportPanel.jsx` and is not a reusable component.
- **Fields have no file import on the desktop.** They are entered by hand in `DesktopFacilities.jsx`. The local model is `local_locations` (with `lighting_available`), `local_fields` (surface, size, `supports_halves`, active, priority), `local_practice_slots` and `local_game_slots` (`src-tauri/src/local_domain/facilities.sql`, `facilities.rs`). No goal or equipment value was found in the local field record. The hosted import has `fields` and `field_availability` types in `ImportPanel.jsx`, and `utils/telemetryUtils.js` already maps `lights` and `goal_equipment` headers. Neither side offers a sample file.
- **Accessibility.** `eslint-plugin-jsx-a11y` covers the desktop code. No axe scan does: the Playwright accessibility feature has no desktop scenario and none of the `tests/desktop*.test.jsx` files use axe.

## Approach

Put the desktop screens inside the web workspace's shell and rebuild each one from the web's components, tokens and classes (AGENTS.md sections 6 and 9, `docs/ui/`). The local data layer and every Rust command stay as they are unless an item says otherwise. Web pages are not ported to local data. Where a hosted component already takes its data as props, the desktop reuses it rather than copying it.

## Decisions

Owner, 2026-11-30:

1. An unplaced player who is outside a division's age range is fixed first by widening the range in place (D4). The per-player exception (D7) follows.
2. A division rename syncs to the hosted side (D6 includes a hosted migration).
3. The team-size warning shows at a difference of two or more players between the largest and smallest team.
4. No global search bar on the desktop in this round.
5. Added by the owner the same day: a field import with a sample template is in scope (D10).

Standing rule that applies: AGENTS.md rule 14. D5, D6, D7 and D10 change persistence, teaming rules or import matching. Each needs the owner's go-ahead on its design before its build starts, even though this plan is approved.

## Progress

| Item | What | Class | Status | Pull request | Date |
| ---- | ---- | ----- | ------ | ------------ | ---- |
| D0 | This plan and the C18 row | docs | done | #807 | 2026-11-30 |
| D1 | Shell: sidebar, top bar, routes, theme | (a) | Shell merged. Theme repair verified on this PC. CI and merge pending. | #808, #809; this change | 2026-12-05 |
| D2 | Import, export and league file screens | (a) | Windows import, relaunch, report controls and league file dialog verified. CI pending. | | 2026-12-05 |
| D3 | Team sizing: summary, recommendation, balance, warnings | (a) | Verified in the installed offline workspace. CI pending. | | 2026-12-05 |
| D4 | Actions on unplaced players | (a) | Age and capacity actions and existing-player division assignment merged. | #816, #818 | 2026-12-05 |
| D5 | Play format and the max-roster guideline | (c), rule 14 | Offline save and restart verified, review pending. | | 2026-12-05 |
| D6 | Rename a division | (c), rule 14 | Installed rename, registration choice and restart validated. Hosted windowed rename and rollover tested locally. | #821 | 2026-12-06 |
| D7 | Include one player despite the age range | (c), rule 14 | Validated with a populated season, an independent encrypted profile and an installed restart. | | 2026-12-06 |
| D8 | Home | (a) | Validated on the installed desktop with the saved league and copied roster. | | 2026-12-06 |
| D9 | Accessibility scans, installer, installed check | (a) | Complete. All 13 routes passed in both themes. The private installer passed Windows CI. The in-place upgrade and official live sign-in passed on the regular pilot. | #824 · [Windows CI run 47699649075](https://github.com/JoelA510/SquadLogic/actions/runs/47699649075) | 2026-12-06 |
| D10 | Field and availability import with a sample template | (c), rule 14 | Verified in the installed app and both hosted import views. PR in review. | #819 | 2026-12-05 |

Order is D1, then D2 to D4 in any order, then D10 and D5 to D7, then D8 and D9. D2 to D8 and D10 each depend on D1, and D10 uses D2's file picker. D9 is last. At most two open at once and at most one holding a migration.

## Items

### D1. Shell

Tasks:

- Add a route per section inside the desktop entry (a memory or hash router; the build has no server) and render the sections inside `DashboardLayout`'s chrome: `SideNav` fed by a desktop navigation list beside `constants/navigation.js`, `TopBar` with the league and season pickers and the theme toggle, `Page` and `PageHeader` on every section.
- Sidebar: **Home**; **People** (Players, Coaches and evaluations, Teams and rosters); **Scheduling** (Practices, Games, Fields and availability); **Data** (Import, Reports and exports, League file); **Administration** (Organization sync, Local league access, Operation history, Season settings).
- Use `ThemeContext` so the theme persists; remove the footer toggle. Move Organization connections, Profile settings and Lock profile into the top bar's account menu. Mount `ToastHost`.
- Move each existing section's content in unchanged. Restyling the content is D2 to D4.
- Delete what `desktop.css` no longer needs.

Tests: the existing `tests/desktop*.test.jsx` pass with updated queries; a new test walks every sidebar entry by keyboard and asserts `aria-current`; an axe scan of the shell in both themes.
Done means: every former tab is reachable from the sidebar, the theme survives a restart, and no hosted request is made (the installed smoke's `isolatedLeagueRequests` stays 0).
Stop if: `SideNav` or `TopBar` cannot be used without importing the Supabase client. Then extract the presentational part first, as its own change.

### D2. Import, export and league file

Tasks:

- Extract the drop area from `ImportPanel.jsx` into `components/ui/` (a visible button, a drop target, accepted formats, keyboard and screen-reader support) and use it in the web import and in every desktop file choice: registrations, coaches and evaluations, schedule file, league file.
- Give every import the same three steps (choose file, review changes, apply) with text saying what the file is, which formats are accepted, and that nothing changes until it is confirmed. Add the missing help text to the coach and evaluation import.
- One **Import** page listing each import with its purpose. **Reports and exports** as cards that say what each file contains and who it is for.
- **League file** as its own page, described as a backup or a way to move a league to another PC, with the passphrase explained. Rename "Update from league file" to wording that says it merges a file into this league; the owner picks the words in review.

Tests: the existing import and archive tests pass; a test for the new component (keyboard, drop, rejected type); axe scans of the three pages.
Done means: no bare file input remains in the desktop build.

### D3. Team sizing

Tasks:

- A division summary on Teams and rosters: players, eligible players, players per team (smallest and largest) at the chosen team count, from `assessTeamCount`. It updates as the team count or roster limits change, before anything is saved.
- "Recommended: N teams" with "Use N", replacing the default of 2. Reuse `TeamingConfiguration`'s presentation where it takes props.
- A table of all divisions: players, recommended teams, saved teams, players per team, status.
- After generation, the balance board (`BalanceBoard`, `TeamSizeOutcomeList`) and warnings: largest minus smallest team is two or more; a team over the maximum or under the minimum; rating or experience spread, using the hosted thresholds.

Tests: unit tests for the summary's numbers against `assessTeamCount`; a component test that changing the team count changes the summary without saving; a warning test per condition.
Done means: an administrator sees the recommended count and per-team size before generating, and every warning names the division and the numbers.

### D4. Actions on unplaced players

Tasks:

- List players with no division beside the unplaced ones (today they are dropped silently), with "Assign a division".
- Per reason, an action in the row: outside the age range, "Widen <division> to include age N (K players)", which saves the division's range through the existing settings action; not enough room, "Add a team" or "Raise the maximum to N".
- Each action shows what will change and regenerates the preview. Nothing is saved to rosters until the administrator saves teams.

Tests: one per action, including that widening a range affects exactly the players named.
Done means: the case of players younger than a division's minimum is resolved without leaving Teams and rosters. No schema change.

### D5. Play format and the max-roster guideline (rule 14)

The owner approved an optional play format. Store it with the division’s roster limits in its encrypted league and portable files. Keep explicit hosted formats even when the organization has never set numeric roster limits. For an older league, show a suggestion from the oldest eligible age using the existing demo season’s age bands. An administrator can change the format or return to the age suggestion. Use the existing roster formula and allow an administrator to exceed its guideline.

Tasks: add a play format per division locally (extend the roster-limits JSON or add a column; decide in the design note), carry it through archive and transfer validation (`validate_portable_limits`) and organization sync to hosted `play_format`; derive defaults by age with `deriveDivisionRosterConfigs`; show the guideline beside the maximum and warn when the maximum exceeds it.
Tests: Rust tests for old and new shapes (an archive written before this change still opens); sync round trip; the warning.
Done means: a league file from the previous build opens, and the guideline shows for every division with a format.

### D6. Rename a division (rule 14)

The owner approved renaming the saved division in place. Preserve its imported labels and use its ID for roster and fixture references. Ask the administrator to choose a division when the file and saved gender policy disagree or more than one eligible division claims an alias. Show proposed generated-team name changes separately. A renamed division carries its aliases into the next season and into an encrypted copy.

Tasks: a local rename action; a dialog that also sets boys, girls or coed explicitly; remember the label the division was imported under so re-import maps to it instead of recreating it (local migration); offer to rename generated team names; a hosted function and migration so sync carries a rename instead of creating a second division. Find out first why a mixed-gender age group can land in one gendered division at import (`localLeagueRegistrations.js`), using a synthetic file, and fix the cause if it is a defect.
Tests: rename then re-import; rename then sync both ways; rollover; schedule file import; pgTAP for the hosted function with its revert and smoke scripts.
Done means: a renamed division keeps its players, teams and games locally and on the hosted side, and re-import does not bring the old name back.

### D7. Include one player despite the age range (rule 14)

Tasks: a per-player exception stored locally and on the hosted side, honoured by `applyPlayUpEligibility`, shown wherever the player is listed, removable; an "Include in <division>" action in the D4 list.
Tests: core tests for the exception; local and hosted persistence; sync; regeneration keeps the player placed.
Done means: an included player stays placed across regeneration and sync, and the exception is visible and reversible.

### D8. Home

Tasks: cards (players, teams, practice slots, games scheduled), the setup checklist (`components/setup/SetupChecklist.jsx` fed from local data), a needs-attention list (unplaced players, warnings from D3) and recent activity from the operation history.
Done means: Home answers "what is left to do" without a hosted request.

### D9. Accessibility, installer, installed check

Tasks: an axe scan for every desktop route in both themes, wired so a new route without a scan fails (as `tests/accessibilityRoutes.test.js` does for the web); keyboard pass; rebuild the private installer; run the installed lifecycle and the retained-data upgrade check.
Done means: scans green, the installer hash and installed receipt recorded in the completion plan, and the pilot upgraded with its data intact after the owner's go-ahead.

### D10. Field and availability import with a sample template (rule 14)

One file describes every venue and field and when each can be used, so an administrator does not type them in one by one.

The owner approved storing equipment with the field. A field from an older file has unspecified equipment until an administrator selects a value. The native backup picker continues to open encrypted league files. CSV and Excel share the same downloadable sample and weekly review on desktop and hosted deployments. An administrator can exclude a refused row and review the remaining rows again. The confirmation covers exactly the changes reviewed. It checks the current league version and any bookings or lighting requests made since preview.
The CSV and Excel examples are packaged with the application. The desktop saves the chosen format through the Windows picker. The hosted page serves the same files. For an existing shared league, new grounds, field sections, availability and creation history travel together. The receiving database compares the actual result to the reviewed portable identities and keeps the existing register intact when it cannot reproduce the new records. Later edits preserve bookings, dated changes and lighting. Changing a field between full and half use keeps its section identities. Keeping an organization’s edit also keeps the declined change out of its history.


Tasks:

- A sample template the app can save to disk without a network, as CSV and as an Excel workbook, with a few synthetic rows and a short guide to each column. Offer the same file from the hosted field import.
- One row per field per day of the week. Columns: venue, field, day, start time, end time, use (practice, game or both), venue has lights, equipment (game equipment or practice only), surface, size, whether the field can be split into halves, and an optional division.
- A row whose equipment is practice only never produces a game slot, whatever its use column says, and the review says so.
- Import through the three steps from D2. The review shows venues, fields and slots to add, change and leave alone, and every row it cannot read with the reason. Re-importing the same file changes nothing.
- Read the header names the hosted import already accepts (`telemetryUtils.js`) so one file works on both sides. Verify that against the hosted `fields` and `field_availability` imports before promising it in the guide.
- Design note first, for the owner: where equipment is stored locally (no such value exists today, so this is a local persistence change and must travel through the league file and organization sync), and how the import treats a slot that already has a booked practice, a dated change or a lighting arrangement. The existing rules refuse to disturb those; the import must too.

Tests: the template itself imports cleanly and round-trips; a test per column and per refusal; times that cross midnight or end before they start are refused; Rust tests that booked slots are preserved; a league file from the previous build still opens.
Done means: from an empty league, saving the template, filling it in and importing it yields the venues, fields, and practice and game slots it describes, with lights and equipment recorded, and nothing a file says can remove a booked practice or a scheduled game.

## Not in this plan

- Running hosted pages against local data, or a shared local and hosted adapter.
- A global search bar on the desktop.
- Merging or splitting divisions. Rename plus an explicit gender setting covers the case that prompted this.

## Open questions

- Why a mixed-gender age group landed in one gendered division in an owner test. The importer should split by each player's gender unless the file names the division. To be answered in D6 with a synthetic file.

## Log

- 2026-12-05. D3 on `codex/desktop-team-sizing`. Use the same eligible players and linked coaches as generation when advising a team count. Preview roster limits before save and preserve all existing teams. Show proposed team sizes and recorded rating or experience differences with the hosted balance board in read-only mode. The hosted board displays averages to one decimal place. Display differences at that precision and exclude missing observations. _Executed_: 36 tests covering sizing, generation, the shell and saved roster review. _Fully validated on this PC_: 51 registrations, including one waitlisted player, produced 50 eligible players and a recommendation of five teams. Selecting four predicted 12–13 players per team. Restoring five, generating, and saving produced five distinct team IDs. Reopening the same league in a new process preserved all five. Both launches recorded zero external requests.

- 2026-12-05. D2 on `codex/desktop-import-screens`. Moved player registration into Import. Coach and schedule imports also remain available beside their directories and schedules. The shared file chooser supports keyboard selection and dropping CSV or Excel files. Encrypted league files use the Windows picker so the native process opens only the file the operator selects. The league file screen explains backup, transfer, passphrase and merge. Reports identify the recipient and contents. _Executed_: import, archive, report and navigation tests, including axe checks on the three routes. _Fully validated on this PC_: opened the Windows picker by keyboard, imported one synthetic player, exited, reopened the same league, and selected the same file. The review showed one unchanged and disabled Apply. Both processes opened the report controls and encrypted merge dialog with zero outbound requests observed. The full suite also identified the two hosted pipeline registries that must classify this desktop chooser. CI pending.

- 2026-12-05. _Fully validated on the previous Windows build_: every sidebar section opened offline, but reopening the same league after quitting reset its theme. The offline WebView uses private browsing. Store the light/dark choice for the Windows account so it is also available before profile selection. _Fully validated on the repaired Windows QA installation_: the same saved league reopened with its chosen theme after a process exit. All 11 sidebar routes opened during both launches, with zero external requests observed. The installed CI smoke now changes the theme with the keyboard and checks it in the next process. Branch: `codex/fix-offline-theme`.

- 2026-11-30. Plan drawn up from a read of `c4dd1bf4` and approved by the owner. Nothing built. Next: D1.
- 2026-11-30. Owner added the field import (D10) before any build started.
- 2026-11-30. D1 met its stop condition on the first read: `SideNav` and `TopBar` import the hosted organization and sign-in contexts. Extracted `SideNavView` and `TopBarView` (`frontend/src/components/chrome/`), which take everything as props; `SideNav` and `TopBar` are now thin hosted wrappers with the same output. _Executed_: `tests/chrome.test.jsx` (17, unchanged) and the new `tests/chromeViews.test.jsx` (7) pass, and the local gates. Not done: nothing on the desktop uses the views yet. Next: the desktop shell on a new branch from `main`. Watch for: the installed-app scripts under `scripts/desktop/installed-*.mjs` click the current navigation by button name, so the shell change must update them in the same pull request; they run only in Windows CI.
- 2026-11-30. D1, second part: the desktop shell. `DesktopLocalWorkspace` renders `TopBarView` and an in-memory router; `DesktopLeagueSeason` renders `SideNavView` from `constants/desktopNavigation.js` and one page whose heading follows the route. Section contents are unchanged. Decisions made while building: "Registration and teams" stays one section until D2 moves the registration import to an Import page; there is no Home entry until D8, so a league opens on Registration and teams; Organization sync and Local league access are sections holding the button that opens their existing dialog; the league name is no longer a heading (it is in the top bar and the page header, carrying `data-league-id`). _Executed_: 132 desktop unit tests, the new `tests/desktopShell.test.jsx` (navigation, account menu, theme persistence, axe in both themes) and the local gates. The full run passed 10542 of 10543 tests; the one failure was a focus assertion in `tests/desktopTerminalOperations.test.jsx`, which renders a component this change does not touch, failed the same way once before this work began, and passed three times alone on this tree. It is a flaky test and is not fixed here. **Not run**: the installed-build scripts (`scripts/desktop/installed-*.mjs`, now going through `installed-shell.mjs`) run only in the Windows pilot workflow; the next pilot build is their first run and D1 is not done until it passes. Private QA scripts outside the repository that drive the installed app by the old button names also need the same update before D9. Next: D2.
- 2026-11-30. Handoff: Claude Code stops after D1 (#808 merged, #809 in review); Codex continues from D2. Added "Handoff, 2026-11-30" above, covering the open installed-build check, the two merge rules, who reviews class (c) items, the flaky focus test and the owner go-ahead items. _Read_ only; nothing executed for this note.
- 2026-11-30. Handoff section updated with the owner's decisions of the same day: the standing merge rule applies, by squash (the repository now allows squash merges only), and the class (c) adversarial review is `$review-change` in a fresh session. _Read_ only.

- 2026-12-05. D4. **Fully validated on Windows:** the placement review named both players affected by widening the age band. Cancel kept the old range. Saving the range produced a new proposal. Adding a team changed only that proposal. Raising the maximum and then saving the roster put all four eligible players on the original saved team. After a full exit and relaunch the same league and team IDs reopened, all four players were present, and the registration without a division was still listed. The installed run observed zero external requests. **Executed:** five component cases failed on the previous editor and passed after the repair, including refusal to present a draft after a concurrent revision. The Windows lifecycle check exercises the age action before saving the roster. Assigning a division to a registration without an external ID still needs a stable-ID write. A corrected reimport was verified to propose a duplicate and was canceled.

- 2026-12-05. D4 division assignment design approved. Select the existing player by its saved ID and choose an existing division in the same editable season. Record the change with the player, retain it in encrypted backups, and review it alongside the player when syncing an organization. A concurrent assignment stays visible for review. The installer uses the Windows picker for encrypted backups. D5, D6, D7 and D10 received design approval.

- D6 review. Renaming an imported U-number division keeps its effective age band even when the new name contains no age. Conflicting archive renames retain both copies’ former import names. Hosted game and practice imports read these aliases. An explicit registration label takes priority over an age-derived label, and competing coed and gender-specific matches need review.

- D7 implementation follows the approved player-specific design. The Teams review can grant or remove the exception. The player record in a shared organization exposes the same setting to administrators. Older files and players begin without an exception. Eligible age and play-up classification remain visible. A saved team keeps its players when a grant is removed. Windows restart, independent encrypted copy and shared review use synthetic players.

- 2026-12-06. D6. _Executed_: with a registered player and a birthdate window, the organization accepted a rename that made the same two implicit age bounds explicit. The window and import revision stayed unchanged. A real band change was refused. The same tests retained the division and roster through rollover and a second organization. _Fully validated on Windows_: the registration preview asked for a destination when coed and boys-only divisions qualified. Cancel preserved the roster and the choice was offered again after restart.

- 2026-12-06. D7. _Fully validated on Windows_. The installed workspace granted and removed the exception for one player. The saved team and player IDs survived restart. The database suite exercised 23 grant, removal, transfer and conflict checks.

- 2026-12-06. D8. _Fully validated on Windows_. Home opened on the selected season after restart. Its Teams link reopened the retained roster, including the roster in a separate encrypted copy.

- 2026-12-06. D9. _Fully validated on Windows_. The installed app passed the keyboard and accessibility checks on 13 routes in both themes. Canceled imports and independent copies retained their rosters across restart. The private CI delivery and in-place upgrade are recorded after merge.

- 2026-12-06. D9. _Fully validated_. The installer from [Windows CI run 47699649075](https://github.com/JoelA510/SquadLogic/actions/runs/47699649075) upgraded the regular pilot to build `1.2.0 (d2fd29dc)`. The retained league reopened with both team IDs, all 24 player assignments and the roster locks intact. Official live sign-in returned from an existing Edge session. Only the original profile could reuse the remembered sign-in after restart. Forget sign-in removed the connection, and a session-only sign-in ended on exit.
