import { z } from 'zod';
import {
  baselineDriftSummary,
  baselineParitySoundness,
  checkBaselineParity,
  makePublicationSnapshot,
  readPublicationSnapshot,
  serialisePublicationSnapshot,
} from '@squadlogic/core/publication/index.js';
import { invokeDesktop } from './desktopNative.js';

const id = z.uuid();
const digest = z.string().regex(/^[a-f0-9]{16}$/);
const version = z.number().int().positive();
const revision = z.number().int().nonnegative();
const origin = z.enum(['local', 'archive']);
const row = z.object({
  id,
  version,
  sourceVersion: version,
  source: origin,
  seasonId: id.nullable(),
  label: z.string().min(1),
  channel: z.string().min(1),
  publishedAt: z.string().min(1),
  rowCount: version,
  digest,
});
const index = z.object({ revision, baselines: z.array(row).max(25), hasMore: z.boolean() });
const references = z
  .record(id, id)
  .refine((values) => new Set(Object.values(values)).size === Object.keys(values).length);
const details = z.object({
  id,
  revision,
  version,
  sourceVersion: version,
  source: origin,
  document: z.record(z.string(), z.unknown()),
  teamIdMap: references,
  fieldIdMap: references.default({}),
  recordedBy: id.nullable(),
  recordedAt: z.iso.datetime({ offset: true }),
});
const receipt = z.object({ id, revision, version, digest, rowCount: version });

export function createLocalPublicationClient(session, invoke = invokeDesktop) {
  const action = (request) => invoke('local_publication_baseline', { session, request });
  return {
    async list(leagueId, seasonId, offset = 0) {
      const result = index.parse(await action({ type: 'list', leagueId, seasonId, offset }));
      if (
        result.baselines.some((item) => item.seasonId !== null && item.seasonId !== seasonId) ||
        (result.hasMore && result.baselines.length !== 25)
      )
        throw Error('The publication list did not match this season.');
      return result;
    },
    async read(leagueId, seasonId, selectedId) {
      const item = details.parse(
        await action({ type: 'read', leagueId, seasonId, id: selectedId })
      );
      if (item.id !== selectedId)
        throw Error('The saved publication did not match your selection.');
      return item;
    },
    async record(leagueId, seasonId, expectedRevision, operationId, document) {
      const result = receipt.parse(
        await action({
          type: 'record',
          leagueId,
          seasonId,
          expectedRevision,
          operationId,
          document,
        })
      );
      if (
        result.revision !== expectedRevision + 1 ||
        result.digest !== document.digest ||
        result.rowCount !== document.rows.length
      )
        throw Error(
          'The publication receipt did not match the reviewed schedule. Reopen the publication list.'
        );
      return result;
    },
  };
}

const datedPracticeCoverage = 'Includes every dated practice occurrence.';

export function prepareLocalPublication(master, metadata) {
  const { snapshot } = makePublicationSnapshot({
    ...metadata,
    notes: metadata.notes ?? datedPracticeCoverage,
    columns: master.headers,
    rows: master.rows,
  });
  return serialisePublicationSnapshot(snapshot);
}

export function compareLocalPublication(item, master) {
  const read = readPublicationSnapshot(item.document);
  const reverse = (map) => new Map(Object.entries(map).map(([before, after]) => [after, before]));
  const teams = reverse(item.teamIdMap);
  const fields = reverse(item.fieldIdMap);
  // Compare a newly rekeyed copy using the identifiers in its original publication. The
  // stored document and its digest are byte-for-byte the artifact the source recorded.
  const currentRows = master.rows.map((row) => ({
    ...row,
    'Team ID': teams.get(row['Team ID']) ?? row['Team ID'],
    Field: fields.get(row.Field) ?? row.Field,
  }));
  const gamesOnly =
    item.document.notes !== datedPracticeCoverage &&
    [...read.snapshot.rows, ...currentRows].some((row) => row['Event Type'] === 'Practice');
  const relevant = (rows) =>
    gamesOnly ? rows.filter((row) => row['Event Type'] !== 'Practice') : rows;
  const parity = checkBaselineParity({
    snapshot: { ...read.snapshot, rows: relevant(read.snapshot.rows) },
    currentRows: relevant(currentRows),
  });
  return {
    gamesOnly,
    summary: baselineDriftSummary(parity),
    soundness: baselineParitySoundness(parity, read.findings),
    rows: parity.buckets.differing,
    findings: [...read.findings, ...parity.findings].filter((f) => f.severity === 'compromise'),
  };
}
