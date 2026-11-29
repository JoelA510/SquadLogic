import { useEffect, useRef, useState } from 'react';
import { z } from 'zod';
import { supabase } from '../../lib/supabaseClient.js';
import Button from '../ui/Button.jsx';
import LeagueRestoreReview from './LeagueRestoreReview.jsx';

const counter = z.string().regex(/^[1-9][0-9]*$/);
const version = z.object({
  revision: counter,
  kind: z.string().min(1),
  recordId: z.uuid(),
  relatedId: z.uuid().nullable(),
  before: z.record(z.string(), z.json()).nullable(),
  after: z.record(z.string(), z.json()).nullable(),
  beforeLabels: z.record(z.string(), z.string()).optional(),
  afterLabels: z.record(z.string(), z.string()).optional(),
  actorId: z.uuid().nullable(),
  actorName: z.string().nullable(),
  changedAt: z.iso.datetime({ offset: true }),
  source: z.enum(['server', 'restore', 'sync', 'import']).optional(),
  sourceRevision: counter.nullish(),
});
const result = z.object({ versions: z.array(version), nextBeforeRevision: counter.nullable() });
const kindNames = {
  game: 'Game',
  score: 'Score',
  team: 'Team',
  membership: 'Roster membership',
  practice: 'Practice',
  practiceException: 'Dated practice exception',
  unplaced: 'Time TBD',
};

function display(value) {
  if (value === null || value === undefined) return 'Empty';
  if (Array.isArray(value)) return value.map(display).join(', ') || 'Empty';
  if (typeof value === 'boolean') return value ? 'Yes' : 'No';
  return typeof value === 'object' ? JSON.stringify(value) : String(value);
}

function VersionList({ entries, onReview }) {
  return (
    <ol className="space-y-3">
      {entries.map((row) => {
        const fields = [
          ...new Set([...Object.keys(row.before ?? {}), ...Object.keys(row.after ?? {})]),
        ].filter((k) => JSON.stringify(row.before?.[k]) !== JSON.stringify(row.after?.[k]));
        return (
          <li key={row.revision}>
            <strong>
              {kindNames[row.kind] ?? row.kind}{' '}
              {row.before === null ? 'added' : row.after === null ? 'removed' : 'updated'}
            </strong>
            <p>
              {new Date(row.changedAt).toLocaleString()} ·{' '}
              {row.actorName || row.actorId || 'System or unrecorded actor'} · revision{' '}
              {row.revision}
              {row.source === 'restore' &&
                row.sourceRevision &&
                ' · restored from revision ' + row.sourceRevision}
            </p>
            <ul>
              {fields.map((key) => (
                <li key={key}>
                  {key.replace(/_id$/, '').replaceAll('_', ' ')} ·{' '}
                  {row.beforeLabels?.[key] ?? display(row.before?.[key])} →{' '}
                  {row.afterLabels?.[key] ?? display(row.after?.[key])}
                </li>
              ))}
            </ul>
            {['game', 'score', 'team', 'membership'].includes(row.kind) && (
              <div className="flex flex-wrap gap-2">
                {['before', 'after'].map((side) => (
                  <Button
                    key={side}
                    variant="ghost"
                    size="sm"
                    onClick={() => onReview({ row, side })}
                  >
                    Review {side} revision {row.revision}
                  </Button>
                ))}
              </div>
            )}
          </li>
        );
      })}
    </ol>
  );
}

