// @vitest-environment node
import { mkdtempSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { afterEach, describe, expect, it } from 'vitest';
import { desktopBuildOptions } from '../scripts/desktop/build.mjs';
import { checkDesktopAssets } from '../scripts/desktop/check-assets.mjs';

const root = fileURLToPath(new URL('../', import.meta.url));
const read = (name) => readFileSync(path.join(root, name), 'utf8');
const pkg = JSON.parse(read('package.json'));
const base = JSON.parse(read('src-tauri/tauri.conf.json'));
const env = {
  VITE_OFFICIAL_SITE_URL: 'https://squadlogic.secureyour.tech',
  VITE_SUPABASE_URL: 'https://mmwupqsjkikqzvmdvuzm.supabase.co',
  VITE_SUPABASE_ANON_KEY: 'sb_publishable_example',
  VITE_TURNSTILE_SITE_KEY: 'publicExampleKey',
};
const options = (flags = [], raw = env, version = pkg.version) =>
  desktopBuildOptions(flags, raw, version, '1234abcd');

describe('the privately installed application', () => {
  it('uses the same version for the package, native executable and bundled UI', () => {
    expect(base.version).toBe('../package.json');
    expect(read('src-tauri/Cargo.toml')).toContain('version = "' + pkg.version + '"');
    const { config, buildVersion } = options();
    expect(config.version).toBe(pkg.version);
    expect(buildVersion).toBe(config.version);
    expect(base.build.frontendDist).toBe('../dist');
    expect(base.build.beforeBuildCommand).toContain('npm run frontend:build');
    expect(base.bundle.targets).toEqual(['nsis']);
    expect(base.bundle.windows.nsis.installMode).toBe('currentUser');
  });

  it('uses the same identity and a lower numeric version for upgrade exercises', () => {
    expect(options(['--predecessor'], env, '1.2.0').buildVersion).toBe('1.1.99');
    expect(options(['--predecessor'], env, '1.2.5').buildVersion).toBe('1.2.4');
    expect(options(['--predecessor']).config).not.toHaveProperty('identifier');
    expect(() => options([], env, '1.2.65536')).toThrow('65535');
    expect(() => options(['--predecessor'], env, '0.0.0')).toThrow('No lower');
  });

  it('restricts a disposable local database to its own named installation and profile', () => {
    const localEnv = { ...env, VITE_SUPABASE_URL: 'http://127.0.0.1:45721' };
    expect(() => options([], localEnv)).toThrow('origin');
    const { config } = options(['--local-qa'], localEnv);
    expect(config.identifier).toBe(base.identifier + '.qa');
    expect(config.productName).not.toBe(base.productName);
    expect(config.mainBinaryName).toBe('squadlogic-qa');
    expect(config.app.security.csp['connect-src']).toContain('ws://127.0.0.1:45721');
    expect(config.app.security.csp['connect-src']).not.toContain('supabase.co');
  });

  it('rejects a mock, an incorrect destination and a hosted build without its challenge', () => {
    expect(() => options([], { ...env, VITE_USE_MOCK_SUPABASE: 'true' })).toThrow('real backend');
    expect(() => options([], { ...env, VITE_OFFICIAL_SITE_URL: 'http://example.org' })).toThrow(
      'official HTTPS'
    );
    expect(() => options([], { ...env, VITE_TURNSTILE_SITE_KEY: '' })).toThrow('Turnstile');
    expect(() => options(['--ci-smoke'], env)).toThrow('origin');
    expect(() => options(['--local-qa', '--ci-smoke'])).toThrow('incompatible');
  });
});

describe('packaged frontend contents', () => {
  let directory;
  afterEach(() => {
    if (directory) rmSync(directory, { recursive: true, force: true });
  });
  it('fails if the index references an absent asset, even when the entry exists', () => {
    directory = mkdtempSync(path.join(tmpdir(), 'squadlogic-assets-'));
    mkdirSync(path.join(directory, 'assets'));
    writeFileSync(
      path.join(directory, 'index.html'),
      '<script src="/assets/index.js"></script><link href="/assets/app.css">'
    );
    writeFileSync(path.join(directory, 'assets/index.js'), 'export {};');
    expect(() => checkDesktopAssets(directory)).toThrow('/assets/app.css');
    writeFileSync(path.join(directory, 'assets/app.css'), 'body {}');
    expect(() => checkDesktopAssets(directory)).not.toThrow();
    writeFileSync(path.join(directory, 'index.html'), '<html></html>');
    expect(() => checkDesktopAssets(directory)).toThrow('Missing desktop entry');
  });
});
