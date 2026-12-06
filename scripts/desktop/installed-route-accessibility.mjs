import assert from 'node:assert/strict';
import axe from 'axe-core';
import { expect } from '@playwright/test';
import { DESKTOP_SECTIONS } from '../../frontend/src/constants/desktopNavigation.js';

export async function checkRouteAccessibility(page) {
  const nav = page.getByRole('navigation', { name: 'Primary', exact: true });
  const themeOfPage = async () =>
    (await page.locator('html').getAttribute('data-theme')) ?? 'light';
  const original = await themeOfPage();
  assert.ok(['dark', 'light'].includes(original), 'The active theme must be recorded');
  const expected = DESKTOP_SECTIONS.map((section) => section.label).sort();
  const observed = (await nav.getByRole('link').allTextContents()).map((s) => s.trim());
  // The external website has its own accessibility suite.
  assert.deepEqual(
    observed.filter((s) => s !== 'Open SquadLogic in your browser').sort(),
    expected
  );
  await page.evaluate(axe.source);
  const findings = [];
  const covered = [];
  for (const theme of [original, original === 'light' ? 'dark' : 'light']) {
    if ((await themeOfPage()) !== theme) {
      await page
        .getByRole('button', { name: 'Switch to ' + theme + ' mode', exact: true })
        .press('Enter');
      await expect.poll(themeOfPage).toBe(theme);
    }
    for (const section of DESKTOP_SECTIONS) {
      const link = nav.getByRole('link', { name: section.label, exact: true });
      await link.focus();
      await page.keyboard.press('Tab');
      await page.keyboard.press('Shift+Tab');
      await expect(link).toBeFocused();
      assert.equal(
        await link.evaluate((a) => a.matches(':focus-visible')),
        true,
        'Keyboard focus on ' + section.label
      );
      await link.press('Enter');
      await expect(
        page.getByRole('heading', { name: section.label, level: 1, exact: true })
      ).toBeVisible();
      const main = page.getByRole('main').last();
      await expect(main).toBeVisible();
      await expect(
        main.getByRole('status').filter({ hasText: /^(Opening|Reading|Loading)\b/i })
      ).toHaveCount(0);
      const contentFocused = () =>
        main.evaluate((element) => element.contains(document.activeElement));
      for (let tabs = 0; tabs < 50 && !(await contentFocused()); tabs += 1) {
        await page.keyboard.press('Tab');
      }
      assert.ok(await contentFocused(), 'Tab could not reach ' + section.label);
      assert.ok(
        await page.evaluate(() => {
          const target = document.activeElement;
          return (
            target.matches(':focus-visible') &&
            target.getClientRects().length > 0 &&
            getComputedStyle(target).visibility === 'visible'
          );
        }),
        'Keyboard focus is hidden on ' + section.label
      );
      const audit = await page.evaluate(async () => {
        await document.fonts.ready;
        const result = await window.axe.run(document, {
          runOnly: {
            type: 'tag',
            values: ['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa', 'wcag22aa'],
          },
        });
        return {
          passes: result.passes.length,
          issues: result.violations.map((v) => ({
            rule: v.id,
            targets: v.nodes.map((n) => n.target),
          })),
        };
      });
      assert.ok(audit.passes > 0, 'No accessibility checks ran on ' + section.label);
      if (audit.issues.length)
        findings.push({ theme, section: section.label, issues: audit.issues });
      covered.push(theme + ' ' + section.label);
    }
  }
  await page
    .getByRole('button', { name: 'Switch to ' + original + ' mode', exact: true })
    .press('Enter');
  assert.equal(new Set(covered).size, expected.length * 2);
  assert.deepEqual(findings, [], 'Accessibility findings: ' + JSON.stringify(findings));
  return covered;
}
