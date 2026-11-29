import { z } from 'zod';
import { BLACKOUT_DB_REASON, NoteSchema } from '@squadlogic/core/fieldAdmin/index.js';

const id = z.uuid();
const count = z.number().int().nonnegative();
const label = z.string().trim().min(1).max(160);
const date = z.iso.date();
const clock = z.string().regex(/^(?:[01]\d|2[0-3]):[0-5]\d$/);
const activeDate = date.nullable().optional();
const coordinates = (limit) => z.number().min(-limit).max(limit).nullish();
const venue = z.strictObject({
  kind: z.literal('location'),
  id: id.nullish(),
  name: label,
  lighting_available: z.boolean().nullable(),
  latitude: coordinates(90),
  longitude: coordinates(180),
});
const field = z.strictObject({
  kind: z.literal('field'),
  id: id.nullish(),
  name: label,
  location_id: id,
  surface_type: label.max(80).nullish(),
  size: label.max(80).nullish(),
  supports_halves: z.boolean(),
  active: z.boolean(),
  priority_rating: z.number().int().positive(),
});
const slot = {
  id: id.nullish(),
  field_id: id,
  division_id: id.nullish(),
  field_subunit_id: id.nullish(),
  start_time: clock,
  end_time: clock,
  capacity: z.number().int().min(1).max(65535),
};
const practice = z.strictObject({
  ...slot,
  kind: z.literal('practiceSlot'),
  day_of_week: z.enum(['mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun']),
  valid_from: activeDate,
  valid_until: activeDate,
});
const game = z.strictObject({
  ...slot,
  kind: z.literal('gameSlot'),
  slot_date: date,
  week_index: count.min(1).max(65535).nullish(),
});
const blackout = z.strictObject({
  kind: z.literal('blackout'),
  id: id.nullish(),
  scope: z.enum(['location', 'field']),
  scopeId: id,
  blackoutFrom: date,
  blackoutUntil: date,
  allDay: z.boolean(),
  startMinutes: count.max(1440).nullish(),
  endMinutes: count.max(1440).nullish(),
  reason: z.enum(/** @type {[string,...string[]]} */ ([...BLACKOUT_DB_REASON])),
  note: NoteSchema.nullish(),
});
const facility = z
  .discriminatedUnion('kind', [venue, field, practice, game, blackout])
  .superRefine((record, ctx) => {
    const issue = (message) => ctx.addIssue({ code: 'custom', message });
    if (record.kind === 'location' && (record.latitude == null) !== (record.longitude == null))
      issue('Supply both coordinates or leave both empty.');
    if (
      (record.kind === 'practiceSlot' || record.kind === 'gameSlot') &&
      record.end_time <= record.start_time
    )
      issue('The slot must end after it starts.');
    if (
      record.kind === 'practiceSlot' &&
      record.valid_from &&
      record.valid_until &&
      record.valid_from > record.valid_until
    )
      issue('The last available date must follow the first.');
    if (record.kind === 'blackout') {
      if (record.blackoutFrom > record.blackoutUntil)
        issue('The last day must be on or after the first.');
      if (
        record.allDay
          ? record.startMinutes != null || record.endMinutes != null
          : record.startMinutes == null ||
            record.endMinutes == null ||
            record.startMinutes >= record.endMinutes
      )
        issue('Choose all day or a valid start and end for the closure.');
    }
  });
const zone = z
  .string()
  .min(1)
  .refine((v) => {
    try {
      new Intl.DateTimeFormat('en', { timeZone: v });
      return !/^[+-]/.test(v);
    } catch (e) {
      if (e instanceof RangeError) return false;
      throw e;
    }
  }, 'Choose a recognized IANA time zone.');
const settings = z
  .strictObject({ timeZone: zone, startDate: date, endDate: date })
  .refine((v) => v.startDate <= v.endDate, 'The season must end on or after its start.');
const age = z.number().int().min(1).max(25).nullable();
const band = z
  .strictObject({
    minAge: age,
    maxAge: age,
    genderPolicy: z.enum(['boys', 'girls', 'coed']).nullable(),
    birthdateStart: date.nullable(),
    birthdateEnd: date.nullable(),
  })
  .refine(
    (v) =>
      ((v.minAge === null && v.maxAge === null) ||
        (v.minAge !== null && v.maxAge !== null && v.minAge <= v.maxAge)) &&
      ((v.birthdateStart === null && v.birthdateEnd === null) ||
        (v.birthdateStart !== null &&
          v.birthdateEnd !== null &&
          v.birthdateStart <= v.birthdateEnd)),
    'Supply complete age and date ranges, in order.'
  );

