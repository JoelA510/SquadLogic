import { randomUUID } from 'node:crypto';
import { expect } from '@playwright/test';
import { createBdd } from 'playwright-bdd';
import { SEEDED_ADMIN } from './registrations.js';

const { When, Then } = createBdd();

When('a new administrator signs up with a valid password', async ({ page }) => {
  await page.goto('/');
  await page.getByRole('button', { name: 'Sign Up', exact: true }).click();
  await page.getByLabel('Email', { exact: true }).fill(`signup-${randomUUID()}@example.test`);
  await page.getByLabel('Password', { exact: true }).fill(`Aa1-${randomUUID()}`);
  await page.getByRole('button', { name: 'Sign Up', exact: true }).click();
});

Then('the new administrator can name their organization', async ({ page }) => {
  await expect(page).toHaveURL(/\/organizations\/new$/);
  await expect(page.getByRole('textbox', { name: 'Organization Name' })).toBeVisible();
});

When('I sign out and sign back in without reloading', async ({ page }) => {
  await page.getByRole('button', { name: /^Account menu/ }).click();
  await page.getByRole('menuitem', { name: 'Sign out' }).click();
  await page.locator('#email').fill(SEEDED_ADMIN.email);
  await page.locator('#password').fill(SEEDED_ADMIN.password);
  await page.locator('button[type="submit"]').click();
});

Then('I am back on my club dashboard', async ({ page }) => {
  await expect(page.getByRole('heading', { name: /welcome back/i })).toBeVisible();
  await expect(page).toHaveURL(/\/$/);
});

const rotationEmail = `rotate-${randomUUID()}@example.test`;
const currentPassword = `Aa1-${randomUUID()}`;
const nextPassword = `Bb2-${randomUUID()}`;

When('an existing administrator without password metadata signs in', async ({ page }) => {
  const url = new URL(process.env.E2E_REAL_BACKEND_SUPABASE_URL ?? '');
  if (!['localhost', '127.0.0.1'].includes(url.hostname)) throw new Error('Expected local Auth');
  const key = process.env.E2E_REAL_BACKEND_SERVICE_KEY;
  if (!key) throw new Error('Missing local fixture service key');
  const endpoint = new URL('/auth/v1/admin/users', url).href;
  const headers = { apikey: key, Authorization: 'Bearer ' + key };
  const created = await page.request.post(endpoint, {
    headers,
    data: {
      email: rotationEmail,
      password: currentPassword,
      email_confirm: true,
      user_metadata: { password_length: currentPassword.length },
    },
  });
  expect(created.ok()).toBe(true);
  const { id } = await created.json();
  const legacy = await page.request.put(endpoint + '/' + id, {
    headers,
    data: {
      user_metadata: { password_length: null },
    },
  });
  expect(legacy.ok()).toBe(true);
  expect((await legacy.json()).user_metadata?.password_length ?? null).toBeNull();
  await page.goto('/');
  await page.locator('#email').fill(rotationEmail);
  await page.locator('#password').fill(currentPassword);
  await page.locator('button[type="submit"]').click();
});

When('that administrator changes their password in Account Settings', async ({ page }) => {
  await expect(page).toHaveURL(/\/organizations\/new$/);
  await page.goto('/account');
  await page.getByLabel('New Password', { exact: true }).fill(nextPassword);
  await page.getByLabel('Confirm Password', { exact: true }).fill(nextPassword);
  const update = page.getByRole('button', { name: 'Update Password' });
  await expect(update).toBeDisabled();
  await page.getByLabel('Current Password', { exact: true }).fill(currentPassword);
  await update.click();
  await expect(page.getByText('Password updated.', { exact: true })).toBeVisible();
});

Then('that administrator can sign back in with the new password', async ({ page }) => {
  await page.getByRole('button', { name: /^Account menu/ }).click();
  await page.getByRole('menuitem', { name: 'Sign out' }).click();
  await page.locator('#email').fill(rotationEmail);
  await page.locator('#password').fill(nextPassword);
  await page.locator('button[type="submit"]').click();
  await expect(page).toHaveURL(/\/organizations\/new$/);
  await page.goto('/account');
  await expect(page.getByLabel('Current Password', { exact: true })).toBeVisible();
});
