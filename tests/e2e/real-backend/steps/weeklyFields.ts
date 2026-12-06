import { randomUUID } from 'node:crypto';
import { expect, type Page } from '@playwright/test';
import { createBdd } from 'playwright-bdd';

const { When, Then } = createBdd();
const files = new WeakMap<Page, Buffer>();

async function openTemplate(page: Page, name: RegExp) {
  await page.goto('/import');
  await page.getByRole('button', { name }).click();
  await page.getByRole('button', { name: 'Open weekly field template' }).click();
  const file = page.getByLabel('Weekly field file', { exact: true });
  await expect(file).toBeAttached();
  return file;
}

When('I preview a new practice-only field in the hosted fields import', async ({ page }) => {
  const picker = await openTemplate(page, /^fields\b/i);
  const buffer = Buffer.from(
    'Venue,Field,Day,Start time,End time,Slot type,Lights,Equipment,Surface,Size,Supports halves,Division\r\n' +
      'Test Park ' +
      randomUUID() +
      ',West,Monday,17:00,18:00,Both,Yes,Practice only,Grass,7v7,No,\r\n'
  );
  files.set(page, buffer);
  await picker.setInputFiles({ name: 'weekly-fields.csv', mimeType: 'text/csv', buffer });
  const review = page.getByRole('region', { name: 'Weekly field import review' });
  await expect(review).toContainText('3 changes to save. 0 rows excluded.');
  await expect(review).toContainText('Practice window');
  await expect(review).not.toContainText('Game window');
  await expect(review.getByRole('button', { name: 'Apply field import' })).toBeDisabled();
});

Then('the practice window is saved only after confirmation', async ({ page }) => {
  const review = page.getByRole('region', { name: 'Weekly field import review' });
  await review.getByRole('checkbox').check();
  await review.getByRole('button', { name: 'Apply field import' }).click();
  await expect(page.getByText('Field import saved 3 changes.', { exact: true })).toBeVisible();
});

Then('the field availability import finds no changes in the same file', async ({ page }) => {
  const picker = await openTemplate(page, /^field[_ ]availability\b/i);
  const buffer = files.get(page);
  if (!buffer) throw new Error('Expected the file from the first review.');
  await picker.setInputFiles({ name: 'weekly-fields.csv', mimeType: 'text/csv', buffer });
  const review = page.getByRole('region', { name: 'Weekly field import review' });
  await expect(review).toContainText('0 changes to save. 0 rows excluded.');
  await expect(review.getByRole('button', { name: 'Apply field import' })).toHaveCount(0);
});
