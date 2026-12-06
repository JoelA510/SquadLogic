import { z } from 'zod';
import { CutoffSchema } from '../utils/seasonSchemas.js';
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
  address: z.string().trim().min(1).max(500).nullish(),
  effective_to: activeDate,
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
  max_age: label.max(80).nullish(),
  effective_to: activeDate,
  supports_halves: z.boolean(),
  equipment: z.enum(['game', 'practice_only']).optional(),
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
  label: label.nullish(),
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
const seasonStatus = z.enum(['draft', 'active', 'completed']);
const cutoffMode = z.enum(['birth_year', 'school_year_aug_jul', 'custom']);
const month = z.number().int().min(1).max(12).nullable(),
  day = z.number().int().min(1).max(31).nullable();
const rollover = z
  .strictObject({
    seasonName: label,
    seasonYear: z.number().int().min(1900).max(2200),
    startDate: date.nullable(),
    endDate: date.nullable(),
  })
  .refine(
    (v) => !v.startDate || !v.endDate || v.endDate >= v.startDate,
    'The season must end on or after its start.'
  );
const fingerprint = z.string().regex(/^[a-f0-9]{64}$/);
const previewRequest = { ...seasonContext, expectedRevision: count };
const rolloverRequest = {
  leagueId: id,
  sourceSeasonId: id,
  expectedRevision: count,
  settings: rollover,
};
const sharingKind = z.enum(['practiceSlot', 'gameSlot', 'blackout']);
const sharingMode = z.enum(['selected', 'organization']);
const sharingReason = z.enum([
  'reserved-division',
  'missing-season-settings',
  'different-time-zone',
  'outside-season-dates',
]);
const sharing = z
  .strictObject({
    kind: sharingKind,
    recordId: id,
    mode: sharingMode,
    seasonIds: z.array(id),
    record: facility.nullish(),
  })
  .superRefine((x, ctx) => {
    if (
      new Set(x.seasonIds).size !== x.seasonIds.length ||
      (x.mode === 'organization') !== (x.seasonIds.length === 0)
    )
      ctx.addIssue({
        code: 'custom',
        message: 'Choose all seasons or a unique list of selected seasons.',
      });
    if (x.record && (x.record.id !== x.recordId || x.record.kind !== x.kind))
      ctx.addIssue({
        code: 'custom',
        message: 'The edited availability must match the selected record.',
      });
  });
const fieldTemplateEdits = z
  .array(
    z.strictObject({
      line: count.min(2),
      newId: id.nullable(),
      record: facility,
    })
  )
  .min(1)
  .max(10000);
const fieldTemplateScope = { ...seasonContext, expectedRevision: count, edits: fieldTemplateEdits };
const requestSchemas = {
  previewFieldTemplate: z.strictObject({
    type: z.literal('previewFieldTemplate'),
    ...fieldTemplateScope,
  }),
  applyFieldTemplate: z.strictObject({
    type: z.literal('applyFieldTemplate'),
    ...fieldTemplateScope,
    operationId: id,
    previewToken: z.string().regex(/^[0-9a-f]{64}$/),
  }),
  previewAvailabilitySharing: z.strictObject({
    type: z.literal('previewAvailabilitySharing'),
    ...previewRequest,
    change: sharing,
  }),
  applyAvailabilitySharing: z.strictObject({
    type: z.literal('applyAvailabilitySharing'),
    ...writes,
    change: sharing,
    previewToken: fingerprint,
  }),
  previewRollover: z.strictObject({ type: z.literal('previewRollover'), ...rolloverRequest }),
  createSeasonFrom: z.strictObject({
    type: z.literal('createSeasonFrom'),
    ...rolloverRequest,
    operationId: id,
    previewToken: fingerprint,
  }),
  previewActivation: z.strictObject({ type: z.literal('previewActivation'), ...previewRequest }),
  activateSeason: z.strictObject({
    type: z.literal('activateSeason'),
    ...writes,
    previewToken: fingerprint,
  }),
  saveSeasonCutoff: z.strictObject({
    type: z.literal('saveSeasonCutoff'),
    ...writes,
    cutoff: CutoffSchema,
  }),
  renameDivision: z.strictObject({
    type: z.literal('renameDivision'),
    ...writes,
    divisionId: id,
    name: label,
    genderPolicy: z.enum(['coed', 'boys', 'girls']),
  }),
  createDivision: z.strictObject({ type: z.literal('createDivision'), ...writes, name: label }),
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
  setSubfieldEnd: z.strictObject({
    type: z.literal('setSubfieldEnd'),
    ...writes,
    subfieldId: id,
    effectiveTo: date.nullable(),
  }),
};

