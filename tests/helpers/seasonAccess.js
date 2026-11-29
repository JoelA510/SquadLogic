import { seedMockDb } from './seedMockDb.js';

/** Mount a scheduling page as a member of its actual, persisted test season. */
export function seedSchedulingAccess(organizationId, seasonId, role = 'admin') {
  const profileId = 'mock-admin-id';
  sessionStorage.setItem('__MOCK_SESSION__', JSON.stringify({ user: { id: profileId } }));
  seedMockDb({
    season_settings: [
      { id: seasonId, organization_id: organizationId, timezone: 'America/New_York' },
    ],
    organization_members: [{ organization_id: organizationId, profile_id: profileId, role }],
  });
}

/** The RPC response for page doubles with no season-specific fields or closures. */
export async function unscopedSchedulingRpc(name) {
  const data =
    name === 'get_season_availability_exclusions'
      ? { gameSlots: [], practiceSlots: [], blackouts: [] }
      : null;
  return { data, error: null };
}
