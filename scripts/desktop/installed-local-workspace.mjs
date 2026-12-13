import { checkRouteAccessibility } from './installed-route-accessibility.mjs';
import { checkPlayerAgeException } from './installed-player-age-exception.mjs';
import { checkDivisionIdentity } from './installed-division-identity.mjs';
import { checkWeeklyFields } from './installed-weekly-fields.mjs';
import assert from 'node:assert/strict';
import { randomInt } from 'node:crypto';
import { readFile, writeFile } from 'node:fs/promises';
import { expect } from '@playwright/test';
import writeXlsxFile from 'write-excel-file/node';
import path from 'node:path';
import { checkLeagueArchive } from './installed-league-archive.mjs';
import { checkRosterExport } from './installed-roster-report.mjs';
import { accountAction, closeLeague, openLeague, openSection } from './installed-shell.mjs';

const uuid = /^[\da-f]{8}-[\da-f]{4}-[\da-f]{4}-[\da-f]{4}-[\da-f]{12}$/i;
const fixture = Array.from({ length: 24 }, (_, i) => {
  const number = String(i + 1).padStart(3, '0');
  return { source: 'OFF-' + number, first: 'Player' + number, last: 'Pilot' };
});

async function createLeague(page, name) {
  await page.getByRole('button', { name: 'Create league', exact: true }).click();
  await page.getByLabel('League name', { exact: true }).fill(name);
  await page.getByLabel('Season name', { exact: true }).fill('Fall 2026');
  await page.getByLabel('Season year', { exact: true }).fill('2026');
  await page.getByRole('button', { name: 'Save league', exact: true }).click();
  await expect(openLeague(page)).toHaveText(name);
  await expect(page.getByRole('heading', { name: 'Home', level: 1 })).toBeVisible();
  const totals = page.getByRole('region', { name: 'Season totals' });
  await expect(totals.getByRole('link', { name: 'Players 0', exact: true })).toBeVisible();
  await expect(totals.getByRole('link', { name: 'Games scheduled 0', exact: true })).toBeVisible();
  return openLeague(page).getAttribute('data-league-id');
}

async function readRoster(page) {
  const teamButtons = page.getByRole('button').and(page.locator('[data-team-id]'));
  await expect(teamButtons).toHaveCount(2);
  const result = [];
  const seen = new Set();
  for (const team of await teamButtons.all()) {
    const id = await team.getAttribute('data-team-id');
    const name = (await team.innerText()).trim();
    assert.match(id ?? '', uuid);
    await team.click();
    const roster = page.getByRole('region', { name, exact: true });
    await expect(roster.getByRole('heading', { name, exact: true })).toBeVisible();
    const members = roster.locator('[data-player-id]');
    await expect(members).toHaveCount(12);
    const players = [];
    for (const member of await members.all()) {
      const playerId = await member.getAttribute('data-player-id');
      const text = (await member.innerText()).trim();
      const player = fixture.find((row) => text.includes(row.first) && text.includes(row.last));
      assert.ok(player, 'A saved team identified a player outside the imported roster.');
      assert.match(playerId ?? '', uuid);
      assert.ok(!seen.has(player.source), 'A player appeared on two saved teams.');
      seen.add(player.source);
      players.push({ id: playerId, source: player.source });
    }
    const locked = name === 'U10 River';
    await expect(
      roster.getByText(locked ? 'Roster locked' : 'Roster editable', { exact: true })
    ).toBeVisible();
    result.push({ id, name, locked, players: players.sort((a, b) => a.id.localeCompare(b.id)) });
  }
  assert.equal(new Set(result.map((team) => team.id)).size, 2);
  assert.deepEqual(result.map((team) => team.name).sort(), ['U10 River', 'U10 Team 02']);
  assert.equal(new Set(result.flatMap((team) => team.players.map((player) => player.id))).size, 24);
  assert.deepEqual(
    [...seen].sort(),
    fixture.map((row) => row.source)
  );
  return result.sort((a, b) => a.id.localeCompare(b.id));
}

