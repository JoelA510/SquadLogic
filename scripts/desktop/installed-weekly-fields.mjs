import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { readFile, unlink } from 'node:fs/promises';
import path from 'node:path';
import { expect } from '@playwright/test';
import { selectLeagueFile } from './installed-league-archive.mjs';
import { openSection } from './installed-shell.mjs';

export async function checkWeeklyFields(page, appPid, directory, initial) {
  const button = (name) => page.getByRole('button', { name, exact: true });
  if (initial) {
    await openSection(page, 'Season settings');
    await page.getByLabel('League time zone').fill('America/Los_Angeles');
    await page.getByLabel('First day of season').fill('2027-04-01');
    await page.getByLabel('Last day of season').fill('2027-04-12');
    await button('Save season calendar').click();
    await expect(page.getByText('Season calendar saved.', { exact: true })).toBeVisible();
  }
  await openSection(page, 'Import');
  await page
    .getByLabel('What are you importing?')
    .selectOption({ label: 'Weekly field availability' });
  const format = initial ? 'xlsx' : 'csv';
  const suggested = 'squadlogic-weekly-fields.' + format;
  const selected = path.join(directory, 'Weekly field template ' + randomUUID() + '.' + format);
  await selectLeagueFile(
    button(initial ? 'Download Excel template' : 'Download CSV template'),
    appPid,
    'SaveTemplate',
    selected,
    suggested
  );
  await expect(
    page.getByText('Saved ' + path.basename(selected) + '.', { exact: true })
  ).toBeVisible();
  const bytes = await readFile(selected);
  const original = await readFile(
    new URL('../../frontend/public/templates/' + suggested, import.meta.url)
  );
  assert.deepEqual(bytes, original, 'Windows must save the packaged sample at the selected path.');
  await page.getByLabel('Weekly field file', { exact: true }).setInputFiles(selected);
  if (initial) await button('Preview worksheet').click();
  const review = page.getByRole('region', { name: 'Weekly field import review' });
  await expect(review).toContainText((initial ? 9 : 0) + ' changes to save. 0 rows excluded.');
  if (initial) {
    await expect(button('Apply field import')).toBeDisabled();
    await review.getByRole('checkbox').check();
    await button('Apply field import').click();
    await expect(page.getByText('Field import saved 9 changes.', { exact: true })).toBeVisible();
  } else {
    await expect(button('Apply field import')).toHaveCount(0);
  }
  // The smoke owns this unique sample. Preserve an unexpected file for diagnosis.
  assert.deepEqual(await readFile(selected), original, 'Import changed the exported template.');
  await unlink(selected);
}
