import fs from 'node:fs';
import { createBdd } from 'playwright-bdd';
import { waitForMockClient } from './mockReady.js';
import { MOCK_ORG_ID, MOCK_SEASON_ID } from '../../../frontend/src/lib/mockSeedIds.js';
import { expect, type Locator, type Page } from '@playwright/test';
import { readXlsx } from '../../helpers/readXlsx.js';
import { parseIcs } from '../../helpers/parseIcs.js';
import {
  TEAM_SCHEDULE_COLUMNS,
  TEAM_SCHEDULE_HEADERS as H,
} from '../../../packages/core/src/teamScheduleExport.js';
import { SCHEDULE_EXPORT_COLUMNS } from '../../../packages/core/src/outputGeneration.js';

/**
 * The schedule downloads (plan docs/changes/2026-10-22-admin-focus.md, R7).
 * Each download is caught with Playwright's `download` event and read from
 * disk: the files are checked, not the page. Seeding is `admin_navigation.ts`'s
 * "Team A has an upcoming game and a weekly practice" (a saved game at home to
 * Team B, 10:00 to 11:00, and four Thursday practices at 17:30).
 */

const { Given, When, Then } = createBdd();

/** The last file of each kind, by suggested name. CI runs one worker. */
const files = new Map<string, Buffer>();
let lastCsvRows: string[][] = [];

async function download(page: Page, scope: Locator, button: string) {
  const control = scope.getByRole('button', { name: button, exact: true });
  await expect(control).toBeVisible({ timeout: 20_000 });
  const [file] = await Promise.all([page.waitForEvent('download'), control.click()]);
  const path = await file.path();
  files.set(file.suggestedFilename(), fs.readFileSync(path));
}

const fileNamed = (name: string) => {
  const bytes = files.get(name);
  if (!bytes) throw new Error(`no download named ${name}; got ${[...files.keys()].join(', ')}`);
  return bytes;
};

/** RFC 4180, enough for the export: quoted cells, doubled quotes, commas inside. */
function parseCsv(text: string): string[][] {
  const rows: string[][] = [];
  let row: string[] = [];
  let cell = '';
  let quoted = false;
  for (let i = 0; i < text.length; i += 1) {
    const ch = text[i];
    if (quoted) {
      if (ch === '"' && text[i + 1] === '"') {
        cell += '"';
        i += 1;
      } else if (ch === '"') quoted = false;
      else cell += ch;
    } else if (ch === '"') quoted = true;
    else if (ch === ',') {
      row.push(cell);
      cell = '';
    } else if (ch === '\n') {
      row.push(cell);
      rows.push(row);
      row = [];
      cell = '';
    } else cell += ch;
  }
  row.push(cell);
  rows.push(row);
  return rows;
}

When('I download {string} from the team page', async ({ page }, button: string) => {
  await download(page, page.getByRole('group', { name: "Download this team's schedule" }), button);
});

When('I download {string} from the generated files', async ({ page }, button: string) => {
  await download(page, page.locator('body'), button);
});

Then(
  'the CSV {string} lists the game against {string} and {int} practices',
  async ({ page: _page }, name: string, opponent: string, practices: number) => {
    const rows = parseCsv(fileNamed(name).toString('utf8'));
    expect(rows[0]).toEqual([...TEAM_SCHEDULE_COLUMNS]);
    const body = rows
      .slice(1)
      .map((cells) =>
        Object.fromEntries(TEAM_SCHEDULE_COLUMNS.map((column, i) => [column, cells[i]]))
      );
    const timedGame = body.filter(
      (r) =>
        r[H.EVENT_TYPE] === 'Game' &&
        r[H.OPPONENT] === opponent &&
        r[H.START] === '10:00' &&
        r[H.END] === '11:00' &&
        r[H.STATUS] === 'Scheduled'
    );
    expect(timedGame).toHaveLength(1);
    expect(
      body.filter(
        (r) => r[H.EVENT_TYPE] === 'Practice' && r[H.START] === '17:30' && r[H.END] === '18:30'
      )
    ).toHaveLength(practices);
    // The saved game is the team's only game: no row of a legacy table, and none without a day.
    expect(body.filter((r) => r[H.EVENT_TYPE] === 'Game')).toHaveLength(1);
    expect(body.filter((r) => r[H.REASON_CODE] === 'GAME_SLOT_MISSING')).toHaveLength(0);
    lastCsvRows = rows;
  }
);

