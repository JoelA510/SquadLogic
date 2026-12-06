import { useState } from 'react';
import { Link } from 'react-router-dom';
import Button from '../ui/Button.jsx';

export default function DesktopUnassignedPlayers({
  players,
  divisions,
  onAssign,
  busy,
  clearError,
}) {
  const [selection, setSelection] = useState(null);
  if (!players.length) return null;
  function choose(player, divisionId = '') {
    clearError();
    setSelection({ playerId: player.id, divisionId, operationId: crypto.randomUUID() });
  }
  function assign(event) {
    event.preventDefault();
    onAssign(selection);
  }
  return (
    <section aria-labelledby="local-unassigned">
      <h3 id="local-unassigned">Players without a division</h3>
      <p>These registrations need a division before they can be placed on a team.</p>
      <ul>
        {players.map((player) => {
          const name = [player.first_name, player.last_name].filter(Boolean).join(' ');
          const editing = selection?.playerId === player.id;
          return (
            <li key={player.id} className="local-fields">
              <span>{name}</span>
              {Number.isInteger(player.natural_age) && <span>Age {player.natural_age}</span>}
              {onAssign && divisions.length > 0 && (
                <>
                  <span>
                    {player.external_registration_id
                      ? 'Registration ID ' + player.external_registration_id
                      : 'Local player ID ' + player.id}
                  </span>
                  {editing ? (
                    <form
                      className="local-fields"
                      aria-label={'Assign a division for ' + name}
                      onSubmit={assign}
                    >
                      <fieldset disabled={busy} className="local-fields">
                        <label>
                          Division for {name}
                          <select
                            required
                            value={selection.divisionId}
                            onChange={(event) => choose(player, event.target.value)}
                          >
                            <option value="">Choose a division</option>
                            {divisions.map((d) => (
                              <option key={d.id} value={d.id}>
                                {d.name}
                              </option>
                            ))}
                          </select>
                        </label>
                        <p>
                          Save the division assignment, then review the proposed teams before saving
                          a roster.
                        </p>
                        <div className="local-actions">
                          <Button type="submit" disabled={!selection.divisionId}>
                            Save division assignment
                          </Button>
                          <Button
                            variant="secondary"
                            onClick={() => {
                              setSelection(null);
                              clearError();
                            }}
                          >
                            Cancel
                          </Button>
                        </div>
                      </fieldset>
                    </form>
                  ) : (
                    <Button variant="secondary" disabled={busy} onClick={() => choose(player)}>
                      Assign a division
                    </Button>
                  )}
                </>
              )}
            </li>
          );
        })}
      </ul>
      {!divisions.length && onAssign && (
        <Link to="/settings">Create a division in Season settings</Link>
      )}
    </section>
  );
}
