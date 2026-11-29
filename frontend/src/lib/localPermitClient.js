import { z } from 'zod';
import { invokeDesktop } from './desktopNative.js';

const uuid = z.uuid(),
  revision = z.number().int().nonnegative(),
  digest = z.string().regex(/^[a-f0-9]{64}$/);
const attachment = z.strictObject({
  name: z.string().min(1).max(255),
  mime: z.enum(['application/pdf', 'image/png', 'image/jpeg']),
  byteLength: z
    .number()
    .int()
    .min(1)
    .max(10 * 1024 * 1024),
  sha256: digest,
});
const metadata = z.strictObject({
  id: uuid.nullish(),
  issuer: z.string().trim().min(1).max(200),
  permitNumber: z.string().trim().min(1).max(100).nullable(),
  validFrom: z.iso.date(),
  validTo: z.iso.date(),
  notes: z.string().trim().min(1).max(2000).nullable(),
  locationIds: z.array(uuid),
  fieldIds: z.array(uuid),
});
const record = metadata.extend({ id: uuid, file: attachment.nullable() });
const canceled = z.object({ status: z.literal('canceled') });
const saved = z.object({ id: uuid, revision });
function checked(schema, value) {
  const parsed = schema.safeParse(value);
  if (!parsed.success)
    throw new Error(
      'The permit receipt could not be verified. Reload the league to check the saved record.'
    );
  return parsed.data;
}
export function createLocalPermitClient(session, invoke = invokeDesktop) {
  const call = (request) => invoke('local_facility_permit', { session, request });
  function scope(leagueId, permitId) {
    return { leagueId: uuid.parse(leagueId), permitId: uuid.parse(permitId) };
  }
  function validateSave(result, id, base) {
    if ((id && result.id !== id) || result.revision !== base + 1)
      throw new Error('The saved permit did not match this review. Reload the league.');
    return result;
  }
  return {
    async list(leagueId) {
      return checked(
        z.object({ revision, permits: z.array(record) }),
        await call({ type: 'list', leagueId: uuid.parse(leagueId) })
      );
    },
    async save(leagueId, base, permit, op) {
      const data = metadata.parse(permit);
      if (data.validFrom > data.validTo || data.locationIds.length + data.fieldIds.length < 1)
        throw new Error('Choose at least one facility and enter the validity dates in order.');
      return validateSave(
        checked(
          saved,
          await call({
            type: 'save',
            leagueId: uuid.parse(leagueId),
            expectedRevision: revision.parse(base),
            operationId: uuid.parse(op),
            permit: data,
          })
        ),
        data.id,
        base
      );
    },
    async choose(leagueId, permitId, base) {
      return checked(
        z.discriminatedUnion('status', [
          canceled,
          z.object({
            status: z.literal('ready'),
            previewId: uuid,
            file: attachment,
            previousFile: attachment.nullable(),
          }),
        ]),
        await call({
          type: 'chooseAttachment',
          ...scope(leagueId, permitId),
          expectedRevision: revision.parse(base),
        })
      );
    },
    async confirm(leagueId, permitId, base, stage, op) {
      const result = validateSave(
        checked(
          saved.extend({ file: attachment }),
          await call({
            type: 'confirmAttachment',
            ...scope(leagueId, permitId),
            expectedRevision: revision.parse(base),
            previewId: uuid.parse(stage.previewId),
            operationId: uuid.parse(op),
          })
        ),
        permitId,
        base
      );
      if (
        result.file.sha256 !== stage.file.sha256 ||
        result.file.byteLength !== stage.file.byteLength
      )
        throw new Error(
          'The saved attachment differs from the file you reviewed. Reload the permit.'
        );
      return result;
    },
    async cancel(previewId) {
      return checked(
        canceled,
        await call({ type: 'cancelAttachment', previewId: uuid.parse(previewId) })
      );
    },
    async exportFile(leagueId, permit) {
      const result = checked(
        z.discriminatedUnion('status', [
          canceled,
          z.object({
            status: z.literal('saved'),
            fileName: z.string().min(1),
            sha256: digest,
            byteLength: z.number().int().positive(),
          }),
        ]),
        await call({ type: 'exportAttachment', ...scope(leagueId, permit.id) })
      );
      if (
        result.status === 'saved' &&
        (result.sha256 !== permit.file.sha256 || result.byteLength !== permit.file.byteLength)
      )
        throw new Error(
          'The exported copy differs from the selected attachment. Reload the permit before sharing it.'
        );
      return result;
    },
    async previewImage(leagueId, permit) {
      if (!['image/jpeg', 'image/png'].includes(permit.file?.mime))
        throw new Error('Choose an attached image to preview.');
      const buffer = await invoke('local_facility_permit_preview', {
        session,
        ...scope(leagueId, permit.id),
        sha256: digest.parse(permit.file.sha256),
      });
      if (!(buffer instanceof ArrayBuffer) || buffer.byteLength !== permit.file.byteLength)
        throw new Error('The attachment size could not be verified.');
      const hash = Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256', buffer)), (b) =>
        b.toString(16).padStart(2, '0')
      ).join('');
      if (hash !== permit.file.sha256)
        throw new Error('The attachment does not match this permit.');
      return new Blob([buffer], { type: permit.file.mime });
    },
    async previewPdf(leagueId, permit, pageIndex) {
      if (
        permit.file?.mime !== 'application/pdf' ||
        !Number.isSafeInteger(pageIndex) ||
        pageIndex < 0
      )
        throw new Error('Choose a page in the attached PDF.');
      const buffer = await invoke('local_facility_permit_pdf_page', {
        session,
        ...scope(leagueId, permit.id),
        sha256: digest.parse(permit.file.sha256),
        pageIndex,
      });
      if (!(buffer instanceof ArrayBuffer) || buffer.byteLength < 29)
        throw new Error('The PDF page could not be displayed.');
      const view = new DataView(buffer),
        pageCount = view.getUint32(0, true);
      if (
        pageCount <= pageIndex ||
        view.getUint32(4) !== 0x89504e47 ||
        view.getUint32(8) !== 0x0d0a1a0a
      )
        throw new Error('The document reader returned an unreadable page.');
      return { pageCount, image: new Blob([buffer.slice(4)], { type: 'image/png' }) };
    },
  };
}
