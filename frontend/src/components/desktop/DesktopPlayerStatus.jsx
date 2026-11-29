import { useState } from 'react';
import Button from '../ui/Button.jsx';
import { useDesktopAction } from './useDesktopAction.js';

const statuses = {
  active: 'Active',
  waitlist: 'Waitlist',
  inactive: 'Inactive',
  pending: 'Pending',
};
export default function DesktopPlayerStatus({ player, league, client, team, onSaved }) {
  const [choice, setChoice] = useState(player.status ?? 'active');
  const [operation, setOperation] = useState(() => crypto.randomUUID());
  const action = useDesktopAction();
  function save(event) {
    event.preventDefault();
    void action.run(async () => {
      await client.setPlayerStatus(
        league.id,
        league.seasonId,
        league.revision,
        { playerId: player.id, status: choice },
        operation
      );
      onSaved('Registration status saved for ' + player.first_name + ' ' + player.last_name + '.');
    });
  }
  return (
    <form onSubmit={save} className="local-fields">
      <fieldset className="local-fields" disabled={action.busy || league.status === 'completed'}>
        <label>
          Registration status
          <select
            value={choice}
            onChange={(e) => {
              setChoice(e.target.value);
              setOperation(crypto.randomUUID());
              action.clearError();
            }}
          >
            {Object.entries(statuses).map(([key, label]) => (
              <option key={key} value={key}>
                {label}
              </option>
            ))}
          </select>
        </label>
        {team && (
          <p>The current seat on {team.name} is retained when registration status changes.</p>
        )}
        <Button type="submit" variant="secondary" disabled={choice === (player.status ?? 'active')}>
          Save registration status
        </Button>
      </fieldset>
      {action.error && <p role="alert">{action.error}</p>}
    </form>
  );
}
