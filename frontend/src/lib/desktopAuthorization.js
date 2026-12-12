import { z } from 'zod';
import {
  isDesktopDescriptorContentType,
  parseDesktopDeploymentDescriptor,
} from '@squadlogic/core/desktop/deployment.js';

// GoTrue's authorization request reference is opaque. Account and client IDs are UUIDs.
const authId = z.string().regex(/^[A-Za-z0-9._~-]{16,128}$/);
const localCallback = 'http://127.0.0.1:47963/desktop/callback';
const details = z.object({
  authorization_id: authId,
  redirect_uri: z.literal(localCallback),
  user: z.object({ id: z.uuid(), email: z.string() }),
  client: z.object({ id: z.uuid(), name: z.string().trim().min(1).max(160) }),
  scope: z.string().max(100),
});
const permittedScopes = new Set(['openid', 'profile', 'email']);

export function authorizationRequestId(search) {
  const values = new URLSearchParams(search).getAll('authorization_id');
  return values.length === 1 && authId.safeParse(values[0]).success ? values[0] : null;
}

export async function readDesktopDescriptor(apiOrigin, fetcher = fetch) {
  const response = await fetcher('/.well-known/squadlogic-desktop.json', {
    credentials: 'omit',
    cache: 'no-store',
    redirect: 'error',
  });
  if (!response.ok || !isDesktopDescriptorContentType(response.headers.get('content-type')))
    throw new Error(
      'Desktop sign-in is not configured on this deployment. Ask its administrator to publish the desktop connection settings.'
    );
  const allowLocalTest =
    window.location.protocol === 'http:' &&
    ['127.0.0.1', '[::1]'].includes(window.location.hostname);
  return parseDesktopDeploymentDescriptor(await response.json(), apiOrigin, { allowLocalTest });
}

export function checkedDesktopReturn(raw) {
  let url;
  try {
    url = new URL(raw);
  } catch (error) {
    if (!(error instanceof TypeError)) throw error;
  }
  const safe =
    url &&
    !url.username &&
    !url.password &&
    !url.hash &&
    url.origin + url.pathname === localCallback;
  if (!safe)
    throw new Error(
      'The authorization response did not identify the registered SquadLogic desktop callback.'
    );
  const params = url.searchParams;
  const state = params.getAll('state');
  const allowed = new Set(['code', 'state', 'error', 'error_description', 'error_uri']);
  const code = params.getAll('code'),
    error = params.getAll('error');
  if (
    state.length !== 1 ||
    !/^[a-zA-Z0-9._~-]{16,256}$/.test(state[0]) ||
    code.length + error.length !== 1 ||
    !(code[0] || error[0]) ||
    [...params.keys()].some((key) => !allowed.has(key) || params.getAll(key).length !== 1)
  )
    throw new Error(
      'The authorization response is incomplete. Start a new connection from SquadLogic.'
    );
  // Keep the provider's redirect registration and the direct installer's loopback
  // flow. Only the isolated client generates this versioned 32-byte nonce.
  if (/^ac1\.[a-zA-Z0-9_-]{43}$/.test(state[0])) {
    const target = 'tech.secureyour.squadlogic:/desktop/callback?state=' + state[0];
    if (error[0] === 'access_denied') return target + '&error=access_denied';
    if (code[0] && /^[a-zA-Z0-9._~-]{1,2048}$/.test(code[0])) return target + '&code=' + code[0];
    throw new Error('The desktop response is invalid. Start a new connection from SquadLogic.');
  }
  return url.href;
}

export function readDesktopAuthorization(value, { authorizationId, userId, clientId }) {
  if (value && typeof value === 'object' && 'redirect_url' in value)
    return { redirect: checkedDesktopReturn(value.redirect_url) };
  const parsed = details.safeParse(value);
  if (
    !parsed.success ||
    parsed.data.authorization_id !== authorizationId ||
    parsed.data.user.id !== userId ||
    parsed.data.client.id !== clientId
  )
    throw new Error(
      'This request does not match your account and the registered desktop app. Start a new connection from SquadLogic.'
    );
  const scopes = parsed.data.scope.split(/\s+/).filter(Boolean);
  if (!scopes.length || scopes.some((scope) => !permittedScopes.has(scope)))
    throw new Error('The desktop request includes an unsupported permission.');
  return { name: parsed.data.client.name, email: parsed.data.user.email, scopes };
}