async function checkSeasonGame(page, initial) {
  const button = (name) => page.getByRole('button', { name, exact: true });
  if (initial) {
    await openSection(page, 'Season settings');
    await page.getByLabel('League time zone').fill('America/Los_Angeles');
    await page.getByLabel('First day of season').fill('2026-09-01');
    await page.getByLabel('Last day of season').fill('2026-09-30');
    await button('Save season calendar').click();
    await expect(page.getByText('Season calendar saved.', { exact: true })).toBeVisible();
    await openSection(page, 'Fields and availability');
    await button('Add venue').click();
    await page.getByLabel('Venue name').fill('Pilot Park');
    await button('Save venue').click();
    await expect(page.getByText('Venue saved.', { exact: true })).toBeVisible();
    await button('Add field').click();
    await page
      .getByRole('combobox', { name: 'Venue', exact: true })
      .selectOption({ label: 'Pilot Park' });
    await page.getByLabel('Field name').fill('East grass');
    await button('Save field').click();
    await expect(page.getByText('Field saved.', { exact: true })).toBeVisible();
    await button('Add game slot').click();
    await page
      .getByRole('combobox', { name: 'Field', exact: true })
      .selectOption({ label: 'East grass' });
    await page.getByLabel('Game date').fill('2026-09-05');
    await page.getByLabel('Week index').fill('1');
    await page.getByLabel('Start time').fill('10:00');
    await page.getByLabel('End time').fill('11:00');
    await button('Save game slot').click();
    await expect(page.getByText('Game slot saved.', { exact: true })).toBeVisible();
  }
  await openSection(page, 'Games');
  if (initial) {
    await button('Generate preview').click();
    await expect(page.getByRole('heading', { name: 'Generated preview · 1 placed' })).toBeVisible();
    await button('Save preview').click();
    await button('Apply saved preview').click();
    await button('Confirm schedule').click();
    await expect(page.getByText('Reviewed schedule applied.', { exact: true })).toBeVisible();
  }
  const game = page.getByRole('button', {
    name: /^Open fixture (U10 River vs U10 Team 02|U10 Team 02 vs U10 River) East grass · 2026-09-05 · 10:00–11:00$/,
  });
  await expect(game).toHaveCount(1);
  if (initial) {
    await game.click();
    const dialog = page.getByRole('dialog');
    await dialog.getByLabel('U10 River score', { exact: true }).fill('0');
    await dialog.getByLabel('U10 Team 02 score', { exact: true }).fill('2');
    await dialog.getByRole('button', { name: 'Save score', exact: true }).click();
    await expect(page.getByText('Game score saved.', { exact: true })).toBeVisible();
  }
  const homeFirst = (await game.getAttribute('aria-label')).startsWith('Open fixture U10 River');
  await expect(game.locator('..')).toContainText(homeFirst ? 'Score 0–2' : 'Score 2–0');
}

