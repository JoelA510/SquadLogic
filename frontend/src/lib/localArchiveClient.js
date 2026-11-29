import { z } from 'zod';
import { invokeDesktop } from './desktopNative.js';

const id = z.uuid();
const count = z.number().int().nonnegative();
const label = z.string().min(1);
const password = z.string().min(12).max(128);
const canceled = z.object({ status: z.literal('canceled') });
const saved = z.object({
  status: z.literal('saved'),
  fileName: label,
  byteLength: count.positive(),
  sha256: z.string().regex(/^[a-f0-9]{64}$/i),
  warning: label.optional(),
});
const field = z.object({
  field: label,
  before: z.json(),
  incoming: z.json(),
  conflict: z.boolean(),
});
const change = z.object({
  id,
  kind: label,
  label,
  action: z.enum(['add', 'update', 'remove', 'restore']),
  conflict: z.boolean(),
  fields: z.array(field),
  actor: label.nullish(),
  at: label.nullish(),
  previousActor: label.nullish(),
  previousAt: label.nullish(),
  blockedReason: label.nullish(),
});
const ready = z
  .object({
    status: z.literal('ready'),
    previewId: id,
    fileName: label,
    sha256: z.string().regex(/^[a-f0-9]{64}$/i),
    attribution: z.literal('archiveReported'),
    source: z.object({
      leagueName: label,
      revision: count,
      exportedAt: label,
      applicationVersion: label,
      actors: z.record(label, label).optional(),
    }),
    counts: z.record(label, count),
    changes: z.array(change),
    conflicts: z.array(id),
    baseRevision: count.nullable(),
  })
  .refine((value) => {
    const ids = new Set(value.changes.map((item) => item.id));
    const marked = new Set(value.changes.filter((item) => item.conflict).map((item) => item.id));
    return (
      ids.size === value.changes.length &&
      marked.size === value.conflicts.length &&
      new Set(value.conflicts).size === marked.size &&
      value.conflicts.every((item) => marked.has(item))
    );
  }, 'The conflict list does not match the preview.');
const receipt = z.object({
  leagueId: id,
  leagueName: label.optional(),
  seasonId: id,
  revision: count,
  applied: count,
  kept: count,
});
const actions = {
  export: [
    z.strictObject({ type: z.literal('export'), leagueId: id, passphrase: password }),
    z.union([saved, canceled]),
  ],
  preview: [
    z.discriminatedUnion('mode', [
      z.strictObject({ type: z.literal('preview'), mode: z.literal('copy'), passphrase: password }),
      z.strictObject({
        type: z.literal('preview'),
        mode: z.literal('update'),
        passphrase: password,
        leagueId: id,
      }),
    ]),
    z.union([ready, canceled]),
  ],
  cancel: [z.strictObject({ type: z.literal('cancel'), previewId: id }), canceled],
  confirm: [
    z.strictObject({
      type: z.literal('confirm'),
      previewId: id,
      operationId: id,
      overrides: z.array(id),
      copyName: z.string().trim().min(1).max(120).optional(),
    }),
    receipt,
  ],
};

export function createLocalArchiveClient(session, invoke = invokeDesktop) {
  return async function archiveAction(request) {
    const [input, output] = actions[request.type];
    const checked = input.safeParse(request);
    if (!checked.success)
      throw new Error(
        'Check the league selection and use an archive passphrase of 12 to 128 characters.'
      );
    const result = output.safeParse(
      await invoke('local_league_archive', { session, request: checked.data })
    );
    if (!result.success)
      throw new Error(
        'The app could not verify the archive response. Reopen your league and check its records before retrying.'
      );
    return result.data;
  };
}
