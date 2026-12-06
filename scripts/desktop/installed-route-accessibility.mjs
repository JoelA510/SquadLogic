import assert from 'node:assert/strict';
import axe from 'axe-core';
import { expect } from '@playwright/test';
import { DESKTOP_SECTIONS } from '../../frontend/src/constants/desktopNavigation.js';

// Compare the pixels of the focused ring with the same focused control painted with its
// resting outline and shadow. This also detects rings drawn by a containing label or group.
async function hasPaintedFocus(page) {
  const marker = 'data-squadlogic-focus-probe';
  const freeze = await page.addStyleTag({ content: '* { transition: none !important; }' });
  try {
    const probes = await page.evaluate((marker) => {
      const target = document.activeElement;
      if (
        !(target instanceof HTMLElement) ||
        !target.matches(':focus-visible') ||
        !target.getClientRects().length ||
        getComputedStyle(target).visibility !== 'visible'
      )
        return null;
      const chain = [];
      for (let node = target; node; node = node.parentElement) chain.push(node);
      const ring = (node) => {
        const css = getComputedStyle(node);
        return { outline: css.outline, offset: css.outlineOffset, shadow: css.boxShadow };
      };
      const focused = chain.map(ring);
      target.blur();
      const resting = chain.map(ring);
      target.focus({ preventScroll: true });
      if (document.activeElement !== target) return null;
      const candidates = [];
      for (const [i, node] of chain.entries()) {
        const on = focused[i],
          off = resting[i];
        if (on.outline === off.outline && on.offset === off.offset && on.shadow === off.shadow)
          continue;
        const rect = node.getBoundingClientRect();
        const x = Math.max(0, Math.floor(rect.left) - 8),
          y = Math.max(0, Math.floor(rect.top) - 8);
        const width = Math.min(innerWidth, Math.ceil(rect.right) + 8) - x;
        const height = Math.min(innerHeight, Math.ceil(rect.bottom) + 8) - y;
        if (width <= 0 || height <= 0) continue;
        node.setAttribute(marker, String(i));
        candidates.push({
          clip: { x, y, width, height },
          resting: `[${marker}="${i}"] { outline: ${off.outline} !important;
          outline-offset: ${off.offset} !important; box-shadow: ${off.shadow} !important; }`,
        });
      }
      return candidates;
    }, marker);
    for (const probe of probes ?? []) {
      const options = { clip: probe.clip, animations: 'disabled', caret: 'hide' };
      const focused = await page.screenshot(options);
      const resting = await page.screenshot({ ...options, style: probe.resting });
      if (!focused.equals(resting)) return true;
    }
    return false;
  } finally {
    await page
      .locator('[' + marker + ']')
      .evaluateAll((nodes, attr) => nodes.forEach((node) => node.removeAttribute(attr)), marker);
    await freeze.evaluate((node) => node.remove());
  }
}

async function checkFocusIndicator(page, label, plant) {
  assert.ok(await hasPaintedFocus(page), 'No painted keyboard focus on ' + label);
  if (!plant) return;
  // The focused element still matches :focus-visible and has a nonzero outline width.
  // The transparent ring must produce no visible change on the control or its wrapper.
  const suppressed = await page.addStyleTag({
    content: `
    * { outline: none !important; box-shadow: none !important; }
    :focus-visible, :focus-within { outline: 2px solid transparent !important; }
  `,
  });
  try {
    assert.ok(await page.evaluate(() => document.activeElement.matches(':focus-visible')));
    assert.equal(await hasPaintedFocus(page), false, 'An invisible ring passed on ' + label);
  } finally {
    await suppressed.evaluate((node) => node.remove());
  }
}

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
      await checkFocusIndicator(
        page,
        section.label + ' navigation link in ' + theme,
        section === DESKTOP_SECTIONS[0]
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
      // The file picker draws its ring on the surrounding label.
      await checkFocusIndicator(
        page,
        section.label + ' content in ' + theme,
        section.path === '/coaches'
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
