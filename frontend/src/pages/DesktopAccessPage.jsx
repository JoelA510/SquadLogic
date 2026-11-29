import { useEffect, useRef, useState } from 'react';
import Button from '../components/ui/Button.jsx';
import { SUPABASE_URL } from '../config.js';
import { readDesktopDescriptor } from '../lib/desktopAuthorization.js';
import { hasDesktopGrant, revokeDesktopGrant } from '../lib/desktopGrant.js';

export default function DesktopAccessPage({ session, account }) {
  const [revision, setRevision] = useState(0);
  const [state, setState] = useState({ phase: 'loading', clientId: '', message: '' });
  const [confirming, setConfirming] = useState(false);
  const busy = useRef(false);
  const mounted = useRef(false);
  const token = session.access_token;
  const sameAccount = account === session.user.id && !session.user.is_anonymous;
  useEffect(() => {
    mounted.current = true;
    return () => {
      mounted.current = false;
    };
  }, []);
  useEffect(() => {
    let current = true;
    if (sameAccount && !busy.current) {
      setState({ phase: 'loading', clientId: '', message: '' });
      void (async () => {
        try {
          const { clientId } = await readDesktopDescriptor(SUPABASE_URL);
          const active = await hasDesktopGrant(token, clientId);
          if (current) setState({ phase: active ? 'active' : 'none', clientId, message: '' });
        } catch (error) {
          if (current) setState({ phase: 'error', clientId: '', message: error.message });
        }
      })();
    }
    return () => {
      current = false;
    };
  }, [sameAccount, token, revision]);

  async function revoke() {
    if (!sameAccount || !confirming || state.phase !== 'active' || busy.current) return;
    busy.current = true;
    setConfirming(false);
    setState({ ...state, phase: 'revoking' });
    try {
      await revokeDesktopGrant(token, state.clientId);
      if (mounted.current) setState({ phase: 'revoked', clientId: '', message: '' });
    } catch (error) {
      if (mounted.current) setState({ phase: 'error', clientId: '', message: error.message });
    } finally {
      busy.current = false;
    }
  }
  return (
    <main className="min-h-screen flex items-center justify-center p-4">
      <section
        className="card w-full max-w-lg p-6 space-y-4"
        aria-labelledby="desktop-access-heading"
      >
        <h1 id="desktop-access-heading">Manage desktop access</h1>
        {!sameAccount ? (
          <p role="alert">
            Open this link from SquadLogic Desktop and sign in to the website with the same account.
          </p>
        ) : (
          <>
            <p>Signed in as {session.user.email || session.user.id}.</p>
            {state.phase === 'loading' && <p role="status">Checking desktop accessâ€¦</p>}
            {state.phase === 'none' && (
              <p role="status">
                This account has no active SquadLogic Desktop grant on this deployment.
              </p>
            )}
            {state.phase === 'revoked' && (
              <p role="status">
                Desktop access revoked. A new desktop sign-in will require your approval.
              </p>
            )}
            {state.phase === 'revoking' && <p role="status">Revoking desktop accessâ€¦</p>}
            {state.phase === 'error' && (
              <>
                <p role="alert">{state.message}</p>
                <Button onClick={() => setRevision((n) => n + 1)}>Check again</Button>
              </>
            )}
            {state.phase === 'active' && (
              <>
                <p>
                  Revoking access stops SquadLogic Desktop from renewing this accountâ€™s sessions
                  on every device connected to this deployment. Downloaded leagues stay on those
                  devices.
                </p>
                <p>
                  To stop remembering only this profile, choose <strong>Forget sign-in</strong> in
                  the desktop app.
                </p>
                <div className="flex flex-wrap gap-3">
                  <Button
                    variant={confirming ? 'secondary' : 'primary'}
                    onClick={() => setConfirming(!confirming)}
                  >
                    {confirming ? 'Cancel' : 'Revoke desktop access'}
                  </Button>
                  {confirming && (
                    <Button variant="danger" onClick={() => void revoke()}>
                      Confirm revocation on all devices
                    </Button>
                  )}
                </div>
              </>
            )}
          </>
        )}
      </section>
    </main>
  );
}
