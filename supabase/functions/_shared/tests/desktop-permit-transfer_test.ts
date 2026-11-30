import { assert, assertEquals } from 'https://deno.land/std@0.203.0/assert/mod.ts';
import { handlePermitTransfer } from '../desktopPermitTransfer.ts';

const org = '11111111-1111-4111-8111-111111111111';
const permit = '22222222-2222-4222-8222-222222222222';
const object = '33333333-3333-4333-8333-333333333333';
const snapshot = '44444444-4444-4444-8444-444444444444';
const api = 'https://deployment.example.test';
const config = { api, key: 'client-test' };
const credentials = { Authorization: 'Bearer synthetic-session' };
const bytes = new TextEncoder().encode('%PDF-test\n%%EOF');
const sha = Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256', bytes)), (b) =>
  b.toString(16).padStart(2, '0')
).join('');
const path = [org, permit, object + '.pdf'].join('/');
const file = {
  object_path: path,
  object_id: object,
  permit_id: permit,
  object_version: 'revision-1',
  mime: 'application/pdf',
  byte_length: bytes.length,
  sha256: sha,
};
const endpoint = api + '/functions/v1/desktop-permit-transfer?organizationId=' + org;
const get = () =>
  new Request(endpoint + '&snapshotId=' + snapshot + '&sha256=' + sha, {
    headers: credentials,
  });
const stored = (body: BodyInit = bytes, head: HeadersInit = { 'Content-Type': file.mime }) =>
  new Response(body, { headers: head });
Deno.test(
  'preparation hashes the actual current file using the selected administrator and object version',
  async () => {
    const calls: string[] = [];
    const send: typeof fetch = async (url, options) => {
      const location = String(url);
      calls.push(location);
      const headers = new Headers(options?.headers);
      assertEquals(headers.get('Authorization'), credentials.Authorization);
      assertEquals(headers.get('apikey'), config.key);
      assertEquals(options?.redirect, 'error');
      if (location.endsWith('/desktop_permit_files_to_verify')) {
        return Response.json([file]);
      }
      if (location.endsWith('/storage/v1/object/authenticated/facility-permits/' + path))
        return stored();
      assert(location.endsWith('/desktop_record_permit_digest'));
      assertEquals(JSON.parse(String(options?.body)), {
        p_organization_id: org,
        p_permit_id: permit,
        p_object_id: object,
        p_object_version: 'revision-1',
        p_sha256: sha,
      });
      return new Response(null, { status: 204 });
    };
    const result = await handlePermitTransfer(
      new Request(endpoint, { method: 'POST', headers: credentials }),
      config,
      send
    );
    assertEquals(result.status, 200);
    assertEquals(await result.json(), {
      organizationId: org,
      verified: 1,
      complete: true,
    });
    assertEquals(calls.length, 3);
  }
);
Deno.test('a frozen file exposes the expected bytes and native integrity headers', async () => {
  const result = await handlePermitTransfer(get(), config, (url, init) => {
    if (String(url).includes('/rpc/')) {
      assertEquals(JSON.parse(String(init?.body)), {
        p_organization_id: org,
        p_snapshot_id: snapshot,
        p_sha256: sha,
      });
      return Promise.resolve(Response.json(file));
    }
    return Promise.resolve(stored());
  });
  assertEquals(result.status, 200);
  assertEquals(result.headers.get('X-Content-SHA256'), sha);
  assertEquals(result.headers.get('Content-Length'), String(bytes.length));
  assertEquals(result.headers.get('Cache-Control'), 'no-store');
  assertEquals(new Uint8Array(await result.arrayBuffer()), bytes);
});
Deno.test(
  'a replaced, truncated, mislabeled or oversized file never produces a successful download',
  async () => {
    for (const make of [
      () => stored(new TextEncoder().encode('%PDF-TEST\n%%EOF')),
      () => stored(bytes.slice(0, -1)),
      () => stored(bytes, { 'Content-Type': 'image/png' }),
      () => stored(new Uint8Array(bytes.length + 1)),
      () => stored(new Uint8Array(bytes.length)),
    ]) {
      const result = await handlePermitTransfer(get(), config, (url) =>
        Promise.resolve(String(url).includes('/rpc/') ? Response.json(file) : make())
      );
      assertEquals(result.status, 409);
      assertEquals(result.headers.get('X-Content-SHA256'), null);
    }
  }
);
Deno.test('permission loss and an unexpected provider failure remain distinguishable', async () => {
  for (const [code, outcome] of [
    [401, 401],
    [403, 403],
    [503, 502],
  ]) {
    let calls = 0;
    const result = await handlePermitTransfer(get(), config, () => {
      calls++;
      return Promise.resolve(new Response(null, { status: code }));
    });
    assertEquals(result.status, outcome);
    assertEquals(calls, 1);
  }
});
Deno.test('unusable object identities are refused before a Storage request', async () => {
  for (const patch of [
    { object_path: path.replace(org, snapshot) },
    {
      byte_length: 10485761,
    },
    { object_path: '../another-document.pdf' },
  ]) {
    let calls = 0;
    const result = await handlePermitTransfer(get(), config, () => {
      calls++;
      return Promise.resolve(Response.json({ ...file, ...patch }));
    });
    assertEquals(result.status, 409);
    assertEquals(calls, 1);
  }
});
Deno.test(
  'a superseded reviewed digest stays recoverable and any other database failure does not',
  async () => {
    for (const [body, outcome] of [
      [{ code: 'PT409', message: 'The review changed.' }, 409],
      [{ code: 'XX000', message: 'internal error' }, 502],
      [null, 502],
    ] as const) {
      let calls = 0;
      const result = await handlePermitTransfer(get(), config, (url) => {
        calls++;
        assert(String(url).endsWith('/rpc/desktop_read_snapshot_permit'));
        return Promise.resolve(
          body === null
            ? new Response('<html>gateway</html>', { status: 500 })
            : Response.json(body, { status: 500 })
        );
      });
      assertEquals(result.status, outcome);
      assertEquals(calls, 1);
      assertEquals(result.headers.get('X-Content-SHA256'), null);
    }
  }
);

Deno.test(
  'a caller with no session is refused as unauthorized before the request is read',
  async () => {
    const bare = api + '/functions/v1/desktop-permit-transfer';
    for (const headers of [{}, { Authorization: 'Bearer ' + config.key }] as HeadersInit[]) {
      const response = await handlePermitTransfer(
        new Request(bare, { method: 'POST', headers }),
        config,
        () => {
          throw new Error('no request may leave for a caller with no session');
        }
      );
      assertEquals(response.status, 401);
      assertEquals(await response.json(), { error: 'Unauthorized' });
    }
  }
);