export default function LeagueVersionHistory(props) {
  return (
    <RecordVersions
      key={[props.organizationId, props.subject, props.recordId].join('/')}
      {...props}
    />
  );
}
function RecordVersions({
  organizationId,
  subject,
  recordId,
  label,
  client = supabase,
  initiallyOpen = false,
  onRestored = undefined,
}) {
  const [restoring, setRestoring] = useState(null);
  const [notice, setNotice] = useState('');
  const [open, setOpen] = useState(initiallyOpen);
  const [entries, setEntries] = useState([]);
  const [next, setNext] = useState(null);
  const [request, setRequest] = useState({ cursor: null, attempt: 0 });
  const [state, setState] = useState(initiallyOpen ? 'loading' : 'idle');
  const [error, setError] = useState('');
  const list = useRef([]);
  useEffect(() => {
    if (!open) return;
    let live = true;
    async function read() {
      const { data, error } = await client.rpc('list_league_record_versions', {
        p_organization_id: organizationId,
        p_subject: subject,
        p_record_id: recordId,
        p_before_revision: request.cursor,
        p_limit: 25,
      });
      if (error) {
        if (['PGRST202', '42883'].includes(error.code)) {
          if (live) setState('unavailable');
          return;
        }
        throw new Error(error.message || 'Could not read record history.');
      }
      const parsed = result.safeParse(data);
      if (!parsed.success)
        throw new Error(
          'The server returned unreadable record history. Retry the history request.'
        );
      const page = parsed.data;
      const prev = request.cursor ? list.current : [];
      const last = prev.at(-1)?.revision;
      if (
        (request.cursor && last !== request.cursor) ||
        page.versions.some((row, index) =>
          index > 0
            ? BigInt(row.revision) >= BigInt(page.versions[index - 1].revision)
            : request.cursor && BigInt(row.revision) >= BigInt(request.cursor)
        ) ||
        (page.nextBeforeRevision !== null &&
          page.versions.at(-1)?.revision !== page.nextBeforeRevision)
      )
        throw new Error('The record history page did not follow the selected revision.');
      if (live) {
        list.current = prev.concat(page.versions);
        setEntries(list.current);
        setNext(page.nextBeforeRevision);
        setState('ready');
      }
    }
    read().catch((cause) => {
      if (live) {
        setState('error');
        setError(cause.message || 'Could not read record history.');
      }
    });
    return () => {
      live = false;
    };
  }, [client, open, organizationId, subject, recordId, request]);
  return (
    <section className="space-y-2">
      <Button
        variant="secondary"
        size="sm"
        aria-expanded={open}
        onClick={() => {
          list.current = [];
          setEntries([]);
          setNext(null);
          setState(open ? 'idle' : 'loading');
          setError('');
          setRequest({ cursor: null, attempt: 0 });
          setOpen(!open);
        }}
      >
        {open ? 'Hide ' + label : 'View ' + label}
      </Button>
      {open && (
        <>
          {state === 'loading' && <p role="status">Reading recorded changes…</p>}
          {state === 'unavailable' && <p>This deployment is awaiting the record history update.</p>}
          {state === 'error' && (
            <>
              <p role="alert">{error}</p>
              <Button
                variant="secondary"
                onClick={() => {
                  setState('loading');
                  setError('');
                  setRequest((v) => ({ ...v, attempt: v.attempt + 1 }));
                }}
              >
                Retry history
              </Button>
            </>
          )}
          {notice && <p role="status">{notice}</p>}
          {entries.length > 0 && <VersionList entries={entries} onReview={setRestoring} />}
          {restoring && (
            <LeagueRestoreReview
              {...restoring}
              client={client}
              organizationId={organizationId}
              onClose={() => setRestoring(null)}
              onRestored={(result) => {
                setRestoring(null);
                setNotice('Restored in revision ' + result.revision + '.');
                list.current = [];
                setEntries([]);
                setNext(null);
                setError('');
                setState('loading');
                setRequest((v) => ({ cursor: null, attempt: v.attempt + 1 }));
                onRestored?.();
              }}
            />
          )}
          {state === 'ready' && !entries.length && (
            <p>No changes have been recorded since this deployment enabled version history.</p>
          )}
          {state === 'ready' && next && (
            <Button
              variant="secondary"
              onClick={() => {
                setState('loading');
                setRequest({ cursor: next, attempt: 0 });
              }}
            >
              Show earlier versions
            </Button>
          )}
        </>
      )}
    </section>
  );
}
