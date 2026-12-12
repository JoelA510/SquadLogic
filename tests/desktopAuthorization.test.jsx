import { describe, it, expect, vi } from 'vitest';
import { StrictMode } from 'react';
import { render, screen, fireEvent, waitFor } from '@testing-library/react';
import DesktopAuthorizePage from '../frontend/src/pages/DesktopAuthorizePage.jsx';
import {
  authorizationRequestId,
  checkedDesktopReturn,
  readDesktopDescriptor,
} from '../frontend/src/lib/desktopAuthorization.js';

const authorizationId = crypto.randomUUID().replaceAll('-', ''),
  clientId = crypto.randomUUID(),
  userId = crypto.randomUUID();
const redirect = 'http://127.0.0.1:47963/desktop/callback';
const state = 'f'.repeat(48);
const session = { user: { id: userId, is_anonymous: false } };
const request = {
  authorization_id: authorizationId,
  redirect_uri: redirect,
  scope: 'openid email',
  user: { id: userId, email: 'admin@example.test' },
  client: { id: clientId, name: 'SquadLogic Desktop' },
};
const options = {
  authorizationId,
  session,
  apiOrigin: 'https://sample.supabase.co',
  readDescriptor: async () => ({ clientId }),
  returnToApp: vi.fn(),
};
describe('desktop OAuth consent', () => {
  it('routes only validated package returns to the fixed Windows protocol', () => {
    const marker = 'ac1.' + 'b'.repeat(43);
    const target = 'tech.secureyour.squadlogic:/desktop/callback?state=' + marker;
    const source = redirect + '?state=' + marker;
    expect(checkedDesktopReturn(source + '&code=approved')).toBe(target + '&code=approved');
    expect(checkedDesktopReturn(source + '&error=access_denied&error_description=declined')).toBe(
      target + '&error=access_denied'
    );
    for (const bad of [
      source + '&code=approved&state=' + marker,
      source + '&code=bad%22value',
      source + '&code=' + 'a'.repeat(2049),
      source + '&error=other',
      target + '&code=approved',
      source.replace('127.0.0.1', 'localhost') + '&code=approved',
    ]) {
      expect(() => checkedDesktopReturn(bad)).toThrow();
    }
    const legacy = redirect + '?state=' + state + '&code=abc';
    expect(checkedDesktopReturn(legacy)).toBe(legacy);
  });
  it('uses only one well-formed provider authorization request', () => {
    expect(authorizationRequestId('?authorization_id=' + authorizationId)).toBe(authorizationId);
    expect(
      authorizationRequestId(
        '?authorization_id=' + authorizationId + '&authorization_id=' + authorizationId
      )
    ).toBeNull();
    expect(authorizationRequestId('?authorization_id=unknown')).toBeNull();
    expect(authorizationRequestId('?authorization_id=' + 'a'.repeat(129))).toBeNull();
    expect(authorizationRequestId('?authorization_id=invalid%2Fbounded%2Fidentifier')).toBeNull();
  });
  it.each([true, false])(
    'takes the explicit consent choice (%s) and validates the receiving app before returning',
    async (allow) => {
      const target =
        redirect + (allow ? '?code=synthetic-code' : '?error=access_denied') + '&state=' + state;
      const oauth = {
        getAuthorizationDetails: vi.fn().mockResolvedValue({ data: request }),
        approveAuthorization: vi.fn().mockResolvedValue({ data: { redirect_url: target } }),
        denyAuthorization: vi.fn().mockResolvedValue({ data: { redirect_url: target } }),
      };
      const navigate = vi.fn();
      render(
        <DesktopAuthorizePage {...options} client={{ auth: { oauth } }} returnToApp={navigate} />
      );
      expect(await screen.findByText(/admin@example.test/)).toBeVisible();
      expect(oauth.approveAuthorization).not.toHaveBeenCalled();
      fireEvent.click(
        screen.getByRole('button', { name: allow ? 'Allow desktop sign-in' : 'Deny request' })
      );
      await waitFor(() => expect(navigate).toHaveBeenCalledWith(target));
      const used = allow ? oauth.approveAuthorization : oauth.denyAuthorization;
      expect(used).toHaveBeenCalledWith(authorizationId, { skipBrowserRedirect: true });
      expect(allow ? oauth.denyAuthorization : oauth.approveAuthorization).not.toHaveBeenCalled();
    }
  );
  it('waits for the user to return an already consented grant and recovers an expired request', async () => {
    const target = redirect + '?code=synthetic-code&state=' + state;
    const oauth = {
      approveAuthorization: vi.fn(),
      denyAuthorization: vi.fn(),
      getAuthorizationDetails: vi
        .fn()
        .mockResolvedValueOnce({ data: null, error: { message: 'expired' } })
        .mockResolvedValueOnce({ data: { redirect_url: target } }),
    };
    const navigate = vi.fn();
    render(
      <DesktopAuthorizePage {...options} client={{ auth: { oauth } }} returnToApp={navigate} />
    );
    expect(await screen.findByRole('alert')).toHaveTextContent('expired');
    fireEvent.click(screen.getByRole('button', { name: 'Recheck request' }));
    expect(await screen.findByRole('button', { name: 'Return to SquadLogic' })).toBeVisible();
    expect(navigate).not.toHaveBeenCalled();
    fireEvent.click(screen.getByRole('button', { name: 'Return to SquadLogic' }));
    expect(navigate).toHaveBeenCalledWith(target);
  });
  it('keeps an unrelated provider client and account out of a named desktop request', async () => {
    const oauth = {
      approveAuthorization: vi.fn(),
      denyAuthorization: vi.fn(),
      getAuthorizationDetails: vi.fn().mockResolvedValue({
        data: { ...request, client: { id: crypto.randomUUID(), name: 'Other app' } },
      }),
    };
    render(<DesktopAuthorizePage {...options} client={{ auth: { oauth } }} />);
    expect(await screen.findByRole('alert')).toHaveTextContent('does not match');
    expect(screen.queryByRole('button', { name: 'Allow desktop sign-in' })).toBeNull();
  });
  it('reads a previously approved request once across strict lifecycle checks and session refresh', async () => {
    const target = redirect + '?code=grant&state=' + state;
    const oauth = {
      getAuthorizationDetails: vi
        .fn()
        .mockResolvedValueOnce({ data: { redirect_url: target } })
        .mockResolvedValue({ data: null, error: { message: 'already consumed' } }),
      approveAuthorization: vi.fn(),
      denyAuthorization: vi.fn(),
    };
    const client = { auth: { oauth } };
    const page = render(
      <StrictMode>
        <DesktopAuthorizePage {...options} client={client} />
      </StrictMode>
    );
    expect(await screen.findByRole('button', { name: 'Return to SquadLogic' })).toBeVisible();
    page.rerender(
      <StrictMode>
        <DesktopAuthorizePage
          {...options}
          client={client}
          session={{ user: { ...session.user } }}
        />
      </StrictMode>
    );
    expect(oauth.getAuthorizationDetails).toHaveBeenCalledTimes(1);
  });
  it('rejects a provider result naming the wrong account', async () => {
    const oauth = {
      approveAuthorization: vi.fn(),
      denyAuthorization: vi.fn(),
      getAuthorizationDetails: vi.fn().mockResolvedValue({
        data: { ...request, user: { ...request.user, id: crypto.randomUUID() } },
      }),
    };
    render(<DesktopAuthorizePage {...options} client={{ auth: { oauth } }} />);
    expect(await screen.findByRole('alert')).toHaveTextContent('does not match');
    expect(screen.queryByRole('button', { name: 'Allow desktop sign-in' })).toBeNull();
  });
  it('ignores a consent result after this signed-in session goes away', async () => {
    const { promise: pending, resolve } = Promise.withResolvers();
    const oauth = {
      denyAuthorization: vi.fn(),
      getAuthorizationDetails: vi.fn().mockResolvedValue({ data: request }),
      approveAuthorization: vi.fn().mockReturnValue(pending),
    };
    const navigate = vi.fn();
    const view = render(
      <DesktopAuthorizePage {...options} client={{ auth: { oauth } }} returnToApp={navigate} />
    );
    fireEvent.click(await screen.findByRole('button', { name: 'Allow desktop sign-in' }));
    view.unmount();
    resolve({ data: { redirect_url: redirect + '?code=sample&state=' + state } });
    await pending;
    expect(navigate).not.toHaveBeenCalled();
  });
  it('verifies deployment discovery, the fixed loopback return, and a single decision', async () => {
    const data = { product: 'SquadLogic', apiOrigin: 'https://example.supabase.co', clientId };
    const result = await readDesktopDescriptor(
      data.apiOrigin,
      async () =>
        new Response(JSON.stringify(data), { headers: { 'content-type': 'application/json' } })
    );
    expect(result).toEqual(data);
    await expect(
      readDesktopDescriptor(
        data.apiOrigin,
        async () => new Response('website', { headers: { 'content-type': 'text/html' } })
      )
    ).rejects.toThrow(/not configured/);
    expect(() => checkedDesktopReturn(redirect + '?code=one&code=two&state=' + state)).toThrow(
      /incomplete/
    );
    expect(() =>
      checkedDesktopReturn('https://other.example/desktop/callback?code=one&state=' + state)
    ).toThrow(/registered/);
  });
});
