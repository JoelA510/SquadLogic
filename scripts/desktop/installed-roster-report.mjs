import assert from 'node:assert/strict';
import { createHash, randomUUID } from 'node:crypto';
import { appendFile, readFile } from 'node:fs/promises';
import path from 'node:path';
import { expect } from '@playwright/test';
import Papa from 'papaparse';
import { selectLeagueFile } from './installed-league-archive.mjs';
import { openSection } from './installed-shell.mjs';

export async function checkRosterExport(page, appPid, directory, leagueName, teams, players) {
  const button = (name) => page.getByRole('button', { name, exact: true });
  await openSection(page, 'Reports and exports');
  await expect(page.getByRole('heading', { name: 'Season reports' })).toBeVisible();
  const reportType = page.getByRole('combobox', { name: 'Report', exact: true });
  await expect(reportType).toBeVisible();
  await reportType.selectOption({ label: 'Team rosters' });
  await button('Prepare report').click();
  await expect(
    page.getByRole('status').filter({ hasText: players.length + ' report rows' })
  ).toBeVisible();
  const filename = 'Verified roster ' + randomUUID() + '.csv';
  const file = path.join(directory, filename);
  await selectLeagueFile(
    button('Save CSV file'),
    appPid,
    'SaveReport',
    file,
    'SquadLogic ' + leagueName + ' - Fall 2026 - Team rosters.csv'
  );
  const notice = page.getByRole('status').filter({ hasText: 'Saved ' + filename });
  await expect(notice).toBeVisible();
  const bytes = await readFile(file);
  const digest = createHash('sha256').update(bytes).digest('hex');
  await expect(notice).toContainText(digest);
  const report = Papa.parse(bytes.toString('utf8'), { header: true, skipEmptyLines: true });
  assert.deepEqual(report.errors, []);
  assert.deepEqual(report.meta.fields, [
    'Division',
    'Team',
    'Given name',
    'Family name',
    'Roster status',
  ]);
  const expected = teams.flatMap((team) =>
    team.players.map(({ source }) => {
      const player = players.find((item) => item.source === source);
      assert.ok(player, 'The saved roster contains an unexpected registration.');
      return ['U10', team.name, player.first, player.last, team.locked ? 'Locked' : 'Assigned'];
    })
  );
  const actual = report.data.map((row) => report.meta.fields.map((field) => row[field]));
  // Check membership and lock state against the registrations and the two saved teams.
  assert.deepEqual(actual.sort(), expected.sort());
  await appendFile(path.join(directory, 'roster-exports.txt'), `${digest}\t${filename}\n`, 'utf8');
}
