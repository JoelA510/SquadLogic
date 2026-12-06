import assert from 'node:assert/strict';
import { expect } from '@playwright/test';
import { openSection } from './installed-shell.mjs';

export async function checkDivisionIdentity(page, previous) {
  const button = (name) => page.getByRole('button', { name, exact: true });
  const team = page.locator('button[data-team-id]');
  async function importOriginal() {
    await openSection(page, 'Import');
    const csv =
      'Registration ID,First Name,Last Name,Date of Birth,Division,Gender\r\nidentity-1,Example,Player,2016-02-01,U10, Female';
    await page.getByLabel('Registration file', { exact: true }).setInputFiles({
      name: 'original-label.csv',
      mimeType: 'text/csv',
      buffer: Buffer.from(csv),
    });
  }
  const firstRun = !previous;
  if (firstRun) {
    await importOriginal();
    await expect(page.getByText('1 new · 0 changed · 0 unchanged', { exact: true })).toBeVisible();
    await button('Import players').click();
    await expect(
      page.getByText('Registrations saved. Added 1 and updated 0.', { exact: true })
    ).toBeVisible();
    await openSection(page, 'Teams');
    await button('Generate teams').click();
    await button('Save roster').click();
    await expect(team).toHaveCount(1);
    await team.click();
    const teamId = await team.getAttribute('data-team-id');
    const player = page.locator('li[data-player-id]');
    await expect(player).toHaveCount(1);
    const playerId = await player.getAttribute('data-player-id');
    await openSection(page, 'Season settings');
    await page.locator('summary').filter({ hasText: /^U10$/ }).click();
    await button('Rename U10').press('Enter');
    const dialog = page.getByRole('dialog', { name: 'Rename U10' });
    await dialog.getByLabel('Division name', { exact: true }).fill('Falcons');
    await dialog.getByLabel('Division gender policy').selectOption('coed');
    await dialog.getByRole('button', { name: 'Save division' }).click();
    await expect(dialog).toHaveCount(0);
    await openSection(page, 'Teams');
    await expect(team).toHaveText('U10 Team 01');
    await page.getByText('Review generated team names', { exact: true }).click();
    await button('Rename U10 Team 01 to Falcons Team 01').press('Enter');
    previous = { teamId, playerId };
  }
  assert.ok(previous.teamId && previous.playerId);
  await openSection(page, 'Season settings');
  const section = page
    .locator('details')
    .filter({ has: page.locator('summary').filter({ hasText: /^Falcons$/ }) })
    .last();
  if ((await section.getAttribute('open')) === null)
    await section.locator('summary').first().click();
  await expect(section.getByText('Previous import names: U10')).toBeVisible();
  await expect(section.getByLabel('Minimum age', { exact: true })).toHaveValue('10');
  await expect(section.getByLabel('Maximum age', { exact: true })).toHaveValue('10');
  await importOriginal();
  await expect(page.getByText('0 new · 0 changed · 1 unchanged', { exact: true })).toBeVisible();
  await openSection(page, 'Teams');
  await expect(team).toHaveText('Falcons Team 01');
  await expect(team).toHaveAttribute('data-team-id', previous.teamId);
  await team.click();
  await expect(page.locator('li[data-player-id]')).toHaveAttribute(
    'data-player-id',
    previous.playerId
  );
  await openSection(page, 'Import');
  const registrationFile = page.getByLabel('Registration file', { exact: true });
  const header = 'Registration ID,First Name,Last Name,Date of Birth,Age Group,Division,Gender';
  if (firstRun) {
    await registrationFile.setInputFiles({
      name: 'boys-division.csv',
      mimeType: 'text/csv',
      buffer: Buffer.from(header + '\nidentity-2,Second,Player,2016-02-01,9,U10B,M'),
    });
    await button('Import players').click();
    await expect(
      page.getByText('Registrations saved. Added 1 and updated 0.', { exact: true })
    ).toBeVisible();
  }
  await registrationFile.setInputFiles({
    name: 'age-only.csv',
    mimeType: 'text/csv',
    buffer: Buffer.from(header + '\nidentity-3,Third,Player,2016-02-01,9,,M'),
  });
  const choice = page
    .getByRole('group', { name: 'Resolve division matches' })
    .getByRole('combobox');
  await expect(button('Preview matched registrations')).toBeDisabled();
  await expect(choice.getByRole('option', { name: 'Falcons', exact: true })).toHaveCount(1);
  await choice.selectOption({ label: 'U10B' });
  await button('Preview matched registrations').click();
  await expect(page.getByText('1 new · 0 changed · 0 unchanged', { exact: true })).toBeVisible();
  await button('Cancel import').click();
  return previous;
}
