import { z } from 'zod';
import { supabase } from './supabaseClient.js';

const id = z.uuid(),
  hash = z.string().regex(/^[a-f0-9]{64}$/),
  day = z.iso.date();
const location = z.object({
  kind: z.literal('location'),
  id,
  name: z.string(),
  lighting_available: z.boolean().nullable(),
});
const field = z.object({
  kind: z.literal('field'),
  id,
  name: z.string(),
  location_id: id,
  surface_type: z.string().nullable(),
  size: z.string().nullable(),
  active: z.boolean().nullable(),
  supports_halves: z.boolean().nullable(),
  priority_rating: z.number().int().nullable(),
  equipment: z.enum(['game', 'practice_only']).optional(),
});
const slot = z.object({
  id,
  field_id: id,
  division_id: id.nullable(),
  field_subunit_id: id.nullable(),
  start_time: z.string().nullable(),
  end_time: z.string().nullable(),
  capacity: z.number().int().nullable(),
});
const context = z.object({
  league: z.object({
    id,
    seasonId: id,
    startDate: day.nullable(),
    endDate: day.nullable(),
    status: z.enum(['draft', 'active', 'completed']),
    timeZone: z.string().nullable(),
  }),
  revision: hash,
  divisions: z.array(
    z.object({
      id,
      name: z.string(),
      importAliases: z.array(z.string().min(1).max(160)).optional(),
    })
  ),
  locations: z.array(location),
  fields: z.array(field),
  practiceSlots: z.array(
    slot.extend({
      kind: z.literal('practiceSlot'),
      day_of_week: z.string(),
      valid_from: day.nullable(),
      valid_until: day.nullable(),
      label: z.string().nullable(),
    })
  ),
  gameSlots: z.array(
    slot.extend({
      kind: z.literal('gameSlot'),
      slot_date: day.nullable(),
      week_index: z.number().int().nullable(),
    })
  ),
});
const preview = z.object({
  revision: hash,
  previewToken: hash.nullable(),
  blocked: z.array(z.object({ line: z.number().int().min(2), reason: z.string().min(1) })),
});
const receipt = z.object({ revision: hash, applied: z.number().int().positive() });
async function invoke(name, args, schema) {
  const { data, error } = await supabase.rpc(name, args);
  if (error) {
    if (['PGRST202', '42883'].includes(error.code))
      throw new Error(
        'Weekly field import is being enabled on this deployment. Reopen this import after the database update.'
      );
    throw new Error(error.message || 'The field import could not reach the organization.');
  }
  const parsed = schema.safeParse(data);
  if (!parsed.success)
    throw new Error(
      'The organization returned an unreadable field import response. Reopen the review.'
    );
  return parsed.data;
}
export const hostedWeeklyFieldClient = {
  async readFacilities(org, season) {
    const current = await invoke('weekly_field_context', { p_org: org, p_season: season }, context);
    if (current.league.id !== org || current.league.seasonId !== season)
      throw new Error('The field review belongs to a different organization or season.');
    return current;
  },
  async previewFieldTemplate(org, season, revision, edits) {
    const result = await invoke(
      'review_weekly_field_import',
      { p_org: org, p_season: season, p_revision: revision, p_edits: edits },
      preview
    );
    if (
      result.revision !== revision ||
      Boolean(result.previewToken) !== (result.blocked.length === 0) ||
      result.blocked.some((b) => !edits.some((e) => e.line === b.line))
    )
      throw new Error('The review did not match the proposed fields. Reopen the file.');
    return result;
  },
  async applyFieldTemplate(org, season, revision, edits, token, operation) {
    const result = await invoke(
      'review_weekly_field_import',
      {
        p_org: org,
        p_season: season,
        p_revision: revision,
        p_edits: edits,
        p_preview_token: token,
        p_operation: operation,
      },
      receipt
    );
    if (result.applied !== edits.length)
      throw new Error(
        'The organization confirmed a different change count. Reopen the fields before retrying.'
      );
    return result;
  },
};
