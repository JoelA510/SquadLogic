import { fireEvent, render, screen } from '@testing-library/react';
import { describe, expect, it, vi } from 'vitest';
import DesktopPublicationBaselines from '../frontend/src/components/desktop/DesktopPublicationBaselines.jsx';
import {
  compareLocalPublication,
  createLocalPublicationClient,
  prepareLocalPublication,
} from '../frontend/src/lib/localPublicationClient.js';
import { localPublicationMaster } from '../frontend/src/lib/localPublicationMaster.js';

function fixture() {
  const id = () => crypto.randomUUID();
  const scope = { leagueId: id(), seasonId: id(), revision: 2 };
  const div = id(),
    home = id(),
    away = id(),
    field = id(),
    slot = id(),
    pslot = id(),
    coach = id();
  const snapshot = {
    league: {
      id: scope.leagueId,
      seasonId: scope.seasonId,
      revision: 2,
      timeZone: 'America/Los_Angeles',
    },
    divisions: [{ id: div, name: 'U10' }],
    teams: [
      { id: home, name: 'North', divisionId: div, leadCoachId: coach },
      { id: away, name: 'South', divisionId: div },
    ],
  };
  const facilities = {
    ...scope,
    fields: [{ id: field }],
    gameSlots: [{ id: slot, field_id: field }],
    practiceSlots: [
      { id: pslot, field_id: field, day_of_week: 'mon', start_time: '17:00', end_time: '18:00' },
    ],
  };
  const schedule = {
    ...scope,
    games: [
      {
        id: id(),
        homeTeamId: home,
        awayTeamId: away,
        slotId: slot,
        start: '2027-09-11T17:00:00Z',
        end: '2027-09-11T18:00:00Z',
      },
    ],
    practices: [
      { id: id(), teamId: home, slotId: pslot, firstDate: '2027-09-12', lastDate: '2027-09-24' },
    ],
    unplaced: { games: [], practices: [{ teamId: away, reason: 'no-slot-available' }] },
  };
  const people = {
    ...scope,
    coaches: [{ id: coach, fullName: 'Coach Example', email: 'coach@example.test' }],
  };
  const master = localPublicationMaster(snapshot, facilities, schedule, people);
  const document = prepareLocalPublication(master, {
    snapshotId: id(),
    label: 'Opening',
    channel: 'Email',
    publishedBy: id(),
    publishedAt: '2027-08-26T18:00:00',
  });
  const index = {
    id: id(),
    version: 2,
    sourceVersion: 2,
    seasonId: scope.seasonId,
    source: 'local',
    label: 'Opening',
    channel: 'Email',
    publishedAt: '2027-08-26T18:00:00',
    rowCount: 5,
    digest: document.digest,
  };
  return {
    scope,
    snapshot,
    facilities,
    schedule,
    people,
    master,
    document,
    index,
    home,
    away,
    field,
    detail: {
      ...index,
      document,
      revision: 2,
      teamIdMap: {},
      fieldIdMap: {},
      recordedAt: '2027-08-26T18:01:00Z',
      recordedBy: id(),
    },
  };
}
describe('local schedule publications', () => {
  it('publishes the dated exception and keeps its original reason on the affected team', () => {
    const f = fixture();
    const practice = { ...f.schedule.practices[0], id: crypto.randomUUID() };
    const schedule = {
      ...f.schedule,
      practices: [practice],
      practiceExceptions: [
        {
          id: crypto.randomUUID(),
          teamId: practice.teamId,
          practiceId: practice.id,
          firstDate: '2027-09-13',
          lastDate: '2027-09-13',
          kind: 'time_tbd',
          reason: 'past-sunset',
          withdrawnAt: null,
        },
      ],
    };
    const master = localPublicationMaster(f.snapshot, f.facilities, schedule, f.people);
    expect(
      master.rows.filter((r) => r['Team ID'] === f.home && r['Event Type'] === 'Practice')
    ).toEqual(
      expect.arrayContaining([
        expect.objectContaining({
          Start: 'TIME TBD',
          Notes: expect.stringMatching(/2027-09-13.*sunset/),
        }),
        expect.objectContaining({ Start: '2027-09-21T00:00:00.000Z' }),
      ])
    );
    expect(master.csv).not.toContain('2027-09-14T00:00:00.000Z');
    const { snapshotId, label, publishedBy, publishedAt, channel } = f.document;
    const item = {
      ...f.detail,
      document: prepareLocalPublication(master, {
        snapshotId,
        label,
        publishedBy,
        publishedAt,
        channel,
      }),
    };
    const restored = localPublicationMaster(f.snapshot, f.facilities, f.schedule, f.people);
    const compared = compareLocalPublication(item, restored);
    expect(compared.gamesOnly).toBe(false);
    expect(compared.summary.matched).toBe(4);
    expect(compared.summary.added + compared.summary.differing).toBe(1);
    const older = { ...item, document: { ...item.document, notes: null } };
    expect(compareLocalPublication(older, restored)).toMatchObject({
      gamesOnly: true,
      summary: { matched: 2, added: 0, removed: 0, differing: 0 },
    });
  });
  it('freezes the master rows with contact order, real season clock, and each missing practice; maps independent IDs only for comparison', () => {
    const f = fixture();
    expect(f.master.rows).toHaveLength(5);
    expect(f.master.rows).toContainEqual(
      expect.objectContaining({
        'Team Name': 'North',
        'Event Type': 'Practice',
        Start: '2027-09-14T00:00:00.000Z',
        Coaches: 'Coach Example',
        'Coach Emails': 'coach@example.test',
      })
    );
    expect(f.master.rows).toContainEqual(
      expect.objectContaining({ 'Team Name': 'South', Start: 'TIME TBD' })
    );
    const teamIdMap = { [f.home]: crypto.randomUUID(), [f.away]: crypto.randomUUID() },
      fieldIdMap = { [f.field]: crypto.randomUUID() };
    const copied = f.master.rows.map((r) => ({
      ...r,
      'Team ID': teamIdMap[r['Team ID']],
      Field: fieldIdMap[r.Field] ?? r.Field,
    }));
    const detail = { ...f.detail, teamIdMap, fieldIdMap };
    const result = compareLocalPublication(detail, { rows: copied });
    expect(result.summary).toEqual({
      matched: 5,
      differing: 0,
      added: 0,
      removed: 0,
      drifted: false,
    });
    expect(result.soundness.sound).toBe(true);
    const changed = copied.map((r) =>
      r['Event Type'] === 'Game' ? { ...r, Field: 'Another field' } : r
    );
    expect(compareLocalPublication(detail, { rows: changed }).summary.differing).toBe(2);
    expect(f.document.rows).toEqual(f.master.rows);
    expect(() =>
      localPublicationMaster(f.snapshot, f.facilities, { ...f.schedule, revision: 3 }, f.people)
    ).toThrow(/changed/);
  });
  it('keeps the same reviewed document and operation on a lost write response; requires confirmation and checks the actual receipt', async () => {
    const f = fixture();
    let attempts = 0;
    const native = vi.fn(async (_, { request }) => {
      if (request.type === 'list') return { revision: 2, baselines: [f.index], hasMore: false };
      if (request.type === 'read') return f.detail;
      expect(request.type).toBe('record');
      if (++attempts === 1) throw Error('Reply was interrupted.');
      return {
        id: crypto.randomUUID(),
        revision: 3,
        version: 3,
        rowCount: 5,
        digest: request.document.digest,
      };
    });
    const client = createLocalPublicationClient('test-session', native);
    const reload = vi.fn();
    render(
      <DesktopPublicationBaselines
        snapshot={f.snapshot}
        profile={{ id: crypto.randomUUID() }}
        client={client}
        facilityClient={{ readFacilities: async () => f.facilities }}
        scheduleClient={{ readSchedule: async () => f.schedule }}
        peopleClient={{ readCoaches: async () => f.people }}
        onReload={reload}
      />
    );
    fireEvent.click(await screen.findByRole('button', { name: 'Compare v2 with this season' }));
    expect(await screen.findByText('The compared schedule fields match.')).toBeVisible();
    fireEvent.click(screen.getByRole('button', { name: 'Record a publication' }));
    fireEvent.change(screen.getByLabelText('Publication name'), {
      target: { value: 'Second edition' },
    });
    fireEvent.change(screen.getByLabelText('Where it was shared'), {
      target: { value: 'Club office' },
    });
    fireEvent.click(screen.getByRole('button', { name: 'Review publication' }));
    const save = await screen.findByRole('button', { name: 'Confirm publication' });
    expect(attempts).toBe(0);
    fireEvent.click(save);
    expect(await screen.findByRole('alert')).toHaveTextContent('interrupted');
    fireEvent.click(save);
    await vi.waitFor(() => expect(reload).toHaveBeenCalledWith(expect.stringContaining('v3')));
    const writes = native.mock.calls.filter(([, args]) => args.request.type === 'record');
    expect(writes).toHaveLength(2);
    expect(writes[0][1]).toEqual(writes[1][1]);
    expect(writes[0][1].request.document.rows).toEqual(f.master.rows);
  });
  it('refuses wrong-season, wrong selection and mismatched write receipts', async () => {
    const f = fixture();
    const invoke = vi
      .fn()
      .mockResolvedValueOnce({
        revision: 2,
        baselines: [{ ...f.index, seasonId: crypto.randomUUID() }],
        hasMore: false,
      })
      .mockResolvedValueOnce({ ...f.detail, id: crypto.randomUUID() })
      .mockResolvedValueOnce({
        id: f.index.id,
        revision: 3,
        version: 3,
        rowCount: 3,
        digest: f.document.digest,
      });
    const c = createLocalPublicationClient('value', invoke),
      scope = [f.scope.leagueId, f.scope.seasonId];
    await expect(c.list(...scope)).rejects.toThrow(/season/);
    await expect(c.read(...scope, f.index.id)).rejects.toThrow(/selection/);
    await expect(c.record(...scope, 2, crypto.randomUUID(), f.document)).rejects.toThrow(/receipt/);
  });
});
