import { useState } from 'react';
import Button from '../ui/Button.jsx';
import Modal from '../ui/Modal.jsx';
import { useDesktopAction } from './useDesktopAction.js';

export default function DesktopProfileSettings({ profile, changeLock, onClose }) {
  const [kind, setKind] = useState(profile.protected ? 'password' : 'pin');
  const [oldSecret, setOld] = useState('');
  const [secret, setSecret] = useState('');
  const [repeat, setRepeat] = useState('');
  const [requestId, setRequestId] = useState(() => crypto.randomUUID());
  const action = useDesktopAction();

  function save(event) {
    event.preventDefault();
    void action.run(async () => {
      if (kind !== 'none' && secret !== repeat)
        throw new Error('The new credentials do not match. Enter them again.');
      await changeLock(
        profile.protected ? oldSecret : null,
        kind === 'none' ? null : secret,
        requestId
      );
      onClose('Profile lock updated.');
    });
  }

  return (
    <Modal
      open
      title="Change profile lock"
      onClose={() => {
        if (!action.busy) onClose('');
      }}
    >
      <form
        onSubmit={save}
        onChange={() => setRequestId(crypto.randomUUID())}
        className="local-panel"
      >
        <p>
          {profile.name}{' '}
          {profile.protected
            ? 'uses a profile lock on this PC.'
            : 'can currently be opened without a PIN or password.'}
        </p>
        <fieldset disabled={action.busy} className="local-fields">
          {profile.protected && (
            <label>
              Current PIN or password
              <input
                required
                type="password"
                maxLength={128}
                autoComplete="off"
                value={oldSecret}
                onChange={(e) => setOld(e.target.value)}
              />
            </label>
          )}
          <label>
            New profile lock
            <select
              value={kind}
              onChange={(e) => {
                setKind(e.target.value);
                setSecret('');
                setRepeat('');
              }}
            >
              <option value="none">None</option>
              <option value="pin">PIN</option>
              <option value="password">Password</option>
            </select>
          </label>
          {kind === 'none' ? (
            <p>Anyone using this Windows account will be able to open this profile.</p>
          ) : (
            <>
              <label>
                {kind === 'pin'
                  ? 'New PIN (at least 6 digits)'
                  : 'New password (at least 8 characters)'}
                <input
                  type="password"
                  required
                  maxLength={128}
                  minLength={kind === 'pin' ? 6 : 8}
                  inputMode={kind === 'pin' ? 'numeric' : 'text'}
                  pattern={kind === 'pin' ? '[0-9]{6,128}' : undefined}
                  autoComplete="off"
                  value={secret}
                  onChange={(e) => setSecret(e.target.value)}
                />
              </label>
              <label>
                {kind === 'pin' ? 'Confirm new PIN' : 'Confirm new password'}
                <input
                  type="password"
                  required
                  maxLength={128}
                  autoComplete="off"
                  value={repeat}
                  onChange={(e) => setRepeat(e.target.value)}
                />
              </label>
            </>
          )}
          <div className="local-actions">
            <Button type="submit">Save profile lock</Button>
            <Button variant="secondary" onClick={() => onClose('')}>
              Cancel
            </Button>
          </div>
        </fieldset>
        {action.error && <p role="alert">{action.error}</p>}
      </form>
    </Modal>
  );
}
