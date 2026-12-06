import { useEffect, useRef, useState } from 'react';
import Button from '../ui/Button.jsx';
import { useDesktopAction } from './useDesktopAction.js';

export const operationNames = {
  scheduler: 'Scheduler run',
  registrations: 'Player registrations',
  coaches: 'Coach import',
  fields: 'Field import',
  fieldAvailability: 'Field availability import',
  games: 'Game schedule import',
  practices: 'Practice schedule import',
  evaluation: 'Evaluation',
  export: 'Report export',
};
export const statusNames = {
  completed: 'Completed',
  completedWithWarnings: 'Completed with warnings',
  needsFix: 'Needs correction',
  failed: 'Failed',
  canceled: 'Canceled',
  rolledBack: 'Rolled back',
  partiallyRolledBack: 'Partially rolled back',
};
const reasons = {
  assignedCoach: 'The coach is assigned to a team.',
  changedRecord: 'The record has changed since import.',
  missingRecord: 'The record is no longer available.',
  historicRule: 'A retained practice rule refers to this coach.',
  changedAssignment: 'Current staffing would conflict with the previous settings.',
  missingChild: 'A required player is no longer in this season.',
  bookedSlot: 'This slot has a booking.',
  relatedRecords: 'Other records depend on this item.',
};
function originLabel(source, recordedHere) {
  if (recordedHere) return 'Recorded in this workspace';
  return source === 'hosted'
    ? 'Received from the hosted service'
    : 'Received from another workspace';
}
function showDate(value) {
  return value ? new Date(value).toLocaleString() : 'Time unrecorded';
}
function Counts({ data }) {
  const shown = Object.entries(data).filter(([, v]) => v !== null && v !== undefined);
  return shown.length ? (
    <ul aria-label="Recorded counts">
      {shown.map(([k, v]) => (
        <li key={k}>
          {(k.charAt(0).toUpperCase() + k.slice(1)).replaceAll('_', ' ')} · {v}
        </li>
      ))}
    </ul>
  ) : (
    <p>Row counts unrecorded.</p>
  );
}
const evaluationMeasures = {
  optimization_best_score: 'Best schedule score',
  optimization_seed_score: 'Starting schedule score',
  execution_latency: 'Execution time (ms)',
  combined_fairness_index: 'Combined fairness index',
  practice_coverage: 'Practice coverage (%)',
};
function Outcome({ outcome }) {
  if (outcome.kind === 'hostedEvaluation')
    return (
      <section aria-label="Scheduling evaluation">
        <p>
          {outcome.scope ? `Scheduling evaluation (${outcome.scope})` : 'Scheduling evaluation'}
        </p>
        {outcome.startedAt && (
          <p>
            Started{' '}
            <time dateTime={outcome.startedAt}>{new Date(outcome.startedAt).toLocaleString()}</time>
          </p>
        )}
        {outcome.executionMs !== null && <p>Run time {outcome.executionMs} ms</p>}
        <ul aria-label="Recorded measurements">
          {outcome.metrics.map((measure) => (
            <li key={measure.id}>
              {evaluationMeasures[measure.key]} · {measure.value ?? 'Value unavailable'}
              {measure.thresholds?.min !== undefined && ` · Minimum ${measure.thresholds.min}`}
              {measure.thresholds?.target !== undefined && ` · Target ${measure.thresholds.target}`}
              {measure.thresholds?.max !== undefined && ` · Maximum ${measure.thresholds.max}`}
            </li>
          ))}
        </ul>
      </section>
    );
  if (outcome.kind === 'import' && outcome.registrationReview) {
    const review = outcome.registrationReview;
    return (
      <section aria-label="Registration import review">
        {review.finalize && (
          <>
            <h3>Registration results</h3>
            <Counts data={review.finalize} />
          </>
        )}
        {review.buddyPairs && (
          <>
            <h3>Buddy request results</h3>
            <Counts data={review.buddyPairs} />
          </>
        )}
        {review.usesSeasonAgeRule && review.ageRuleRevision !== null && (
          <p>Season age rule revision {review.ageRuleRevision}</p>
        )}
      </section>
    );
  }
  if (outcome.kind === 'schedulerRun')
    return (
      <section aria-label="Recorded scheduler result">
        <p>
          {outcome.scope === 'team'
            ? 'Team generation'
            : outcome.scope === 'game'
              ? 'Game scheduling'
              : 'Practice scheduling'}{' '}
          · {outcome.method}
        </p>
        {outcome.summary.totalAssignments !== null && (
          <p>{outcome.summary.totalAssignments} assignments recorded.</p>
        )}
        {outcome.parameters.importJobId && <p>Source import {outcome.parameters.importJobId}</p>}
        {outcome.gameReview && (
          <>
            <p>
              Games {outcome.gameReview.summary.totalGames} · Unscheduled matchups{' '}
              {outcome.gameReview.summary.unscheduledMatchups} · Teams with byes{' '}
              {outcome.gameReview.summary.teamsWithByes}
            </p>
            {outcome.gameReview.warnings?.length > 0 && (
              <ul aria-label="Saved game warnings">
                {outcome.gameReview.warnings.map((warning, index) => (
                  <li key={warning.type + index}>{warning.message}</li>
                ))}
              </ul>
            )}
          </>
        )}
        {(outcome.terminationReason || outcome.gameReview?.metricTerminationReason) && (
          <p>
            Stopped because{' '}
            {outcome.terminationReason || outcome.gameReview.metricTerminationReason}
          </p>
        )}
        {!!Object.keys(outcome.metrics).length && <Counts data={outcome.metrics} />}
        {!!outcome.warnings.length && (
          <ul aria-label="Scheduler warnings">
            {outcome.warnings.map((w, i) => (
              <li key={w.code + i}>
                {w.code} · {w.count}
              </li>
            ))}
          </ul>
        )}
        {!!outcome.notJudged.length && (
          <p>Checks omitted by this run · {outcome.notJudged.join(', ')}</p>
        )}
      </section>
    );
  if (outcome.kind === 'export')
    return (
      <p>
        {outcome.reportKind} · {outcome.fileName || 'File name unrecorded'}
        {outcome.byteLength !== null && ' · ' + outcome.byteLength + ' bytes'}
        {outcome.sha256 && ' · SHA-256 ' + outcome.sha256}
      </p>
    );
  if (outcome.kind === 'evaluation')
    return (
      <ul aria-label="Evaluation results">
        {outcome.metrics.map((m) => (
          <li key={m.key}>
            {m.key} · {m.value}
          </li>
        ))}
        {outcome.findings.map((f) => (
          <li key={f.code}>
            {f.code} · {f.severity} · {f.count}
          </li>
        ))}
      </ul>
    );
  if (outcome.kind === 'rollback') return <p>Rollback of operation {outcome.jobId}</p>;
  return null;
}
function History({ league, client, onSaved, profile }) {
  const [offset, setOffset] = useState(0);
  const [attempt, setAttempt] = useState(0);
  const [loaded, setPage] = useState(null);
  const pageKey = [offset, attempt].join('/');
  const page = loaded?.key === pageKey ? loaded : null;
  const mounted = useRef(true);
  useEffect(() => {
    mounted.current = true;
    return () => {
      mounted.current = false;
    };
  }, []);
  const [selected, setSelected] = useState(null);
  const [review, setReview] = useState(null);
  const [status, setStatus] = useState('');
  const heading = useRef(null);
  const selectionButton = useRef(null);
  const action = useDesktopAction();
  useEffect(() => {
    let active = true;
    client
      .list(league.id, league.seasonId, offset)
      .then((v) => {
        if (active) setPage({ key: pageKey, value: v });
      })
      .catch((err) => {
        if (active)
          setPage({ key: pageKey, error: err?.message || 'Could not read the operation history.' });
      });
    return () => {
      active = false;
    };
  }, [client, league.id, league.seasonId, league.revision, offset, pageKey]);
  useEffect(() => {
    if (selected) heading.current?.focus();
  }, [selected]);
  function dismiss() {
    setSelected(null);
    setReview(null);
    action.clearError();
    selectionButton.current?.focus();
  }
  function open(row, button) {
    selectionButton.current = button;
    setSelected(null);
    setReview(null);
    void action.run(async () => {
      const response = await client.read(league.id, league.seasonId, row.id);
      if (response.revision !== page.value.revision)
        throw Error('The league changed. Reload the history.');
      setSelected(response);
    });
  }
  function prepare() {
    void action.run(async () => {
      const p = await client.preview(league.id, league.seasonId, selected.id, selected.revision);
      setReview({ ...p, operationId: crypto.randomUUID() });
    });
  }
  function apply() {
    void action.run(async () => {
      const result = await client.confirm(
        league.id,
        league.seasonId,
        selected.id,
        review.revision,
        review.previewToken,
        review.operationId
      );
      const message =
        statusNames[result.status] +
        ' · ' +
        (result.counts.deleted ?? 0) +
        ' deleted, ' +
        (result.counts.restored ?? 0) +
        ' restored, ' +
        (result.counts.blocked ?? 0) +
        ' protected.';
      dismiss();
      setStatus(message);
      setAttempt((n) => n + 1);
      if (mounted.current) onSaved?.(message);
    });
  }
  return (
    <section className="card local-panel" aria-labelledby="local-terminal-history">
      <h2 id="local-terminal-history">Operation history</h2>
      <p>
        {league.name} · {league.seasonName}
      </p>
      {status && <p role="status">{status}</p>}
      {page?.error ? (
        <>
          <p role="alert">{page.error}</p>
          <Button onClick={() => setAttempt((n) => n + 1)}>Retry history</Button>
        </>
      ) : !page ? (
        <p role="status">Reading operation history…</p>
      ) : (
        <>
          {page.value.receipts.length === 0 ? (
            <p>No recorded operations on this page.</p>
          ) : (
            <ul className="local-list">
              {page.value.receipts.map((r) => (
                <li key={r.id}>
                  <Button
                    variant="secondary"
                    disabled={action.busy}
                    onClick={(e) => open(r, e.currentTarget)}
                  >
                    {operationNames[r.operationKind]} · {r.sourceLabel || 'File name unrecorded'} ·{' '}
                    {showDate(r.completedAt ?? r.createdAt)}
                  </Button>
                  <span>
                    {' '}
                    {statusNames[r.status]} · {originLabel(r.source, r.recordedHere)}
                    {r.seasonId === null ? ' · League-wide' : ''}
                  </span>
                </li>
              ))}
            </ul>
          )}
          {(offset > 0 || page.value.hasMore) && (
            <nav aria-label="Operation history pages">
              <Button
                variant="secondary"
                disabled={!offset || action.busy}
                onClick={() => {
                  dismiss();
                  setOffset((n) => Math.max(0, n - 25));
                }}
              >
                Previous page
              </Button>
              <Button
                variant="secondary"
                disabled={!page.value.hasMore || action.busy}
                onClick={() => {
                  dismiss();
                  setOffset((n) => n + 25);
                }}
              >
                Next page
              </Button>
            </nav>
          )}
        </>
      )}
      {selected && (
        <section aria-labelledby="terminal-detail">
          <h3 tabIndex={-1} ref={heading} id="terminal-detail">
            {selected.receipt.sourceLabel || operationNames[selected.receipt.operationKind]}
          </h3>
          <p>
            {statusNames[selected.receipt.status]} ·{' '}
            {operationNames[selected.receipt.operationKind]} ·{' '}
            {selected.seasonId === null ? 'League-wide' : league.seasonName}
          </p>
          <p>
            Recorded by{' '}
            {(profile && selected.receipt.actor === profile.id
              ? profile.name
              : selected.receipt.actor) || 'an unrecorded administrator'}{' '}
            · {showDate(selected.receipt.completedAt ?? selected.receipt.createdAt)}
          </p>
          <p>{originLabel(selected.receipt.source, selected.recordedHere)}</p>
          <p>Operation ID {selected.id}</p>
          {selected.receipt.totalRows !== null && (
            <p>
              {selected.receipt.processedRows ?? 'Unknown'} of {selected.receipt.totalRows} rows
              processed.
            </p>
          )}
          <Counts data={selected.receipt.counts} />
          <Outcome outcome={selected.receipt.outcome} />
          {selected.undo.available && league.status !== 'completed' ? (
            !review && (
              <Button variant="secondary" disabled={action.busy} onClick={prepare}>
                Review rollback
              </Button>
            )
          ) : (
            <p>
              {league.status === 'completed'
                ? 'This completed season is read-only.'
                : selected.undo.reason}
            </p>
          )}
          {review && (
            <section aria-label="Rollback review">
              <h4>Review affected records</h4>
              {review.alreadyUndone > 0 && <p>{review.alreadyUndone} previously rolled back.</p>}
              <ul>
                {review.results.map((r) => (
                  <li key={r.id}>
                    {review.labels[r.id] || r.id} ·{' '}
                    {r.result === 'blocked'
                      ? 'Keep'
                      : r.result === 'deleted'
                        ? 'Delete'
                        : 'Restore'}
                    {r.reason && ' · ' + (reasons[r.reason] || r.reason)}
                  </li>
                ))}
              </ul>
              {review.canApply ? (
                <Button disabled={action.busy} onClick={apply}>
                  Confirm rollback
                </Button>
              ) : (
                <p>No remaining change can be rolled back.</p>
              )}
              <Button
                variant="secondary"
                disabled={action.busy}
                onClick={() => {
                  setReview(null);
                  action.clearError();
                }}
              >
                Cancel rollback
              </Button>
            </section>
          )}
          <Button variant="ghost" disabled={action.busy} onClick={dismiss}>
            Close details
          </Button>
        </section>
      )}
      {action.error && <p role="alert">{action.error}</p>}
    </section>
  );
}
export default function DesktopTerminalOperations(props) {
  return (
    <History
      key={[props.league.id, props.league.seasonId, props.league.revision].join('/')}
      {...props}
    />
  );
}
