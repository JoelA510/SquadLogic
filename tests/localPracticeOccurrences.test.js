import { describe, it, expect, vi } from 'vitest';
import {
  localPracticeOccurrences,
  localPracticeBookings,
  localApprovedLighting,
  createLocalPracticeOccurrenceClient,
} from '../frontend/src/lib/localPracticeOccurrenceClient.js';
const uid = (n) => '07ddf363-99b9-4cdb-a143-' + String(n).padStart(12, '0');
const [l, s, d, team, series, mon, tue, ex, undated, light, owner, peer] = Array.from(
  { length: 12 },
  (_, i) => uid(i + 1)
);
const scope = { leagueId: l, seasonId: s, revision: 4 },
  at = '2026-09-01T20:00:00.000Z';
function fixture() {
  const first = {
    id: ex,
    practiceId: series,
    teamId: team,
    kind: 'relocated',
    slotId: tue,
    reason: null,
    causeKind: null,
    causeId: null,
    firstDate: '2026-09-07',
    lastDate: '2026-09-08',
    createdBy: owner,
    createdAt: at,
    withdrawnBy: null,
    withdrawnAt: null,
  };
  const second = {
    ...first,
    id: undated,
    firstDate: '2026-09-14',
    lastDate: '2026-09-14',
    kind: 'time_tbd',
    slotId: null,
    reason: 'declined',
  };
  return {
    teamId: team,
    schedule: {
      ...scope,
      practiceExceptions: [first, second],
      practices: [
        {
          id: series,
          teamId: team,
          divisionId: d,
          slotId: mon,
          firstDate: '2026-09-01',
          lastDate: '2026-09-30',
          locked: false,
        },
      ],
    },
    facilities: {
      ...scope,
      practiceSlots: [
        { id: mon, day_of_week: 'mon', start_time: '16:00', end_time: '17:00' },
        { id: tue, day_of_week: 'tue', start_time: '17:00', end_time: '18:00' },
      ],
    },
  };
}
describe('offline dated practice calendars, occupied slots and approvals', () => {
  it('changes the recorded date and slot, keeps dated TIME TBD and restores a withdrawn change', () => {
    const f = fixture();
    const dates = () =>
      localPracticeOccurrences(f).occurrences.map((r) => [
        r.date,
        r.kind,
        r.slot?.id ?? null,
        r.code ?? null,
      ]);
    expect(dates()).toEqual([
      ['2026-09-08', 'relocated', tue, null],
      ['2026-09-14', 'time_tbd', null, 'declined'],
      ['2026-09-21', 'series', mon, null],
      ['2026-09-28', 'series', mon, null],
    ]);
    expect(
      localPracticeBookings(f.schedule, f.facilities).map((b) => [
        b.slotId,
        b.firstDate,
        b.lastDate,
      ])
    ).toEqual([
      [tue, '2026-09-08', '2026-09-08'],
      [mon, '2026-09-21', '2026-09-28'],
    ]);
    f.schedule.practiceExceptions[0] = {
      ...f.schedule.practiceExceptions[0],
      withdrawnBy: owner,
      withdrawnAt: at,
    };
    expect(dates()[0]).toEqual(['2026-09-07', 'series', mon, null]);
    const open = { ...f.schedule.practiceExceptions[1], lastDate: null };
    const expanded = localPracticeOccurrences({
      ...f,
      schedule: { ...f.schedule, practiceExceptions: [open] },
    });
    expect(expanded.undated).toMatchObject([
      { assignmentId: series, exceptionId: undated, code: 'PRACTICE_EXCEPTION_WINDOW_OPEN' },
    ]);
    expect(expanded.occurrences.map((r) => r.date)).toEqual(['2026-09-07']);
    expect(() =>
      localPracticeOccurrences({ ...f, facilities: { ...f.facilities, revision: 3 } })
    ).toThrow(/same league/);
  });
  it('presents only authorized approved windows to the solver and rejects an inconsistent native receipt', async () => {
    const lighting = {
      id: light,
      originSeasonId: s,
      slotId: tue,
      firstDate: '2026-09-01',
      lastDate: '2026-09-15',
      kind: 'portable-lighting',
      status: 'approved',
      requestedBy: owner,
      requestedAt: at,
      decidedBy: peer,
      decidedAt: at,
      withdrawnBy: null,
      withdrawnAt: null,
    };
    expect(
      localApprovedLighting([
        lighting,
        { ...lighting, status: 'withdrawn' },
        { ...lighting, status: 'requested' },
      ])
    ).toEqual([{ slotId: tue, from: '2026-09-01', until: '2026-09-15' }]);
    const invoke = vi
      .fn()
      .mockResolvedValueOnce({ ...scope, practiceExceptions: [], lightingOverrides: [lighting] });
    const c = createLocalPracticeOccurrenceClient('session', invoke);
    expect((await c.readPracticeOverrides(l, s)).lightingOverrides[0].decidedBy).toBe(peer);
    invoke.mockResolvedValueOnce({
      ...scope,
      practiceExceptions: [],
      lightingOverrides: [{ ...lighting, decidedBy: owner }],
    });
    await expect(c.readPracticeOverrides(l, s)).rejects.toThrow(/reopen/i);
    const change = { type: 'withdrawLighting', id: light },
      token = '2'.repeat(64);
    const receipt = {
      revision: 4,
      id: light,
      before: lighting,
      after: { ...lighting, status: 'withdrawn', withdrawnBy: owner, withdrawnAt: at },
    };
    invoke.mockResolvedValueOnce({ ...receipt, previewToken: token });
    await expect(c.previewPracticeOverride(l, s, 4, change)).resolves.toMatchObject({
      previewToken: token,
    });
    invoke.mockResolvedValueOnce({ ...receipt, revision: 5 });
    await expect(c.applyPracticeOverride(l, s, 4, change, token)).resolves.toMatchObject({
      revision: 5,
    });
    const count = invoke.mock.calls.length;
    await expect(
      c.previewPracticeOverride(l, s, 5, { ...change, privateNote: 'do not store' })
    ).rejects.toThrow();
    expect(invoke).toHaveBeenCalledTimes(count);
  });
});
