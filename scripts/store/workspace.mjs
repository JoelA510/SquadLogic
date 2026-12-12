// Only synthetic records on a new runner. Nothing except the named PNGs leaves this machine.
import assert from 'node:assert/strict';
import { createHash, randomBytes } from 'node:crypto';
import { mkdir, readFile, writeFile } from 'node:fs/promises';
import path from 'node:path';
import { chromium, expect } from '@playwright/test';
import { selectLeagueFile } from '../desktop/installed-league-archive.mjs';
import { accountAction, openLeague, openSection } from '../desktop/installed-shell.mjs';

const [phase, port, pid, folder] = process.argv.slice(2);
assert.equal(process.env.RUNNER_ENVIRONMENT, 'github-hosted');
assert.equal(folder, path.join(process.env.RUNNER_TEMP, 'store-qa'));
assert.ok(['original', 'packaged', 'restart', 'return'].includes(phase));
assert.match(port, /^\d{1,5}$/);
assert.match(pid, /^[1-9]\d*$/);
const initial = phase === 'original';
const screens = path.join(folder, 'screens');
const state = path.join(folder, 'test.json');
const evidence = initial
  ? { phrase: randomBytes(24).toString('hex') }
  : JSON.parse(await readFile(state, 'utf8'));
const names =
  'Avery Jordan Morgan Riley Quinn Taylor Skyler Alex Jamie Kai River Sam Rowan Sage Blair Casey Drew Ellis Devon Cameron Sidney Frankie Bailey Charlie'.split(
    ' '
  );
const league = 'Meadow Park Soccer';
const endpoint = 'http://127.0.0.1:' + port;
const local = (url) => new URL(url).origin === 'https://tauri.localhost';
await expect
  .poll(
    async () => {
      try {
        const result = await fetch(endpoint + '/json/list', { signal: AbortSignal.timeout(1500) });
        return result.ok && (await result.json()).some((t) => t.type === 'page' && local(t.url));
      } catch (error) {
        if (error.cause?.code !== 'ECONNREFUSED' && error.name !== 'TimeoutError') throw error;
        return false;
      }
    },
    { timeout: 60000 }
  )
  .toBe(true);

