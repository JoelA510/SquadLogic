import { useEffect, useState } from 'react';
import Button from '../ui/Button.jsx';
import Modal from '../ui/Modal.jsx';
import { useDesktopAction } from './useDesktopAction.js';

export default function DesktopConnections({
  client,
  profile,
  onClose,
  onKeepOffline = undefined,
}) {
  const [list, setList] = useState(null);
  const [attempt, setAttempt] = useState(null);
  const [orgs, setOrgs] = useState(null);
  const [org, setOrg] = useState('');
  const [remember, setRemember] = useState(false);
  const [keepOffline, setKeepOffline] = useState(true);
  const [personal, setPersonal] = useState(false);
  const [deployment, setDeployment] = useState({ apiOrigin: '', authOrigin: '', publicKey: '' });
  const [confirmation, setConfirmation] = useState(null);
  const [message, setMessage] = useState('');
  const [readError, setReadError] = useState('');
  const [refresh, setRefresh] = useState(0);
  const [pollRetry, setPollRetry] = useState(0);
  const action = useDesktopAction();
  function load() {
    setReadError('');
    setRefresh((value) => value + 1);
  }
  useEffect(() => {
    let current = true;
    client
      .list()
      .then(({ connections }) => {
        if (current) setList(connections);
      })
      .catch((err) => {
        if (current) setReadError(err.message || 'Could not read saved connections.');
      });
    return () => {
      current = false;
    };
  }, [client, refresh]);
  useEffect(() => {
    if (!attempt || orgs !== null) return;
    let alive = true;
    let timer;
    async function poll() {
      try {
        const result = await client.poll(attempt);
        if (!alive) return;
        switch (result.status) {
          case 'waiting':
            timer = setTimeout(poll, 1000);
            break;
          case 'restartRequired':
            setAttempt(null);
            setReadError('');
            setMessage(result.message + ' Start a new sign-in from this profile.');
            break;
          case 'chooseOrganization':
            setOrgs(result.organizations);
            setOrg('');
            setMessage('Choose an organization for this profile.');
            break;
          default:
            setAttempt(null);
            setMessage(
              result.status === 'denied'
                ? 'Desktop sign-in was denied.'
                : 'The sign-in request expired. Start it again.'
            );
            break;
        }
      } catch (cause) {
        if (alive) setReadError(cause.message || 'Could not check the browser sign-in.');
      }
    }
    void poll();
    return () => {
      alive = false;
      clearTimeout(timer);
    };
  }, [client, attempt, orgs, pollRetry]);
  function start(official) {
    void action.run(async () => {
      setReadError('');
      setMessage('');
      setConfirmation(null);
      const response = official
        ? await client.beginOfficial()
        : await client.begin(
            Object.fromEntries(
              Object.entries(deployment).map(([key, value]) => [key, value.trim()])
            )
          );
      setPersonal(false);
      setOrgs(null);
      setRemember(false);
      setAttempt(response.attemptId);
      setMessage('Complete sign-in in your system browser.');
    });
  }
  function cancel(close = false) {
    if (action.busy) return;
    void action.run(async () => {
      if (attempt) await client.cancel(attempt);
      setAttempt(null);
      setOrgs(null);
      setReadError('');
      setMessage('Sign-in canceled.');
      if (close) onClose();
    });
  }
  function manage(type, row) {
    void action.run(async () => {
      await client.manage(type, row.connectionId);
      setConfirmation(null);
      setMessage(
        type === 'forget'
          ? 'Saved sign-in forgotten.'
          : type === 'disconnect'
            ? 'Working offline.'
            : 'Organization connection resumed.'
      );
      load();
    });
  }
  return (
    <Modal
      open
      title="Organization connections"
      onClose={() => {
        if (action.busy) return;
        if (attempt) cancel(true);
        else onClose();
      }}
    >
      <div className="local-fields">
        <p>Local profile Â· {profile.name}</p>
        {message && <p role="status">{message}</p>}
        {action.error && <p role="alert">{action.error}</p>}
        {readError && (
          <>
            <p role="alert">{readError}</p>
            <Button
              variant="secondary"
              onClick={() => {
                load();
                setPollRetry((value) => value + 1);
              }}
            >
              Retry connection check
            </Button>
          </>
        )}
        {attempt ? (
          <>
            {orgs !== null &&
              (orgs.length ? (
                <form
                  className="local-fields"
                  onSubmit={(e) => {
                    e.preventDefault();
                    void action.run(async () => {
                      const result = await client.select(attempt, org, remember);
                      if (result.connection.organizationId !== org)
                        throw new Error(
                          'The sign-in receipt named another organization. Reopen connections before using it.'
                        );
                      setAttempt(null);
                      setOrgs(null);
                      setMessage('Connected to ' + result.connection.organizationName + '.');
                      load();
                      if (onKeepOffline && keepOffline) onKeepOffline(result.connection);
                      else if (onKeepOffline && !keepOffline) {
                        await client.openWorkspace(result.connection.connectionId);
                        setMessage(
                          'Opened ' + result.connection.organizationName + ' in your browser.'
                        );
                      }
                    });
                  }}
                >
                  <fieldset disabled={action.busy} className="local-fields">
                    <label>
                      Organization
                      <select required value={org} onChange={(e) => setOrg(e.target.value)}>
                        <option value="">Choose an organization</option>
                        {orgs.map((o) => (
                          <option key={o.organizationId} value={o.organizationId}>
                            {o.name} Â· {o.role}
                          </option>
                        ))}
                      </select>
                    </label>
                    <label className="local-check">
                      <input
                        type="checkbox"
                        checked={remember}
                        onChange={(e) => setRemember(e.target.checked)}
                      />
                      Remember this sign-in for {profile.name}
                    </label>
                    {onKeepOffline && (
                      <label className="local-check">
                        <input
                          type="checkbox"
                          checked={keepOffline}
                          onChange={(e) => setKeepOffline(e.target.checked)}
                        />
                        Keep an offline copy on this PC
                      </label>
                    )}
                    {onKeepOffline && (
                      <p>
                        {keepOffline
                          ? 'Review the download before saving the league to this profile.'
                          : 'The organization will open in your browser. You can download a league later.'}
                      </p>
                    )}
                    <Button type="submit" disabled={!org}>
                      Use selected organization
                    </Button>
                  </fieldset>
                </form>
              ) : (
                <p>This account has no available organization on this deployment.</p>
              ))}
            <Button variant="secondary" disabled={action.busy} onClick={() => cancel()}>
              Cancel sign-in
            </Button>
          </>
        ) : (
          <>
            {list === null && !readError && <p role="status">Reading saved connectionsâ€¦</p>}
            {list?.map((row) => (
              <section key={row.connectionId} className="card local-panel">
                <h3>{row.organizationName}</h3>
                <p>
                  {row.apiOrigin} Â· {row.role} Â· {row.connected ? 'Connected' : 'Offline'} Â·{' '}
                  {row.remembered
                    ? 'Remembered on this profile'
                    : row.renewable
                      ? 'This session Â· sign-in can be renewed until this profile locks'
                      : 'This session'}
                </p>
                {confirmation === row.connectionId ? (
                  <>
                    <p>Forget the saved sign-in for {row.organizationName} on this profile?</p>
                    <div className="local-actions">
                      <Button
                        variant="secondary"
                        disabled={action.busy}
                        onClick={() => setConfirmation(null)}
                      >
                        Keep connection
                      </Button>
                      <Button
                        variant="danger"
                        disabled={action.busy}
                        onClick={() => manage('forget', row)}
                      >
                        Confirm forget
                      </Button>
                    </div>
                  </>
                ) : (
                  <div className="local-actions">
                    {(row.connected || row.renewable) && (
                      <Button
                        variant="secondary"
                        disabled={action.busy}
                        onClick={() => manage(row.connected ? 'disconnect' : 'resume', row)}
                      >
                        {row.connected ? 'Work offline' : 'Reconnect'}
                      </Button>
                    )}
                    {row.remembered && (
                      <Button
                        variant="ghost"
                        disabled={action.busy}
                        onClick={() => setConfirmation(row.connectionId)}
                      >
                        Forget sign-in
                      </Button>
                    )}
                    {row.connected && (
                      <Button
                        variant="secondary"
                        disabled={action.busy}
                        onClick={() =>
                          void action.run(async () => {
                            await client.openWorkspace(row.connectionId);
                            setMessage('Opened ' + row.organizationName + ' in your browser.');
                          })
                        }
                      >
                        Open organization in browser
                      </Button>
                    )}
                    {(row.connected || row.renewable) && (
                      <Button
                        variant="ghost"
                        disabled={action.busy}
                        onClick={() =>
                          void action.run(async () => {
                            await client.openAccessManagement(row.connectionId);
                            setMessage('Opened desktop access settings in your browser.');
                          })
                        }
                      >
                        Manage desktop access in browser
                      </Button>
                    )}
                  </div>
                )}
              </section>
            ))}
            {!personal ? (
              <div className="local-actions">
                <Button disabled={action.busy} onClick={() => start(true)}>
                  Sign in to official SquadLogic
                </Button>
                <Button
                  variant="secondary"
                  disabled={action.busy}
                  onClick={() => setPersonal(true)}
                >
                  Add personal deployment
                </Button>
              </div>
            ) : (
              <form
                onSubmit={(e) => {
                  e.preventDefault();
                  start(false);
                }}
                className="local-fields"
              >
                <fieldset className="local-fields" disabled={action.busy}>
                  <legend>Personal deployment</legend>
                  {[
                    ['authOrigin', 'SquadLogic website', 'url'],
                    ['apiOrigin', 'Supabase project URL', 'url'],
                    ['publicKey', 'Publishable or public anon key', 'text'],
                  ].map(([key, label, type]) => (
                    <label key={key}>
                      {label}
                      <input
                        required
                        type={type}
                        autoComplete="off"
                        value={deployment[key]}
                        onChange={(e) => setDeployment({ ...deployment, [key]: e.target.value })}
                      />
                    </label>
                  ))}
                  <div className="local-actions">
                    <Button type="submit">Open browser sign-in</Button>
                    <Button variant="secondary" onClick={() => setPersonal(false)}>
                      Cancel
                    </Button>
                  </div>
                </fieldset>
              </form>
            )}
          </>
        )}
        {!attempt && (
          <Button variant="ghost" disabled={action.busy} onClick={onClose}>
            Close connections
          </Button>
        )}
      </div>
    </Modal>
  );
}
