import { useState } from 'react';
import Button from '../ui/Button.jsx';
import { CutoffSchema } from '../../utils/seasonSchemas.js';
import { useDesktopAction } from './useDesktopAction.js';

const countLabels = {
  players: 'Players',
  coaches: 'Coaches',
  teams: 'Teams',
  practices: 'Practices',
  games: 'Games',
  practiceSlots: 'Practice slots',
  gameSlots: 'Game slots',
  blackouts: 'Closures',
  gameScores: 'Game scores',
  practiceTbd: 'Time TBD practices',
  gameTbd: 'Time TBD games',
};
const cutoffNames = {
  school_year_aug_jul: 'School year (August–July)',
  birth_year: 'Calendar year',
  custom: 'Custom month and day',
};
export function DesktopSeasonRules({ league, client, playerCount, onSaved }) {
  const [division, setDivision] = useState('');
  const [mode, setMode] = useState(league.ageCutoffMode);
  const [month, setMonth] = useState(league.ageCutoffMonth ?? '');
  const [day, setDay] = useState(league.ageCutoffDay ?? '');
  const [op, setOp] = useState(() => crypto.randomUUID());
  const action = useDesktopAction();
  function edit(setter, value) {
    setter(value);
    setOp(crypto.randomUUID());
    action.clearError();
  }
  const complete = league.status === 'completed';
  return (
    <section className="card local-panel">
      <h2>Age cutoff and divisions</h2>
      <form
        className="local-fields"
        onSubmit={(e) => {
          e.preventDefault();
          void action.run(async () => {
            const input = CutoffSchema.safeParse({
              mode,
              month: mode === 'custom' ? month : null,
              day: mode === 'custom' ? day : null,
            });
            if (!input.success) throw Error(input.error.issues[0].message);
            await client.saveSeasonCutoff(
              league.id,
              league.seasonId,
              league.revision,
              input.data,
              op
            );
            onSaved('Age cutoff saved for ' + league.seasonName + '.');
          });
        }}
      >
        <fieldset className="local-fields" disabled={action.busy || complete || playerCount > 0}>
          <legend>Age cutoff for {league.seasonName}</legend>
          <label>
            Age rule
            <select value={mode} onChange={(e) => edit(setMode, e.target.value)}>
              {Object.entries(cutoffNames).map(([v, text]) => (
                <option key={v} value={v}>
                  {text}
                </option>
              ))}
            </select>
          </label>
          {mode === 'custom' && (
            <>
              <label>
                Cutoff month
                <input
                  type="number"
                  min="1"
                  max="12"
                  required
                  value={month}
                  onChange={(e) => edit(setMonth, e.target.value)}
                />
              </label>
              <label>
                Cutoff day
                <input
                  type="number"
                  min="1"
                  max="31"
                  required
                  value={day}
                  onChange={(e) => edit(setDay, e.target.value)}
                />
              </label>
            </>
          )}
          <Button type="submit" variant="secondary">
            Save age cutoff
          </Button>
        </fieldset>
        {playerCount > 0 && (
          <p>
            The cutoff is fixed after the first registration. Set a different rule when creating the
            next season.
          </p>
        )}
      </form>
      <form
        className="local-fields"
        onSubmit={(e) => {
          e.preventDefault();
          void action.run(async () => {
            await client.createDivision(
              league.id,
              league.seasonId,
              league.revision,
              division.trim(),
              op
            );
            onSaved(division.trim() + ' division created.');
          });
        }}
      >
        <fieldset className="local-fields" disabled={complete || action.busy}>
          <legend>Add a division</legend>
          <label>
            New division name
            <input
              value={division}
              required
              maxLength={160}
              onChange={(e) => edit(setDivision, e.target.value)}
            />
          </label>
          <Button type="submit" variant="secondary" disabled={!division.trim()}>
            Create division
          </Button>
        </fieldset>
      </form>
      {action.error && <p role="alert">{action.error}</p>}
    </section>
  );
}
export default function DesktopSeasonLifecycle({ league, client, onSaved }) {
  const [form, setForm] = useState({
    seasonName: '',
    seasonYear: String(league.seasonYear + 1),
    startDate: '',
    endDate: '',
  });
  const [preview, setPreview] = useState(null),
    [activation, setActivation] = useState(null);
  const [operation, setOperation] = useState(() => crypto.randomUUID());
  const action = useDesktopAction();
  function change(k, v) {
    setForm({ ...form, [k]: v });
    setPreview(null);
    setOperation(crypto.randomUUID());
    action.clearError();
  }
  const settings = {
    ...form,
    seasonYear: Number(form.seasonYear),
    seasonName: form.seasonName.trim(),
    startDate: form.startDate || null,
    endDate: form.endDate || null,
  };
  return (
    <section className="card local-panel">
      <h2>Season rollover</h2>
      {league.statusInferred && (
        <p>
          When this profile was upgraded, the open season became active and the other seasons became
          drafts.
        </p>
      )}
      {league.status === 'draft' && (
        <section className="local-fields">
          <h3>Activate {league.seasonName}</h3>
          {activation ? (
            <>
              <p>
                {activation.previous
                  ? activation.previous.name + ' will be completed and become read-only. '
                  : ''}
                {activation.target.name} will become the active season.
              </p>
              <div className="local-actions">
                <Button
                  variant="secondary"
                  disabled={action.busy}
                  onClick={() => setActivation(null)}
                >
                  Cancel activation
                </Button>
                <Button
                  variant="danger"
                  disabled={action.busy}
                  onClick={() =>
                    void action.run(async () => {
                      await client.activateSeason(
                        league.id,
                        league.seasonId,
                        league.revision,
                        activation.previewToken,
                        operation
                      );
                      onSaved(activation.target.name + ' is now active.');
                    })
                  }
                >
                  Confirm season activation
                </Button>
              </div>
            </>
          ) : (
            <Button
              variant="secondary"
              disabled={action.busy}
              onClick={() =>
                void action.run(async () => {
                  setActivation(
                    await client.previewActivation(league.id, league.seasonId, league.revision)
                  );
                  setPreview(null);
                  setOperation(crypto.randomUUID());
                })
              }
            >
              Review activation
            </Button>
          )}
        </section>
      )}
      <form
        className="local-fields"
        onSubmit={(e) => {
          e.preventDefault();
          void action.run(async () => {
            setPreview(
              await client.previewRollover(league.id, league.seasonId, league.revision, settings)
            );
            setActivation(null);
            setOperation(crypto.randomUUID());
          });
        }}
      >
        <fieldset disabled={action.busy} className="local-fields">
          <legend>Start a draft from {league.seasonName}</legend>
          {[
            ['seasonName', 'Draft season name', 'text'],
            ['seasonYear', 'Draft year', 'number'],
            ['startDate', 'Draft first day', 'date'],
            ['endDate', 'Draft last day', 'date'],
          ].map(([key, label, type]) => (
            <label key={key}>
              {label}
              <input
                type={type}
                required={key === 'seasonName' || key === 'seasonYear'}
                maxLength={key === 'seasonName' ? 160 : undefined}
                min={
                  key === 'seasonYear'
                    ? 1900
                    : key === 'endDate' && form.startDate
                      ? form.startDate
                      : undefined
                }
                max={key === 'seasonYear' ? 2200 : undefined}
                value={form[key]}
                onChange={(e) => change(key, e.target.value)}
              />
            </label>
          ))}
          <Button variant="secondary" type="submit">
            Preview next season
          </Button>
        </fieldset>
      </form>
      {preview && (
        <section className="local-fields">
          <h3>Review {preview.draft.name}</h3>
          <p>
            From {preview.source.name} · {preview.draft.seasonYear} ·{' '}
            {preview.draft.startDate || 'Start date unset'} –{' '}
            {preview.draft.endDate || 'End date unset'} ·{' '}
            {preview.draft.timeZone || 'Time zone unset'}
          </p>
          <p>
            Age cutoff · {cutoffNames[preview.draft.ageCutoffMode]}
            {preview.draft.ageCutoffMode === 'custom'
              ? ' · ' + preview.draft.ageCutoffMonth + '/' + preview.draft.ageCutoffDay
              : ''}
          </p>
          <p>
            Shared with the draft · {preview.shared.venues} venues and {preview.shared.fields}{' '}
            fields.
          </p>
          <details>
            <summary>Division rules carried forward · {preview.divisions.length}</summary>
            <ul>
              {preview.divisions.map((d) => (
                <li key={d.name}>
                  {d.name} ·{' '}
                  {d.birthdateStart && d.birthdateEnd
                    ? d.birthdateStart + ' – ' + d.birthdateEnd
                    : 'No birthdate window'}{' '}
                  · {d.practicesPerWeek} practices/week · roster {d.rosterLimits.minRosterSize}–
                  {d.rosterLimits.maxRosterSize}
                </li>
              ))}
            </ul>
          </details>
          <details open>
            <summary>Stay in {preview.source.name}</summary>
            <ul>
              {Object.entries(preview.excluded).map(([k, v]) => (
                <li key={k}>
                  {countLabels[k] || k} · {v}
                </li>
              ))}
            </ul>
          </details>
          <div className="local-actions">
            <Button variant="secondary" disabled={action.busy} onClick={() => setPreview(null)}>
              Cancel rollover
            </Button>
            <Button
              disabled={action.busy}
              onClick={() =>
                void action.run(async () => {
                  await client.createSeasonFrom(
                    league.id,
                    league.seasonId,
                    league.revision,
                    settings,
                    preview.previewToken,
                    operation
                  );
                  onSaved(preview.draft.name + ' created as a draft.');
                })
              }
            >
              Create reviewed draft
            </Button>
          </div>
        </section>
      )}
      {action.error && <p role="alert">{action.error}</p>}
    </section>
  );
}
