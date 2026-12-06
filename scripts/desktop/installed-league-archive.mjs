import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { createHash, randomBytes } from 'node:crypto';
import { readFile } from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { promisify } from 'node:util';
import { expect } from '@playwright/test';
import { attachPermit, checkCopiedPermit } from './installed-permit-attachment.mjs';
import { accountAction, closeLeague, openLeague, openSection } from './installed-shell.mjs';

const run = promisify(execFile);
const selector = fileURLToPath(new URL('./select-archive-file.ps1', import.meta.url));

export async function selectLeagueFile(trigger, appPid, mode, file, suggestedName) {
  assert.match(String(appPid), /^[1-9]\d*$/);
  await Promise.all([
    run(
      'pwsh.exe',
      [
        '-NoProfile',
        '-NonInteractive',
        '-File',
        selector,
        '-ApplicationProcessId',
        String(appPid),
        '-Mode',
        mode,
        '-ArchivePath',
        file,
        ...(suggestedName ? ['-SuggestedName', suggestedName] : []),
      ],
      { windowsHide: true, timeout: 45000 }
    ),
    trigger.click(),
  ]);
}

export async function checkLeagueArchive(
  page,
  { phase, marker, evidence, appPid, source, readRoster, checkGame }
) {
  const button = (name) => page.getByRole('button', { name, exact: true });
  const dialog = page.getByRole('dialog');
  const file = path.join(path.dirname(evidence), 'Pilot league.squadlogic');
  const recipient = 'Archive recipient ' + marker;
  const initial = phase === 'initial';
  const phrase = randomBytes(24).toString('hex');
  let permitSha256 = source.archive?.permitSha256;
  if (initial) {
    await page.locator('button[data-league-id="' + source.first + '"]').click();
    permitSha256 = await attachPermit(page, appPid, selectLeagueFile);
    await openSection(page, 'League file');
    await button('Export league file').click();
    await dialog.getByLabel('Archive passphrase', { exact: true }).fill(phrase);
    await dialog.getByLabel('Confirm archive passphrase', { exact: true }).fill(phrase);
    await selectLeagueFile(button('Choose where to save'), appPid, 'Save', file);
    await expect(
      page.getByRole('status').filter({ hasText: 'Saved Pilot league.squadlogic' })
    ).toBeVisible();
  }
  const digest = createHash('sha256')
    .update(await readFile(file))
    .digest('hex');
  await accountAction(page, 'Lock profile');
  if (initial) {
    await button('Create local profile').click();
    await page.getByLabel('Profile name', { exact: true }).fill(recipient);
    await page
      .getByRole('combobox', { name: 'Profile lock', exact: true })
      .selectOption({ label: 'None' });
    await button('Create profile').click();
    await expect(page.locator('button[data-league-id]')).toHaveCount(0);
    await button('Open league file as a copy').click();
    const passphrase = dialog.getByLabel('Archive passphrase', { exact: true });
    await passphrase.fill(randomBytes(24).toString('hex'));
    await selectLeagueFile(button('Choose file to preview'), appPid, 'Open', file);
    await expect(dialog.getByRole('alert')).toBeVisible();
    await expect(page.locator('button[data-league-id]')).toHaveCount(0);
    await passphrase.fill(phrase);
    await selectLeagueFile(button('Choose file to preview'), appPid, 'Open', file);
    await expect(dialog.getByRole('heading', { name: 'Review independent copy' })).toBeVisible();
    await expect(dialog.locator('code')).toHaveText(digest);
    await button('Create independent copy').click();
  } else {
    assert.equal(digest, source.archive.digest, 'The portable file changed between installations.');
    await button(recipient).click();
    await expect(page.locator('button[data-league-id]')).toHaveCount(1);
    await page.locator('button[data-league-id="' + source.archive.leagueId + '"]').click();
  }

  const heading = openLeague(page);
  if (initial) {
    await expect
      .poll(async () =>
        [source.name, source.name + ' (copy)'].includes((await heading.innerText()).trim())
      )
      .toBe(true);
  } else {
    await expect(heading).toHaveText(source.archive.name);
  }
  const name = (await heading.innerText()).trim();
  const leagueId = await heading.getAttribute('data-league-id');
  assert.ok(leagueId && leagueId !== source.first && leagueId !== source.second);
  await openSection(page, 'Teams');
  const copied = await readRoster(page);
  const sourceIds = new Set(
    source.teams.flatMap((team) => [team.id, ...team.players.map((p) => p.id)])
  );
  assert.equal(copied.length, source.teams.length);
  for (const team of copied) {
    const original = source.teams.find((row) => row.name === team.name);
    assert.ok(original && !sourceIds.has(team.id), 'Expected a new team ID for the named team.');
    assert.equal(team.locked, original.locked);
    assert.ok(team.players.every((player) => !sourceIds.has(player.id)));
    assert.deepEqual(
      team.players.map((p) => p.source).sort(),
      original.players.map((p) => p.source).sort()
    );
  }
  if (!initial) {
    assert.equal(leagueId, source.archive.leagueId);
    assert.equal(name, source.archive.name);
    assert.deepEqual(copied, source.archive.teams);
  }
  await checkGame(page, false);
  // Archives created by earlier installer qualifications predate the synthetic permit.
  if (initial || permitSha256 !== undefined)
    await checkCopiedPermit(page, appPid, selectLeagueFile, permitSha256);
  await closeLeague(page);
  await expect(page.locator('button[data-league-id]')).toHaveCount(1);
  return { digest, leagueId, name, teams: copied, permitSha256 };
}
