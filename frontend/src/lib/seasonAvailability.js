import { z } from 'zod';

const exclusions = z.strictObject({
  gameSlots: z.array(z.uuid()),
  practiceSlots: z.array(z.uuid()),
  blackouts: z.array(z.uuid()),
});
const empty = () => ({ gameSlots: [], practiceSlots: [], blackouts: [] });
const rpcName = 'get_season_availability_exclusions';

/** Read season scope through the signed-in member's organization. */
export async function loadSeasonAvailability(client, organizationId, seasonId) {
  if (!organizationId || !seasonId) return empty();
  const { data, error } = await client.rpc(rpcName, {
    p_organization_id: organizationId,
    p_season_settings_id: seasonId,
  });
  if (error) {
    // The SPA can deploy ahead of the migration that introduces both sharing and this RPC.
    if (['PGRST202', '42883'].includes(error.code) && error.message?.includes(rpcName)) {
      return empty();
    }
    throw new Error(
      error.message || 'The seasons allowed to use this field availability could not be read.'
    );
  }
  const checked = exclusions.safeParse(data);
  if (!checked.success) throw new Error('The deployment returned unreadable season availability.');
  return checked.data;
}

/** Imported closure windows have their own identifiers and always retain their original scope. */
export function eligibleSeasonRows(rows, excluded, key) {
  const ids = new Set(excluded[key]);
  return rows.filter(
    (r) => (key === 'blackouts' && r.source !== 'field_blackouts') || !ids.has(r.id)
  );
}
