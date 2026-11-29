import { useRef, useState } from 'react';
import Button from '../ui/Button.jsx';
import { useDesktopAction } from './useDesktopAction.js';

function focusOnMount(element) {
  element?.focus();
}

export default function DesktopTeamActions({ team, league, client, onSaved }) {
  const [name, setName] = useState(team.name);
  const [editing, setEditing] = useState(false);
  const [confirmLock, setConfirmLock] = useState(false);
  const [op, setOp] = useState(() => crypto.randomUUID());
  const action = useDesktopAction();
  const returnFocus = useRef(null);
  function focusTrigger(element, trigger) {
    if (element && returnFocus.current === trigger) {
      returnFocus.current = null;
      element.focus();
    }
  }
  function begin() {
    setOp(crypto.randomUUID());
    action.clearError();
  }
  return (
    <div className="local-fields">
      <p>{team.locked ? 'Roster locked' : 'Roster editable'}</p>
      {editing ? (
        <form
          onSubmit={(e) => {
            e.preventDefault();
            void action.run(async () => {
              await client.renameTeam(
                league.id,
                league.seasonId,
                league.revision,
                { teamId: team.id, name: name.trim() },
                op
              );
              onSaved('Team renamed to ' + name.trim() + '.');
            });
          }}
          className="local-fields"
        >
          <fieldset className="local-fields" disabled={action.busy}>
            <label>
              New team name
              <input
                ref={focusOnMount}
                required
                maxLength={160}
                value={name}
                onChange={(e) => {
                  setName(e.target.value);
                  begin();
                }}
              />
            </label>
            <div className="local-actions">
              <Button type="submit" disabled={!name.trim() || name.trim() === team.name}>
                Save team name
              </Button>
              <Button
                variant="ghost"
                onClick={() => {
                  returnFocus.current = 'rename';
                  setEditing(false);
                }}
              >
                Cancel rename
              </Button>
            </div>
          </fieldset>
        </form>
      ) : (
        <Button
          variant="secondary"
          ref={(el) => focusTrigger(el, 'rename')}
          disabled={action.busy || team.locked || confirmLock}
          onClick={() => {
            begin();
            setName(team.name);
            setEditing(true);
          }}
        >
          Rename team
        </Button>
      )}
      {confirmLock ? (
        <>
          <p>
            {team.locked
              ? 'Unlock ' + team.name + ' so administrators can review and apply roster changes?'
              : 'Lock ' + team.name + ' to protect this roster from regeneration and imports?'}
          </p>
          <div className="local-actions">
            <Button
              variant="secondary"
              ref={focusOnMount}
              disabled={action.busy}
              onClick={() => {
                returnFocus.current = 'lock';
                setConfirmLock(false);
              }}
            >
              Cancel
            </Button>
            <Button
              disabled={action.busy}
              onClick={() =>
                void action.run(async () => {
                  await client.setTeamRosterLocked(
                    league.id,
                    league.seasonId,
                    league.revision,
                    { teamId: team.id, locked: !team.locked },
                    op
                  );
                  onSaved(team.name + (team.locked ? ' unlocked.' : ' locked.'));
                })
              }
            >
              {team.locked ? 'Confirm unlock' : 'Confirm lock'}
            </Button>
          </div>
        </>
      ) : (
        <Button
          variant="secondary"
          disabled={action.busy || editing}
          ref={(el) => focusTrigger(el, 'lock')}
          onClick={() => {
            begin();
            setConfirmLock(true);
          }}
        >
          {team.locked ? 'Unlock roster' : 'Lock roster'}
        </Button>
      )}
      {action.error && <p role="alert">{action.error}</p>}
    </div>
  );
}
