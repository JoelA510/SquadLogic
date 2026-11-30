import {
  makePublicationSnapshot,
  serialisePublicationSnapshot,
} from '@squadlogic/core/publication/index.js';
import { randomUUID } from 'node:crypto';
import { expect } from '@playwright/test';

type Session = { token: string; anonKey: string };
type RecordImage = { lineage: string; content: Record<string, unknown> };
type Frame = { snapshotId: string; familyId: string; recordCount: number; revision: string };
type TeamRun = {
  id: string;
  created_by: string;
  parameters: { source: string; previousRunId?: string };
  results: { team_players: { team_id: string; player_id: string }[] };
};

export async function verifyReviewTransfer(
  url: string,
  source: Session,
  organization: string,
  firstPractice = false
) {
  const headers = (session: Session) => ({
    apikey: session.anonKey,
    Authorization: `Bearer ${session.token}`,
  });
  const rpc = async <T>(
    session: Session,
    name: string,
    data: Record<string, unknown>
  ): Promise<T> => {
    const response = await fetch(`${url}/rest/v1/rpc/${name}`, {
      method: 'POST',
      headers: { ...headers(session), 'Content-Type': 'application/json' },
      body: JSON.stringify(data),
    });
    expect(response.status, name).toBe(200);
    return response.json();
  };
  const snapshot = async (session: Session, org: string) => {
    const frame = await rpc<Frame>(session, 'desktop_begin_organization_snapshot', {
      p_organization_id: org,
    });
    const records: RecordImage[] = [];
    while (records.length < frame.recordCount) {
      const page = await rpc<{ records: RecordImage[] }>(
        session,
        'desktop_read_organization_snapshot',
        {
          p_organization_id: org,
          p_snapshot_id: frame.snapshotId,
          p_after: records.at(-1)?.lineage ?? null,
          p_limit: 17,
        }
      );
      expect(page.records.length).toBeGreaterThan(0);
      records.push(...page.records);
    }
    expect(records).toHaveLength(frame.recordCount);
    expect(new Set(records.map((row) => row.lineage)).size).toBe(frame.recordCount);
    return { frame, records };
  };
  const rows = async <T>(
    session: Session,
    org: string,
    table: string,
    select: string
  ): Promise<T[]> => {
    const endpoint = new URL(`/rest/v1/${table}`, url);
    endpoint.search = new URLSearchParams({ select, organization_id: `eq.${org}` }).toString();
    const response = await fetch(endpoint, { headers: headers(session) });
    expect(response.status, table).toBe(200);
    return response.json();
  };
  const teamReports = async (session: Session, org: string) =>
    (
      await rows<TeamRun>(session, org, 'scheduler_runs', 'id,parameters,results,created_by')
    ).filter((run) =>
      ['team_analysis_review', 'manual_roster_review'].includes(run.parameters?.source)
    );

  // Enumerate from the actual runs that the preceding Teams screens wrote.
  const sourceRuns = await teamReports(source, organization);
  expect(sourceRuns.some((run) => run.parameters.source === 'team_analysis_review')).toBe(true);
  if (!firstPractice) {
    expect(sourceRuns.some((run) => run.parameters.source === 'manual_roster_review')).toBe(true);
  }
  type Named = { id: string; name: string };
  const [sourceTeams, sourceFields] = await Promise.all(
    ['teams', 'fields'].map((table) => rows<Named>(source, organization, table, 'id,name'))
  );
  const team = sourceTeams[0],
    field = sourceFields[0];
  expect(team).toBeDefined();
  expect(field).toBeDefined();
  const comparisonKey = randomUUID();
  const { snapshot: publication } = makePublicationSnapshot({
    snapshotId: comparisonKey,
    label: 'Field and team comparison',
    channel: 'Club office',
    publishedAt: '2026-04-10T18:00:00',
    publishedBy: 'Committee',
    columns: ['Team ID', 'Field'],
    rows: [{ 'Team ID': team.id, Field: field.id }],
  });
  const document = serialisePublicationSnapshot(publication);
  await rpc(source, 'admin_publish_schedule_baseline', {
    p_organization_id: organization,
    p_document: document,
  });
  const original = await snapshot(source, organization);
  const password = randomUUID();
  const signup = await fetch(`${url}/auth/v1/signup`, {
    method: 'POST',
    headers: { apikey: source.anonKey, 'Content-Type': 'application/json' },
    body: JSON.stringify({
      email: `review-transfer-${randomUUID()}@example.test`,
      password,
      data: { password_length: password.length },
    }),
  });
  expect(signup.status, 'independent receiving account').toBe(200);
  const account = await signup.json();
  expect(typeof account.access_token).toBe('string');
  const receiver = { anonKey: source.anonKey, token: account.access_token };
  const destination = await rpc<string>(receiver, 'desktop_create_transfer_destination', {
    p_operation_id: randomUUID(),
    p_name: 'Receiving league',
    p_slug: `review-copy-${randomUUID()}`,
    p_timezone: 'UTC',
  });
  const empty = await snapshot(receiver, destination);
  const operation = randomUUID();
  const review = await rpc<{
    previewId: string;
    changes: { blockedReason: string | null; action: string }[];
  }>(receiver, 'desktop_preview_organization_changes', {
    p_organization_id: destination,
    p_operation_id: operation,
    p_family_id: original.frame.familyId,
    p_base_revision: empty.frame.revision,
    p_changes: original.records.map((row) => ({
      lineage: row.lineage,
      base: null,
      incoming: row.content,
    })),
  });
  expect(review.changes).toHaveLength(original.records.length);
  expect(
    review.changes.filter((row) => row.blockedReason !== null || row.action !== 'add')
  ).toEqual([]);
  const receipt = await rpc<{ applied: number; kept: number }>(
    receiver,
    'desktop_apply_organization_changes',
    {
      p_organization_id: destination,
      p_preview_id: review.previewId,
      p_operation_id: operation,
      p_overrides: [],
    }
  );
  expect(receipt.applied).toBe(original.records.length);
  expect(receipt.kept).toBe(0);
  const reopened = await snapshot(receiver, destination);
  expect(reopened.records.map(({ lineage, content }) => ({ lineage, content }))).toEqual(
    original.records.map(({ lineage, content }) => ({ lineage, content }))
  );

  const published = (
    await rows<{ id: string; snapshot_id: string; digest: string }>(
      receiver,
      destination,
      'publication_baselines',
      'id,snapshot_id,digest'
    )
  ).find((row) => row.snapshot_id === comparisonKey);
  expect(published?.digest).toBe(document.digest);
  const aliases = await rpc<{ teamIds: Record<string, string>; fieldIds: Record<string, string> }>(
    receiver,
    'desktop_publication_comparison_ids',
    { p_organization_id: destination, p_baseline_id: published?.id }
  );
  for (const [table, originalRow, local] of [
    ['teams', team, aliases.teamIds[team.id]],
    ['fields', field, aliases.fieldIds[field.id]],
  ] as const) {
    expect(local).not.toBe(originalRow.id);
    expect(await rows<Named>(receiver, destination, table, 'id,name')).toContainEqual({
      id: local,
      name: originalRow.name,
    });
  }
  const received = await teamReports(receiver, destination);
  expect(received.map((run) => run.parameters.source).sort()).toEqual(
    sourceRuns.map((run) => run.parameters.source).sort()
  );
  const ids = async (table: string) =>
    new Set((await rows<{ id: string }>(receiver, destination, table, 'id')).map((row) => row.id));
  const [teams, players] = await Promise.all([ids('teams'), ids('players')]);
  if (firstPractice) {
    type PracticeRun = {
      run_type: string;
      started_at: string;
      completed_at: string;
      metrics: { seedScore?: number };
      results: {
        optimization?: unknown;
        edgeEvaluation?: { slotUtilization: { slotId: string }[] };
      };
    };
    const practice = async (session: Session, org: string) =>
      (
        await rows<PracticeRun>(
          session,
          org,
          'scheduler_runs',
          'run_type,started_at,completed_at,metrics,results'
        )
      ).filter((run) => run.run_type === 'practice' && typeof run.metrics?.seedScore === 'number');
    const originals = await practice(source, organization);
    const copies = await practice(receiver, destination);
    expect(originals.length).toBeGreaterThan(0);
    expect(copies).toHaveLength(originals.length);
    const destinationSlots = await ids('practice_slots');
    const sourceSlots = new Set(
      (await rows<{ id: string }>(source, organization, 'practice_slots', 'id')).map((s) => s.id)
    );
    for (const copy of copies) {
      expect(originals.map((r) => [r.started_at, r.completed_at, r.metrics])).toContainEqual([
        copy.started_at,
        copy.completed_at,
        copy.metrics,
      ]);
      expect(copy.results.optimization).toEqual(copy.metrics);
      const slots = copy.results.edgeEvaluation?.slotUtilization ?? [];
      expect(slots.length).toBeGreaterThan(0);
      for (const slot of slots) {
        expect(sourceSlots.has(slot.slotId)).toBe(false);
        expect(destinationSlots.has(slot.slotId)).toBe(true);
      }
    }
  }
  const originalIds = new Set(sourceRuns.map((run) => run.id));
  const receivedIds = new Set(received.map((run) => run.id));
  for (const run of received) {
    expect(originalIds.has(run.id)).toBe(false);
    expect(run.created_by).toBe(account.user.id);
    expect(run.results.team_players.length).toBeGreaterThan(0);
    for (const assignment of run.results.team_players) {
      expect(teams.has(assignment.team_id)).toBe(true);
      expect(players.has(assignment.player_id)).toBe(true);
    }
    if (run.parameters.source === 'manual_roster_review') {
      expect(receivedIds.has(run.parameters.previousRunId ?? '')).toBe(true);
    }
  }
}