const seasonReceipt = z.object({ seasonId: id, revision: count });
const facilityReceipt = z.object({ id, revision: count });
const seasonIdentity = z.object({ id, name: label });
const sharingSeason = seasonIdentity.extend({ status: seasonStatus });
const scope = z.object({ mode: sharingMode, seasons: z.array(sharingSeason) });
const responseSchemas = {
  previewFieldTemplate: z.strictObject({
    revision: count,
    previewToken: z
      .string()
      .regex(/^[0-9a-f]{64}$/)
      .nullable(),
    blocked: z.array(z.strictObject({ line: count.min(2), reason: z.string().min(1) })),
  }),
  applyFieldTemplate: z.strictObject({ revision: count, applied: count.min(1) }),
  previewAvailabilitySharing: z.object({
    id,
    kind: sharingKind,
    originSeasonId: id,
    seasonId: id,
    revision: count,
    previewToken: fingerprint,
    before: scope,
    after: scope,
    previousRecord: facility,
    record: facility,
    affectedSeasons: z.array(
      sharingSeason.extend({
        wasShared: z.boolean(),
        willBeShared: z.boolean(),
        unavailableReason: sharingReason.nullable(),
      })
    ),
  }),
  applyAvailabilitySharing: facilityReceipt,
  previewRollover: z.object({
    source: seasonIdentity,
    draft: z.object({
      name: label,
      seasonYear: z.number().int(),
      startDate: date.nullable(),
      endDate: date.nullable(),
      timeZone: zone.nullable(),
      ageCutoffMode: cutoffMode,
      ageCutoffMonth: month,
      ageCutoffDay: day,
    }),
    divisions: z.array(
      z.object({
        name: label,
        birthdateStart: date.nullable(),
        birthdateEnd: date.nullable(),
        minAge: age,
        maxAge: age,
        genderPolicy: z.string().nullable(),
        importAliases: z.array(label).optional(),
        rosterLimits: z.object({
          minRosterSize: count,
          maxRosterSize: count,
          targetTeamSize: count,
          playFormat: z.string().min(1).max(80).optional(),
        }),
        practicesPerWeek: count,
        practiceOnly: z.boolean(),
        practiceMinutes: count.nullable(),
        practicePairs: z.array(z.string()),
      })
    ),
    shared: z.object({
      venues: count,
      fields: count,
      practiceSlots: count.default(0),
      gameSlots: count.default(0),
      blackouts: count.default(0),
    }),
    excluded: z.object({
      players: count,
      coaches: count,
      teams: count,
      practices: count,
      games: count,
      practiceSlots: count,
      gameSlots: count,
      blackouts: count,
      gameScores: count,
      practiceTbd: count,
      gameTbd: count,
    }),
    revision: count,
    previewToken: fingerprint,
  }),
  createSeasonFrom: seasonReceipt,
  saveSeasonCutoff: seasonReceipt,
  renameDivision: z.object({
    divisionId: id,
    name: label,
    genderPolicy: z.enum(['coed', 'boys', 'girls']),
    importAliases: z.array(label),
    revision: count,
  }),
  createDivision: z.object({ divisionId: id, revision: count }),
  previewActivation: z.object({
    target: seasonIdentity,
    previous: seasonIdentity.nullable(),
    revision: count,
    previewToken: fingerprint,
  }),
  activateSeason: seasonReceipt,
  listSeasons: z.object({
    leagueId: id,
    activeSeasonId: id,
    selectedSeasonId: id.optional(),
    liveSeasonId: id.nullish(),
    revision: count,
    seasons: z
      .array(
        z.object({
          id,
          name: label,
          seasonYear: z.number().int().min(1900).max(2200),
          status: seasonStatus.optional(),
          statusInferred: z.boolean().optional(),
        })
      )
      .nonempty(),
  }),
  readFacilities: z.object({
    ...seasonContext,
    revision: count,
    sharedAvailability: z
      .array(scope.extend({ id, kind: sharingKind, originSeasonId: id }))
      .default([]),
    unavailableShared: z
      .array(z.object({ id, kind: sharingKind, originSeasonId: id, reason: sharingReason }))
      .default([]),
    otherSeasonBookings: z
      .array(
        z.object({
          slotId: id,
          seasonId: id,
          firstDate: date,
          lastDate: date,
          units: count.min(1).optional(),
        })
      )
      .default([]),
    locations: z.array(venue.extend({ id })),
    fields: z.array(field.extend({ id })),
    fieldAgeLimits: z
      .array(
        z.object({
          fieldId: id,
          limit: z.number().int().positive().nullable(),
          eligibleDivisionIds: z.array(id),
          unknownDivisionIds: z.array(id),
        })
      )
      .default([]),
    fieldSubunits: z.array(z.object({ id, field_id: id, label, effective_to: activeDate })),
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
  setSubfieldEnd: facilityReceipt,
};

export function checkLocalFacilityRequest(request) {
  if (request.type.endsWith('AvailabilitySharing') && request.change?.record?.kind === 'gameSlot') {
    const { start: _start, end: _end, ...civil } = request.change.record;
    return requestSchemas[request.type].parse({
      ...request,
      change: { ...request.change, record: civil },
    });
  }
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
    (type === 'previewFieldTemplate' &&
      (parsed.data.revision !== request.expectedRevision ||
        Boolean(parsed.data.previewToken) !== (parsed.data.blocked.length === 0) ||
        parsed.data.blocked.some(
          (item) => !request.edits.some((edit) => edit.line === item.line)
        ))) ||
    (type === 'applyFieldTemplate' &&
      (parsed.data.applied !== request.edits.length ||
        parsed.data.revision !== request.expectedRevision + request.edits.length)) ||
    ((type === 'listSeasons' || type === 'readFacilities') &&
      parsed.data.leagueId !== request.leagueId) ||
    (type === 'listSeasons' &&
      !parsed.data.seasons.some((s) => s.id === parsed.data.activeSeasonId)) ||
    ([
      'readFacilities',
      'setActiveSeason',
      'activateSeason',
      'saveSeasonCutoff',
      'saveSeasonSettings',
    ].includes(type) &&
      parsed.data.seasonId !== request.seasonId) ||
    (type === 'renameDivision' &&
      (parsed.data.divisionId !== request.divisionId ||
        parsed.data.name !== request.name ||
        parsed.data.genderPolicy !== request.genderPolicy ||
        parsed.data.revision !== request.expectedRevision + 1)) ||
    (type === 'saveDivisionAgeBand' && parsed.data.divisionId !== request.divisionId) ||
    (type.endsWith('AvailabilitySharing') &&
      (parsed.data.id !== request.change.recordId ||
        (type === 'previewAvailabilitySharing' &&
          (parsed.data.seasonId !== request.seasonId ||
            parsed.data.kind !== request.change.kind ||
            parsed.data.record.id !== request.change.recordId ||
            parsed.data.previousRecord.id !== request.change.recordId)))) ||
    (type === 'removeBlackout' && parsed.data.id !== request.blackoutId) ||
    (type === 'setSubfieldEnd' && parsed.data.id !== request.subfieldId) ||
    (type === 'saveFacility' && request.record.id && parsed.data.id !== request.record.id) ||
    (type === 'previewRollover' && parsed.data.source.id !== request.sourceSeasonId) ||
    (type === 'previewActivation' && parsed.data.target.id !== request.seasonId) ||
    (type !== 'applyFieldTemplate' &&
      'expectedRevision' in request &&
      parsed.data.revision !== request.expectedRevision + (type.startsWith('preview') ? 0 : 1))
  )
    throw new Error(
      `Unreadable response to ${type}. Reopen the league and check its saved records before retrying.`
    );
  return parsed.data;
}
