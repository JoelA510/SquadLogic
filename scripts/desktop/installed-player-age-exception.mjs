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
      'age-4,Local,Example,2019-02-01,U7',
    ].join('\r\n');
    await page.getByLabel('Registration file', { exact: true }).setInputFiles({
      name: 'age-groups.csv',
      mimeType: 'text/csv',
      buffer: Buffer.from(csv),
    });
    await button('Import players').click();
    await expect(
      page.getByText('Registrations saved. Added 4 and updated 0.', { exact: true })
    ).toBeVisible();
    await openSection(page, 'Season settings');
    for (const [name, min, max] of [
      ['U10', '9', '10'],
      ['U7', '6', '8'],
    ]) {
      const group = page
        .locator('details')
        .filter({ has: page.getByText(name, { exact: true }).and(page.locator('summary')) });
      await group.locator('summary').click();
      await group.getByLabel('Minimum age', { exact: true }).fill(min);
      await group.getByLabel('Maximum age', { exact: true }).fill(max);
      await group.getByRole('button', { name: 'Save eligibility', exact: true }).click();
      await expect(
        page.getByText('Eligibility saved for ' + name + '.', { exact: true })
      ).toBeVisible();
    }
    await openSection(page, 'Teams');
    await page
      .getByRole('combobox', { name: 'Division', exact: true })
      .selectOption({ label: 'U10' });
    await button('Generate teams').click();
    await expect(
      page.getByRole('region', { name: 'Age exceptions for registrations placed elsewhere' })
    ).toBeVisible();
    await expect(button('Include in U10')).toHaveCount(2);
    async function grantNext() {
      await button('Include in U10').first().press('Enter');
      const review = page.getByRole('region', { name: /Review placement change for/ });
      const name = (await review.getAttribute('aria-label')).replace(
        'Review placement change for ',
        ''
      );
      await review.getByRole('button', { name: 'Save setting and regenerate' }).press('Enter');
      await expect(button('Remove exception for ' + name)).toBeVisible();
      return name;
    }
    const name = await grantNext();
    await expect(button('Include in U10')).toHaveCount(1);
    const removedName = await grantNext();
    assert.notEqual(name, removedName);
    await button('Save roster').click();
    await team.click();
    await expect(members).toHaveCount(3);
    const ids = await members.evaluateAll((rows) =>
      rows.map((r) => r.getAttribute('data-player-id')).sort()
    );
    assert.equal(new Set(ids).size, 3);
    assert.ok(ids.every(Boolean));
    const remove = button('Remove exception for ' + removedName);
    await remove.press('Enter');
    await expect(remove).toHaveCount(0);
    await expect(button('Remove exception for ' + name)).toBeVisible();
    const teamId = await team.getAttribute('data-team-id');
    assert.deepEqual(
      await members.evaluateAll((rows) =>
        rows.map((row) => row.getAttribute('data-player-id')).sort()
      ),
      ids
    );
    return { name, removedName, teamId, ids };
  }
  await openSection(page, 'Teams');
  await page
    .getByRole('combobox', { name: 'Division', exact: true })
    .selectOption({ label: 'U10' });
  await expect(team).toHaveAttribute('data-team-id', previous.teamId);
  await page.locator('summary').filter({ hasText: 'Saved placement review' }).click();
  // The saved review explains both original placements. Only one exception is still active.
  await expect(
    page.getByText('Plays in U10 under a season age exception.', { exact: true })
  ).toHaveCount(2);
  await expect(button('Remove exception for ' + previous.name)).toBeVisible();
  await expect(button('Remove exception for ' + previous.removedName)).toHaveCount(0);
  await team.click();
  await expect(members).toHaveCount(3);
  const ids = await members.evaluateAll((rows) =>
    rows.map((row) => row.getAttribute('data-player-id')).sort()
  );
  assert.deepEqual(ids, previous.ids);
  return previous;
}
