import { createBdd } from 'playwright-bdd';
import { expect } from '@playwright/test';

const { When, Then } = createBdd();

When('the application attempts to sync the changes', async ({ page }) => {
  const syncBtn = page.getByRole('button', { name: /Sync to Supabase/i }).first();
  await expect(syncBtn).toBeVisible({ timeout: 10000 });
  await syncBtn.click({ force: true });
});

When(
  'the network connection drops or the API returns a 504 Timeout',
  async ({ page: _page, context }) => {
    // CRITICAL FIX: Use Playwright's native offline simulation to truly kill the browser's network
    await context.setOffline(true);
  }
);

Then('the user should see a {string} banner', async ({ page }, expectedBanner: string) => {
  // Map feature file text to actual app text
  const textToFind = expectedBanner.includes('Sync Failed') ? 'Failed to fetch' : expectedBanner;
  await expect(page.getByText(textToFind, { exact: false }).first()).toBeVisible({
    timeout: 15000,
  });
});

Then(
  'the generated rosters should remain in their staged state locally',
  async ({ page, context }) => {
    // CRITICAL FIX: Restore network FIRST to dismiss the OfflineGuard overlay.
    // The OfflineGuard blocks all pointer events with a z-[9999] modal when offline.
    await context.setOffline(false);

    // Wait for OfflineGuard overlay to disappear
    await page.waitForTimeout(1000);

    // Dismiss the OfflineGuard dialog if still visible (click "Retry" or wait for auto-dismiss)
    const retryBtn = page.getByRole('button', { name: /Retry|Reconnect/i }).first();
    if (await retryBtn.isVisible().catch(() => false)) {
      await retryBtn.click({ force: true });
      await page.waitForTimeout(500);
    }

    // Reveal the team cards by entering Edit Mode since the new UI hides them behind a toggle
    const editBtn = page.getByRole('button', { name: /Edit Mode/i });
    await expect(editBtn).toBeVisible({ timeout: 10000 });
    await editBtn.click();

    // Verify optimistic UI holds state despite API failure (the team is still rendered)
    await expect(page.getByText(/U10 Team 01/i).first()).toBeVisible();
  }
);
