import { useEffect, useState } from 'react';
import { z } from 'zod';
import { invokeDesktop } from '../../lib/desktopNative.js';
import Button from '../ui/Button.jsx';
import { useDesktopAction } from './useDesktopAction.js';

const profileSchema = z.object({
  id: z.string().uuid(),
  name: z.string().min(1),
  protected: z.boolean(),
  unavailable: z.boolean().optional(),
});
const unlockedSchema = z.object({ profile: profileSchema, session: z.string().min(1) });

export default function DesktopProfileGate({ children, invoke = invokeDesktop, footer = null }) {
  const [profiles, setProfiles] = useState(null);
  const [unlocked, setUnlocked] = useState(null);
  const [mode, setMode] = useState('list');
  const [selected, setSelected] = useState(null);
  const [name, setName] = useState('');
  const [lockType, setLockType] = useState('none');
  const [secret, setSecret] = useState('');
  const [requestId, setRequestId] = useState(null);
  const [attempt, setAttempt] = useState(0);
  const [listError, setListError] = useState('');
  const action = useDesktopAction();

  useEffect(() => {
    let current = true;
    if (unlocked) return;
    invoke('list_local_profiles')
      .then((value) => {
        const items = z.array(profileSchema).parse(value);
        if (current) setProfiles(items);
      })
      .catch(() => {
        if (current) setListError('Your local profiles could not be read.');
      });
    return () => {
      current = false;
    };
  }, [invoke, unlocked, attempt]);

  function chooseMode(next) {
    setMode(next);
    setRequestId(next === 'create' ? crypto.randomUUID() : null);
    setSelected(null);
    setName('');
    setLockType('none');
    setSecret('');
    action.clearError();
  }

  async function enter(command, args) {
    const result = unlockedSchema.parse(await invoke(command, args));
    if (command === 'unlock_local_profile' && result.profile.id !== args.id)
      throw new Error('The opened profile did not match the selected profile.');
    if (command === 'create_local_profile' && result.profile.id !== args.requestId)
      throw new Error('The created profile did not match the requested profile.');
    chooseMode('list');
    setUnlocked(result);
  }

  if (unlocked) {
    const changeLock = async (currentSecret, newSecret, requestId) => {
      const profile = profileSchema.parse(
        await invoke('change_local_profile_lock', {
          session: unlocked.session,
          currentSecret,
          newSecret,
          requestId,
        })
      );
      if (profile.id !== unlocked.profile.id || profile.protected !== (newSecret !== null))
        throw new Error('The updated profile lock could not be confirmed.');
      setUnlocked({ ...unlocked, profile });
    };
    const lock = () =>
      action.run(async () => {
        setMode('locking');
        try {
          await invoke('lock_local_profile', { session: unlocked.session });
        } catch (error) {
          if (!(error instanceof Error && error.message.startsWith('LOCAL_LOCKED:'))) throw error;
        }
        setProfiles(null);
        setListError('');
        chooseMode('list');
        setUnlocked(null);
      });
    if (mode === 'locking') {
      return (
        <>
          <main className="local-main local-narrow">
            <h1>Lock profile</h1>
            {action.error ? (
              <>
                <p role="alert">{action.error}</p>
                <Button onClick={lock} disabled={action.busy}>
                  Retry lock
                </Button>
              </>
            ) : (
              <p role="status">Locking the local profile…</p>
            )}
          </main>
          {footer}
        </>
      );
    }
    return (
      <>
        {action.error && <p role="alert">{action.error}</p>}
        {children(unlocked, lock, changeLock)}
      </>
    );
  }

  function submit(event) {
    event.preventDefault();
    if (mode === 'create') {
      void action.run(() =>
        enter('create_local_profile', {
          name: name.trim(),
          secret: lockType === 'none' ? null : secret,
          requestId,
        })
      );
    } else if (selected) {
      void action.run(() => enter('unlock_local_profile', { id: selected.id, secret }));
    }
  }

  return (
    <>
      <main className="local-main local-narrow">
        <h1>SquadLogic Desktop</h1>
        {mode === 'list' ? (
          <section className="card local-panel" aria-labelledby="local-profiles">
            <h2 id="local-profiles">Local profiles</h2>
            {listError ? (
              <>
                <p role="alert">{listError}</p>
                <Button
                  variant="secondary"
                  onClick={() => {
                    setListError('');
                    setAttempt((n) => n + 1);
                  }}
                >
                  Retry
                </Button>
              </>
            ) : profiles === null ? (
              <p role="status">Opening local profiles…</p>
            ) : (
              <>
                {profiles.length === 0 && <p>Create a profile to manage a league on this PC.</p>}
                {profiles.map((profile) => (
                  <div className="local-row" key={profile.id}>
                    <Button
                      variant="secondary"
                      data-profile-id={profile.id}
                      disabled={action.busy || profile.unavailable}
                      onClick={() => {
                        if (profile.protected) {
                          chooseMode('unlock');
                          setSelected(profile);
                        } else {
                          void action.run(() =>
                            enter('unlock_local_profile', { id: profile.id, secret: null })
                          );
                        }
                      }}
                    >
                      {profile.name}
                      {profiles.some(
                        (other) => other.id !== profile.id && other.name === profile.name
                      ) && ' · ' + profile.id.slice(-6)}
                    </Button>
                    {profile.unavailable ? (
                      <small>The profile could not be opened. Recover from a league backup.</small>
                    ) : (
                      profile.protected && <small>Locked</small>
                    )}
                  </div>
                ))}
                <Button disabled={action.busy} onClick={() => chooseMode('create')}>
                  Create local profile
                </Button>
              </>
            )}
            <details>
              <summary className="cursor-pointer font-semibold py-1">
                Windows permissions and offline use
              </summary>
              <div className="local-fields mt-3">
                <p>
                  SquadLogic runs without administrator rights. Like other desktop apps, it can read
                  and write files your Windows account can access.
                </p>
                <p>
                  Keep Organization connections unused to work locally. The league database is
                  encrypted. Protect original spreadsheets and exported reports separately, and keep
                  them outside cloud-synced folders.
                </p>
                <p>
                  If you connect, an outgoing review sends proposed changes to the selected
                  organization before you confirm. Canceling cannot recall those records.
                </p>
                <p>
                  <strong>Try it offline.</strong> Disconnect this PC from the internet. Create a
                  test profile and league with invented names. Quit and reopen SquadLogic, then
                  check that the league reopens before reconnecting. Windows and WebView2 may check
                  for updates when online.
                </p>
              </div>
            </details>
          </section>
        ) : (
          <form className="card local-panel" onSubmit={submit}>
            <h2>{mode === 'create' ? 'Create local profile' : 'Unlock ' + selected.name}</h2>
            {mode === 'create' && (
              <>
                <label>
                  Profile name
                  <input
                    required
                    maxLength={80}
                    value={name}
                    onChange={(event) => setName(event.target.value)}
                  />
                </label>
                <label>
                  Profile lock
                  <select
                    value={lockType}
                    onChange={(event) => {
                      setLockType(event.target.value);
                      setSecret('');
                    }}
                  >
                    <option value="none">None</option>
                    <option value="pin">PIN</option>
                    <option value="password">Password</option>
                  </select>
                </label>
                {lockType !== 'none' && (
                  <p className="local-caption">
                    Keep a portable league backup so you can recover your work if you forget your{' '}
                    {lockType === 'pin' ? 'PIN' : 'password'}.
                  </p>
                )}
              </>
            )}
            {(mode === 'unlock' || lockType !== 'none') && (
              <label>
                {mode === 'unlock'
                  ? 'PIN or password'
                  : lockType === 'pin'
                    ? 'PIN (at least 6 digits)'
                    : 'Password (at least 8 characters)'}
                <input
                  type="password"
                  required
                  maxLength={128}
                  minLength={mode === 'unlock' ? 1 : lockType === 'pin' ? 6 : 8}
                  pattern={mode === 'create' && lockType === 'pin' ? '[0-9]{6,128}' : undefined}
                  inputMode={lockType === 'pin' ? 'numeric' : 'text'}
                  autoComplete="off"
                  value={secret}
                  onChange={(event) => setSecret(event.target.value)}
                />
              </label>
            )}
            <div className="local-actions">
              <Button type="submit" disabled={action.busy}>
                {mode === 'create' ? 'Create profile' : 'Unlock profile'}
              </Button>
              <Button variant="secondary" disabled={action.busy} onClick={() => chooseMode('list')}>
                Cancel
              </Button>
            </div>
          </form>
        )}
        {action.error && <p role="alert">{action.error}</p>}
      </main>
      {footer}
    </>
  );
}