const seasonContext = { leagueId: id, seasonId: id };
const writes = { ...seasonContext, expectedRevision: count, operationId: id };
const requestSchemas = {
  listSeasons: z.strictObject({ type: z.literal('listSeasons'), leagueId: id }),
  readFacilities: z.strictObject({ type: z.literal('readFacilities'), ...seasonContext }),
  setActiveSeason: z.strictObject({ type: z.literal('setActiveSeason'), ...writes }),
  createSeason: z.strictObject({
    type: z.literal('createSeason'),
    leagueId: id,
    expectedRevision: count,
    operationId: id,
    seasonName: label,
    seasonYear: z.number().int().min(1900).max(2200),
  }),
  saveSeasonSettings: z.strictObject({
    type: z.literal('saveSeasonSettings'),
    ...writes,
    settings,
  }),
  saveDivisionAgeBand: z.strictObject({
    type: z.literal('saveDivisionAgeBand'),
    ...writes,
    divisionId: id,
    band,
  }),
  saveFacility: z.strictObject({ type: z.literal('saveFacility'), ...writes, record: facility }),
  removeBlackout: z.strictObject({ type: z.literal('removeBlackout'), ...writes, blackoutId: id }),
};

const seasonReceipt = z.object({ seasonId: id, revision: count });
const facilityReceipt = z.object({ id, revision: count });
const responseSchemas = {
  listSeasons: z.object({
    leagueId: id,
    activeSeasonId: id,
    revision: count,
    seasons: z
      .array(z.object({ id, name: label, seasonYear: z.number().int().min(1900).max(2200) }))
      .nonempty(),
  }),
  readFacilities: z.object({
    ...seasonContext,
    revision: count,
    locations: z.array(venue.extend({ id })),
    fields: z.array(field.extend({ id })),
    fieldSubunits: z.array(z.object({ id, field_id: id, label })),
    practiceSlots: z.array(practice.extend({ id })),
    gameSlots: z.array(
      game.extend({ id, start: z.iso.datetime().nullable(), end: z.iso.datetime().nullable() })
    ),
    closures: z.array(blackout.extend({ id })),
  }),
  setActiveSeason: seasonReceipt,
  createSeason: seasonReceipt,
  saveSeasonSettings: seasonReceipt.extend({ settings }),
  saveDivisionAgeBand: z.object({ divisionId: id, revision: count, band }),
  saveFacility: facilityReceipt,
  removeBlackout: facilityReceipt,
};

export function checkLocalFacilityRequest(request) {
  if (request.type === 'saveFacility' && request.record?.kind === 'gameSlot') {
    // A saved slot also displays UTC endpoints derived from the season's clock.
    const { start: _start, end: _end, ...civil } = request.record;
    return requestSchemas.saveFacility.parse({ ...request, record: civil });
  }
  return requestSchemas[request.type].parse(request);
}

export function checkLocalFacilityResponse(request, value) {
  const parsed = responseSchemas[request.type].safeParse(value);
  const { type } = request;
  if (
    !parsed.success ||
    ((type === 'listSeasons' || type === 'readFacilities') &&
      parsed.data.leagueId !== request.leagueId) ||
    (type === 'listSeasons' &&
      !parsed.data.seasons.some((s) => s.id === parsed.data.activeSeasonId)) ||
    (['readFacilities', 'setActiveSeason', 'saveSeasonSettings'].includes(type) &&
      parsed.data.seasonId !== request.seasonId) ||
    (type === 'saveDivisionAgeBand' && parsed.data.divisionId !== request.divisionId) ||
    (type === 'removeBlackout' && parsed.data.id !== request.blackoutId) ||
    (type === 'saveFacility' && request.record.id && parsed.data.id !== request.record.id) ||
    ('expectedRevision' in request && parsed.data.revision !== request.expectedRevision + 1)
  )
    throw new Error(
      `Unreadable response to ${type}. Reopen the league and check its saved records before retrying.`
    );
  return parsed.data;
}
