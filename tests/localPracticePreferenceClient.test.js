import { describe, expect, it, vi } from 'vitest';
import {
  createLocalPracticePreferenceClient,
  prepareLocalPreferenceFile,
} from '../frontend/src/lib/localPracticePreferenceClient.js';

const uuid = (n) => '62bc15dd-82ff-40ca-aae5-' + String(n).padStart(12, '0');
const [l, s, team, coach, div, venue, key, actor, other] = Array.from({ length: 9 }, (_, i) =>
  uuid(i + 1)
);
const date = '2026-09-01T14:00:00.000Z';
const rule = { id: key, teamId: team, coachId: coach, level: 'must', weekdays: ['TUE'] };
const stored = {
  ...rule,
  source: 'admin',
  status: 'in_force',
  requestedLevel: 'must',
  mustDecision: 'accepted',
  createdBy: actor,
  modifiedBy: actor,
  createdAt: date,
  modifiedAt: date,
};
describe('offline practice preference input, preview and native receipts', () => {
  it('sends a bound typed operation and rejects changed scope, unknown inputs or inconsistent decisions', async () => {
    const calls = vi
      .fn()
      .mockResolvedValueOnce({ leagueId: l, seasonId: s, revision: 3, rules: [stored] });
    const c = createLocalPracticePreferenceClient('local-session', calls);
    expect((await c.readPracticePreferences(l, s)).rules[0].weekdays).toEqual(['TUE']);
    calls.mockResolvedValueOnce({ leagueId: l, seasonId: other, revision: 3, rules: [stored] });
    await expect(c.readPracticePreferences(l, s)).rejects.toThrow(/reopen/i);
    calls.mockResolvedValueOnce({
      leagueId: l,
      seasonId: s,
      revision: 3,
      rules: [{ ...stored, mustDecision: 'pending' }],
    });
    await expect(c.readPracticePreferences(l, s)).rejects.toThrow(/reopen/i);
    const change = { type: 'add', rule },
      delta = { id: key, before: null, after: stored },
      previewToken = '7'.repeat(64);
    const count = calls.mock.calls.length;
    await expect(
      c.previewPracticePreferences(l, s, 3, { type: 'add', rule: { ...rule, notes: 'discard' } })
    ).rejects.toThrow();
    expect(calls).toHaveBeenCalledTimes(count);
    calls.mockResolvedValueOnce({ revision: 3, changes: [delta], previewToken });
    expect(await c.previewPracticePreferences(l, s, 3, change)).toMatchObject({
      revision: 3,
      previewToken,
    });
    calls.mockResolvedValueOnce({ revision: 4, changes: [delta] });
    await c.applyPracticePreferences(l, s, 3, change, previewToken, other);
    expect(calls).toHaveBeenLastCalledWith('local_league_action', {
      session: 'local-session',
      request: expect.objectContaining({
        type: 'applyPracticePreferences',
        expectedRevision: 3,
        operationId: other,
        previewToken,
      }),
    });
    calls.mockResolvedValueOnce({ revision: 4, changes: [{ ...delta, id: other }] });
    await expect(c.applyPracticePreferences(l, s, 3, change, previewToken, other)).rejects.toThrow(
      /reopen/i
    );
  });
  it('identifies valid coach worksheets and distinct duplicate, unknown-coach and displaced accepted rules', () => {
    const row = {
      email: 'assistant@example.test',
      team: 'River',
      day: 'Tue',
      request_level: 'must',
      comments: 'exclude',
    };
    const file = {
      headers: Object.keys(row),
      rows: [row, { ...row }, { ...row, email: 'different@example.test' }],
      league: {
        league: { id: l, seasonId: s, revision: 4 },
        teams: [{ id: team, name: 'River', divisionId: div, assistantCoachIds: [coach] }],
        coaches: [{ id: coach, email: row.email, fullName: 'Assistant Example', status: 'active' }],
        divisions: [{ id: div }],
      },
      facilities: {
        leagueId: l,
        seasonId: s,
        revision: 4,
        locations: [{ id: venue, name: 'Park' }],
      },
      preferences: {
        leagueId: l,
        seasonId: s,
        revision: 4,
        rules: [{ ...stored, source: 'import' }],
      },
      today: '2026-09-01',
    };
    const projected = prepareLocalPreferenceFile(file);
    expect(projected.file.ignoredColumns).toContain('comments');
    expect(projected.plan).toMatchObject({
      inserted_rules: 1,
      duplicate_rule_rows: 1,
      unknown_coach_rows: 1,
      replaced_rules: 1,
      accepted_musts_replaced: 1,
      pending_musts: 1,
    });
    expect(projected.change.rules[0]).toMatchObject({
      coachId: coach,
      teamId: team,
      level: 'must',
      weekdays: ['TUE'],
    });
    expect(JSON.stringify(projected.change)).not.toMatch(/@|comments|exclude/);
    expect(() =>
      prepareLocalPreferenceFile({ ...file, preferences: { ...file.preferences, revision: 5 } })
    ).toThrow(/same league and season/);
  });
});
