import { readFileSync } from 'node:fs';
import { expect } from '@playwright/test';
import { createBdd } from 'playwright-bdd';

const { Then, When } = createBdd();
// The ordinary web run uses the browser origin. The same scenario can run against the frontend
// stamped for the desktop QA profile; its external links must survive leaving the WebView.
const revision = process.env.SQUADLOGIC_DESKTOP_REVISION;
const version =
  process.env.SQUADLOGIC_DESKTOP_VERSION ||
  JSON.parse(readFileSync(new URL('../../../package.json', import.meta.url), 'utf8')).version;
const buildLabel = `Desktop ${version} (${revision})`;
function expectedWebOrigin(pageUrl: string) {
  return new URL(revision ? (process.env.VITE_OFFICIAL_SITE_URL ?? '') : pageUrl).origin;
}

Then('the sign-in page offers the browser access appropriate to this build', async ({ page }) => {
  const hosted = page.getByRole('link', { name: 'Open SquadLogic in your browser' });
  if (revision) {
    await expect(page.getByText(buildLabel, { exact: true })).toBeVisible();
  } else {
    await expect(page.getByText(/^Desktop /)).toHaveCount(0);
  }
  await expect(hosted).toHaveCount(0);
});

When('I open Account Settings and create an invite with the keyboard', async ({ page }) => {
  await page.goto('/account');
  const generate = page.getByRole('button', { name: 'Generate invite' });
  await expect(generate).toBeVisible();
  await generate.focus();
  await page.keyboard.press('Enter');
  await expect(page.getByText('Invite ready', { exact: false })).toBeVisible();
});

Then(
  'Account Settings shares the complete invite code at the reachable web origin',
  async ({ page }) => {
    const invites = page.getByRole('region', { name: 'Admin Invites' });
    const code = await invites.getByText('Code', { exact: true }).locator('+ code').innerText();
    expect(code.trim()).not.toBe('');
    const expected = `${expectedWebOrigin(page.url())}/invite/${encodeURIComponent(code)}`;
    await expect(invites.getByText(expected, { exact: true })).toBeVisible();
  }
);

Then('the dashboard identifies the installed build when present', async ({ page }) => {
  const banner = page
    .getByRole('banner')
    .filter({ has: page.getByRole('button', { name: 'SquadLogic home' }) });
  await expect(banner).toBeVisible();
  if (revision) {
    await expect(banner.getByText(buildLabel, { exact: true })).toBeVisible();
  } else {
    await expect(banner.getByText(/^Desktop /)).toHaveCount(0);
  }
});

Then('I can open the Windows download information with the keyboard', async ({ page }) => {
  const entry = page.getByText('Work offline on Windows', { exact: true });
  if (revision) {
    await expect(entry).toHaveCount(0);
    return;
  }
  await expect(entry).toBeVisible();
  await entry.focus();
  await page.keyboard.press('Enter');
  await expect(page.getByText(/No online account or server setup/)).toBeVisible();
  const guide = page.getByRole('link', { name: 'Windows setup guide' });
  await expect(guide).toBeVisible();
  await expect(guide).toHaveAttribute(
    'href',
    'https://github.com/JoelA510/SquadLogic/blob/main/docs/windows.md'
  );
  const store = page.getByRole('link', { name: 'Get it from Microsoft Store' });
  await expect(store).toHaveAttribute('href', 'https://apps.microsoft.com/detail/9NVJVN0CZ8CP');
  await expect(store).toHaveAccessibleDescription(/files your Windows account can access/i);
  await expect(store).not.toHaveAccessibleDescription(/unsigned/i);
  await page.keyboard.press('Tab');
  await expect(store).toBeFocused();
  const download = page.getByRole('link', { name: 'Download from GitHub' });
  await expect(download).toBeVisible();
  await expect(download).toHaveAccessibleDescription(/unsigned.*unknown publisher/i);
  await expect(download).toHaveAccessibleDescription(/files your Windows account can access/i);
  for (const name of ['Windows privacy policy', 'Check offline operation']) {
    const link = page.getByRole('link', { name });
    await expect(link).toBeVisible();
    await link.focus();
    await expect(link).toBeFocused();
  }
  await expect(download).toHaveAttribute(
    'href',
    'https://github.com/JoelA510/SquadLogic/releases/download/v1.3.0/SquadLogic_1.3.0_x64-setup.exe'
  );
});
