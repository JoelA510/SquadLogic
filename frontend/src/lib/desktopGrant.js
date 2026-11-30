import { z } from 'zod';
import { SUPABASE_URL, SUPABASE_ANON_KEY } from '../config.js';

const id = z.string().uuid();
const grants = z.array(z.object({ client: z.object({ id }) }));

// Bind this request to the account that saw the confirmation, even if another
// tab switches the browser's active account before the Auth request finishes.
async function request(token, clientId, revoke) {
  const url = new URL('/auth/v1/user/oauth/grants', SUPABASE_URL);
  if (revoke) url.searchParams.set('client_id', id.parse(clientId));
  const response = await fetch(url, {
    method: revoke ? 'DELETE' : 'GET',
    headers: { apikey: SUPABASE_ANON_KEY, Authorization: 'Bearer ' + token },
    credentials: 'omit',
    redirect: 'error',
    cache: 'no-store',
  });
  if (!response.ok) {
    throw new Error(
      response.status === 401 || response.status === 403
        ? 'Sign in to this website with the account used by the desktop app.'
        : 'The website could not check desktop access. Check your connection and try again.'
    );
  }
  return response;
}

export async function hasDesktopGrant(token, clientId) {
  const response = await request(token, clientId, false);
  const parsed = grants.safeParse(await response.json());
  if (!parsed.success)
    throw new Error('The service returned an unreadable list of connected apps.');
  return parsed.data.some((grant) => grant.client.id === clientId);
}

export async function revokeDesktopGrant(token, clientId) {
  await request(token, clientId, true);
  if (await hasDesktopGrant(token, clientId)) {
    throw new Error('Desktop access is still active. Check again before retrying.');
  }
}
