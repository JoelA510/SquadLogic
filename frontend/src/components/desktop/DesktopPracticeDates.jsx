import { useState } from 'react';
import { PRACTICE_EXCEPTION_TBD_REASONS } from '@squadlogic/core/utils/practiceExceptions.js';
import { PRACTICE_TBD_CAUSES } from '@squadlogic/core/utils/practiceOccurrences.js';
import { localPracticeOccurrences } from '../../lib/localPracticeOccurrenceClient.js';
import Button from '../ui/Button.jsx';
import Modal from '../ui/Modal.jsx';
import { describeLocalSlot } from './DesktopFixtureDetails.jsx';
import { useDesktopAction } from './useDesktopAction.js';

export default function DesktopPracticeDates({
  snapshot,
  facilities,
  schedule,
  client,
  profile,
  calendarSelection = undefined,
  onCalendarChange = undefined,
  onSaved,
}) {
  const { league, teams } = snapshot;
  const selection =
    calendarSelection?.seasonId === league.seasonId &&
    teams.some((team) => team.id === calendarSelection.teamId)
      ? calendarSelection
      : null;
  const [teamId, setTeam] = useState(selection?.teamId ?? '');
  const [expanded, setExpanded] = useState(selection?.expanded ?? false);
  const [practiceId, setPractice] = useState('');
  const [kind, setKind] = useState('relocated');
  const [slotId, setSlot] = useState('');
  const [firstDate, setFirst] = useState('');
  const [lastDate, setLast] = useState('');
  const [reason, setReason] = useState('');
  const [review, setReview] = useState(null);
  const action = useDesktopAction();
  const writable = league.status !== 'completed';
  const series = schedule.practices.filter((p) => p.teamId === teamId);
  const current = series.find((p) => p.id === practiceId);
  const slots = facilities.practiceSlots;
  const slotName = (id) =>
    describeLocalSlot(
      slots.find((s) => s.id === id),
      facilities
    );
  const teamName = (id) => teams.find((t) => t.id === id)?.name ?? 'Former team';
  const dates = teamId ? localPracticeOccurrences({ teamId, schedule, facilities }) : null;
  const scope = [league.id, league.seasonId, league.revision];
  const describe = (r) => {
    if (!r) return 'No saved change';
    const range = r.firstDate + ' – ' + (r.lastDate ?? 'open ended');
    if (!r.practiceId)
      return slotName(r.slotId) + ' · ' + range + ' · portable lighting ' + r.status;
    return (
      teamName(r.teamId) +
      ' · ' +
      range +
      ' · ' +
      (r.kind === 'time_tbd'
        ? 'Time TBD · ' + (PRACTICE_TBD_CAUSES[r.reason] ?? r.reason)
        : slotName(r.slotId)) +
      (r.withdrawnAt ? ' · withdrawn' : '')
    );
  };
  function preview(change) {
    void action.run(async () => {
      const receipt = await client.previewPracticeOverride(...scope, change);
      setReview({ change, receipt, op: crypto.randomUUID() });
    });
  }
  function submit(event) {
    event.preventDefault();
    const dates = { firstDate, lastDate: lastDate || null };
    if (kind === 'lighting')
      preview({ type: 'requestLighting', id: crypto.randomUUID(), slotId, ...dates });
    else
      preview({
        type: 'recordException',
        id: crypto.randomUUID(),
        practiceId,
        kind,
        ...dates,
        ...(kind === 'time_tbd' ? { reason } : { slotId }),
      });
  }
  function changeKind(value) {
    setKind(value);
    setSlot('');
    setReason('');
    action.clearError();
  }
  return (
    <section className="card local-panel" aria-label="Practice dates and lighting">
      <h2>Practice dates and lighting</h2>
      <label>
        Team calendar
        <select
          value={teamId}
          onChange={(e) => {
            setTeam(e.target.value);
            setExpanded(false);
            onCalendarChange?.({
              seasonId: league.seasonId,
              teamId: e.target.value,
              expanded: false,
            });
            setPractice('');
            setSlot('');
          }}
        >
          <option value="">Choose a team</option>
          {teams.map((t) => (
            <option key={t.id} value={t.id}>
              {t.name}
            </option>
          ))}
        </select>
      </label>
      {dates && (
        <details
          key={teamId}
          open={expanded}
          onToggle={(event) => {
            const open = event.currentTarget.open;
            if (expanded !== open) {
              setExpanded(open);
              onCalendarChange?.({ seasonId: league.seasonId, teamId, expanded: open });
            }
          }}
        >
          <summary>
            Practice calendar · {dates.occurrences.length} dated · {dates.undated.length} undated
          </summary>
          <ul>
            {dates.occurrences.map((r) => (
              <li key={r.assignmentId + r.date}>
                {r.date} ·{' '}
                {r.kind === 'time_tbd'
                  ? 'Time TBD · ' + (PRACTICE_TBD_CAUSES[r.code] ?? r.code)
                  : slotName(r.slot.id)}
              </li>
            ))}
            {dates.undated.map((r) => (
              <li key={r.assignmentId + '/' + r.exceptionId}>
                Time TBD · {PRACTICE_TBD_CAUSES[r.code] ?? r.code}
              </li>
            ))}
            {dates.findings
              .filter(
                (f) =>
                  !dates.undated.some(
                    (u) =>
                      u.code === f.code &&
                      u.assignmentId === f.assignmentId &&
                      u.exceptionId === f.exceptionId
                  )
              )
              .map((f, i) => (
                <li key={i}>
                  Calendar finding · {PRACTICE_TBD_CAUSES[f.code] ?? f.code}
                  {f.date && ' · ' + f.date}
                </li>
              ))}
          </ul>
        </details>
      )}
      {writable && (
        <form className="local-fields" onSubmit={submit}>
          <fieldset className="local-fields" disabled={action.busy}>
            <legend>Change practice dates</legend>
            <label>
              Change
              <select value={kind} onChange={(e) => changeKind(e.target.value)}>
                <option value="relocated">Move practices within dates</option>
                <option value="time_tbd">Mark practices Time TBD</option>
                <option value="lighting">Request portable lighting for a slot</option>
              </select>
            </label>
            {kind !== 'lighting' && (
              <label>
                Practice series
                <select
                  required
                  value={practiceId}
                  onChange={(e) => {
                    setPractice(e.target.value);
                    setSlot('');
                  }}
                >
                  <option value="">Choose a saved practice</option>
                  {series.map((p) => (
                    <option key={p.id} value={p.id}>
                      {slotName(p.slotId)} · {p.firstDate} – {p.lastDate}
                    </option>
                  ))}
                </select>
              </label>
            )}
            {kind !== 'time_tbd' ? (
              <label>
                {kind === 'lighting' ? 'Lighting slot' : 'Replacement slot'}
                <select required value={slotId} onChange={(e) => setSlot(e.target.value)}>
                  <option value="">Choose a slot</option>
                  {slots
                    .filter(
                      (s) =>
                        kind === 'lighting' ||
                        (s.id !== current?.slotId &&
                          (!s.division_id || s.division_id === current?.divisionId))
                    )
                    .map((s) => (
                      <option key={s.id} value={s.id}>
                        {slotName(s.id)}
                      </option>
                    ))}
                </select>
              </label>
            ) : (
              <label>
                Reason
                <select required value={reason} onChange={(e) => setReason(e.target.value)}>
                  <option value="">Choose a reason</option>
                  {PRACTICE_EXCEPTION_TBD_REASONS.map((v) => (
                    <option key={v} value={v}>
                      {PRACTICE_TBD_CAUSES[v]}
                    </option>
                  ))}
                </select>
              </label>
            )}
            <label>
              First affected date
              <input
                required
                type="date"
                value={firstDate}
                onChange={(e) => setFirst(e.target.value)}
              />
            </label>
            <label>
              {kind === 'time_tbd' ? 'Last affected date (optional)' : 'Last affected date'}
              <input
                required={kind !== 'time_tbd'}
                type="date"
                min={firstDate}
                value={lastDate}
                onChange={(e) => setLast(e.target.value)}
              />
            </label>
            <Button type="submit" disabled={kind !== 'lighting' && !current}>
              Review dated change
            </Button>
          </fieldset>
        </form>
      )}
      {(schedule.practiceExceptions ?? [])
        .filter((r) => r.teamId === teamId)
        .map((r) => (
          <div key={r.id}>
            <p>{describe(r)}</p>
            {writable && !r.withdrawnAt && (
              <Button
                variant="secondary"
                disabled={action.busy}
                onClick={() => preview({ type: 'withdrawException', id: r.id })}
              >
                Withdraw practice change
              </Button>
            )}
          </div>
        ))}
      {(schedule.lightingOverrides ?? []).map((r) => (
        <div key={r.id}>
          <p>{describe(r)}</p>
          {writable &&
            r.status === 'requested' &&
            (r.requestedBy === profile.id ? (
              <p>A different administrator must review this request.</p>
            ) : (
              <>
                <Button
                  disabled={action.busy}
                  onClick={() => preview({ type: 'decideLighting', id: r.id, decision: 'approve' })}
                >
                  Approve lighting
                </Button>
                <Button
                  variant="secondary"
                  disabled={action.busy}
                  onClick={() => preview({ type: 'decideLighting', id: r.id, decision: 'reject' })}
                >
                  Reject lighting
                </Button>
              </>
            ))}
          {writable && ['requested', 'approved'].includes(r.status) && (
            <Button
              variant="ghost"
              disabled={action.busy}
              onClick={() => preview({ type: 'withdrawLighting', id: r.id })}
            >
              Withdraw lighting
            </Button>
          )}
        </div>
      ))}
      {action.error && !review && <p role="alert">{action.error}</p>}
      {review && (
        <Modal
          open
          title="Review dated practice change"
          onClose={() => {
            if (!action.busy) setReview(null);
          }}
        >
          <p>Before · {describe(review.receipt.before)}</p>
          <p>After · {describe(review.receipt.after)}</p>
          {action.error && <p role="alert">{action.error}</p>}
          <div className="local-actions">
            <Button
              disabled={action.busy}
              onClick={() =>
                void action.run(async () => {
                  await client.applyPracticeOverride(
                    ...scope,
                    review.change,
                    review.receipt.previewToken,
                    review.op
                  );
                  onSaved('Dated practice change saved.');
                })
              }
            >
              Confirm dated change
            </Button>
            <Button variant="secondary" disabled={action.busy} onClick={() => setReview(null)}>
              Back
            </Button>
          </div>
        </Modal>
      )}
    </section>
  );
}