export async function checkLocalWorkspace(page, phase, marker, evidence, appPid) {
  const profile = 'Local pilot ' + marker;
  const leagueA = 'Amber ' + marker;
  const leagueB = 'Green ' + marker;
  let observed = null;
  let saved;
  let themeButtonAfterRestart;
  await expect(
    page.getByRole('heading', { name: 'SquadLogic Desktop', exact: true })
  ).toBeVisible();
  const create = page.getByRole('button', { name: 'Create local profile', exact: true });
  await expect(create).toBeVisible();
  if (phase === 'initial' || phase === 'upgraded') {
    const privacy = page.getByText('Windows permissions and offline use', { exact: true });
    await privacy.focus();
    await page.keyboard.press('Enter');
    await expect(page.getByText(/files your Windows account can access/)).toBeVisible();
    await expect(page.getByText(/disconnect this PC/i)).toBeVisible();
    await page.keyboard.press('Enter');
    await expect(page.getByText(/disconnect this PC/i)).toBeHidden();
  }
  if (phase === 'initial' || phase === 'clean' || phase === 'cold-default') {
    await expect(
      page.getByText('Create a profile to manage a league on this PC.', { exact: true })
    ).toBeVisible();
    await expect(page.locator('[data-profile-id]')).toHaveCount(0);
    if (phase !== 'initial') return null;
    const toggle = page.getByRole('button', { name: /^Use (dark|light) theme$/ });
    themeButtonAfterRestart =
      (await toggle.innerText()) === 'Use dark theme' ? 'Use light theme' : 'Use dark theme';
    await toggle.focus();
    await page.keyboard.press('Enter');
    await expect(toggle).toHaveAccessibleName(themeButtonAfterRestart);
    await create.click();
    await page.getByLabel('Profile name', { exact: true }).fill(profile);
    await page
      .getByRole('combobox', { name: 'Profile lock', exact: true })
      .selectOption({ label: 'None' });
    await page.getByRole('button', { name: 'Create profile', exact: true }).click();
  } else {
    saved = JSON.parse(await readFile(evidence, 'utf8'));
    assert.ok(['Use light theme', 'Use dark theme'].includes(saved.themeButtonAfterRestart));
    await expect(
      page.getByRole('button', { name: saved.themeButtonAfterRestart, exact: true })
    ).toBeVisible();
    const named = page.getByRole('button', { name: profile, exact: true });
    await expect(named).toBeVisible();
    await named.click();
    const secret = page.getByLabel('PIN or password', { exact: true });
    const unlock = page.getByRole('button', { name: 'Unlock profile', exact: true });
    if (phase === 'upgraded') {
      await secret.fill('000000');
      await unlock.click();
      await expect(page.getByRole('alert')).toBeVisible();
      await expect(page.getByRole('heading', { name: 'Local leagues', exact: true })).toHaveCount(
        0
      );
    }
    await secret.fill(saved.pin);
    await unlock.click();
  }

  const listHeading = page.getByRole('heading', { name: 'Local leagues', exact: true });
  await expect(listHeading).toBeVisible();
  if (phase === 'initial') {
    await expect(
      page.getByText('Create a league and its first season to import registrations.', {
        exact: true,
      })
    ).toBeVisible();
    const identityLeague = 'Division identity ' + marker;
    await createLeague(page, identityLeague);
    const identity = await checkDivisionIdentity(page, null);
    await closeLeague(page);
    await createLeague(page, 'Player age exception ' + marker);
    const ageException = await checkPlayerAgeException(page, null);
    await openSection(page, 'Home');
    const needsAttention = page.getByRole('region', { name: 'Needs attention' });
    await needsAttention
      .getByRole('link', { name: /has 3 players, below the minimum of 10/ })
      .press('Enter');
    await expect(page.getByRole('heading', { name: 'Teams', level: 1 })).toBeVisible();
    await closeLeague(page);
    const second = await createLeague(page, leagueB);
    await expect(page.getByText(/\b0 registered players · draft$/)).toBeVisible();
    await checkWeeklyFields(page, appPid, path.dirname(evidence), true);
    await closeLeague(page);
    const first = await createLeague(page, leagueA);
    assert.match(first ?? '', uuid);
    assert.match(second ?? '', uuid);
    assert.notEqual(first, second);
    const header = 'Registration ID,First Name,Last Name,Date of Birth,Division,Waitlist,Gender';
    await openSection(page, 'Import');
    const rows = fixture.map((p, index) =>
      [
        p.source,
        p.first,
        p.last,
        index === 0 ? '2019-02-01' : '2016-02-01',
        index === fixture.length - 1 ? '' : 'U10',
        '',
        index % 2 ? 'Male' : 'Female',
      ].join(',')
    );
    const picker = page.getByLabel('Registration file', { exact: true });
    await picker.focus();
    await expect(picker).toBeFocused();
    const [chooser] = await Promise.all([page.waitForEvent('filechooser'), picker.press('Enter')]);
    await chooser.setFiles({
      name: 'local-pilot.csv',
      mimeType: 'text/csv',
      buffer: Buffer.from([header, ...rows].join('\r\n')),
    });
    await expect(page.getByRole('heading', { name: 'Review local-pilot.csv' })).toBeVisible();
    await page.getByRole('button', { name: 'Cancel import', exact: true }).click();
    const asText = (cells) => cells.map((value) => ({ type: String, value }));
    const workbook = await writeXlsxFile([
      { sheet: 'Notes', data: [asText(['For the administrator'])] },
      { sheet: 'Players', data: [header, ...rows].map((row) => asText(row.split(','))) },
    ]).toBuffer();
    await page.getByLabel('Registration file', { exact: true }).setInputFiles({
      name: 'local-pilot.xlsx',
      mimeType: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
      buffer: Buffer.from(workbook),
    });
    await expect(page.getByRole('button', { name: 'Preview worksheet' })).toBeDisabled();
    await page.getByLabel('Registration worksheet').selectOption('Players');
    await page.getByRole('button', { name: 'Preview worksheet' }).click();
    await expect(
      page.getByRole('heading', { name: 'Review local-pilot.xlsx · Players' })
    ).toBeVisible();
    await page.getByRole('button', { name: 'Import players', exact: true }).click();
    await expect(
      page.getByText('Registrations saved. Added 24 and updated 0.', { exact: true })
    ).toBeVisible();
    await openSection(page, 'Teams');
    await page
      .getByRole('combobox', { name: 'Division', exact: true })
      .selectOption({ label: 'U10' });
    const unassigned = page.getByRole('region', { name: 'Players without a division' });
    const selected = fixture.at(-1);
    await expect(
      unassigned.getByText(selected.first + ' ' + selected.last, { exact: true })
    ).toBeVisible();
    await unassigned.getByRole('button', { name: 'Assign a division' }).press('Enter');
    await unassigned.getByRole('combobox').selectOption({ label: 'U10' });
    await unassigned.getByRole('button', { name: 'Save division assignment' }).press('Enter');
    await expect(unassigned).toHaveCount(0);
    await expect(page.getByRole('heading', { name: 'Review roster' })).toBeVisible();
    await expect(page.locator('button[data-team-id]')).toHaveCount(0);
    await page.getByText('Roster limits for U10', { exact: true }).click();
    await page.getByRole('combobox', { name: 'Play format', exact: true }).selectOption('5v5');
    await expect(page.getByText(/5v5.*guideline of 8 players per team/)).toBeVisible();
    await page.getByLabel('Minimum players per team', { exact: true }).fill('10');
    await page.getByLabel('Target players per team', { exact: true }).fill('12');
    await page.getByLabel('Maximum players per team', { exact: true }).fill('12');
    await page.getByRole('button', { name: 'Save roster limits', exact: true }).click();
    await expect(page.getByText('Roster limits saved for U10.', { exact: true })).toBeVisible();
    await page.getByLabel('Number of teams', { exact: true }).fill('2');
    await page.getByRole('button', { name: 'Generate teams', exact: true }).click();
    const widen = page.getByRole('button', {
      name: 'Widen U10 to include age 7 (1 player)',
      exact: true,
    });
    await widen.press('Enter');
    const review = page.getByRole('region', {
      name: 'Review placement change for Player001 Pilot',
    });
    await expect(review.getByRole('listitem')).toHaveCount(1);
    await expect(review.getByRole('listitem')).toContainText('Player001 Pilot');
    await review.getByRole('button', { name: 'Save setting and regenerate' }).click();
    await expect(page.getByText('Eligibility saved for U10.', { exact: true })).toBeVisible();
    await expect(widen).toHaveCount(0);
    await expect(page.locator('button[data-team-id]')).toHaveCount(0);
    const board = page.getByRole('region', { name: 'Roster balance' });
    await expect(board).toBeVisible();
    const genders = await board.getByText(/^\d+B·\d+G$/).allTextContents();
    assert.equal(genders.length, 2);
    const counts = genders.map((value) =>
      value
        .match(/^(\d+)B·(\d+)G$/)
        .slice(1)
        .map(Number)
    );
    assert.deepEqual(
      [0, 1].map((i) => counts.reduce((n, team) => n + team[i], 0)),
      [12, 12]
    );
    await page.getByRole('button', { name: 'Save roster', exact: true }).click();
    await expect(page.getByText('Roster saved for U10.', { exact: true })).toBeVisible();
    // Adding a third team keeps both saved twelve-player rosters and starts the new one empty.
    await page.getByLabel('Number of teams', { exact: true }).fill('3');
    await expect(page.getByText(/Estimated roster sizes: 0–12/)).toBeVisible();
    await expect(page.locator('button[data-team-id]')).toHaveCount(2);
    await page.getByLabel('Number of teams', { exact: true }).fill('2');
    const originalTeam = page.getByRole('button', { name: 'U10 Team 01', exact: true });
    const originalId = await originalTeam.getAttribute('data-team-id');
    await originalTeam.press('Enter');
    await page.getByRole('button', { name: 'Rename team', exact: true }).press('Enter');
    const name = page.getByLabel('New team name', { exact: true });
    await expect(name).toBeFocused();
    await name.fill('U10 River');
    await name.press('Enter');
    const heading = page.getByRole('heading', { name: 'U10 River', exact: true });
    await expect(heading).toBeFocused();
    await expect(page.getByRole('button', { name: 'U10 River', exact: true })).toHaveAttribute(
      'data-team-id',
      originalId
    );
    await page.getByRole('button', { name: 'Lock roster', exact: true }).press('Space');
    await expect(page.getByRole('button', { name: 'Cancel', exact: true })).toBeFocused();
    await page.keyboard.press('Tab');
    const confirm = page.getByRole('button', { name: 'Confirm lock', exact: true });
    await expect(confirm).toBeFocused();
    await confirm.press('Enter');
    await expect(heading).toBeFocused();
    const teams = await readRoster(page);
    await checkSeasonGame(page, true);
    await checkRosterExport(page, appPid, path.dirname(evidence), leagueA, teams, fixture);
    const accessibilityRoutes = await checkRouteAccessibility(page);
    await openSection(page, 'Teams');
    const pin = randomInt(100000, 1000000).toString();
    await accountAction(page, 'Profile settings');
    const dialog = page.getByRole('dialog', { name: 'Change profile lock', exact: true });
    await dialog
      .getByRole('combobox', { name: 'New profile lock', exact: true })
      .selectOption({ label: 'PIN' });
    await dialog.getByLabel('New PIN (at least 6 digits)', { exact: true }).fill(pin);
    await dialog.getByLabel('Confirm new PIN', { exact: true }).fill(pin);
    await dialog.getByRole('button', { name: 'Save profile lock', exact: true }).click();
    await expect(page.getByText('Profile lock updated.', { exact: true })).toBeVisible();
    saved = {
      first,
      second,
      secondSeasonStatus: 'draft',
      checkedWeeklyFields: true,
      accessibilityRoutes,
      ageException,
      identity,
      teams,
      pin,
      name: leagueA,
      themeButtonAfterRestart,
    };
  } else {
    if (saved.ageException) {
      await page
        .getByRole('button', { name: 'Player age exception ' + marker, exact: true })
        .click();
      await checkPlayerAgeException(page, saved.ageException);
      await closeLeague(page);
    }
    if (saved.identity) {
      await page.getByRole('button', { name: 'Division identity ' + marker, exact: true }).click();
      await checkDivisionIdentity(page, saved.identity);
      await closeLeague(page);
    }
    const second = page.getByRole('button', { name: leagueB, exact: true });
    await expect(second).toHaveAttribute('data-league-id', saved.second);
    await second.click();
    await expect(openLeague(page)).toHaveText(leagueB);
    await expect(openLeague(page)).toHaveAttribute('data-league-id', saved.second);
    // Evidence from the first pilot predates draft seasons. Its saved control league was active.
    const controlStatus = saved.secondSeasonStatus ?? 'active';
    assert.ok(['draft', 'active'].includes(controlStatus));
    await expect(
      page.getByText(new RegExp('\\b0 registered players · ' + controlStatus + '$'))
    ).toBeVisible();
    if (saved.checkedWeeklyFields)
      await checkWeeklyFields(page, appPid, path.dirname(evidence), false);
    await closeLeague(page);
    const first = page.getByRole('button', { name: leagueA, exact: true });
    await expect(first).toHaveAttribute('data-league-id', saved.first);
    await first.click();
    const reopened = openLeague(page);
    await expect(reopened).toHaveText(leagueA);
    await expect(reopened).toHaveAttribute('data-league-id', saved.first);
    observed = (await reopened.innerText()).slice('Amber '.length);
    await openSection(page, 'Teams');
    await page.getByText('Roster limits for U10', { exact: true }).click();
    await expect(page.getByRole('combobox', { name: 'Play format', exact: true })).toHaveValue(
      '5v5'
    );
    await expect(page.getByText(/maximum of 12 exceeds the 5v5 guideline of 8/)).toBeVisible();
    await expect(page.getByLabel('Minimum players per team', { exact: true })).toHaveValue('10');
    await expect(page.getByLabel('Target players per team', { exact: true })).toHaveValue('12');
    await expect(page.getByLabel('Maximum players per team', { exact: true })).toHaveValue('12');
    assert.deepEqual(
      await readRoster(page),
      saved.teams,
      'The exact saved team memberships changed.'
    );
    await checkSeasonGame(page, false);
    await checkRosterExport(page, appPid, path.dirname(evidence), leagueA, saved.teams, fixture);
  }
  // Close the selected output, so the next process must reopen this league from the picker.
  await closeLeague(page);
  const archive = await checkLeagueArchive(page, {
    phase,
    marker,
    evidence,
    appPid,
    source: saved,
    readRoster,
    checkGame: checkSeasonGame,
  });
  if (phase === 'initial') {
    await writeFile(evidence, JSON.stringify({ ...saved, archive }), { flag: 'wx' });
  }
  return observed;
}
