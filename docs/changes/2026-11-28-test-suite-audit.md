# C13 test-suite audit

The owner accepted the hosted QA and approved this audit on November 28, 2026. The plan was merged in #770. The audit establishes the test baseline for the private Windows build. [Completion gates](2026-11-23-completion.md#gates)

## Why

Administrators depend on the same registration, roster and scheduling behavior across builds. A green run can hide an unused test, an assertion that observes too early or coverage of a feature the product retired. The audit will identify each with evidence and preserve independent checks at the layers where a regression could occur. [Product brief](../product.md) · [Testing conventions](../agents-reference.md#8-testing)

## Starting evidence

Statically reviewed on `35a17d2c`:

- The game import focus test checks the active element immediately after reaching each step. The panel moves focus in a React effect. The scored-game grid test waits for a seeded assignment to render after opening Manual Override. The two scoped-settings cases exercise the hosted row limit and have their own 30-second budgets. These observations identify candidates for measurement. [Focus test](../../tests/gameImportPanel.test.jsx) · [Grid test](../../tests/gameGridScoredGuards.test.jsx) · [Pagination tests](../../tests/scopedSettingsSection.test.jsx)
- The permits scenario for a removed coach role checks that a stale membership is sent home. The coach schedule report tests an administrator’s current workflow. Both have product contracts. The standalone Playwright example opens the Playwright documentation. The two configured browser projects collect generated BDD specs. [Permits scenario](../../tests/e2e/features/permits_page.feature) · [Report tests](../../tests/reportsCoachSchedule.test.js) · [Browser configuration](../../playwright.config.ts)
- The coverage command excludes the performance benchmark and CI runs it separately. Vitest excludes the browser suites. Each runner needs its own inventory and result. [Commands](../../package.json) · [Vitest configuration](../../vitest.config.js)

## Design and tasks

1. **Inventory the suites.** Enumerate tracked candidates independently of each runner and reconcile them with Vitest collection, the benchmark, both Playwright projects, Deno and pgTAP. Record counts, intentional exclusions and orphaned sources. Search for the removed coach login, family and registration flows and retired flags. Trace each candidate to its current product contract or removal decision. For any proposed deletion, identify the assertion, its runner and any remaining coverage for that contract. Verify which jobs collect the Playwright example before considering removal.
2. **Check the named timing cases.** Run the three suites together on unchanged main and repeat the focused assertions. Record the exact command, result and elapsed time. In the focus test, check keyboard focus after both mapping and preview have finished. In the scored grid, compare the refusal with the control that moves an unscored game into the same cell. In the 1,001-division cases, check the last seeded identity, its setting and the expected population. Retain the pagination boundary. Record unreproduced failures as such. Change a timeout only where measurements and the observed readiness condition justify it.
3. **Repair proven problems.** Make test-only changes in a separate PR. Give each deletion or revision a named disposition and reason. Prove a revised check fails when its production behavior is deliberately removed in a disposable checkout, then passes on the restored source. Suitable controls include suppressing heading focus, omitting the scored-move guard or truncating a read to the first page. Preserve tests of current administrative coach workflows and protections for stale roles. Record possible product defects separately for review.
4. **Verify and report.** Reconcile collection counts before and after, run the changed cases, and record the full repository gates and required CI results on the reviewed head. Record findings, retained cases, removals and any unverified items here. Close C13 in the completion plan on the strength of those results. The owner’s O1 result and formal desktop approval remain separate entries in that plan.

## Risks and rollback

The main risk is deleting a regression guard because it mentions a retired feature. Trace both its input and its expected outcome before removing it. Several suites may exercise one operation legitimately through different boundaries. Preserve their distinct failure conditions. Use synthetic data and the existing thresholds, runner isolation and retry settings throughout. The proposed changes affect tests and documentation. Reverting a test change restores the earlier assertion without touching league data.

## Done when

The report accounts for the runner inventory, gives a disposition for every flagged candidate, records evidence for all three timing suites and lists the verification run for each change. Every repaired assertion has a failing control and the final gates are green. The audit follows the repository’s existing testing and privacy rules and introduces no dependency, public API or migration.

## Results

### Runner inventory

Executed on approved base `251fc560`. Starting from `git ls-tree -r --name-only HEAD`, the inventory counted tracked test sources, Gherkin scenarios and example rows, and SQL files. Vitest's file list and both generated Playwright project lists matched their tracked contracts file by file. Inspection of other tracked JavaScript and TypeScript found no additional test declarations. CI receipts for the base cover identical runner inputs. PR head `77f1a3e9` and main `35a17d2c` had identical trees, and only two documents changed between that main and the approved base.

| Runner                         | Reconciled sources                                                    | Cases exercised in baseline CI                                                                        |
| ------------------------------ | --------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------- |
| Vitest coverage                | 612 files                                                             | 10,231 tests on Linux. Two Unix executable stubs in `checkAudit.test.js` skip on Windows.             |
| Vitest performance             | One file, intentionally run outside coverage                          | One 1,500-player benchmark                                                                            |
| Playwright mock                | 52 features, 224 plain scenarios and 38 example rows in four outlines | 262                                                                                                   |
| Playwright with local Supabase | Six features                                                          | Seven                                                                                                 |
| Deno                           | 27 files                                                              | 304 in UTC and the same 304 in Los Angeles                                                            |
| pgTAP                          | 95 SQL files, including three helper files with one assertion each    | 3,000. Separate safeguarded game and practice import runs repeat 234 and 112 assertions respectively. |

The two browser inventories used `bddgen` followed by `playwright test --project=<project> --workers=1 --list --reporter=json`, once in mock mode (`chromium`) and once with the local backend configured (`real-backend`). The pgTAP template's `.sql.txt` suffix excludes it from execution. Of the 641 tracked JavaScript/TypeScript test files, only `tests/e2e/example.spec.ts` was uncollected. Its two assertions opened the Playwright documentation and checked its title and starter link. Removing that example leaves 640 files across coverage, performance and Deno. Executed again on the candidate, the Vitest files and every Playwright scenario name and source file matched the baseline. [Build, Vitest and mock E2E](https://github.com/JoelA510/SquadLogic/actions/runs/46129162058/job/140939440377) · [Real E2E](https://github.com/JoelA510/SquadLogic/actions/runs/46125627173/job/140919470906) · [Deno](https://github.com/JoelA510/SquadLogic/actions/runs/46125627218/job/140919471448) · [pgTAP](https://github.com/JoelA510/SquadLogic/actions/runs/46125627193/job/140919471217)

### Retired functionality

- **Coach sign-in and portal.** Keep the stale-role dashboard and permits checks, the administrator's coach schedule report and the admin team-practice scenario. They cover rejection of a retired membership, an active export, a current schedule and the absence of family controls. The practice-reader census contains a historical comment. [Dashboard](../../tests/dashboardStaleRole.test.jsx) · [Permits](../../tests/e2e/features/permits_page.feature) · [Coach report](../../tests/reportsCoachSchedule.test.js) · [Team schedule](../../tests/e2e/features/team_portal_practice_changes.feature) · [Reader census](../../tests/practiceReaderCensus.test.js)
- **Family accounts, paperwork, RSVP and team chat.** Keep the SQL removal checks and their mock counterpart. They verify the retired surfaces stay absent while the administrator's registration import remains available. [Guardian removal](../../supabase/tests/guardian_view_removed.sql) · [Registration and paperwork removal](../../supabase/tests/registration_compliance_removed.sql) · [RSVP and chat removal](../../supabase/tests/rsvp_and_team_chat_removed.sql) · [Mock checks](../../tests/mockCrudRpcs.test.js)
- **Nine retired flags.** Five test files contain a match. The registry census checks the retired keys stay absent and the live accessibility flag stays available. Divisions, feature settings and organization context cover ignored legacy values. The uppercase spelling in the audit-log fixture is arbitrary nested metadata whose preservation the assertion checks. Retain all five. [Retired key list](2026-11-23-completion.md#c6-retire-the-flags-nothing-reads-class-a-the-squadlogic-feature-guardians-skill) · [Registry](../../tests/featureFlagReferences.test.js) · [Divisions](../../tests/divisions.test.js) · [Settings](../../tests/FeatureFlagSettings.test.jsx) · [Organization context](../../tests/organizationContextSeasonDefault.test.jsx) · [Metadata](../../tests/verify_hardening.test.js)

### Timing and failing controls

Executed on WSL Ubuntu with Node 24.22.3, npm 11.19.0, UTC and two Vitest workers. From the repository root, run the command below. Append the shown name filter to repeat the eight targeted cases. The full baseline passed 81/81 in 19.07 s from Vitest's start to the last suite end. The two focused baseline runs passed 8/8 in 3.38 s and 3.33 s by the same measure. The final three suites passed 81/81 in 5.91 s wall time. These are observations on this machine.

```sh
./node_modules/.bin/vitest run tests/gameImportPanel.test.jsx tests/gameGridScoredGuards.test.jsx tests/scopedSettingsSection.test.jsx --maxWorkers=2
# Focused repeat, using the same command with this additional argument
# -t 'moves focus to the step heading|a scored game is not moved|rows read are only the pair|more than 1,000 divisions'
```

| Case                         | Failing control and disposition                                                                                                                                                                                                                                                                                                                                                                                                                                   |
| ---------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Game import focus            | Suppressing only the preview handoff left the original assertion green because the reused heading already had focus. Delaying focus by 220 ms made its immediate assertion fail. The revised test starts on the named file input or Preview button, then waits for the new step's named heading to receive focus. It failed separately when either the mapping or preview handoff was suppressed and passed with the delayed handoff.                             |
| Scored-game grid             | Restricting the move guard to published games made both scored-game refusals fail (keyboard and drag). The same-cell unscored placement control stayed green. The historical timeout did not recur on the unchanged grid. Retain its assertions and waits.                                                                                                                                                                                                        |
| Scoped settings across pages | Returning only the first page yielded 501 of 1,001 scoped rows and 1,000 of 1,004 displayed divisions. Both suites failed. Keeping every row but dropping the last chunk's setting passed the original direct-reader test. The revised assertion failed on that change and verifies the last stored row's identity and value. The UI already verifies the last division's name, setting and the entire population. Retain both paths and their existing timeouts. |

The controls ran in disposable checkouts. The audit strengthened the focus and settings tests and removed the uncollected example.

### Candidate verification

Fully validated locally with `npm run test:coverage -- --maxWorkers=2`. All 10,231 tests in 612 files passed in 687.56 s. Coverage measured 94.76% statements, 86.68% branches, 96.84% functions and 95.79% lines. The separate performance test passed for 1,500 players. Typecheck, ESLint, knip, advisor lint, the production frontend build with the CI stand-in Sentry DSN, bundle budgets and diff hygiene passed. The results PR carries the reviewed commit’s CI jobs for mock and real-backend browser execution, Deno, pgTAP and the dependency and workflow audits.
