import { useState } from 'react';
import Button from '../ui/Button.jsx';
import { useDesktopAction } from './useDesktopAction.js';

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
    </details>
  );
}
