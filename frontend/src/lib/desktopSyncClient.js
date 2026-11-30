import { z } from 'zod';
import { invokeDesktop } from './desktopNative.js';
const id = z.uuid(),
  count = z.number().int().nonnegative(),
  text = z.string().min(1);
const revision = z.string().regex(/^(0|[1-9][0-9]{0,18})$/);
const row = z.object({
  id,
  kind: text,
  label: text,
  action: z.enum(['update', 'add', 'delete', 'remove', 'restore', 'unchanged']),
  conflict: z.boolean(),
  fields: z.array(
    z.object({ field: text, before: z.json(), incoming: z.json(), conflict: z.boolean() })
  ),
  blockedReason: text.nullish(),
  // Who last changed this record where it came from, and when. `actorOrigin` says whether that
  // is the deployment's own record of a signed-in administrator ('server') or a label the
  // transferred archive carried ('archive'); `previousActor` / `previousAt` stay local.
  actor: text.nullish(),
  at: text.nullish(),
  actorOrigin: z.enum(['server', 'archive']).nullish(),
  previousActor: text.nullish(),
  previousAt: text.nullish(),
});
const changes = z.array(row).refine((v) => new Set(v.map((x) => x.id)).size === v.length);
// An earlier facility document an upload leaves in this profile's encrypted
// league: a shared organization receives only what a permit has attached now.
const offlineDocument = z.object({
  permitLineage: id,
  issuer: text,
  permitNumber: text.nullish(),
  sha256: z.string().regex(/^[0-9a-f]{64}$/),
  name: text,
  mime: text,
  byteLength: count.min(1),
});
const pushReview = z.object({
  previewId: id,
  organizationId: id,
  baseRevision: revision,
  changes,
  expiresAt: text,
  offlineDocuments: z.array(offlineDocument).default([]),
});
const pullReview = z.object({
  previewId: id,
  organizationId: id,
  snapshotId: id,
  remoteRevision: revision,
  baseRevision: count.nullish(),
  changes,
  sourceLeague: text,
  familyId: id,
});
const intent = z.object({
  operationId: id,
  stage: z.enum(['prepared', 'review', 'confirming', 'acknowledged']),
  preview: pushReview.nullish(),
  overrides: z.array(id).nullish(),
});
const scope = z.object({ connectionId: id, organizationId: id });
const confirmed = z.object({
  leagueId: id,
  leagueName: text.optional(),
  seasonId: id,
  revision: count,
  applied: count,
  kept: count,
});
export function createDesktopSyncClient(session, invoke = invokeDesktop) {
  const call = async (request, schema) => {
    const parsed = schema.safeParse(await invoke('local_league_sync', { session, request }));
    if (!parsed.success)
      throw Error(
        'SquadLogic could not verify the sync receipt. Reopen the organization connection to check the saved operation.'
      );
    return parsed.data;
  };
  function verified(data, dest) {
    if (data.organizationId !== dest.organizationId)
      throw Error('The sync response named another organization. Reopen the connection.');
    return data;
  }
  function connection(dest) {
    return scope.parse(dest).connectionId;
  }
  return {
    async status(dest, leagueId) {
      return verified(
        await call(
          { type: 'status', connectionId: connection(dest), leagueId: id.parse(leagueId) },
          z.object({
            organizationId: id,
            familyId: id.nullable(),
            revision: revision.nullable(),
            pending: intent.nullable(),
            bound: z.boolean(),
            lastSyncedAt: text.nullable(),
            pendingCount: count.nullable(),
          })
        ),
        dest
      );
    },
    async previewPush(dest, leagueId, operationId) {
      return verified(
        await call(
          {
            type: 'previewPush',
            connectionId: connection(dest),
            leagueId: id.parse(leagueId),
            operationId: id.parse(operationId),
          },
          z.union([
            pushReview,
            z.object({ status: z.literal('unchanged'), organizationId: id, revision }),
          ])
        ),
        dest
      );
    },
    async previewPull(dest, leagueId) {
      return verified(
        await call(
          {
            type: 'previewPull',
            connectionId: connection(dest),
            leagueId: id.nullable().parse(leagueId),
            mode: leagueId ? 'update' : 'copy',
          },
          pullReview
        ),
        dest
      );
    },
    async confirmPush(dest, leagueId, operationId, overrides, acknowledgedDocuments = []) {
      return verified(
        await call(
          {
            type: 'confirmPush',
            connectionId: connection(dest),
            leagueId: id.parse(leagueId),
            operationId: id.parse(operationId),
            overrides: z.array(id).parse(overrides),
            // The documents the review said stay on this PC. The native side
            // refuses the upload unless these are exactly that list.
            acknowledgedDocuments: z
              .array(z.string().regex(/^[0-9a-f]{64}$/))
              .parse(acknowledgedDocuments),
          },
          z.object({ organizationId: id, revision, applied: count, kept: count })
        ),
        dest
      );
    },
    async confirmPull(dest, previewId, operationId, overrides, copyName, leagueId = null) {
      return call(
        {
          type: 'confirmPull',
          ...(leagueId === null ? {} : { leagueId: id.parse(leagueId) }),
          connectionId: connection(dest),
          previewId: id.parse(previewId),
          operationId: id.parse(operationId),
          overrides: z.array(id).parse(overrides),
          ...(copyName?.trim()
            ? { copyName: z.string().trim().min(1).max(120).parse(copyName) }
            : {}),
        },
        confirmed
      );
    },
    async cancel(dest, flow, leagueId, operationId, previewId) {
      const target =
        flow === 'push'
          ? { type: 'cancelPush', leagueId: id.parse(leagueId), operationId: id.parse(operationId) }
          : { type: 'cancelPull', previewId: id.parse(previewId) };
      return call(
        { ...target, connectionId: connection(dest) },
        z.object({ status: z.literal('canceled') })
      );
    },
  };
}
