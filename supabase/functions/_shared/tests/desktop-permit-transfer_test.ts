import { assert, assertEquals } from 'https://deno.land/std@0.203.0/assert/mod.ts';
import { handlePermitTransfer } from '../desktopPermitTransfer.ts';

const org = '11111111-1111-4111-8111-111111111111';
const permit = '22222222-2222-4222-8222-222222222222';
const object = '33333333-3333-4333-8333-333333333333';
const snapshot = '44444444-4444-4444-8444-444444444444';
const api = 'https://deployment.example.test';
const config = { api, key: 'client-test', recorder: 'deployment-test' };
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
const operation = '55555555-5555-4555-8555-555555555555';
const reserved = '66666666-6666-4666-8666-666666666666';
const place = [org, permit, reserved + '.pdf'].join('/');
const put = (body: BodyInit = bytes, head: HeadersInit = { 'Content-Type': file.mime }) =>
  new Request(endpoint + '&sha256=' + sha + '&operationId=' + operation, {
    method: 'PUT',
    headers: { ...credentials, ...head },
    body,
  });
const reservation = {
  organizationId: org,
  operationId: operation,
  sha256: sha,
  permitId: permit,
  objectPath: place,
  fileName: 'Field.pdf',
  mime: file.mime,
  size: bytes.length,
};
Deno.test('a sent document waits in the place its reviewed operation reserved', async () => {
  const calls: string[] = [];
  let uploaded: Uint8Array<ArrayBuffer> | null = null;
  const result = await handlePermitTransfer(put(), config, async (url, options) => {
    const location = String(url);
    calls.push(location);
    const headers = new Headers(options?.headers);
    if (!location.endsWith('/desktop_record_staged_permit_object')) {
      assertEquals(headers.get('Authorization'), credentials.Authorization);
    }
    if (location.endsWith('/desktop_reserve_permit_object')) {
      assertEquals(JSON.parse(String(options?.body)), {
        p_organization_id: org,
        p_operation_id: operation,
        p_sha256: sha,
      });
      return Response.json(reservation);
    }
    if (location.includes('/storage/v1/object/authenticated/facility-permits/')) {
      // The read-back: the deployment hashes what it actually wrote.
      assertEquals(location.endsWith(place), true);
      // It reads back exactly what the upload wrote.
      assert(uploaded !== null);
      return new Response(uploaded, { headers: { 'Content-Type': file.mime } });
    }
    if (location.includes('/storage/v1/object/facility-permits/')) {
      assertEquals(location.endsWith(place), true);
      assertEquals(headers.get('x-upsert'), 'true');
      assertEquals(headers.get('Content-Type'), file.mime);
      uploaded = new Uint8Array(await new Response(options?.body).arrayBuffer());
      return Response.json({ Key: place });
    }
    assert(location.endsWith('/desktop_record_staged_permit_object'));
    // The deployment's own credential records what it read; the caller's
    // session is not what asserts the digest.
    assertEquals(headers.get('Authorization'), 'Bearer deployment-test');
    assertEquals(headers.get('apikey'), 'deployment-test');
    assertEquals(JSON.parse(String(options?.body)), {
      p_organization_id: org,
      p_operation_id: operation,
      p_sha256: sha,
      p_content_sha256: sha,
    });
    return new Response(null, { status: 204 });
  });
  assertEquals(result.status, 200);
  // The receipt the native client checks, field for field.
  assertEquals(await result.json(), {
    organizationId: org,
    operationId: operation,
    sha256: sha,
    mime: file.mime,
    size: bytes.length,
  });
  assertEquals(uploaded, bytes);
  assertEquals(calls.length, 4);
});
Deno.test('nothing is stored for bytes, a length or a type the review did not record', async () => {
  for (const [body, head] of [
    // The same length and a valid signature: the digest alone differs.
    [new TextEncoder().encode('%PDF-tesX\n%%EOF'), undefined],
    [bytes.slice(0, -1), undefined],
    [new Uint8Array([...bytes, 10]), undefined],
    [bytes, { 'Content-Type': 'image/png' }],
  ] as const) {
    let stored = 0;
    const result = await handlePermitTransfer(
      put(body, head ?? { 'Content-Type': file.mime }),
      config,
      (url) => {
        if (String(url).includes('/storage/')) stored++;
        return Promise.resolve(Response.json(reservation));
      }
    );
    assertEquals(result.status, 409);
    assertEquals(stored, 0);
  }
});
Deno.test('a document the operation does not carry is refused before any upload', async () => {
  let stored = 0;
  const result = await handlePermitTransfer(put(), config, (url) => {
    if (String(url).includes('/storage/')) stored++;
    return Promise.resolve(
      Response.json({ code: '22023', message: 'not carried' }, { status: 400 })
    );
  });
  assertEquals(result.status, 409);
  assertEquals(stored, 0);
});
Deno.test(
  'a reservation that does not name this organization and permit is not uploaded to',
  async () => {
    for (const patch of [
      { objectPath: [org, reserved, reserved + '.pdf'].join('/') },
      { permitId: reserved },
      { size: 10485761 },
      { mime: 'text/plain' },
    ]) {
      let stored = 0;
      const result = await handlePermitTransfer(put(), config, (url) => {
        if (String(url).includes('/storage/')) stored++;
        return Promise.resolve(Response.json({ ...reservation, ...patch }));
      });
      assertEquals(result.status, 502);
      assertEquals(stored, 0);
    }
  }
);
Deno.test('without its own credential the deployment stages nothing', async () => {
  let calls = 0;
  const result = await handlePermitTransfer(put(), { api, key: config.key }, () => {
    calls++;
    return Promise.resolve(Response.json(reservation));
  });
  assertEquals(result.status, 503);
  assertEquals(calls, 0);
});
const cleanup = () => new Request(endpoint, { method: 'DELETE', headers: credentials });
Deno.test(
  'cleanup removes what the database offers as the caller and reports what is left',
  async () => {
    const other = [org, permit, '55555555-5555-4555-8555-555555555555.png'].join('/');
    const answers = [[other, path], [other]];
    const removals: unknown[] = [];
    const result = await handlePermitTransfer(cleanup(), config, (url, options) => {
      const location = String(url);
      const headers = new Headers(options?.headers);
      assertEquals(headers.get('Authorization'), credentials.Authorization);
      assertEquals(headers.get('apikey'), config.key);
      assertEquals(options?.redirect, 'error');
      if (location.endsWith('/rest/v1/rpc/desktop_reclaim_staged_permit_objects')) {
        assertEquals(JSON.parse(String(options?.body)), { p_organization_id: org });
        return Promise.resolve(
          Response.json({ organizationId: org, objectPaths: answers.shift() })
        );
      }
      assertEquals(location, api + '/storage/v1/object/facility-permits');
      assertEquals(options?.method, 'DELETE');
      removals.push(JSON.parse(String(options?.body)));
      return Promise.resolve(Response.json([]));
    });
    assertEquals(result.status, 200);
    assertEquals(await result.json(), { organizationId: org, removed: 1, remaining: 1 });
    assertEquals(removals, [{ prefixes: [other, path] }]);
    assertEquals(answers.length, 0);
  }
);
Deno.test('cleanup with nothing offered makes no Storage request', async () => {
  let storage = 0;
  const result = await handlePermitTransfer(cleanup(), config, (url) => {
    if (String(url).includes('/storage/')) storage++;
    return Promise.resolve(Response.json({ organizationId: org, objectPaths: [] }));
  });
  assertEquals(await result.json(), { organizationId: org, removed: 0, remaining: 0 });
  assertEquals(storage, 0);
});
Deno.test('cleanup names nothing outside this organization or the document shape', async () => {
  const foreign = ['99999999-9999-4999-8999-999999999999', permit, object + '.pdf'].join('/');
  const offered = [foreign, org + '/' + permit, [org, permit, object + '.exe'].join('/'), 7, path];
  const removals: unknown[] = [];
  const result = await handlePermitTransfer(cleanup(), config, (url, options) => {
    if (String(url).includes('/storage/')) {
      removals.push(JSON.parse(String(options?.body)));
      return Promise.resolve(Response.json([]));
    }
    return Promise.resolve(Response.json({ organizationId: org, objectPaths: offered }));
  });
  assertEquals(result.status, 200);
  assertEquals(removals, [{ prefixes: [path] }]);
  let storage = 0;
  const malformed = await handlePermitTransfer(cleanup(), config, (url) => {
    if (String(url).includes('/storage/')) storage++;
    return Promise.resolve(Response.json({ organizationId: org, objectPaths: 'not-a-list' }));
  });
  assertEquals(malformed.status, 502);
  assertEquals(storage, 0);
});
Deno.test('cleanup without a session or without administration access is refused', async () => {
  const anonymous = await handlePermitTransfer(
    new Request(endpoint, { method: 'DELETE', headers: { Authorization: 'Bearer ' + config.key } }),
    config,
    () => Promise.reject(new Error('unreachable'))
  );
  assertEquals(anonymous.status, 401);
  const member = await handlePermitTransfer(cleanup(), config, () =>
    Promise.resolve(Response.json({ code: '42501' }, { status: 403 }))
  );
  assertEquals(member.status, 403);
});
