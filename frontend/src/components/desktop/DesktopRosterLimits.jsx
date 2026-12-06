import { useState } from 'react';
import { parseAgeNumbersFromName } from '@squadlogic/core/ageGroups.js';
import { calculateMaxRosterSize, parsePlayableCount } from '@squadlogic/core/rosterSizing.js';
import Button from '../ui/Button.jsx';
import { useDesktopAction } from './useDesktopAction.js';

const fields = [
  ['minRosterSize', 'Minimum players per team'],
  ['targetTeamSize', 'Target players per team'],
  ['maxRosterSize', 'Maximum players per team'],
];

// Age suggestions follow the demo season. Older imports may only have a U-code.
const formatsByAge = [
  [4, 'Minis'],
  [6, '4v4'],
  [8, '5v5'],
  [10, '7v7'],
  [12, '9v9'],
  [25, '11v11'],
];

export default function DesktopRosterLimits({
  division,
  league,
  client,
  onSaved,
  onPreview,
  disabled = false,
  teams = [],
}) {
  const initial = division.rosterLimits;
  const [limits, setLimits] = useState(initial);
  const [operationId, setOperation] = useState(() => crypto.randomUUID());
  const action = useDesktopAction();
  const age = division.max_age ?? parseAgeNumbersFromName(division.name)?.maxAge;
  const suggested =
    Number.isInteger(age) && age > 0
      ? formatsByAge.find(([upper]) => age <= upper)?.[1]
      : undefined;
  const format = limits.playFormat || suggested;
  const count = format ? parsePlayableCount(format, { invalidCountAsNull: true }) : null;
  const guideline = count === null ? null : calculateMaxRosterSize(count);
  function changeLimits(next) {
    setLimits(next);
    onPreview(next);
    setOperation(crypto.randomUUID());
    action.clearError();
  }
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
      if (limits.playFormat) values.playFormat = limits.playFormat;
      const formatOnly = fields.every(([field]) => values[field] === initial[field]);
      const clear = Boolean(initial.playFormat && !limits.playFormat);
      await client.saveDivisionRosterLimits(
        league.id,
        league.revision,
        division.id,
        values,
        operationId,
        ...(formatOnly ? [clear, true] : clear ? [true] : [])
      );
      onSaved('Roster limits saved for ' + division.name + '.');
    });
  }
  return (
    <>
      {guideline &&
        teams
          .filter((team) => team.playerIds.length > guideline)
          .map((team) => (
            <p key={team.id}>
              {team.name} has {team.playerIds.length} players, above the {format} guideline of{' '}
              {guideline}.
            </p>
          ))}
      <details className="local-fields">
        <summary>Roster limits for {division.name}</summary>
        <form onSubmit={save} className="local-fields">
          <fieldset className="local-fields" disabled={disabled || action.busy}>
            <label>
              Play format
              <select
                value={limits.playFormat ?? ''}
                onChange={(event) => changeLimits({ ...limits, playFormat: event.target.value })}
              >
                <option value="">Use age guideline</option>
                {[
                  ...new Set([
                    ...formatsByAge.map(([, value]) => value),
                    ...(initial.playFormat ? [initial.playFormat] : []),
                  ]),
                ].map((value) => (
                  <option key={value} value={value}>
                    {value}
                  </option>
                ))}
              </select>
            </label>
            {format ? (
              <p>
                {format}
                {!limits.playFormat ? ' based on age' : ''}
                {guideline
                  ? ' · roster guideline of ' + guideline + ' players per team.'
                  : ' · use the division’s own roster limits.'}
              </p>
            ) : (
              <p>Choose a play format or set the division’s age band to see a roster guideline.</p>
            )}
            {guideline && Number(limits.maxRosterSize) > guideline && (
              <p>
                The maximum of {limits.maxRosterSize} exceeds the {format} guideline of {guideline}.
                You can still save it.
              </p>
            )}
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
                    changeLimits(next);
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
    </>
  );
}