Then('the CSV has no contact column', async () => {
  for (const column of lastCsvRows[0]) expect(column).not.toMatch(/mail|phone|contact|guardian/i);
  expect(lastCsvRows.flat().join('\n')).not.toMatch(/@[a-z0-9-]+\.[a-z]/i);
});

Then("the workbook {string} holds the CSV's rows", async ({ page: _page }, name: string) => {
  const sheet = readXlsx(new Uint8Array(fileNamed(name)));
  expect(sheet.rows).toEqual(lastCsvRows);
});

Then(
  'the calendar {string} holds the game against {string} and {int} practices of {string}',
  async ({ page: _page }, name: string, opponent: string, practices: number, team: string) => {
    const { calendar, events } = parseIcs(fileNamed(name).toString('utf8'));
    expect(calendar['X-WR-CALNAME']).toBe(`${team} Schedule`);
    expect(calendar['X-WR-TIMEZONE']).toBe('America/Los_Angeles');
    const summaries = events.map((e) => e.SUMMARY.value);
    expect(summaries.filter((s) => s === `Game: ${team} vs ${opponent}`)).toHaveLength(1);
    expect(summaries.filter((s) => s === `Practice - ${team}`)).toHaveLength(practices);
    // Every event has its time: the description counts nothing as unconfirmed.
    expect(String(calendar['X-WR-CALDESC'] ?? '')).not.toMatch(/no confirmed time/);
  }
);

Then(
  "the workbook {string} has the master schedule's columns",
  async ({ page: _page }, name: string) => {
    const sheet = readXlsx(new Uint8Array(fileNamed(name)));
    expect(sheet.rows[0]).toEqual([...SCHEDULE_EXPORT_COLUMNS]);
  }
);

/**
 * The TIME TBD list as the writers leave it (migration 20261108020000): the mock persists no
 * schedule through the SQL, so the rows `get_schedule_tbd` reads are seeded here, as the real-backend
 * project's writers would leave them. Team A (t1) is two practices short; the game t2 v t1 is not placed.
 */
Given(
  'Team A is short of {int} practices and its game against {string} could not be placed',
  async ({ page }, missing: number, _opponent: string) => {
    if (page.url() === 'about:blank') await page.goto('/');
    await waitForMockClient(page);
    await page.evaluate(
      ({ orgId, seasonId, missing }) => {
        const db = JSON.parse(
          sessionStorage.getItem('__MOCK_DB__') || JSON.stringify(window.__MOCK_DB__ || {})
        );
        const org = localStorage.getItem('squadlogic_active_org') || orgId;
        db.schedule_tbd = [
          {
            id: 'tbd-e2e-practice',
            organization_id: org,
            season_settings_id: seasonId,
            kind: 'practice',
            division_id: 'u8-div-id',
            team_id: 't1',
            missing_count: missing,
            reason: 'no-slot-available',
          },
          {
            id: 'tbd-e2e-game',
            organization_id: org,
            season_settings_id: seasonId,
            kind: 'game',
            division_id: 'u8-div-id',
            home_team_id: 't2',
            away_team_id: 't1',
            week_index: 3,
            reason: 'coach-scheduling-conflict',
          },
        ];
        window.__saveMockDB__(db);
      },
      { orgId: MOCK_ORG_ID, seasonId: MOCK_SEASON_ID, missing }
    );
  }
);

Given('Team A has a home game imported with a date and no kickoff', async ({ page }) => {
  await page.evaluate(
    ({ orgId, seasonId }) => {
      const db = JSON.parse(sessionStorage.getItem('__MOCK_DB__') || '{}');
      db.schedule_tbd.push({
        id: 'tbd-e2e-import',
        organization_id: localStorage.getItem('squadlogic_active_org') || orgId,
        season_settings_id: seasonId,
        kind: 'game',
        division_id: 'u8-div-id',
        home_team_id: 't1',
        away_team_id: 't2',
        game_date: '2026-12-12',
        reason: 'imported-without-time',
      });
      window.__saveMockDB__(db);
    },
    { orgId: MOCK_ORG_ID, seasonId: MOCK_SEASON_ID }
  );
});

