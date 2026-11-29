// Connect only to the isolated WebView2 instance started by windows-pilot.ps1.
import assert from 'node:assert/strict';
import { setTimeout as delay } from 'node:timers/promises';
import { chromium, expect } from '@playwright/test';
import { checkLocalWorkspace } from './installed-local-workspace.mjs';

const [port, version, revision, phase, marker, configuration, localReference, appPid] =
  process.argv.slice(2);
assert.match(port ?? '', /^\d{1,5}$/);
assert.ok(Number(port) > 0 && Number(port) < 65536);
assert.match(version ?? '', /^\d+\.\d+\.\d+$/);
assert.match(revision ?? '', /^[0-9a-f]{8}$/);
assert.ok(['cold-default', 'initial', 'relaunch', 'upgraded', 'clean'].includes(phase));
assert.match(marker ?? '', /^[a-f0-9-]{36}$/);
assert.ok(['ci-smoke', 'hosted', 'offline', 'offline-smoke'].includes(configuration));
const offline = configuration === 'offline' || configuration === 'offline-smoke';

const endpoint = `http://127.0.0.1:${port}`;
const webOrigin = 'https://tauri.localhost';
const deadline = Date.now() + 60_000;
let ready = false;
let endpointResponded = false;
let pageCount = 0;
while (Date.now() < deadline && !ready) {
  try {
    const response = await fetch(`${endpoint}/json/list`, { signal: AbortSignal.timeout(1500) });
    if (response.ok) {
      endpointResponded = true;
      const targets = await response.json();
      pageCount = targets.filter((target) => target.type === 'page').length;
      ready = targets.some(
        (target) => target.type === 'page' && new URL(target.url).origin === webOrigin
      );
    }
  } catch (error) {
    // The local debugging socket is created during WebView2 startup.
    if (error.cause?.code !== 'ECONNREFUSED' && error.name !== 'TimeoutError') throw error;
  }
  if (!ready) await delay(300);
}
assert.ok(
  ready,
  `The bundled WebView2 page did not open (endpoint responded: ${endpointResponded}, pages: ${pageCount}).`
);

const browser = await chromium.connectOverCDP(endpoint, { timeout: 15_000 });
async function checkProfile(page) {
  const key = 'squadlogic.installed-pilot.qa';
  const saved = await page.evaluate((storageKey) => localStorage.getItem(storageKey), key);
  if (phase === 'initial' || phase === 'clean') {
    assert.equal(saved, null, 'Fresh install unexpectedly recovered earlier profile data.');
  } else {
    assert.equal(saved, marker, 'The exact earlier WebView profile did not survive.');
  }
  if (phase === 'initial') {
    await page.evaluate(
      ([storageKey, value]) => localStorage.setItem(storageKey, value),
      [key, marker]
    );
  }
  return saved;
}

try {
  const bundledPages = () =>
    browser.contexts().flatMap((context) =>
      context.pages().filter((page) => {
        const address = page.url();
        return address && new URL(address).origin === webOrigin;
      })
    );
  // A WebView target may exist before Playwright receives its first frame navigation.
  await expect.poll(() => bundledPages().length, { timeout: 20_000 }).toBe(1);
  const [page] = bundledPages();
  page.setDefaultTimeout(20_000);
  await page.bringToFront();
  const buildInfo = page.getByText(`Desktop ${version} (${revision})`, { exact: true });
  await buildInfo.waitFor();
  const storage = {};
  if (offline) {
    assert.ok(localReference, 'Missing local workspace reference file.');
    storage.league = await checkLocalWorkspace(page, phase, marker, localReference, appPid);
    assert.equal(new URL(page.url()).origin, webOrigin);
  } else {
    if (configuration === 'hosted') {
      const workspace = page.getByRole('link', { name: 'Open league workspace', exact: true });
      const hostedOrigin = 'https://squadlogic.secureyour.tech';
      let requested = false;
      let requestFailed = false;
      const isWorkspace = (request) =>
        request.isNavigationRequest() &&
        request.frame() === page.mainFrame() &&
        new URL(request.url()).origin === hostedOrigin;
      page.on('request', (request) => {
        if (isWorkspace(request)) requested = true;
      });
      page.on('requestfailed', (request) => {
        if (isWorkspace(request)) requestFailed = true;
      });
      await workspace.focus();
      await expect(workspace).toBeFocused();
      try {
        await Promise.all([
          page.waitForURL((url) => url.origin === hostedOrigin, {
            waitUntil: 'commit',
            timeout: 30_000,
          }),
          workspace.press('Enter'),
        ]);
      } catch (error) {
        // A public CI log can report the expected origin and control state without a page's
        // actual URL, query, body or field values.
        const origin = new URL(page.url()).origin;
        const onLauncher = origin === webOrigin;
        const focused =
          onLauncher && (await workspace.evaluate((link) => link === document.activeElement));
        throw new Error(
          `Workspace navigation failed (on launcher: ${onLauncher}, on hosted origin: ${origin === hostedOrigin}, link focused: ${focused}, began request: ${requested}, request failed: ${requestFailed}).`,
          { cause: error }
        );
      }
    }
    const heading = page.getByRole('heading', { name: 'Sign in to manage schedules', exact: true });
    await heading.waitFor();
    await page.getByLabel('Email', { exact: true }).waitFor();
    await page.getByLabel('Password', { exact: true }).waitFor();
    await page.getByRole('button', { name: 'Sign In', exact: true }).waitFor();

    const forgot = page.getByRole('button', { name: 'Forgot Password?' });
    await forgot.focus();
    await page.keyboard.press('Enter');
    await page.getByRole('heading', { name: 'Reset your password' }).waitFor();
    await page.getByRole('button', { name: 'Back to Sign In' }).click();
    await heading.waitFor();
    if (configuration === 'hosted') {
      // The actual league session lives on the official origin. Use a harmless
      // marker while signed out so CI can exercise this profile independently.
      assert.equal(new URL(page.url()).origin, 'https://squadlogic.secureyour.tech');
      storage.hosted = await checkProfile(page);
      await page.goBack({ waitUntil: 'domcontentloaded', timeout: 30_000 });
      assert.equal(new URL(page.url()).origin, webOrigin);
      await buildInfo.waitFor();
    }

    // A synthetic marker exercises origin-scoped storage across actual process exits and
    // installations. The hosted credentialed acceptance separately checks a real session.
    storage.bundled = await checkProfile(page);
  }
  if (process.env.SQUADLOGIC_PROFILE_PROOF && phase !== 'cold-default') {
    const observation = {
      proof: process.env.SQUADLOGIC_PROFILE_PROOF,
      version,
      revision,
      phase,
      marker,
      storage,
    };
    console.log('SquadLogic-Profile: ' + JSON.stringify(observation));
  }
  console.log(
    `Verified installed ${offline ? 'local workspace' : 'login and keyboard recovery'}, build ${version} (${revision}), ${phase}.`
  );
} finally {
  // Closing a CDP attachment disconnects the Playwright client. The harness separately closes
  // the actual Windows process through its main window and verifies that it exited.
  await browser.close();
}
