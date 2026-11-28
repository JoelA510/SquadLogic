/**
 * Supabase may deliver a recovery email to the configured site root. Route a
 * password recovery to its form before the auth client consumes the fragment.
 * Supabase still verifies the session supplied by the link.
 * @param {Window} win
 */
export function routeRecoveryLanding(win) {
  const { pathname, search, hash } = win.location;
  if (pathname !== '/' || new URLSearchParams(hash.slice(1)).get('type') !== 'recovery') return;
  win.history.replaceState(win.history.state, '', `/auth/reset-password${search}${hash}`);
}
