import { expect } from '@playwright/test';
import { createBdd } from 'playwright-bdd';
import { randomUUID } from 'node:crypto';

const { When, Then } = createBdd();

When('I open desktop access for another account', async ({ page }) => {
  await page.goto('/desktop/access#account=' + randomUUID());
});

Then(
  'the website asks for the matching desktop account without offering revocation',
  async ({ page }) => {
    await expect(page.getByRole('heading', { name: 'Manage desktop access' })).toBeVisible();
    await expect(page.getByRole('alert')).toContainText('same account');
    await expect(page.getByRole('button', { name: /revoke/i })).toHaveCount(0);
  }
);
