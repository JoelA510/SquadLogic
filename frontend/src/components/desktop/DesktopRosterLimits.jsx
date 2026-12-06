import { useState } from 'react';
import Button from '../ui/Button.jsx';
import { useDesktopAction } from './useDesktopAction.js';

const fields = [
  ['minRosterSize', 'Minimum players per team'],
  ['targetTeamSize', 'Target players per team'],
  ['maxRosterSize', 'Maximum players per team'],
];

export default function DesktopRosterLimits({
  division,
  league,
  client,
  onSaved,
  onPreview,
  disabled = false,
}) {
  const initial = division.rosterLimits;
  const [limits, setLimits] = useState(initial);
  const [operationId, setOperation] = useState(() => crypto.randomUUID());
  const action = useDesktopAction();
  function save(event) {
    event.preventDefault();
    void action.run(async () => {
      const values = Object.fromEntries(fields.map(([field]) => [field, Number(limits[field])]));
      if (
        values.minRosterSize > values.targetTeamSize ||
        values.targetTeamSize > values.maxRosterSize
      ) {
        throw new Error('The target must fall between the minimum and maximum roster sizes.');
      }
      await client.saveDivisionRosterLimits(
        league.id,
        league.revision,
        division.id,
        values,
        operationId
      );
      onSaved('Roster limits saved for ' + division.name + '.');
    });
  }
  return (
    <details className="local-fields">
      <summary>Roster limits for {division.name}</summary>
      <form onSubmit={save} className="local-fields">
        <fieldset className="local-fields" disabled={disabled || action.busy}>
          {fields.map(([field, label]) => (
            <label key={field}>
              {label}
              <input
                type="number"
                min="1"
                max="10000"
                required
                value={limits[field]}
                onChange={(event) => {
                  const next = { ...limits, [field]: event.target.value };
                  setLimits(next);
                  onPreview(next);
                  setOperation(crypto.randomUUID());
                  action.clearError();
                }}
              />
            </label>
          ))}
          <div>
            <Button type="submit" variant="secondary">
              Save roster limits
            </Button>
          </div>
        </fieldset>
        {action.error && <p role="alert">{action.error}</p>}
      </form>
    </details>
  );
}
