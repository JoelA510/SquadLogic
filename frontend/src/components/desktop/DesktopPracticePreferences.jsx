import { useState } from 'react';
import RuleForm, { emptyRuleForm, formOfRow, checkRuleForm } from '../preferences/RuleForm.jsx';
import { summarizeRule, DECISION_LABEL } from '../../utils/coachPreferencePreview.js';
import Button from '../ui/Button.jsx';
import Modal from '../ui/Modal.jsx';
import { useDesktopAction } from './useDesktopAction.js';
import DesktopPreferenceFile from './DesktopPreferenceFile.jsx';

const statusLabels = { in_force: 'In force', replaced: 'Replaced', removed: 'Removed' };

function hostedShape(r) {
  return {
    ...r,
    start_minutes: r.startMinutes,
    venue_ids: r.venueIds,
    keep_weekday: r.keepWeekday,
    keep_start: r.keepStart,
    keep_venue: r.keepVenue,
    coach_priority: r.coachPriority,
    effective_from: r.effectiveFrom,
    effective_to: r.effectiveTo,
  };
}

export function describeDesktopPreference(rule, teamName, locationNames) {
  return summarizeRule(hostedShape(rule), { teamName, locationNames });
}

export default function DesktopPracticePreferences({
  snapshot,
  facilities,
  preferences,
  today,
  client,
  onSaved,
}) {
  const { league, teams, coaches } = snapshot;
  const { locations } = facilities,
    { rules } = preferences;
  const [editor, setEditor] = useState(null);
  const [review, setReview] = useState(null);
  const action = useDesktopAction();
  const names = new Map(locations.map((v) => [v.id, v.name]));
  const teamName = (id) => teams.find((t) => t.id === id)?.name ?? 'Former team';
  const coachName = (id) => coaches.find((c) => c.id === id)?.fullName ?? 'Former coach';
  const summary = (r) => (r ? describeDesktopPreference(r, teamName(r.teamId), names) : 'No rule');
  const scope = [league.id, league.seasonId, league.revision];
  const editable = league.status !== 'completed';
  function begin(row) {
    action.clearError();
    setEditor({
      id: row?.id ?? crypto.randomUUID(),
      editing: Boolean(row),
      pendingDecision: row?.mustDecision === 'pending',
      teamId: row?.teamId ?? '',
      coachId: row?.coachId ?? '',
      form: row ? formOfRow(hostedShape(row)) : emptyRuleForm(),
    });
  }
  function preview(change) {
    return action.run(async () => {
      const receipt = await client.previewPracticePreferences(...scope, change);
      setReview({ receipt, change, op: crypto.randomUUID() });
    });
  }
  function submit(event) {
    event.preventDefault();
    const checked = checkRuleForm(editor.form, {
      coachId: editor.coachId,
      teamId: editor.teamId,
      id: editor.id,
    });
    if (!checked.ok) {
      void action.run(() => {
        throw Error(checked.messages.join(' '));
      });
      return;
    }
    void preview({
      type: editor.editing ? 'edit' : 'add',
      rule: { ...checked.input, id: editor.id, coachId: editor.coachId, teamId: editor.teamId },
    });
  }
  function apply() {
    void action.run(async () => {
      await client.applyPracticePreferences(
        ...scope,
        review.change,
        review.receipt.previewToken,
        review.op
      );
      onSaved('Practice preferences saved.');
    });
  }
  const currentTeam = teams.find((t) => t.id === editor?.teamId);
  const assigned = new Set(
    [currentTeam?.leadCoachId, ...(currentTeam?.assistantCoachIds ?? [])].filter(Boolean)
  );
  return (
    <section className="card local-panel" aria-label="Coach practice preferences">
      <h2>Coach practice preferences</h2>
      {rules.length ? (
        <ul className="local-list">
          {rules.map((rule) => (
            <li key={rule.id}>
              <strong>
                {coachName(rule.coachId)} · {teamName(rule.teamId)}
              </strong>
              <p>{summary(rule)}</p>
              <p>
                {statusLabels[rule.status]}
                {rule.mustDecision &&
                  ' · ' + (DECISION_LABEL[rule.mustDecision] ?? rule.mustDecision)}
              </p>
              {editable && rule.status === 'in_force' && (
                <div className="local-actions">
                  <Button variant="secondary" disabled={action.busy} onClick={() => begin(rule)}>
                    Edit rule
                  </Button>
                  <Button
                    variant="ghost"
                    disabled={action.busy}
                    onClick={() => void preview({ type: 'remove', id: rule.id })}
                  >
                    Remove rule
                  </Button>
                  {rule.mustDecision === 'pending' && (
                    <>
                      <Button
                        disabled={action.busy}
                        onClick={() =>
                          void preview({ type: 'decideMust', id: rule.id, decision: 'accept' })
                        }
                      >
                        Accept as must
                      </Button>
                      <Button
                        variant="secondary"
                        disabled={action.busy}
                        onClick={() =>
                          void preview({ type: 'decideMust', id: rule.id, decision: 'keep_prefer' })
                        }
                      >
                        Keep as prefer
                      </Button>
                    </>
                  )}
                </div>
              )}
            </li>
          ))}
        </ul>
      ) : (
        <p>No practice preferences saved.</p>
      )}
      {editable && (
        <Button variant="secondary" disabled={action.busy} onClick={() => begin(null)}>
          Add practice preference
        </Button>
      )}
      {editable && (
        <DesktopPreferenceFile
          key={today}
          snapshot={snapshot}
          facilities={facilities}
          preferences={preferences}
          today={today}
          onPreview={preview}
        />
      )}
      {editor && !review && (
        <Modal
          open
          title={editor.editing ? 'Edit practice preference' : 'Add practice preference'}
          onClose={() => {
            if (!action.busy) setEditor(null);
          }}
        >
          <form onSubmit={submit} className="local-panel">
            <fieldset disabled={action.busy} className="local-fields">
              <label>
                Team
                <select
                  required
                  disabled={editor.editing}
                  value={editor.teamId}
                  onChange={(e) => setEditor({ ...editor, teamId: e.target.value, coachId: '' })}
                >
                  <option value="">Choose a team</option>
                  {teams.map((t) => (
                    <option key={t.id} value={t.id}>
                      {t.name}
                    </option>
                  ))}
                </select>
              </label>
              <label>
                Assigned coach
                <select
                  required
                  disabled={editor.editing}
                  value={editor.coachId}
                  onChange={(e) => setEditor({ ...editor, coachId: e.target.value })}
                >
                  <option value="">Choose a coach</option>
                  {coaches
                    .filter((c) => assigned.has(c.id) || c.id === editor.coachId)
                    .map((c) => (
                      <option key={c.id} value={c.id}>
                        {c.fullName}
                      </option>
                    ))}
                </select>
              </label>
              {currentTeam && !assigned.size && (
                <p>Assign a coach to this team in Coaches and evaluations.</p>
              )}
              {editor.pendingDecision && (
                <p>The coach requested a must. The level you save will decide that request.</p>
              )}
              <RuleForm
                idPrefix="local-practice-rule"
                form={editor.form}
                onChange={(form) => setEditor({ ...editor, form })}
                locations={locations}
              />
              <Button type="submit">Preview rule changes</Button>
              <Button variant="ghost" onClick={() => setEditor(null)}>
                Cancel
              </Button>
            </fieldset>
          </form>
          {action.error && <p role="alert">{action.error}</p>}
        </Modal>
      )}
      {review && (
        <Modal
          open
          title="Review practice preference changes"
          onClose={() => {
            if (!action.busy) setReview(null);
          }}
        >
          <ul>
            {review.receipt.changes.map(({ id, before, after }) => (
              <li key={id}>
                <strong>
                  {coachName((after ?? before).coachId)} · {teamName((after ?? before).teamId)}
                </strong>
                <p>
                  Before · {summary(before)}
                  {before && ' · ' + statusLabels[before.status]}
                  {before?.mustDecision &&
                    ' · ' + (DECISION_LABEL[before.mustDecision] ?? before.mustDecision)}
                </p>
                <p>
                  After · {summary(after)}
                  {after && ' · ' + statusLabels[after.status]}
                  {after?.mustDecision &&
                    ' · ' + (DECISION_LABEL[after.mustDecision] ?? after.mustDecision)}
                </p>
              </li>
            ))}
          </ul>
          {action.error && <p role="alert">{action.error}</p>}
          <div className="local-actions">
            <Button disabled={action.busy} onClick={apply}>
              Confirm practice preferences
            </Button>
            <Button variant="secondary" disabled={action.busy} onClick={() => setReview(null)}>
              Back
            </Button>
          </div>
        </Modal>
      )}
      {!editor && !review && action.error && <p role="alert">{action.error}</p>}
    </section>
  );
}
