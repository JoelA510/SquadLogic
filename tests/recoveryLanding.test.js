import { afterEach, describe, expect, it } from 'vitest';
import { routeRecoveryLanding } from '../frontend/src/lib/recoveryLanding.js';

afterEach(() => window.history.replaceState(null, '', '/'));

describe('where the email recipient lands', () => {
  it('keeps the provider callback intact when a recovery falls back to the site root', () => {
    const callback = '?source=email#type=recovery&provider_parameter=opaque';
    window.history.replaceState({ existing: true }, '', '/' + callback);
    routeRecoveryLanding(window);
    expect(window.location.pathname).toBe('/auth/reset-password');
    expect(window.location.search + window.location.hash).toBe(callback);
    expect(window.history.state).toEqual({ existing: true });
  });

  it.each(['/', '/#type=signup', '/invite/example#type=recovery', '/auth/reset-password'])(
    'keeps the original destination for %s',
    (path) => {
      window.history.replaceState(null, '', path);
      routeRecoveryLanding(window);
      expect(window.location.pathname + window.location.hash).toBe(path);
    }
  );
});
