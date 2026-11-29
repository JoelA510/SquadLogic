import { z } from 'zod';
import { invokeDesktop } from './desktopNative.js';

const id = z.uuid();
const revision = z.number().int().nonnegative();
const change = z.enum(['grant', 'revoke']);
const token = z.string().regex(/^[a-f0-9]{64}$/);
const name = z.string().trim().min(1).max(160);
const context = { leagueId: id, expectedRevision: revision, profileId: id, change };
const requests = {
  readLocalAccess: z.strictObject({ type: z.literal('readLocalAccess'), leagueId: id }),
  previewLocalAccess: z.strictObject({ type: z.literal('previewLocalAccess'), ...context }),
  applyLocalAccess: z.strictObject({
    type: z.literal('applyLocalAccess'),
    ...context,
    operationId: id,
    previewToken: token,
  }),
};
const result = { leagueId: id, revision, profileId: id, change };
const responses = {
  readLocalAccess: z
    .strictObject({
      leagueId: id,
      revision,
      ownerId: id,
      role: z.enum(['owner', 'member']),
      profiles: z.array(z.strictObject({ id, name, enrolled: z.boolean(), granted: z.boolean() })),
    })
    .refine(
      (r) =>
        new Set(r.profiles.map((p) => p.id)).size === r.profiles.length &&
        r.profiles.some((p) => p.id === r.ownerId && p.granted)
    ),
  previewLocalAccess: z.strictObject({ ...result, profileName: name, previewToken: token }),
  applyLocalAccess: z.strictObject(result),
};

export function createLocalLeagueSharingClient(session, invoke = invokeDesktop) {
  const run = async (request) => {
    const checked = requests[request.type].parse(request);
    const value = await invoke('local_league_action', { session, request: checked });
    const parsed = responses[request.type].safeParse(value);
    if (
      !parsed.success ||
      parsed.data.leagueId !== request.leagueId ||
      (request.type !== 'readLocalAccess' &&
        (parsed.data.profileId !== request.profileId ||
          parsed.data.change !== request.change ||
          parsed.data.revision !==
            request.expectedRevision + (request.type === 'applyLocalAccess' ? 1 : 0)))
    )
      throw new Error(
        'Could not verify the sharing result. Reopen the league and review its current access.'
      );
    return parsed.data;
  };
  return {
    readLocalAccess: (leagueId) => run({ type: 'readLocalAccess', leagueId }),
    previewLocalAccess: (leagueId, expectedRevision, profileId, change) =>
      run({ type: 'previewLocalAccess', leagueId, expectedRevision, profileId, change }),
    applyLocalAccess: (
      leagueId,
      expectedRevision,
      profileId,
      change,
      previewToken,
      operationId = crypto.randomUUID()
    ) =>
      run({
        type: 'applyLocalAccess',
        leagueId,
        expectedRevision,
        profileId,
        change,
        previewToken,
        operationId,
      }),
  };
}
