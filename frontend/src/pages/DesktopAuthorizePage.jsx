import { useEffect, useRef, useState } from 'react';
import { supabase } from '../lib/supabaseClient.js';
import { SUPABASE_URL } from '../config.js';
import Button from '../components/ui/Button.jsx';
import {
  checkedDesktopReturn,
  readDesktopAuthorization,
  readDesktopDescriptor,
} from '../lib/desktopAuthorization.js';

const navigateTo = (url) => window.location.assign(url);

/** @param {{
 * authorizationId: string|null,
 * session: {user:{id:string,is_anonymous?:boolean}},
 * client?: {auth:{oauth?: Pick<typeof supabase.auth.oauth, 'getAuthorizationDetails'|'approveAuthorization'|'denyAuthorization'>}},
 * readDescriptor?: (apiOrigin:string)=>Promise<{clientId:string}>,
 * returnToApp?: (url:string)=>void,
 * apiOrigin?: string
 * }} props */
export default function DesktopAuthorizePage({
  authorizationId,
  session,
  client = supabase,
  readDescriptor = readDesktopDescriptor,
  returnToApp = navigateTo,
  apiOrigin = SUPABASE_URL,
}) {
  const [details, setDetails] = useState(null);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const [attempt, setAttempt] = useState(0);
  const active = useRef(false);
  const generation = useRef(0);
  const userId = session?.user?.id;
  const anonymous = session?.user?.is_anonymous;
  useEffect(() => {
    let live = true;
    generation.current += 1;
    async function load() {
      if (!authorizationId)
        throw new Error('Start a new connection from SquadLogic to open a valid sign-in request.');
      if (!userId || anonymous)
        throw new Error('Sign in with an organization account to connect the desktop app.');
      if (!client.auth.oauth) throw new Error('Desktop sign-in is unavailable on this deployment.');
      const descriptor = await readDescriptor(apiOrigin);
      // An already-approved request can return a one-use authorization code.
      // A discarded effect must never consume that response.
      if (!live) return;
      const { data, error } = await client.auth.oauth.getAuthorizationDetails(authorizationId);
      if (error)
        throw new Error(
          'The sign-in request expired or could not be read. Start a new connection from SquadLogic.'
        );
      const value = readDesktopAuthorization(data, {
        authorizationId,
        userId,
        clientId: descriptor.clientId,
      });
      if (live) setDetails(value);
    }
    setDetails(null);
    setError('');
    setBusy(false);
    active.current = false;
    load().catch((cause) => {
      if (live) setError(cause.message || 'Could not open the sign-in request.');
    });
    return () => {
      live = false;
      generation.current += 1;
    };
  }, [authorizationId, userId, anonymous, client, apiOrigin, readDescriptor, attempt]);

  async function decide(allow) {
    if (active.current || !details) return;
    active.current = true;
    setBusy(true);
    setError('');
    const started = generation.current;
    try {
      if ('redirect' in details) {
        returnToApp(details.redirect);
        return;
      }
      const method = allow ? 'approveAuthorization' : 'denyAuthorization';
      const { data, error } = await client.auth.oauth[method](authorizationId, {
        skipBrowserRedirect: true,
      });
      if (generation.current !== started) return;
      if (error)
        throw new Error(
          'The decision could not be confirmed. Reopen the connection request to check its status.'
        );
      returnToApp(checkedDesktopReturn(data?.redirect_url));
    } catch (cause) {
      if (generation.current === started) {
        setDetails(null);
        setError(cause.message || 'The desktop app could not be reached.');
      }
    } finally {
      if (generation.current === started) {
        active.current = false;
        setBusy(false);
      }
    }
  }
  return (
    <main className="min-h-screen flex items-center justify-center p-4">
      <section
        className="card w-full max-w-lg p-6 space-y-4"
        aria-labelledby="desktop-signin-heading"
      >
        <h1 id="desktop-signin-heading">Connect SquadLogic Desktop</h1>
        {error ? (
          <>
            <p role="alert">{error}</p>
            {authorizationId && (
              <Button variant="secondary" onClick={() => setAttempt((n) => n + 1)}>
                Recheck request
              </Button>
            )}
          </>
        ) : !details ? (
          <p role="status">Checking the sign-in request…</p>
        ) : 'redirect' in details ? (
          <>
            <p>
              You previously approved this desktop connection. Return to the app to choose your
              organization.
            </p>
            <Button disabled={busy} onClick={() => void decide(true)}>
              Return to SquadLogic
            </Button>
          </>
        ) : (
          <>
            <p>
              {details.name} is requesting access as {details.email}. The desktop app can read or
              change league records according to your organization role.
            </p>
            <p>
              You’ll choose the organization in the desktop app. You can disconnect it there at any
              time.
            </p>
            <div className="flex flex-wrap gap-3">
              <Button disabled={busy} onClick={() => void decide(true)}>
                Allow desktop sign-in
              </Button>
              <Button variant="secondary" disabled={busy} onClick={() => void decide(false)}>
                Deny request
              </Button>
            </div>
          </>
        )}
      </section>
    </main>
  );
}
