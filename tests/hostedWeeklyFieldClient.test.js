import { expect, it, vi, beforeEach } from 'vitest';
const { rpc } = vi.hoisted(() => ({ rpc: vi.fn() }));
vi.mock('../frontend/src/lib/supabaseClient.js', () => ({ supabase: { rpc } }));
import { hostedWeeklyFieldClient as client } from '../frontend/src/lib/hostedWeeklyFieldClient.js';
const [org, season] = [crypto.randomUUID(), crypto.randomUUID()];
const revision = '1'.repeat(64),
  token = '2'.repeat(64);
beforeEach(() => rpc.mockReset());
it('guards the returned organization and handles a deployment waiting for its migration', async () => {
  rpc.mockResolvedValueOnce({ error: { code: 'PGRST202' } });
  await expect(client.readFacilities(org, season)).rejects.toThrow('database update');
  rpc.mockResolvedValueOnce({
    data: {
      league: {
        id: crypto.randomUUID(),
        seasonId: season,
        startDate: null,
        endDate: null,
        timeZone: 'UTC',
        status: 'active',
      },
      divisions: [],
      locations: [],
      fields: [],
      gameSlots: [],
      practiceSlots: [],
      revision,
    },
  });
  await expect(client.readFacilities(org, season)).rejects.toThrow(
    'different organization or season'
  );
});
it('binds the affected rows, shared version and confirmation to one operation', async () => {
  const edits = [{ line: 2 }],
    op = crypto.randomUUID();
  rpc.mockResolvedValueOnce({ data: { revision, previewToken: token, blocked: [] } });
  expect(await client.previewFieldTemplate(org, season, revision, edits)).toMatchObject({
    previewToken: token,
  });
  rpc.mockResolvedValueOnce({ data: { revision: token, applied: 1 } });
  await client.applyFieldTemplate(org, season, revision, edits, token, op);
  expect(rpc).toHaveBeenLastCalledWith('review_weekly_field_import', {
    p_org: org,
    p_season: season,
    p_revision: revision,
    p_edits: edits,
    p_preview_token: token,
    p_operation: op,
  });
  rpc.mockResolvedValueOnce({
    data: { revision, previewToken: null, blocked: [{ line: 4, reason: 'Unavailable' }] },
  });
  await expect(client.previewFieldTemplate(org, season, revision, edits)).rejects.toThrow(
    'did not match'
  );
});

it('opens a legacy field register with unspecified capacity, priority and field settings', async () => {
  const fieldId = crypto.randomUUID();
  const renamed = { id: crypto.randomUUID(), name: 'Falcons', importAliases: ['U10'] };
  rpc.mockResolvedValueOnce({
    data: {
      league: {
        id: org,
        seasonId: season,
        startDate: null,
        endDate: null,
        status: 'draft',
        timeZone: null,
      },
      divisions: [renamed],
      locations: [],
      fields: [
        {
          id: fieldId,
          kind: 'field',
          name: 'Legacy',
          location_id: crypto.randomUUID(),
          surface_type: null,
          size: null,
          active: null,
          supports_halves: null,
          priority_rating: null,
        },
      ],
      practiceSlots: [],
      gameSlots: [
        {
          id: crypto.randomUUID(),
          kind: 'gameSlot',
          field_id: fieldId,
          division_id: null,
          field_subunit_id: null,
          start_time: null,
          end_time: null,
          slot_date: null,
          week_index: null,
          capacity: null,
        },
      ],
      revision,
    },
  });
  const saved = await client.readFacilities(org, season);
  expect(saved.divisions).toEqual([renamed]);
  expect(saved.fields[0].active).toBeNull();
  expect(saved.gameSlots[0].capacity).toBeNull();
});
