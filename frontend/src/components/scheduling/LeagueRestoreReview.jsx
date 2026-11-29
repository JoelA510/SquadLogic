import { useEffect, useRef, useState } from 'react';
import { z } from 'zod';
import Modal from '../ui/Modal.jsx';
import Button from '../ui/Button.jsx';

const revision = z.string().regex(/^[1-9][0-9]*$/);
const fields = z.record(z.string(), z.json()).nullable();
const preview = z.object({
  kind: z.string(),
  recordId: z.uuid(),
  relatedId: z.uuid().nullable(),
  sourceRevision: revision,
  baseRevision: revision,
  before: fields,
  proposed: fields,
  beforeLabels: z.record(z.string(), z.string()).optional(),
  proposedLabels: z.record(z.string(), z.string()).optional(),
  changed: z.boolean(),
  blockedReason: z.string().nullable(),
});
const receipt = z.object({
  recordId: z.uuid(),
  operationId: z.uuid(),
  revision,
  sourceRevision: revision,
});
function describe(value) {
  return value == null
    ? 'Empty'
    : typeof value === 'object'
      ? JSON.stringify(value)
      : String(value);
}
export default function LeagueRestoreReview({
  organizationId,
  row,
  side,
  client,
  onClose,
  onRestored,
}) {
  const [review, setReview] = useState(null),
    [error, setError] = useState(''),
    [checked, setChecked] = useState(false),
    [attempt, setAttempt] = useState(0),
    [busy, setBusy] = useState(false);
  const op = useRef(crypto.randomUUID()),
    active = useRef(false),
    mounted = useRef(true);
  const args = { p_organization_id: organizationId, p_source_revision: row.revision, p_side: side };
  useEffect(() => {
    mounted.current = true;
    return () => {
      mounted.current = false;
    };
  }, []);
  useEffect(() => {
    let current = true;
    async function read() {
      const { data, error } = await client.rpc('preview_league_record_restore', {
        p_organization_id: organizationId,
        p_source_revision: row.revision,
        p_side: side,
      });
      if (error)
        throw Error(
          ['42883', 'PGRST202'].includes(error.code)
            ? 'This deployment is awaiting the restore update.'
            : error.message || 'Could not preview the restore.'
        );
      const result = preview.safeParse(data);
      if (
        !result.success ||
        result.data.kind !== row.kind ||
        result.data.recordId !== row.recordId ||
        result.data.relatedId !== row.relatedId ||
        result.data.sourceRevision !== row.revision
      )
        throw Error('The restore preview did not match the selected change.');
      if (current) setReview(result.data);
    }
    read().catch((cause) => {
      if (current) setError(cause.message || 'Could not preview the restore.');
    });
    return () => {
      current = false;
    };
  }, [organizationId, row.kind, row.recordId, row.relatedId, row.revision, side, client, attempt]);
  function refresh() {
    setReview(null);
    setError('');
    setChecked(false);
    op.current = crypto.randomUUID();
    setAttempt((n) => n + 1);
  }
  async function apply() {
    if (!checked || active.current || !review?.changed || review.blockedReason) return;
    active.current = true;
    setBusy(true);
    setError('');
    try {
      const { data, error } = await client.rpc('apply_league_record_restore', {
        ...args,
        p_expected_revision: review.baseRevision,
        p_operation_id: op.current,
      });
      if (!mounted.current) return;
      if (error) {
        if (error.code === '40001') {
          setReview(null);
          setChecked(false);
        }
        throw Error(error.message || 'The restore could not be confirmed.');
      }
      const parsed = receipt.safeParse(data);
      if (
        !parsed.success ||
        parsed.data.recordId !== row.recordId ||
        parsed.data.operationId !== op.current ||
        parsed.data.sourceRevision !== row.revision ||
        BigInt(parsed.data.revision) <= BigInt(review.baseRevision)
      )
        throw Error(
          'The restore receipt did not match the selected record. Recheck the history before retrying.'
        );
      onRestored(parsed.data);
    } catch (cause) {
      if (mounted.current) setError(cause.message || 'The restore could not be confirmed.');
    } finally {
      active.current = false;
      if (mounted.current) setBusy(false);
    }
  }
  const changedKeys = review
    ? [
        ...new Set([...Object.keys(review.before ?? {}), ...Object.keys(review.proposed ?? {})]),
      ].filter((k) => JSON.stringify(review.before?.[k]) !== JSON.stringify(review.proposed?.[k]))
    : [];
  return (
    <Modal
      open
      title="Review version restore"
      onClose={() => {
        if (!busy) onClose();
      }}
    >
      <p>
        Selected values {side} revision {row.revision} ·{' '}
        {row.actorName || row.actorId || 'Unrecorded actor'}
      </p>
      {error && (
        <>
          <p role="alert">{error}</p>
          <Button variant="secondary" disabled={busy} onClick={refresh}>
            Refresh restore preview
          </Button>
        </>
      )}
      {!review && !error && <p role="status">Reading the current record…</p>}
      {review && (
        <>
          {review.blockedReason ? (
            <p role="alert">{review.blockedReason}</p>
          ) : !review.changed ? (
            <p>The current record already matches this version.</p>
          ) : (
            <>
              <ul>
                {changedKeys.map((k) => (
                  <li key={k}>
                    {k.replace(/_id$/, '').replaceAll('_', ' ')} ·{' '}
                    {review.beforeLabels?.[k] ?? describe(review.before?.[k])} →{' '}
                    {review.proposedLabels?.[k] ?? describe(review.proposed?.[k])}
                  </li>
                ))}
              </ul>
              <label>
                <input
                  type="checkbox"
                  checked={checked}
                  disabled={busy}
                  onChange={(e) => setChecked(e.target.checked)}
                />
                Replace these current values and record my restore in organization history
              </label>
              <Button variant="danger" disabled={busy || !checked} onClick={() => void apply()}>
                Confirm restore
              </Button>
            </>
          )}
        </>
      )}
      <Button variant="secondary" disabled={busy} onClick={onClose}>
        Close restore review
      </Button>
    </Modal>
  );
}
