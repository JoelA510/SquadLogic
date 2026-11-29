import { useState } from 'react';
import Button from '../ui/Button.jsx';
import { useDesktopAction } from './useDesktopAction.js';

const pairs = {
  'mon-wed': 'Monday and Wednesday',
  'tue-thu': 'Tuesday and Thursday',
  'wed-fri': 'Wednesday and Friday',
};

function PracticeTiming({ division, league, client, onSaved }) {
  const [minutes, setMinutes] = useState(division.practice_minutes ?? '');
  const [choices, setChoices] = useState(division.practice_pairs ?? []);
  const [operation, setOperation] = useState(() => crypto.randomUUID());
  const action = useDesktopAction();
  const two = (division.practices_per_week ?? 1) === 2;
  function change() {
    setOperation(crypto.randomUUID());
    action.clearError();
  }
  function save(e) {
    e.preventDefault();
    void action.run(async () => {
      await client.saveDivisionPracticeTiming(
        league.id,
        league.seasonId,
        league.revision,
        {
          divisionId: division.id,
          practiceMinutes: minutes === '' ? null : Number(minutes),
          practicePairs: two ? choices : [],
        },
        operation
      );
      onSaved('Practice timing saved for ' + division.name + '.');
    });
  }
  return (
    <form className="local-fields" onSubmit={save}>
      <fieldset className="local-fields" disabled={action.busy}>
        <legend>Practice timing for {division.name}</legend>
        <label>
          Practice length in minutes
          <input
            type="number"
            min="15"
            max="240"
            value={minutes}
            onChange={(e) => {
              setMinutes(e.target.value);
              change();
            }}
          />
        </label>
        <p className="local-caption">Leave the length blank to use the available slot length.</p>
        {two && (
          <fieldset>
            <legend>Allowed weekday pairs</legend>
            {Object.entries(pairs).map(([key, label]) => (
              <label key={key} className="local-check">
                <input
                  type="checkbox"
                  checked={choices.includes(key)}
                  onChange={(e) => {
                    setChoices(
                      e.target.checked ? [...choices, key] : choices.filter((p) => p !== key)
                    );
                    change();
                  }}
                />
                {label}
              </label>
            ))}
          </fieldset>
        )}
        <Button type="submit" variant="secondary">
          Save practice timing
        </Button>
      </fieldset>
      {action.error && <p role="alert">{action.error}</p>}
    </form>
  );
}

export default function DesktopDivisionScheduleRules({ division, league, client, onSaved }) {
  const [count, setCount] = useState(division.practices_per_week ?? 1);
  const [only, setOnly] = useState(division.practice_only ?? false);
  const [operation, setOperation] = useState(() => crypto.randomUUID());
  const action = useDesktopAction();
  function change() {
    setOperation(crypto.randomUUID());
    action.clearError();
  }
  function save(event) {
    event.preventDefault();
    void action.run(async () => {
      await client.saveDivisionScheduling(
        league.id,
        league.seasonId,
        league.revision,
        { divisionId: division.id, practicesPerWeek: Number(count), practiceOnly: only },
        operation
      );
      onSaved('Scheduling rules saved for ' + division.name + '.');
    });
  }
  return (
    <details>
      <summary>Scheduling for {division.name}</summary>
      <form onSubmit={save} className="local-fields">
        <fieldset className="local-fields" disabled={action.busy}>
          <legend>{division.name}</legend>
          <label>
            Practices per team each week
            <input
              type="number"
              min="0"
              max="7"
              required
              value={count}
              onChange={(e) => {
                setCount(e.target.value);
                change();
              }}
            />
          </label>
          <label className="local-check">
            <input
              type="checkbox"
              checked={only}
              onChange={(e) => {
                setOnly(e.target.checked);
                change();
              }}
            />
            Practice-only division
          </label>
          <Button type="submit" variant="secondary">
            Save scheduling rules
          </Button>
        </fieldset>
        {action.error && <p role="alert">{action.error}</p>}
      </form>
      <PracticeTiming division={division} league={league} client={client} onSaved={onSaved} />
    </details>
  );
}
