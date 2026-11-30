const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const digest = /^[0-9a-f]{64}$/;
const limit = 10 * 1024 * 1024;
const types = ['application/pdf', 'image/jpeg', 'image/png'];
type Settings = { api: string; key: string; recorder?: string };
type Transport = typeof fetch;
type Document = { object_path: string; byte_length: number; mime: string };
class TransferError extends Error {
  constructor(
    readonly status: number,
    message: string
  ) {
    super(message);
  }
}
function checked(value: unknown): Record<string, unknown> {
  if (!value || typeof value !== 'object' || Array.isArray(value)) {
    throw new TransferError(502, 'Unexpected facility document details.');
  }
  return value as Record<string, unknown>;
}
function documentDetails(row: Record<string, unknown>, organization: string): Document {
  const { object_path, byte_length, mime } = row;
  const parts = typeof object_path === 'string' ? object_path.split('/') : [];
  if (
    typeof object_path !== 'string' ||
    parts.length !== 3 ||
    parts[0] !== organization ||
    !uuid.test(parts[1]) ||
    !/^[0-9a-f-]+\.(pdf|png|jpe?g)$/.test(parts[2]) ||
    !uuid.test(parts[2].split('.')[0]) ||
    typeof byte_length !== 'number' ||
    !Number.isSafeInteger(byte_length) ||
    byte_length < 1 ||
    byte_length > limit ||
    typeof mime !== 'string' ||
    !types.includes(mime)
  ) {
    throw new TransferError(409, 'Review the saved facility document and try again.');
  }
  return { object_path, byte_length, mime };
}
function signatureMatches(bytes: Uint8Array, mime: string): boolean {
  const starts = (offset: number, expected: number[]) =>
    offset >= 0 && expected.every((byte, index) => bytes[offset + index] === byte);
  if (mime === 'application/pdf') {
    return (
      starts(0, [37, 80, 68, 70, 45]) &&
      new TextDecoder().decode(bytes.subarray(-1024)).includes('%%EOF')
    );
  }
  if (mime === 'image/jpeg') {
    return starts(0, [255, 216, 255]) && starts(bytes.length - 2, [255, 217]);
  }
  return (
    starts(0, [137, 80, 78, 71, 13, 10, 26, 10]) &&
    starts(12, [73, 72, 68, 82]) &&
    starts(bytes.length - 8, [73, 69, 78, 68, 174, 66, 96, 130])
  );
}
function transferError(status: number): TransferError {
  if ([401, 403].includes(status)) {
    return new TransferError(status, 'Sign in with organization administration access.');
  }
  if ([400, 404, 409].includes(status)) {
    return new TransferError(409, 'The facility document or review changed. Start a new download.');
  }
  return new TransferError(502, 'The deployment could not read this facility document.');
}
async function checkedResponse(response: Response) {
  if (response.ok) return response;
  await response.body?.cancel();
  throw transferError(response.status);
}
// The sender's bytes, read against what the review reserved and no further: a
// longer body is refused rather than buffered.
async function receivedBytes(request: Request, mime: string, size: number) {
  const invalid = () =>
    new TransferError(409, "This document's bytes are not the ones the review recorded.");
  const length = request.headers.get('content-length');
  if (
    !request.body ||
    (length !== null && length !== String(size)) ||
    request.headers.get('content-type')?.split(';')[0].toLowerCase() !== mime
  ) {
    await request.body?.cancel();
    throw invalid();
  }
  const bytes = new Uint8Array(size);
  const reader = request.body.getReader();
  let pos = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      if (pos + value.length > bytes.length) {
        await reader.cancel();
        throw invalid();
      }
      bytes.set(value, pos);
      pos += value.length;
    }
  } finally {
    reader.releaseLock();
  }
  if (pos !== bytes.length || !signatureMatches(bytes, mime)) throw invalid();
  const hash = Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256', bytes)), (x) =>
    x.toString(16).padStart(2, '0')
  ).join('');
  return { bytes, hash };
}
async function verifiedBytes(response: Response, info: Document) {
  await checkedResponse(response);
  const invalid = () =>
    new TransferError(
      409,
      'The saved facility document did not match its recorded type or length.'
    );
  const length = response.headers.get('content-length');
  if (
    !response.body ||
    response.headers.get('content-type')?.split(';')[0].toLowerCase() !== info.mime ||
    (length !== null && length !== String(info.byte_length))
  ) {
    await response.body?.cancel();
    throw invalid();
  }
  const bytes = new Uint8Array(info.byte_length);
  const reader = response.body.getReader();
  let pos = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      if (pos + value.length > bytes.length) {
        await reader.cancel();
        throw invalid();
      }
      bytes.set(value, pos);
      pos += value.length;
    }
  } finally {
    reader.releaseLock();
  }
  if (pos !== bytes.length || !signatureMatches(bytes, info.mime)) {
    throw invalid();
  }
  const hash = Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256', bytes)), (x) =>
    x.toString(16).padStart(2, '0')
  ).join('');
  return { bytes, hash };
}
export async function handlePermitTransfer(
  request: Request,
  config: Settings,
  send: Transport = fetch
): Promise<Response> {
  const headers = { 'Cache-Control': 'no-store' };
  const result = (status: number, body: unknown) => Response.json(body, { status, headers });
  const params = new URL(request.url).searchParams;
  const org = params.get('organizationId') ?? '';
  if (!['POST', 'GET', 'PUT', 'DELETE'].includes(request.method)) {
    return result(405, { error: 'Unsupported facility document operation.' });
  }
  // Refused before anything else is read from the request. A caller with no
  // session sends the deployment's public key as its bearer, which passes the
  // gateway; every read below runs as the caller, so that key reaches nothing.
  const auth = request.headers.get('authorization');
  if (!auth || !/^Bearer [^\s]+$/i.test(auth) || auth.slice(7) === config.key) {
    return result(401, { error: 'Unauthorized' });
  }
  if (!uuid.test(org)) return result(400, { error: 'Select an organization.' });
  const credentials = { Authorization: auth, apikey: config.key };
  // `recoverable` names the SQLSTATE this call treats as a changed review.
  // PostgREST answers a raised exception with HTTP 500, so the code in the
  // body is the only signal; every other failure stays visible as its status.
  const rpc = async (name: string, args: Record<string, unknown>, recoverable?: string) => {
    const response = await send(config.api + '/rest/v1/rpc/' + name, {
      method: 'POST',
      redirect: 'error',
      headers: { ...credentials, 'Content-Type': 'application/json' },
      body: JSON.stringify({ p_organization_id: org, ...args }),
    });
    if (!response.ok && recoverable) {
      const detail: unknown = await response.json().catch(() => null);
      const code =
        detail && typeof detail === 'object' && !Array.isArray(detail)
          ? (detail as Record<string, unknown>).code
          : null;
      throw code === recoverable
        ? new TransferError(
            409,
            'The facility document or its review changed. Start a new download.'
          )
        : transferError(response.status);
    }
    return checkedResponse(response);
  };
  const getFile = async (info: Document) =>
    verifiedBytes(
      await send(
        config.api + '/storage/v1/object/authenticated/facility-permits/' + info.object_path,
        { headers: credentials, redirect: 'error' }
      ),
      info
    );
  try {
    if (request.method === 'POST') {
      const batch: unknown = await (await rpc('desktop_permit_files_to_verify', {})).json();
      if (!Array.isArray(batch) || batch.length > 4) {
        throw new TransferError(502, 'Unexpected document verification batch.');
      }
      for (const item of batch) {
        const row = checked(item);
        const info = documentDetails(row, org);
        if (
          typeof row.permit_id !== 'string' ||
          !uuid.test(row.permit_id) ||
          info.object_path.split('/')[1] !== row.permit_id ||
          typeof row.object_id !== 'string' ||
          !uuid.test(row.object_id) ||
          typeof row.object_version !== 'string' ||
          !row.object_version
        ) {
          throw new TransferError(
            409,
            'A current permit file is unavailable. Open its record and check the attachment.'
          );
        }
        const { hash } = await getFile(info);
        const receipt = await rpc('desktop_record_permit_digest', {
          p_permit_id: row.permit_id,
          p_object_id: row.object_id,
          p_object_version: row.object_version,
          p_sha256: hash,
        });
        await receipt.body?.cancel();
      }
      return result(200, {
        organizationId: org,
        verified: batch.length,
        complete: batch.length < 4,
      });
    }
    if (request.method === 'DELETE') {
      // The documents nothing points at any more: a staged one whose review
      // ended without attaching it, and one a permit released. The database
      // keeps its record of each until the object is gone, so this removes
      // what it is given and asks again, and whatever a failure leaves behind
      // is offered the next time. Every step runs as the caller.
      const unwanted = async () => {
        const answer = checked(
          await (await rpc('desktop_reclaim_staged_permit_objects', {})).json()
        );
        const paths = answer.objectPaths;
        if (!Array.isArray(paths) || paths.length > 100) {
          throw new TransferError(502, 'Unexpected facility document cleanup.');
        }
        // Only a document of this organization, in the shape the bucket
        // stores, is ever named to Storage. Anything else is left alone
        // rather than allowed to stop the rest from being removed.
        return paths.filter((path): path is string => {
          const parts = typeof path === 'string' ? path.split('/') : [];
          return (
            parts.length === 3 &&
            parts[0] === org &&
            uuid.test(parts[1]) &&
            /^[0-9a-f-]+\.(pdf|png|jpe?g)$/.test(parts[2]) &&
            uuid.test(parts[2].split('.')[0])
          );
        });
      };
      const offered = await unwanted();
      if (offered.length === 0)
        return result(200, { organizationId: org, removed: 0, remaining: 0 });
      const removal = await checkedResponse(
        await send(config.api + '/storage/v1/object/facility-permits', {
          method: 'DELETE',
          redirect: 'error',
          headers: { ...credentials, 'Content-Type': 'application/json' },
          body: JSON.stringify({ prefixes: offered }),
        })
      );
      await removal.body?.cancel();
      const left = await unwanted();
      const still = offered.filter((path) => left.includes(path)).length;
      return result(200, {
        organizationId: org,
        removed: offered.length - still,
        remaining: left.length,
      });
    }
    if (request.method === 'PUT') {
      const sha = params.get('sha256') ?? '',
        operation = params.get('operationId') ?? '';
      if (!digest.test(sha) || !uuid.test(operation)) {
        await request.body?.cancel();
        return result(400, { error: "Name the reviewed operation and the document's digest." });
      }
      if (!config.recorder) {
        await request.body?.cancel();
        return result(503, {
          error: 'The facility document service needs deployment configuration.',
        });
      }
      // The place this document will occupy, reserved for the permit it belongs
      // to. Asking again returns the same place, so a retry after a lost reply
      // uploads the same object.
      const reservation = checked(
        await (
          await rpc('desktop_reserve_permit_object', {
            p_operation_id: operation,
            p_sha256: sha,
          })
        ).json()
      );
      const place = reservation.objectPath;
      const permit = String(reservation.permitId ?? '');
      const mime = String(reservation.mime ?? '');
      const size = Number(reservation.size);
      const parts = typeof place === 'string' ? place.split('/') : [];
      if (
        parts.length !== 3 ||
        parts[0] !== org ||
        !uuid.test(permit) ||
        parts[1] !== permit ||
        !uuid.test(parts[2].split('.')[0]) ||
        !types.includes(mime) ||
        !Number.isSafeInteger(size) ||
        size < 1 ||
        size > limit
      ) {
        await request.body?.cancel();
        throw new TransferError(502, 'Unexpected facility document reservation.');
      }
      const { bytes, hash } = await receivedBytes(request, mime, size);
      if (hash !== sha) {
        throw new TransferError(409, "This document's bytes are not the ones the review recorded.");
      }
      // The private bucket, in the folder that permit identity owns. Nothing
      // points at these bytes until the reviewed apply attaches them.
      const stored = await checkedResponse(
        await send(config.api + '/storage/v1/object/facility-permits/' + place, {
          method: 'POST',
          redirect: 'error',
          headers: {
            ...credentials,
            'Content-Type': mime,
            'Cache-Control': 'no-store',
            'x-upsert': 'true',
          },
          body: bytes,
        })
      );
      await stored.body?.cancel();
      // The digest apply trusts is the one the deployment reads back from the
      // object it just wrote, through the same reader the download uses.
      const written = await getFile({ object_path: parts.join('/'), byte_length: size, mime });
      // What the deployment read is recorded by the deployment itself, with
      // its own credential, so the digest a reviewed apply trusts is never a
      // caller's assertion. It names only the organization, the operation and
      // the digest this administrator's own reservation was made for.
      const recorded = await checkedResponse(
        await send(config.api + '/rest/v1/rpc/desktop_record_staged_permit_object', {
          method: 'POST',
          redirect: 'error',
          headers: {
            Authorization: 'Bearer ' + config.recorder,
            apikey: config.recorder as string,
            'Content-Type': 'application/json',
          },
          body: JSON.stringify({
            p_organization_id: org,
            p_operation_id: operation,
            p_sha256: sha,
            p_content_sha256: written.hash,
          }),
        })
      );
      await recorded.body?.cancel();
      return result(200, {
        organizationId: org,
        operationId: operation,
        sha256: sha,
        mime,
        size,
      });
    }
    const snapshot = params.get('snapshotId') ?? '',
      sha = params.get('sha256') ?? '';
    if (!uuid.test(snapshot) || !digest.test(sha)) {
      return result(400, { error: 'Select a reviewed facility document.' });
    }
    const row = checked(
      await (
        await rpc(
          'desktop_read_snapshot_permit',
          {
            p_snapshot_id: snapshot,
            p_sha256: sha,
          },
          'PT409'
        )
      ).json()
    );
    if (row.sha256 !== sha) {
      throw new TransferError(409, 'The reviewed attachment changed.');
    }
    const file = documentDetails(row, org);
    const { bytes, hash } = await getFile(file);
    if (hash !== sha) {
      throw new TransferError(409, 'The reviewed attachment changed. Start a new download.');
    }
    return new Response(bytes, {
      headers: {
        ...headers,
        'Content-Type': file.mime,
        'Content-Length': String(bytes.length),
        'X-Content-SHA256': hash,
      },
    });
  } catch (error) {
    if (error instanceof TransferError) {
      return result(error.status, { error: error.message });
    }
    if (error instanceof TypeError || error instanceof SyntaxError) {
      return result(502, {
        error: 'The facility document service is unavailable. Retry the review.',
      });
    }
    throw error;
  }
}
