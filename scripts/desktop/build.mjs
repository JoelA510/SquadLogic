import { execFileSync, spawnSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { validateClientEnv } from '../../frontend/src/envRules.js';

const root = fileURLToPath(new URL('../../', import.meta.url));
const require = createRequire(import.meta.url);
const packageInfo = JSON.parse(readFileSync(path.join(root, 'package.json'), 'utf8'));
const base = JSON.parse(readFileSync(path.join(root, 'src-tauri/tauri.conf.json'), 'utf8'));
const official = 'https://squadlogic.secureyour.tech';
const service = 'https://mmwupqsjkikqzvmdvuzm.supabase.co';

function connectedEndpoint(raw, local, ci) {
  const { env, problems } = validateClientEnv(raw, { production: true });
  if (problems.length || env.isMockMode || raw.VITE_USE_MOCK_SUPABASE === 'true') {
    throw new Error('The installer needs valid public client settings for a real backend');
  }
  if (raw.VITE_OFFICIAL_SITE_URL !== official) throw new Error('Missing official HTTPS site');
  const api = new URL(env.supabaseUrl);
  if (
    local
      ? !/^http:\/\/127\.0\.0\.1:\d+$/.test(api.origin)
      : api.origin !== (ci ? 'https://project-ref.supabase.co' : service)
  ) {
    throw new Error('Unexpected desktop backend origin for this build');
  }
  if (api.href !== api.origin + '/' || api.username || api.password) {
    throw new Error('Unexpected desktop backend URL');
  }
  if (!local && !ci && !env.turnstileSiteKey) {
    throw new Error('The hosted installer needs its public Turnstile site key');
  }
  return api;
}

export function desktopBuildOptions(args, raw, version, revision) {
  const flags = new Set(args);
  const modes = ['--offline-smoke', '--connected', '--ci-smoke', '--local-qa'];
  if (
    args.some((arg) => arg !== '--predecessor' && !modes.includes(arg)) ||
    modes.filter((mode) => flags.has(mode)).length > 1
  ) {
    throw new Error('Unknown or incompatible desktop build options');
  }
  if (!/^[0-9a-f]{8}$/.test(revision)) throw new Error('Desktop build needs a source revision');
  if (!/^\d+\.\d+\.\d+$/.test(version)) throw new Error('Invalid Windows package version');
  const parts = version.split('.').map(Number);
  if (parts.some((n) => n > 65535)) throw new Error('Windows version component exceeds 65535');
  if (flags.has('--predecessor')) {
    const last = parts.findLastIndex((n) => n > 0);
    if (last === -1) throw new Error('No lower Windows version');
    parts[last]--;
    parts.fill(99, last + 1);
  }
  const buildVersion = parts.join('.');
  const local = flags.has('--local-qa');
  const ci = flags.has('--ci-smoke');
  const hosted = flags.has('--connected');
  const offline = !hosted && !ci && !local;
  const api = offline ? null : connectedEndpoint(raw, local, ci);
  const csp = base.app.security.csp;
  const workspaceCsp = api
    ? {
        ...csp,
        'connect-src': csp['connect-src']
          .replaceAll(new URL(service).host, api.host)
          .replace('https://' + api.host, api.origin)
          .replace('wss://' + api.host, api.origin.replace(/^http/, 'ws')),
      }
    : {
        ...csp,
        'script-src': "'self'",
        'frame-src': "'none'",
        'connect-src': "'self' ipc: https://ipc.localhost",
      };
  const config = {
    version: buildVersion,
    app: {
      windows: [
        { ...base.app.windows[0], title: `SquadLogic Desktop ${buildVersion} (${revision})` },
      ],
      security: { csp: workspaceCsp },
    },
  };
  if (local) {
    config.identifier = base.identifier + '.qa';
    config.productName = 'SquadLogic QA';
    // NSIS identifies a running instance by executable name during upgrades.
    config.mainBinaryName = 'squadlogic-qa';
  }
  const clientEnv = {
    VITE_USE_MOCK_SUPABASE: 'false',
    VITE_SUPABASE_PERSISTENCE_URL: api ? new URL('/functions/v1', api).href : '',
    SQUADLOGIC_QA_API: local ? api.origin : '',
    SQUADLOGIC_DESKTOP_LOCAL_WORKSPACE: String(offline),
    SQUADLOGIC_HOSTED_WORKSPACE: String(hosted),
  };
  if (offline) {
    // Vite also reads .env files. Empty values prevent a builder's cloud configuration
    // from becoming part of the local frontend or starting telemetry during first launch.
    Object.assign(clientEnv, {
      VITE_OFFICIAL_SITE_URL: official,
      VITE_SUPABASE_URL: '',
      VITE_SUPABASE_ANON_KEY: '',
      VITE_TURNSTILE_SITE_KEY: '',
      VITE_SENTRY_DSN: '',
      VITE_DEMO_ENABLED: 'false',
    });
  }
  return { config, clientEnv, buildVersion, revision };
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  if (process.platform !== 'win32' || process.arch !== 'x64')
    throw new Error('Use an x64 Windows build host');
  const revision = execFileSync('git', ['rev-parse', 'HEAD'], { cwd: root, encoding: 'utf8' })
    .trim()
    .slice(0, 8);
  const { config, clientEnv, buildVersion } = desktopBuildOptions(
    process.argv.slice(2),
    process.env,
    packageInfo.version,
    revision
  );
  const nativeRoot = path.join(root, 'src-tauri');
  const identifier = config.identifier ?? base.identifier;
  const helperTarget = path.resolve(
    nativeRoot,
    process.env.CARGO_TARGET_DIR || 'target',
    'installer-tools',
    identifier
  );
  const helperBuild = execFileSync(
    'cargo',
    [
      'rustc',
      '--locked',
      '--release',
      '--target-dir',
      helperTarget,
      '-p',
      'squadlogic-profile-cleanup',
      '--message-format=json-render-diagnostics',
      '--',
      '-C',
      'target-feature=+crt-static',
    ],
    {
      cwd: nativeRoot,
      env: { ...process.env, SQUADLOGIC_PROFILE_IDENTIFIER: identifier },
      encoding: 'utf8',
    }
  );
  const helper = helperBuild
    .trim()
    .split('\n')
    .map((line) => JSON.parse(line))
    .find(
      (message) =>
        message.reason === 'compiler-artifact' &&
        message.target.name === 'squadlogic-profile-cleanup' &&
        message.executable
    )?.executable;
  if (!helper) throw new Error('Cargo did not produce the installer profile cleanup executable');
  const cli = require.resolve('@tauri-apps/cli/tauri.js');
  const result = spawnSync(
    process.execPath,
    [cli, 'build', '--config', JSON.stringify(config), '--', '--locked'],
    {
      cwd: root,
      stdio: 'inherit',
      env: {
        ...process.env,
        ...clientEnv,
        SQUADLOGIC_DESKTOP_VERSION: buildVersion,
        SQUADLOGIC_DESKTOP_REVISION: revision,
        SQUADLOGIC_PROFILE_HELPER: helper,
      },
    }
  );
  if (result.error) throw result.error;
  process.exitCode = result.status ?? 1;
}
