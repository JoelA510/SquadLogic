import { expect, type Page } from '@playwright/test';
import { createBdd } from 'playwright-bdd';
import { MOCK_ORG_ID } from '../../../frontend/src/lib/mockSeedIds.js';
import { waitForMockClient } from './mockReady.js';

const { Given, When, Then } = createBdd();

async function openHistory(page: Page) {
  await page.getByRole('button', { name: 'Review applied imports' }).click();
  return page.getByRole('region', { name: 'Applied import history' });
}

When('I review the saved field file', async ({ page }) => {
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
  await page.goto('/import');
  const history = await openHistory(page);
  await history.getByRole('button', { name: 'Review fields.csv' }).click();
  const review = page.getByRole('dialog', { name: 'Review applied import' });
  await expect(review).toContainText('Rolled back');
  await expect(review.getByRole('button', { name: 'Confirm rollback' })).toHaveCount(0);
});

Given('a team has booked the practice slot from that field file', async ({ page }) => {
  await waitForMockClient(page);
  await page.evaluate((organizationId) => {
    const db = window.__MOCK_DB__ as Record<string, Array<Record<string, unknown>>>;
    const field = db.fields.find(
      (item) => item.organization_id === organizationId && item.name === 'Imported Field'
    );
    const slot = db.practice_slots.find(
      (item) => item.organization_id === organizationId && item.field_id === field?.id
    );
    if (!field || !slot) throw new Error('The uploaded field and practice slot must exist.');
    db.practice_assignments.push({
      id: 'history-booked-practice',
      organization_id: organizationId,
      team_id: 't1',
      practice_slot_id: slot.id,
      slot_id: slot.id,
    });
    window.__saveMockDB__(db);
  }, MOCK_ORG_ID);
});

When('I confirm rollback of the booked field file', async ({ page }) => {
  await page.getByRole('dialog').getByRole('button', { name: 'Confirm rollback' }).click();
});

Then('the focused rollback result explains that the practice slot is in use', async ({ page }) => {
  const result = page.getByRole('status').filter({ hasText: 'fields.csv —' });
  await expect(result).toContainText('practice slot in use');
  await expect(result).toBeFocused();
});

Then('the saved rollback result explains that the practice slot is in use', async ({ page }) => {
  const result = page.getByRole('dialog', { name: 'Review applied import' });
  await expect(result).toContainText('Rollback incomplete');
  await expect(result).toContainText('practice slot in use');
});
