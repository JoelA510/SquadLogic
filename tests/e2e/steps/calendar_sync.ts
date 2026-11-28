import { createBdd } from 'playwright-bdd';
import { expect } from '@playwright/test';

/**
 * The team calendar subscription modal, as an admin sees it on a team page
 * (docs/changes/2026-10-27-admin-only.md: the link is the admins' to hand out).
 * DOM assertions only.
 */
const { Then } = createBdd();

Then('a modal should appear displaying a subscription link', async ({ page }) => {
  await expect(page.getByRole('heading', { name: /Calendar Subscription/i }).first()).toBeVisible();
  await expect(page.locator('input[readonly]').first()).toBeVisible();
});

Then('the link should contain {string}', async ({ page }, text: string) => {
  const input = page.locator('input[readonly]').first();
  await expect(input).toHaveValue(new RegExp(text));
});

Then(
  'the link should contain a secure {string} query parameter',
  async ({ page }, param: string) => {
    const input = page.locator('input[readonly]').first();
    await expect(input).toHaveValue(new RegExp(`${param}=`));
  }
);

Then('I should be able to click a button to copy the link to my clipboard', async ({ page }) => {
  const copyBtn = page.getByRole('button', { name: /Copy Link/i }).first();
  await expect(copyBtn).toBeVisible();
  await expect(copyBtn).toBeEnabled();
  const context = page.context();
  const origin = new URL(page.url()).origin;
  await context.grantPermissions(['clipboard-read', 'clipboard-write'], { origin });
  await copyBtn.click();
  await expect(page.getByRole('status').filter({ hasText: 'Calendar link copied.' })).toBeVisible();
  const matches = await page
    .getByLabel('Copy this link to your calendar app:')
    .evaluate(async (field: HTMLInputElement) => {
      const copied = await navigator.clipboard.readText();
      return copied === field.value && new URL(copied).host !== window.location.host;
    });
  expect(matches).toBe(true);
});