const browser = await chromium.connectOverCDP(endpoint);
try {
  const pages = () =>
    browser.contexts().flatMap((c) => c.pages().filter((p) => p.url() && local(p.url())));
  await expect.poll(() => pages().length, { timeout: 20000 }).toBe(1);
  const [page] = pages();
  page.setDefaultTimeout(20000);
  await page.bringToFront();
  await page.getByText('Desktop 1.3.0 (48a98cc9)', { exact: true }).waitFor();
  await page.setViewportSize({ width: 1600, height: 1000 });
  const button = (name) => page.getByRole('button', { name, exact: true });
  const field = (name) => page.getByLabel(name, { exact: true });
  const dialog = page.getByRole('dialog');
  const phrase = dialog.getByLabel('Archive passphrase', { exact: true });
  const leagues = page.locator('button[data-league-id]');
  const create = async (name) => {
    await button('Create local profile').click();
    await field('Profile name').fill(name);
    await page
      .getByRole('combobox', { name: 'Profile lock', exact: true })
      .selectOption({ label: 'None' });
    await button('Create profile').click();
    await button('Open league file as a copy').waitFor();
    await expect(leagues).toHaveCount(0);
  };
  const reopen = async (name, id) => {
    await button(name).click();
    await expect(leagues).toHaveCount(1);
    await expect(leagues).toHaveAttribute('data-league-id', id);
    await leagues.click();
    await expect(openLeague(page)).toHaveAttribute('data-league-id', id);
  };
  async function capture(name) {
    if (!initial && phase !== 'packaged') return;
    await mkdir(screens, { recursive: true });
    await page.mouse.move(0, 0);
    await page.evaluate(() => document.fonts.ready.then(() => true));
    const png = await page.screenshot({
      animations: 'disabled',
      path: path.join(screens, phase + '-' + name + '.png'),
    });
    assert.equal(png.readUInt32BE(16), 1600);
    assert.equal(png.readUInt32BE(20), 1000);
  }
  async function verifySeason() {
    await openSection(page, 'Teams');
    const teams = {};
    for (const team of ['U10 Falcons', 'U10 Comets']) {
      await button(team).click();
      const roster = page
        .getByRole('region', { name: team, exact: true })
        .locator('[data-player-id]');
      await expect(roster).toHaveCount(12);
      teams[team] = (await roster.allInnerTexts())
        .map((text) => {
          const found = names.filter((n) => text.includes(n + ' Example'));
          assert.equal(found.length, 1);
          return found[0];
        })
        .sort();
    }
    assert.deepEqual(Object.values(teams).flat().sort(), [...names].sort());
    if (initial) evidence.teams = teams;
    else assert.deepEqual(teams, evidence.teams);
    await capture('teams');
    await openSection(page, 'Games');
    await expect(
      page.getByRole('button', {
        name: /^Open fixture (U10 Falcons vs U10 Comets|U10 Comets vs U10 Falcons) East grass · 2026-09-05 · 10:00–11:00$/,
      })
    ).toHaveCount(1);
    await capture('games');
    await openSection(page, 'Home');
    await expect(page.getByRole('link', { name: 'Players 24', exact: true })).toBeVisible();
    await capture('home');
  }
  await button('Create local profile').waitFor();
  if (initial) {
    await expect(page.locator('[data-profile-id]')).toHaveCount(0);
    await create('League office');
    await button('Create league').click();
    await field('League name').fill(league);
    await field('Season name').fill('Fall 2026');
    await field('Season year').fill('2026');
    await button('Save league').click();
    await expect(openLeague(page)).toHaveText(league);
    evidence.original = await openLeague(page).getAttribute('data-league-id');
    await openSection(page, 'Import');
    const csv = [
      'Registration ID,First Name,Last Name,Date of Birth,Division,Waitlist,Gender',
      ...names.map((n, i) =>
        [
          'DEMO-' + (i + 100),
          n,
          'Example',
          '2016-02-01',
          'U10',
          '',
          i % 2 ? 'Male' : 'Female',
        ].join(',')
      ),
    ];
    await field('Registration file').setInputFiles({
      name: 'Fall 2026.csv',
      mimeType: 'text/csv',
      buffer: Buffer.from(csv.join('\r\n')),
    });
    await button('Import players').waitFor();
    await capture('registration');
    await button('Import players').click();
    await page.getByText('Registrations saved. Added 24 and updated 0.', { exact: true }).waitFor();
    await openSection(page, 'Teams');
    await page
      .getByRole('combobox', { name: 'Division', exact: true })
      .selectOption({ label: 'U10' });
    await page.getByText('Roster limits for U10', { exact: true }).click();
    for (const [label, n] of [
      ['Minimum', 10],
      ['Target', 12],
      ['Maximum', 12],
    ])
      await field(label + ' players per team').fill(String(n));
    await button('Save roster limits').click();
    await page.getByText('Roster limits saved for U10.', { exact: true }).waitFor();
    await field('Number of teams').fill('2');
    await button('Generate teams').click();
    await page.getByRole('region', { name: 'Roster balance' }).waitFor();
    await capture('balance');
    await button('Save roster').click();
    await page.getByText('Roster saved for U10.', { exact: true }).waitFor();
    for (const [from, to] of [
      ['U10 Team 01', 'U10 Falcons'],
      ['U10 Team 02', 'U10 Comets'],
    ]) {
      await button(from).click();
      await button('Rename team').click();
      await field('New team name').fill(to);
      await field('New team name').press('Enter');
      await button(to).waitFor();
    }
    await openSection(page, 'Season settings');
    await page.getByLabel('League time zone').fill('America/Los_Angeles');
    await page.getByLabel('First day of season').fill('2026-09-01');
    await page.getByLabel('Last day of season').fill('2026-09-30');
    await button('Save season calendar').click();
    await page.getByText('Season calendar saved.', { exact: true }).waitFor();
    await openSection(page, 'Fields and availability');
    await button('Add venue').click();
    await page.getByLabel('Venue name').fill('Meadow Park');
    await button('Save venue').click();
    await page.getByText('Venue saved.', { exact: true }).waitFor();
    await button('Add field').click();
    await page
      .getByRole('combobox', { name: 'Venue', exact: true })
      .selectOption({ label: 'Meadow Park' });
    await page.getByLabel('Field name').fill('East grass');
    await button('Save field').click();
    await page.getByText('Field saved.', { exact: true }).waitFor();
    await button('Add game slot').click();
    await page
      .getByRole('combobox', { name: 'Field', exact: true })
      .selectOption({ label: 'East grass' });
    for (const [label, value] of [
      ['Game date', '2026-09-05'],
      ['Week index', '1'],
      ['Start time', '10:00'],
      ['End time', '11:00'],
    ])
      await page.getByLabel(label).fill(value);
    await button('Save game slot').click();
    await page.getByText('Game slot saved.', { exact: true }).waitFor();
    await openSection(page, 'Games');
    await button('Generate preview').click();
    await page.getByRole('heading', { name: 'Generated preview · 1 placed' }).waitFor();
    await button('Save preview').click();
    await button('Apply saved preview').click();
    await button('Confirm schedule').click();
    await page.getByText('Reviewed schedule applied.', { exact: true }).waitFor();
  } else if (phase === 'restart') {
    await reopen('Season planner', evidence.packaged);
  } else {
    if (phase === 'return') {
      await reopen('League office', evidence.original);
      await verifySeason();
      await accountAction(page, 'Lock profile');
    } else {
      console.log(
        'Direct profile visible on MSIX launch:',
        await button('League office').isVisible()
      );
    }
    await create(phase === 'packaged' ? 'Season planner' : 'Backup review');
    const file = path.join(
      folder,
      phase === 'packaged' ? 'Outbound.squadlogic' : 'Return.squadlogic'
    );
    const digest = createHash('sha256')
      .update(await readFile(file))
      .digest('hex');
    await button('Open league file as a copy').click();
    await phrase.fill(randomBytes(24).toString('hex'));
    await selectLeagueFile(button('Choose file to preview'), pid, 'Open', file);
    await expect(dialog.getByRole('alert')).toBeVisible();
    await expect(leagues).toHaveCount(0);
    await phrase.fill(evidence.phrase);
    await selectLeagueFile(button('Choose file to preview'), pid, 'Open', file);
    await expect(dialog.locator('code')).toHaveText(digest);
    await button('Create independent copy').click();
    await expect(openLeague(page)).toContainText(league);
    const id = await openLeague(page).getAttribute('data-league-id');
    assert.ok(id && id !== evidence.original && id !== evidence.packaged);
    if (phase === 'packaged') evidence.packaged = id;
  }
  await verifySeason();
  if (initial || phase === 'restart') {
    await openSection(page, 'League file');
    await capture('backup');
    const name = initial ? 'Outbound.squadlogic' : 'Return.squadlogic';
    await button('Export league file').click();
    await phrase.fill(evidence.phrase);
    await dialog.getByLabel('Confirm archive passphrase', { exact: true }).fill(evidence.phrase);
    await selectLeagueFile(button('Choose where to save'), pid, 'Save', path.join(folder, name));
    await expect(page.getByRole('status').filter({ hasText: 'Saved ' + name })).toBeVisible();
  }
  await writeFile(state, JSON.stringify(evidence));
  console.log(
    'Verified',
    phase,
    'with 24 unique players, exact team assignments and scheduled game.'
  );
} finally {
  await browser.close();
}
