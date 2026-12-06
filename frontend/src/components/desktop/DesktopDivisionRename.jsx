import { useState } from 'react';
import Button from '../ui/Button.jsx';
import Modal from '../ui/Modal.jsx';
import { useDesktopAction } from './useDesktopAction.js';

export default function DesktopDivisionRename({ division, league, client, onSaved }) {
  const [open, setOpen] = useState(false);
  const [name, setName] = useState(division.name);
  const [gender, setGender] = useState(division.gender_policy || '');
  const [operationId, setOperationId] = useState('');
  const action = useDesktopAction();
  function begin() {
    setName(division.name);
    setGender(division.gender_policy || '');
    setOperationId(crypto.randomUUID());
    action.clearError();
    setOpen(true);
  }
  return (
    <>
      <Button variant="secondary" onClick={begin}>
        Rename {division.name}
      </Button>
      <Modal
        open={open}
        onClose={() => {
          if (!action.busy) setOpen(false);
        }}
        title={'Rename ' + division.name}
      >
        <form
          className="local-fields"
          onSubmit={(event) => {
            event.preventDefault();
            void action.run(async () => {
              await client.renameDivision(
                league.id,
                league.seasonId,
                league.revision,
                division.id,
                name.trim(),
                gender,
                operationId
              );
              setOpen(false);
              onSaved(
                'Division saved as ' +
                  name.trim() +
                  '. Review generated team names in Teams and rosters.'
              );
            });
          }}
        >
          <fieldset className="local-fields" disabled={action.busy}>
            <label>
              Division name
              <input
                required
                maxLength={160}
                value={name}
                onChange={(event) => {
                  setName(event.target.value);
                  setOperationId(crypto.randomUUID());
                }}
              />
            </label>
            <label>
              Division gender policy
              <select
                value={gender}
                required
                onChange={(event) => {
                  setGender(event.target.value);
                  setOperationId(crypto.randomUUID());
                }}
              >
                <option value="">Choose a policy</option>
                <option value="boys">Boys</option>
                <option value="girls">Girls</option>
                <option value="coed">Coed</option>
              </select>
            </label>
            <p>
              Players, teams and fixtures keep this division. Future imports can use its previous
              name.
            </p>
            <Button
              type="submit"
              disabled={
                !name.trim() ||
                !gender ||
                (name.trim() === division.name && gender === division.gender_policy)
              }
            >
              Save division
            </Button>
          </fieldset>
          {action.error && <p role="alert">{action.error}</p>}
        </form>
      </Modal>
    </>
  );
}
