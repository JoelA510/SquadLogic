import React, { useState } from 'react';

function exact(records, label) {
  const matches = records.filter(
    (record) => record.name.trim().toLowerCase() === label.trim().toLowerCase()
  );
  return matches.length === 1 ? matches[0] : null;
}

export function gridDefaults(grid, snapshot, facilities) {
  const grounds = {},
    teamDivisions = {};
  for (const label of grid.grounds) {
    const field = exact(facilities.fields, label);
    if (field) {
      const venue = facilities.locations.find((v) => v.id === field.location_id);
      if (venue) grounds[label] = { location: venue.name, field: field.name, subunit: '' };
    }
  }
  for (const label of grid.teamLabels) {
    const known = exact(snapshot.teams, label);
    if (known)
      teamDivisions[label] = snapshot.divisions.find((d) => d.id === known.divisionId)?.name ?? '';
  }
  return { grounds, teamDivisions, holds: [], lengths: {} };
}

export default function DesktopScheduleGridMap({ grid, value, onChange, facilities, snapshot }) {
  const [commonVenue, setCommonVenue] = useState('');
  function fillGrounds() {
    const next = { ...value.grounds };
    for (const label of grid.grounds) {
      if (next[label]?.skip || next[label]?.field) continue;
      const halves = label.match(/^(.+?)\s*[-�(]?\s+half\s*([ab])\)?$/i);
      next[label] = {
        location: commonVenue.trim(),
        field: halves ? halves[1].trim() : label,
        subunit: halves ? 'Half ' + halves[2].toUpperCase() : '',
      };
    }
    onChange({ ...value, grounds: next });
  }
  const mapGround = (label, patch) =>
    onChange({
      ...value,
      grounds: { ...value.grounds, [label]: { ...value.grounds[label], ...patch } },
    });
  return (
    <section aria-label="Practice grid mapping">
      {grid.blocks.map((block) => (
        <label key={block.headerRow}>
          Practice minutes for block on row {block.headerRow}
          <input
            type="number"
            min="1"
            max="240"
            value={value.lengths[block.headerRow] ?? block.length ?? ''}
            onChange={(e) =>
              onChange({
                ...value,
                lengths: { ...value.lengths, [block.headerRow]: e.target.value },
              })
            }
          />
        </label>
      ))}
      <details open>
        <summary>Map {grid.grounds.length} worksheet grounds</summary>
        <label>
          Venue for remaining grounds
          <input
            list="grid-league-venues"
            value={commonVenue}
            onChange={(event) => setCommonVenue(event.target.value)}
          />
        </label>
        <button
          type="button"
          className="btn btn-default"
          disabled={!commonVenue.trim()}
          onClick={fillGrounds}
        >
          Use worksheet field names for unmapped grounds at this venue
        </button>
        <datalist id="grid-league-venues">
          {facilities.locations.map((v) => (
            <option key={v.id} value={v.name}>
              {v.name}
            </option>
          ))}
        </datalist>
        {grid.grounds.map((label) => {
          const g = value.grounds[label] ?? {};
          return (
            <fieldset key={label}>
              <legend>{label}</legend>
              <label>
                <input
                  type="checkbox"
                  checked={!!g.skip}
                  onChange={(e) => mapGround(label, { skip: e.target.checked })}
                />
                Skip this ground
              </label>
              {!g.skip && (
                <>
                  <label>
                    Venue for {label}
                    <input
                      list="grid-league-venues"
                      value={g.location ?? ''}
                      onChange={(e) => mapGround(label, { location: e.target.value })}
                    />
                  </label>
                  <label>
                    Field for {label}
                    <input
                      value={g.field ?? ''}
                      onChange={(e) => mapGround(label, { field: e.target.value })}
                    />
                  </label>
                  <label>
                    Surface for {label}
                    <select
                      value={g.subunit ?? ''}
                      onChange={(e) => mapGround(label, { subunit: e.target.value })}
                    >
                      <option value="">Whole field</option>
                      <option>Half A</option>
                      <option>Half B</option>
                    </select>
                  </label>
                </>
              )}
            </fieldset>
          );
        })}
      </details>
      <details>
        <summary>Map {grid.teamLabels.length} team and activity labels</summary>
        <datalist id="grid-league-divisions">
          {snapshot.divisions.map((d) => (
            <option key={d.id} value={d.name}>
              {d.name}
            </option>
          ))}
        </datalist>
        {grid.teamLabels.map((label) => (
          <fieldset key={label}>
            <legend>{label}</legend>
            <label>
              <input
                type="checkbox"
                checked={value.holds.includes(label)}
                onChange={(e) =>
                  onChange({
                    ...value,
                    holds: e.target.checked
                      ? [...value.holds, label]
                      : value.holds.filter((h) => h !== label),
                  })
                }
              />
              Non-team activity, leave reserved cells out
            </label>
            {!value.holds.includes(label) && (
              <label>
                Division for {label}
                <input
                  list="grid-league-divisions"
                  value={value.teamDivisions[label] ?? ''}
                  onChange={(e) =>
                    onChange({
                      ...value,
                      teamDivisions: { ...value.teamDivisions, [label]: e.target.value },
                    })
                  }
                />
              </label>
            )}
          </fieldset>
        ))}
      </details>
    </section>
  );
}
