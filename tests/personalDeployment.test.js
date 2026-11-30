import { readFileSync } from 'node:fs';
import http from 'node:http';
import { afterEach, describe, expect, it } from 'vitest';
import {
  parseDesktopCapabilities,
  parseDesktopDeploymentDescriptor,
  validateDeployment,
} from '../packages/core/src/desktop/deployment.js';
import { checkPersonalDeployment } from '../scripts/desktop/check-personal-deployment.mjs';

const key = 'sb_publishable_synthetic_example';
const clientId = '9dfdaa6f-c490-49ee-a9b6-ea0ba66067a8';
const config = {
  apiOrigin: 'https://project.example',
  authOrigin: 'https://league.example',
  publicKey: key,
};
const healthy = {
  product: 'SquadLogic',
  protocolVersion: 1,
  snapshotSchemaVersion: 1,
  archiveSchemaVersion: 16,
  capabilities: ['organization_snapshot', 'reviewed_apply', 'version_restore'],
};

describe('personal deployment configuration', () => {
  it('accepts the archive version written by this Windows release', () => {
    const model = readFileSync('src-tauri/src/local_archives/model.rs', 'utf8');
    const version = /const ARCHIVE_SCHEMA_VERSION: u32 = (\d+);/.exec(model);
    expect(version).not.toBeNull();
    expect(parseDesktopCapabilities(healthy).archiveSchemaVersion).toBe(Number(version[1]));
  });
  it('checks the consent descriptor against the selected project and refuses unexpected credential fields', () => {
    const descriptor = { product: 'SquadLogic', clientId, apiOrigin: config.apiOrigin };
    expect(parseDesktopDeploymentDescriptor(descriptor, config.apiOrigin)).toEqual(descriptor);
    expect(
      parseDesktopDeploymentDescriptor({ ...descriptor, publicKey: key }, config.apiOrigin, {
        expectedPublicKey: key,
      })
    ).toEqual({ ...descriptor, publicKey: key });
    expect(() =>
      parseDesktopDeploymentDescriptor({ ...descriptor, publicKey: key }, config.apiOrigin, {
        expectedPublicKey: 'sb_publishable_other',
      })
    ).toThrow('same publishable');
    expect(() =>
      parseDesktopDeploymentDescriptor(
        { ...descriptor, publicKey: 'sb_secret_private' },
        config.apiOrigin
      )
    ).toThrow('publishable');
    expect(() => parseDesktopDeploymentDescriptor(descriptor, 'https://different.example')).toThrow(
      'different'
    );
    expect(() =>
      parseDesktopDeploymentDescriptor({ ...descriptor, clientId: 'wrong' }, config.apiOrigin)
    ).toThrow('public OAuth');
    expect(() =>
      parseDesktopDeploymentDescriptor(
        { ...descriptor, clientSecret: 'synthetic' },
        config.apiOrigin
      )
    ).toThrow('public OAuth');
  });
  const token = (role) =>
    `eyJhbGciOiJIUzI1NiJ9.${Buffer.from(JSON.stringify({ role })).toString('base64url')}.signature`;
  it('retains independently named API and authorization origins and accepts a legacy public key', () => {
    expect(validateDeployment({ ...config, apiOrigin: config.apiOrigin + '/' })).toEqual(config);
    expect(validateDeployment({ ...config, apiOrigin: 'https://PROJECT.example:443/' })).toEqual(
      config
    );
    expect(validateDeployment({ ...config, publicKey: token('anon') }).publicKey).toBe(
      token('anon')
    );
  });
  it.each(['sb_secret_synthetic_example', token('service_role'), token('authenticated'), 'opaque'])(
    'rejects unrecognized or privileged keys before contacting a project',
    (publicKey) => {
      expect(() => validateDeployment({ ...config, publicKey })).toThrow('publishable');
    }
  );
  it.each([
    'https://user@site.example',
    'http://site.example',
    'https://site.example/api',
    'https://site.example/?query=1',
    'https://site.example/#hash',
  ])('requires an HTTPS origin for both addresses', (value) => {
    for (const field of ['apiOrigin', 'authOrigin']) {
      expect(() => validateDeployment({ ...config, [field]: value })).toThrow('origin');
    }
  });
  it('refuses loopback HTTP for normal connections', () => {
    expect(() => validateDeployment({ ...config, apiOrigin: 'http://127.0.0.1:54321' })).toThrow(
      'origin'
    );
  });
  it.each([
    null,
    { ...healthy, product: 'Other' },
    { ...healthy, protocolVersion: 2 },
    { ...healthy, archiveSchemaVersion: 5 },
    { ...healthy, archiveSchemaVersion: 17 },
    { ...healthy, snapshotSchemaVersion: 2 },
    { ...healthy, snapshotSchemaVersion: undefined },
    { ...healthy, capabilities: ['organization_snapshot'] },
  ])('refuses an incompatible project or incomplete sync deployment', (value) => {
    expect(() => parseDesktopCapabilities(value)).toThrow();
  });
});

describe('operator connection check', () => {
  let server;
  afterEach(async () => {
    if (server) await new Promise((resolve) => server.close(resolve));
  });
  async function atServer(handle) {
    server = http.createServer(handle);
    await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
    const address = server.address();
    if (!address || typeof address === 'string') throw new Error('Expected loopback TCP listener');
    const local = `http://127.0.0.1:${address.port}`;
    return { ...config, apiOrigin: local, authOrigin: local };
  }
  it('calls only the named read-only capability function using the public key', async () => {
    const seen = [];
    const deployment = await atServer((request, response) => {
      seen.push([
        request.method,
        request.url,
        request.headers.apikey,
        request.headers.authorization,
      ]);
      const value =
        request.url === '/.well-known/squadlogic-desktop.json'
          ? { product: 'SquadLogic', clientId, apiOrigin: deployment.apiOrigin }
          : healthy;
      response.writeHead(200, { 'Content-Type': 'application/json' }).end(JSON.stringify(value));
    });
    expect(await checkPersonalDeployment(deployment, { allowLocalTest: true })).toEqual(healthy);
    expect(seen).toEqual([
      ['POST', '/rest/v1/rpc/desktop_sync_capabilities', key, undefined],
      ['GET', '/.well-known/squadlogic-desktop.json', undefined, undefined],
    ]);
  });
  it('does not forward the public credential to a redirect or print an arbitrary response', async () => {
    let count = 0;
    const deployment = await atServer((request, response) => {
      count++;
      response.writeHead(302, { Location: '/moved' }).end();
    });
    await expect(checkPersonalDeployment(deployment, { allowLocalTest: true })).rejects.toThrow(
      'redirect'
    );
    expect(count).toBe(1);
  });
  it('refuses an otherwise valid descriptor served with a media type the consent page cannot use', async () => {
    const deployment = await atServer((request, response) => {
      const descriptor = request.url === '/.well-known/squadlogic-desktop.json';
      const value = descriptor
        ? { product: 'SquadLogic', clientId, apiOrigin: deployment.apiOrigin }
        : healthy;
      response
        .writeHead(200, { 'Content-Type': descriptor ? 'text/plain' : 'application/json' })
        .end(JSON.stringify(value));
    });
    await expect(checkPersonalDeployment(deployment, { allowLocalTest: true })).rejects.toThrow(
      'application/json'
    );
  });
  it('explains an absent migration without including response contents', async () => {
    const deployment = await atServer((request, response) => {
      response.writeHead(404).end('sensitive context');
    });
    await expect(checkPersonalDeployment(deployment, { allowLocalTest: true })).rejects.toThrow(
      'migrations'
    );
  });
});
