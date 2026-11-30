import { expect } from '@playwright/test';

// How the installed-build checks move around the offline workspace's shell: the drawer, the
// league switcher in the top bar and the account menu.

/** The open league's name, which carries its id. */
export const openLeague = (page) => page.locator('span[data-league-id]');

/** Opens a section from the drawer and waits for its page heading. */
export async function openSection(page, name) {
  await page
    .getByRole('navigation', { name: 'Primary', exact: true })
    .getByRole('link', { name, exact: true })
    .click();
  await expect(page.getByRole('heading', { level: 1, name, exact: true })).toBeVisible();
}

/** Returns from the open league to the list of local leagues. */
export async function closeLeague(page) {
  await page.getByRole('button', { name: /^Active League: / }).click();
  await page.getByRole('menuitem', { name: 'All local leagues', exact: true }).click();
  await expect(page.getByRole('heading', { name: 'Local leagues', exact: true })).toBeVisible();
}

/** Chooses an entry of the account menu: a profile action. */
export async function accountAction(page, name) {
  await page.getByRole('button', { name: /^Account menu for / }).click();
  await page.getByRole('menuitem', { name, exact: true }).click();
}
