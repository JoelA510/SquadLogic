import assert from 'node:assert/strict';
import { expect } from '@playwright/test';
import { openSection } from './installed-shell.mjs';

export async function checkPlayerAgeException(page, previous) {
  const button = (name) => page.getByRole('button', { name, exact: true });
  const team = page.locator('button[data-team-id]');
  const members = page.locator('li[data-player-id]');
  if (!previous) {
    await openSection(page, 'Import');
    const csv = [
      'Registration ID,First Name,Last Name,Date of Birth,Division',
      'age-1,Early,Example,2019-02-01,U10',
      'age-2,Younger,Example,2019-02-01,U10',
      'age-3,Regular,Example,2016-02-01,U10',
    ].join('\r\n');
    await page.getByLabel('Registration file', { exact: true }).setInputFiles({
      name: 'age-groups.csv',
      mimeType: 'text/csv',
      buffer: Buffer.from(csv),
    });
    await button('Import players').click();
    await expect(
      page.getByText('Registrations saved. Added 3 and updated 0.', { exact: true })
    ).toBeVisible();
    await openSection(page, 'Season settings');
    await page.locator('summary').filter({ hasText: /^U10$/ }).click();
    await page.getByLabel('Minimum age', { exact: true }).fill('9');
    await page.getByLabel('Maximum age', { exact: true }).fill('10');
    await button('Save eligibility').click();
    await expect(page.getByText('Eligibility saved for U10.', { exact: true })).toBeVisible();
    await openSection(page, 'Teams');
    await button('Generate teams').click();
    await expect(button('Include in U10')).toHaveCount(2);
    await button('Include in U10').first().press('Enter');
    const review = page.getByRole('region', { name: /Review placement change for/ });
    const name = (await review.getAttribute('aria-label')).replace(
      'Review placement change for ',
      ''
    );
    await review.getByRole('button', { name: 'Save setting and regenerate' }).press('Enter');
    await expect(button('Remove exception for ' + name)).toBeVisible();
    await expect(button('Include in U10')).toHaveCount(1);
    await button('Save roster').click();
    await team.click();
    await expect(members).toHaveCount(2);
    const ids = await members.evaluateAll((rows) =>
      rows.map((r) => r.getAttribute('data-player-id')).sort()
    );
    assert.ok(ids[0] && ids[0] !== ids[1]);
    return { name, teamId: await team.getAttribute('data-team-id'), ids };
  }
  await openSection(page, 'Teams');
  await expect(team).toHaveAttribute('data-team-id', previous.teamId);
  const remove = button('Remove exception for ' + previous.name);
  await expect(remove).toBeVisible();
  await team.click();
  await expect(members).toHaveCount(2);
  const readIds = () =>
    members.evaluateAll((rows) => rows.map((r) => r.getAttribute('data-player-id')).sort());
  assert.deepEqual(await readIds(), previous.ids);
  await remove.press('Enter');
  await expect(remove).toHaveCount(0);
  await expect(team).toHaveAttribute('data-team-id', previous.teamId);
  assert.deepEqual(await readIds(), previous.ids);
  return previous;
}
