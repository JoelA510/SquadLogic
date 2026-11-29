import { clockToMinutes } from '@squadlogic/core/fieldAdmin/index.js';
import {
  CoachPreferenceRuleSchema,
  isInertResolution,
  judgeCoachPreferenceCandidate,
  resolveCoachPreferences,
} from '@squadlogic/core/practice/coachPreferences.js';

/** Project stored local records into the shared practice solver's preference gate. */
export function localPracticePreferenceGate({
  schedule,
  facilities,
  teams,
  placeableTeamIds,
  slotIds,
  date,
  findings,
}) {
  const inForce = (schedule.preferenceRules ?? []).filter((r) => r.status === 'in_force');
  if (!inForce.length) return undefined;
  const rules = inForce.map((r) =>
    CoachPreferenceRuleSchema.parse(
      Object.fromEntries(
        Object.keys(CoachPreferenceRuleSchema.shape)
          .filter((k) => r[k] !== undefined)
          .map((k) => [k, r[k]])
      )
    )
  );
  const locations = new Map(facilities.fields.map((f) => [f.id, f.location_id]));
  const placements = new Map(
    facilities.practiceSlots.map((s) => [
      s.id,
      {
        weekday: s.day_of_week.toUpperCase(),
        startMinutes: clockToMinutes(s.start_time),
        locationId: locations.get(s.field_id),
      },
    ])
  );
  const placement = (id) => {
    const place = placements.get(id);
    if (!place?.locationId)
      throw Error(
        'A practice preference refers to a slot without a readable venue. Reopen the slot and retry.'
      );
    return place;
  };
  const placeable = new Set(placeableTeamIds);
  const verdicts = new Map();
  for (const team of teams) {
    if (!placeable.has(team.id)) continue;
    const teamRules = rules.filter(
      (r) => r.teamId === team.id && team.coachIds.includes(r.coachId)
    );
    if (!teamRules.length) continue;
    const keeping = teamRules.some((r) => r.keepWeekday || r.keepStart || r.keepVenue);
    const current = keeping
      ? schedule.practices
          .filter((p) => p.teamId === team.id && p.lastDate >= date)
          .map((p) => placement(p.slotId))
      : [];
    const resolution = resolveCoachPreferences({
      teamId: team.id,
      coachIds: team.coachIds,
      rules: teamRules,
      current,
      date,
    });
    for (const f of resolution.findings) {
      const d = f.details;
      findings.push({
        teamId: team.id,
        code: f.code.toLowerCase().replaceAll('_', '-'),
        rules: d.ruleIds ?? [d.ruleId],
        dimensions: [d.dimension],
        level: d.level,
      });
    }
    if (!isInertResolution(resolution)) {
      verdicts.set(
        team.id,
        new Map(slotIds.map((id) => [id, judgeCoachPreferenceCandidate(resolution, placement(id))]))
      );
    }
  }
  return { verdicts };
}
