import { expect, type Page } from '@playwright/test';
import { createBdd } from 'playwright-bdd';

const { When, Then } = createBdd();

async function openHistory(page: Page) {
  await page.goto('/import');
  await page.getByRole('button', { name: 'Review applied imports' }).click();
  return page.getByRole('region', { name: 'Applied import history' });
}

When('I reopen Data Import and review the saved field file', async ({ page }) => {
  const history = await openHistory(page);
  await history.getByRole('button', { name: 'Review fields.csv' }).click();
  const review = page.getByRole('dialog', { name: 'Review applied import' });
  await expect(review.getByText('fields.csv', { exact: true })).toBeVisible();
  await expect(review.getByText(/^Import ID /)).toBeVisible();
  await expect(review.getByRole('button', { name: 'Cancel' })).toBeFocused();
});

When('I cancel the historical rollback', async ({ page }) => {
  await page.getByRole('dialog').getByRole('button', { name: 'Cancel' }).press('Enter');
});

Then('the reviewed field file still shows Applied', async ({ page }) => {
  await expect(page.getByRole('dialog')).toHaveCount(0);
  const row = page
    .getByRole('listitem')
    .filter({ has: page.getByRole('button', { name: 'Review fields.csv' }) });
  await expect(row).toContainText('Applied');
});

When('I confirm rollback of that saved field file', async ({ page }) => {
  await page.getByRole('button', { name: 'Review fields.csv' }).click();
  await page.getByRole('dialog').getByRole('button', { name: 'Confirm rollback' }).click();
  await expect(
    page.getByRole('status').filter({ hasText: 'fields.csv — Rolled back.' })
  ).toBeVisible();
});

Then('a new Data Import visit shows that exact field file was rolled back', async ({ page }) => {
  const history = await openHistory(page);
  await history.getByRole('button', { name: 'Review fields.csv' }).click();
  const review = page.getByRole('dialog', { name: 'Review applied import' });
  await expect(review).toContainText('Rolled back');
  await expect(review.getByRole('button', { name: 'Confirm rollback' })).toHaveCount(0);
});
