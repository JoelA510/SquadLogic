import { randomUUID } from 'node:crypto';
import { describe, expect, it, vi } from 'vitest';
import {
  buildManualRosterSnapshot,
  buildTeamReviewSnapshot,
} from '../frontend/src/utils/teamReviewPersistence.js';
import { readTeamReviewReceipt } from '../frontend/src/utils/teamReviewReceipt.js';

function review() {
  const organizationId = randomUUID();
  const seasonSettingsId = randomUUID();
  const divisionId = randomUUID();
  const userId = randomUUID();
  const snapshot = buildTeamReviewSnapshot({
    generatedResult: {
      teamsByDivision: {
        U10: [{ id: 'a', name: 'Comets', players: [{ id: randomUUID(), name: 'Player A' }] }],
      },
    },
    divisionKey: 'U10',
    divisionId,
    organizationId,
    seasonSettingsId,
    selectedProgramId: 'U10',
    userId,
    divisionConfig: { maxRosterSize: 12 },
    idFactory: randomUUID,
    runId: randomUUID(),
  });
  const stored = (s) =>
    JSON.parse(
      JSON.stringify({
        id: s.lastRunId,
        organization_id: organizationId,
        season_settings_id: seasonSettingsId,
        run_type: 'team',
        status: 'completed',
        parameters: s.runMetadata.parameters,
        metrics: s.runMetadata.metrics,
        results: s.runMetadata.results,
      })
    );
  return {
    snapshot,
    saved: stored(snapshot),
    stored,
    organizationId,
    seasonSettingsId,
    divisionId,
    userId,
  };
}

function query(data, error = null) {
  const client = {
    from: vi.fn(),
    select: vi.fn(),
    eq: vi.fn(),
    or: vi.fn(),
    maybeSingle: vi.fn().mockResolvedValue({ data, error }),
  };
  for (const fn of [client.from, client.select, client.eq, client.or]) fn.mockReturnValue(client);
  return client;
}

describe('the receipt of a restored roster review', () => {
  it('reads the exact organization, season and team run and recognizes its generated rows', async () => {
    const { snapshot, saved, organizationId, seasonSettingsId } = review();
    const client = query(saved);
    expect(await readTeamReviewReceipt(client, snapshot, organizationId, seasonSettingsId)).toBe(
      'saved'
    );
    expect(client.from).toHaveBeenCalledWith('scheduler_runs');
    expect(client.eq.mock.calls).toEqual([
      ['organization_id', organizationId],
      ['run_type', 'team'],
      ['id', snapshot.lastRunId],
    ]);
    expect(client.or).toHaveBeenCalledWith(
      `season_settings_id.eq.${seasonSettingsId},season_id.eq.${seasonSettingsId}`
    );
  });

  it('recognizes a saved manual roster with its database-shaped team rows', async () => {
    const { snapshot, stored, organizationId, seasonSettingsId, divisionId, userId } = review();
    const team = snapshot.runMetadata.results.teams[0];
    const manual = buildManualRosterSnapshot({
      baseSnapshot: snapshot,
      teams: [team],
      organizationId,
      seasonSettingsId,
      userId,
      divisionRows: [{ id: divisionId, name: 'U10' }],
    });
    expect(
      await readTeamReviewReceipt(query(stored(manual)), manual, organizationId, seasonSettingsId)
    ).toBe('saved');
  });

  it.each([
    ['notes', 'Reviewed roster'],
    ['assistant_coach_ids', [randomUUID()]],
  ])('preserves a manual draft that removed the saved %s', async (field, value) => {
    const { snapshot, stored, organizationId, seasonSettingsId, divisionId, userId } = review();
    snapshot.payload.teamRows[0][field] = value;
    const manual = buildManualRosterSnapshot({
      baseSnapshot: snapshot,
      teams: snapshot.runMetadata.results.teams,
      organizationId,
      seasonSettingsId,
      userId,
      divisionRows: [{ id: divisionId, name: 'U10' }],
    });
    const saved = stored(manual);
    const draft = JSON.parse(JSON.stringify(manual));
    delete draft.payload.teamRows[0][field];
    expect(
      await readTeamReviewReceipt(query(saved), manual, organizationId, seasonSettingsId)
    ).toBe('saved');
    expect(await readTeamReviewReceipt(query(saved), draft, organizationId, seasonSettingsId)).toBe(
      'different'
    );
  });

  it.each([
    [
      'team name',
      (draft) => {
        draft.payload.teamRows[0].name = 'A newer name';
      },
    ],
    [
      'missing team name',
      (draft) => {
        delete draft.payload.teamRows[0].name;
      },
    ],
    [
      'missing division',
      (draft) => {
        delete draft.payload.teamRows[0].division_id;
      },
    ],
    [
      'run status',
      (draft) => {
        draft.runMetadata.status = 'running';
      },
    ],
    [
      'team UUID',
      (draft) => {
        draft.payload.teamRows[0].id = randomUUID();
      },
    ],
    [
      'membership',
      (draft) => {
        draft.payload.teamPlayerRows = [];
      },
    ],
    [
      'generation input',
      (draft) => {
        draft.runMetadata.parameters.selectedProgramId = 'U12';
      },
    ],
    [
      'local override',
      (draft) => {
        draft.manualOverrides = [{ status: 'pending' }];
      },
    ],
    [
      'new team field',
      (draft) => {
        draft.payload.teamRows[0].notes = 'Unsubmitted change';
      },
    ],
  ])('preserves the draft when the same run ID differs by %s', async (_label, change) => {
    const { snapshot, saved, organizationId, seasonSettingsId } = review();
    change(snapshot);
    expect(
      await readTeamReviewReceipt(query(saved), snapshot, organizationId, seasonSettingsId)
    ).toBe('different');
  });

  it('separates an absent run, a refused read and the wrong season', async () => {
    const { snapshot, saved, organizationId, seasonSettingsId } = review();
    expect(
      await readTeamReviewReceipt(query(null), snapshot, organizationId, seasonSettingsId)
    ).toBe('unsaved');
    await expect(
      readTeamReviewReceipt(
        query(null, { message: 'Read refused' }),
        snapshot,
        organizationId,
        seasonSettingsId
      )
    ).rejects.toThrow('Read refused');
    await expect(
      readTeamReviewReceipt(
        query({ ...saved, season_settings_id: randomUUID() }),
        snapshot,
        organizationId,
        seasonSettingsId
      )
    ).rejects.toThrow('organization and season');
    const client = query(saved);
    await expect(
      readTeamReviewReceipt(client, snapshot, randomUUID(), seasonSettingsId)
    ).rejects.toThrow('selected organization and season');
    expect(client.from).not.toHaveBeenCalled();
  });
});