Then(
  'the team CSV {string} includes both unplaced games against {string}',
  async ({ page: _page }, name: string, opponent: string) => {
    lastCsvRows = parseCsv(fileNamed(name).toString('utf8'));
    const games = lastCsvRows
      .slice(1)
      .map((cells) =>
        Object.fromEntries(TEAM_SCHEDULE_COLUMNS.map((column, i) => [column, cells[i]]))
      )
      .filter((r) => r[H.EVENT_TYPE] === 'Game');
    expect(games).toHaveLength(3);
    expect(games).toContainEqual(
      expect.objectContaining({
        Opponent: opponent,
        [H.HOME_AWAY]: 'Home',
        Date: '2026-12-12',
        Start: '',
        End: '',
        Status: 'TIME TBD',
        'Reason Code': 'imported-without-time',
      })
    );
    expect(games).toContainEqual(
      expect.objectContaining({
        Opponent: opponent,
        [H.HOME_AWAY]: 'Away',
        Date: '',
        Start: '',
        End: '',
        Status: 'Date and time TBD',
        'Reason Code': 'coach-scheduling-conflict',
      })
    );
  }
);

Then(
  'the calendar {string} places only the dated unplaced game',
  async ({ page: _page }, name: string) => {
    const { calendar, events } = parseIcs(fileNamed(name).toString('utf8'));
    expect(calendar['X-WR-CALDESC']).toContain('2 of 7 events have no confirmed time');
    expect(calendar['X-WR-CALDESC']).toContain('except 1 with no known day');
    const tentative = events.filter((e) => e.STATUS?.value === 'TENTATIVE');
    expect(tentative).toHaveLength(1);
    expect(tentative[0]).toMatchObject({
      DTSTART: { params: { VALUE: 'DATE' }, value: '20261212' },
      SUMMARY: { value: 'TIME TBD - Game: Team A vs Team B' },
    });
  }
);

Then(
  'the page lists {int} practices of {string} and the game against {string} as not scheduled yet',
  async ({ page }, missing: number, team: string, opponent: string) => {
    const list = page.getByTestId('schedule-tbd-list').first();
    await expect(list).toBeVisible();
    const rows = list.getByTestId('schedule-tbd-row');
    await expect(rows).toHaveCount(2);
    await expect(
      rows.filter({ hasText: `${team} (U8 Coed): ${missing} practices not scheduled` })
    ).toHaveCount(1);
    await expect(rows.filter({ hasText: `${opponent} v ${team}, week 3` })).toHaveCount(1);
  }
);

Then(
  'the master CSV {string} has {int} TIME TBD practices of {string} and the TIME TBD game with {string} at home to {string}',
  async (
    { page: _page },
    name: string,
    missing: number,
    team: string,
    home: string,
    away: string
  ) => {
    const rows = parseCsv(fileNamed(name).toString('utf8'));
    expect(rows[0]).toEqual([...SCHEDULE_EXPORT_COLUMNS]);
    const body = rows
      .slice(1)
      .filter((cells) => cells.length === SCHEDULE_EXPORT_COLUMNS.length)
      .map((cells) =>
        Object.fromEntries(SCHEDULE_EXPORT_COLUMNS.map((column, i) => [column, cells[i]]))
      );
    const tbd = body.filter((r) => r.Start === 'TIME TBD');
    for (const r of tbd) {
      expect(r.Field).toBe('LOCATION TBD');
      expect(r.End).toBe('');
      expect(r.Notes).toMatch(/not scheduled/);
    }
    const practices = tbd.filter((r) => r['Event Type'] === 'Practice' && r['Team Name'] === team);
    expect(practices).toHaveLength(missing);
    // The game: a home row and an away row, with the sides it was given (Team B at home to Team A).
    const games = tbd.filter((r) => r['Event Type'] === 'Game');
    expect(games).toHaveLength(2);
    expect(games.find((r) => r.Role === 'Home')).toMatchObject({
      'Team Name': home,
      Opponent: away,
    });
    expect(games.find((r) => r.Role === 'Away')).toMatchObject({
      'Team Name': away,
      Opponent: home,
    });
    lastCsvRows = rows;
  }
);
