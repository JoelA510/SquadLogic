// @vitest-environment node
import { mkdtempSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import http from 'node:http';
import { fileURLToPath } from 'node:url';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { desktopBuildOptions } from '../scripts/desktop/build.mjs';
import { checkDesktopAssets } from '../scripts/desktop/check-assets.mjs';
import { startOfflineGuard } from '../scripts/desktop/offline-network-guard.mjs';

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

  it.each([{ flags: [] }, { flags: ['--offline-smoke'] }])(
    'builds the local workspace with an offline runtime and no service credentials ($flags)',
    ({ flags }) => {
      const { config, clientEnv } = desktopBuildOptions(flags, {}, pkg.version, '1234abcd');
      expect(base.bundle.windows.webviewInstallMode).toEqual({
        type: 'offlineInstaller',
        silent: true,
      });
      expect(clientEnv.SQUADLOGIC_DESKTOP_LOCAL_WORKSPACE).toBe('true');
      expect(clientEnv.SQUADLOGIC_HOSTED_WORKSPACE).toBe('false');
      expect(clientEnv.VITE_SUPABASE_URL).toBe('');
      expect(clientEnv.VITE_SUPABASE_PERSISTENCE_URL).toBe('');
      expect(config.app.security.csp['connect-src']).toBe("'self' ipc: https://ipc.localhost");
    }
  );

  it('does not embed unrelated build-host settings in the local application', () => {
    const { clientEnv } = options([], {
      ...env,
      VITE_USE_MOCK_SUPABASE: 'true',
      VITE_SUPABASE_PERSISTENCE_URL: 'https://example.invalid',
      VITE_SENTRY_DSN: 'https://example@example.invalid/1',
    });
    expect(clientEnv.VITE_SUPABASE_ANON_KEY).toBe('');
    expect(clientEnv.VITE_SUPABASE_PERSISTENCE_URL).toBe('');
    expect(clientEnv.VITE_TURNSTILE_SITE_KEY).toBe('');
    expect(clientEnv.VITE_SENTRY_DSN).toBe('');
    expect(clientEnv.VITE_USE_MOCK_SUPABASE).toBe('false');
  });

  it('restricts a disposable local database to its own named installation and profile', () => {
    const localEnv = { ...env, VITE_SUPABASE_URL: 'http://127.0.0.1:45721' };
    expect(() => options(['--connected'], localEnv)).toThrow('origin');
    const { config } = options(['--local-qa'], localEnv);
    expect(config.identifier).toBe(base.identifier + '.qa');
    expect(config.productName).not.toBe(base.productName);
    expect(config.mainBinaryName).toBe('squadlogic-qa');
    expect(config.app.security.csp['connect-src']).toContain('ws://127.0.0.1:45721');
    expect(config.app.security.csp['connect-src']).not.toContain('supabase.co');
  });

  it('rejects a mock, an incorrect destination and a hosted build without its challenge', () => {
    expect(() => options(['--connected'], { ...env, VITE_USE_MOCK_SUPABASE: 'true' })).toThrow(
      'real backend'
    );
    expect(() =>
      options(['--connected'], { ...env, VITE_OFFICIAL_SITE_URL: 'http://example.org' })
    ).toThrow('official HTTPS');
    expect(() => options(['--connected'], { ...env, VITE_TURNSTILE_SITE_KEY: '' })).toThrow(
      'Turnstile'
    );
    expect(options(['--connected']).clientEnv.SQUADLOGIC_DESKTOP_LOCAL_WORKSPACE).toBe('false');
    expect(options(['--connected']).clientEnv.SQUADLOGIC_HOSTED_WORKSPACE).toBe('true');
    expect(() => options(['--ci-smoke'], env)).toThrow('origin');
    expect(() => options(['--local-qa', '--ci-smoke'])).toThrow('incompatible');
    expect(() => options(['--connected', '--offline-smoke'])).toThrow('incompatible');
  });
});

describe('offline installed network evidence', () => {
  it('checks the live counter before reporting a quiet session', async () => {
    const request = vi.spyOn(http, 'request');
    try {
      const guard = await startOfflineGuard();
      expect(await guard.close()).toEqual({ requests: 0, runtimeConfiguration: 0 });
      expect(request).toHaveBeenCalledWith(
        expect.objectContaining({ host: '127.0.0.1', port: guard.port, method: 'CONNECT' })
      );
    } finally {
      request.mockRestore();
    }
  });

  it('rejects a control request counted as runtime traffic', async () => {
    const send = http.request.bind(http);
    const request = vi.spyOn(http, 'request').mockImplementationOnce((options) => {
      if (!options || typeof options !== 'object' || !('port' in options)) {
        throw new Error('Expected the local proxy port');
      }
      return send({
        host: '127.0.0.1',
        port: Number(options.port),
        method: 'CONNECT',
        path: 'config.edge.skype.com:443',
      });
    });
    try {
      await expect(startOfflineGuard()).rejects.toThrow('control request');
    } finally {
      request.mockRestore();
    }
  });

  it('observes zero untouched requests and refuses and counts HTTP and HTTPS proxy attempts', async () => {
    const unused = await startOfflineGuard();
    expect(await unused.close()).toEqual({ requests: 0, runtimeConfiguration: 0 });
    const guard = await startOfflineGuard();
    try {
      const response = await fetch(`http://127.0.0.1:${guard.port}/probe`);
      expect(response.status).toBe(503);
      for (const destination of [
        'example.invalid:443',
        'config.edge.skype.com:443',
        'config.edge.skype.com.example.invalid:443',
      ]) {
        const status = await new Promise((resolve, reject) => {
          const probe = http.request({
            host: '127.0.0.1',
            port: guard.port,
            method: 'CONNECT',
            path: destination,
          });
          probe.on('error', reject);
          probe.on('connect', (reply, socket) => {
            socket.destroy();
            resolve(reply.statusCode);
          });
          probe.end();
        });
        expect(status).toBe(503);
      }
    } finally {
      expect(await guard.close()).toEqual({ requests: 4, runtimeConfiguration: 1 });
    }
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
