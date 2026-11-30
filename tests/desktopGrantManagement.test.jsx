import { afterEach, describe, expect, it, vi } from 'vitest';
import { cleanup, fireEvent, render, screen } from '@testing-library/react';
import DesktopAccessPage from '../frontend/src/pages/DesktopAccessPage.jsx';

vi.mock('../frontend/src/config.js', () => ({
  SUPABASE_URL: 'https://api.example.test',
  SUPABASE_ANON_KEY: 'sb_publishable_synthetic',
}));
const clientId = '9dfdaa6f-c490-49ee-a9b6-ea0ba66067a8';
const other = '21970f69-3841-4e92-b4bb-8e0ae18793fd';
const session = { user: { id: other, email: 'admin@example.test' }, access_token: 'synthetic' };

function service({ retain = false, enabled = true } = {}) {
  let active = enabled;
  const api = vi.fn(async (input, options) => {
    if (input === '/.well-known/squadlogic-desktop.json') {
      expect(options.credentials).toBe('omit');
      return Response.json({
        product: 'SquadLogic',
        clientId,
        apiOrigin: 'https://api.example.test',
      });
    }
    const url = new URL(input);
    expect(url.origin + url.pathname).toBe('https://api.example.test/auth/v1/user/oauth/grants');
    expect(options.headers.Authorization).toBe('Bearer synthetic');
    expect(options.redirect).toBe('error');
    if (options.method === 'DELETE') {
      expect(url.searchParams.get('client_id')).toBe(clientId);
      active = retain;
      return new Response(null, { status: 204 });
    }
    expect(options.method).toBe('GET');
    return Response.json([
      ...(active ? [{ client: { id: clientId } }] : []),
      { client: { id: other } },
    ]);
  });
  vi.stubGlobal('fetch', api);
  return api;
}
afterEach(() => {
  cleanup();
  vi.unstubAllGlobals();
});

describe('first-party desktop access', () => {
  it('names the account and all-device effect, allows cancellation and reads back revocation', async () => {
    const api = service();
    render(<DesktopAccessPage session={session} account={other} />);
    const review = await screen.findByRole('button', { name: 'Revoke desktop access' });
    expect(screen.getByText(/admin@example.test/)).toBeVisible();
    expect(screen.getByText(/every device/)).toBeVisible();
    review.focus();
    fireEvent.click(review);
    const cancel = screen.getByRole('button', { name: 'Cancel' });
    expect(cancel).toHaveFocus();
    fireEvent.click(cancel);
    expect(screen.getByRole('button', { name: 'Revoke desktop access' })).toHaveFocus();
    expect(api.mock.calls.filter(([, opts]) => opts.method === 'DELETE')).toHaveLength(0);
    fireEvent.click(screen.getByRole('button', { name: 'Revoke desktop access' }));
    fireEvent.click(screen.getByRole('button', { name: 'Confirm revocation on all devices' }));
    expect(await screen.findByText(/Desktop access revoked/)).toBeVisible();
    expect(api.mock.calls.slice(1).map(([, opts]) => opts.method)).toEqual([
      'GET',
      'DELETE',
      'GET',
    ]);
  });
  it('does not act on a different signed-in account or unrelated client grant', async () => {
    const api = service({ enabled: false });
    const view = render(<DesktopAccessPage session={session} account={clientId} />);
    expect(screen.getByRole('alert')).toHaveTextContent('same account');
    expect(api).not.toHaveBeenCalled();
    view.rerender(<DesktopAccessPage session={session} account={other} />);
    expect(await screen.findByText(/no active SquadLogic Desktop grant/)).toBeVisible();
    expect(screen.queryByRole('button', { name: 'Revoke desktop access' })).toBeNull();
  });
  it('detects a still-active grant after a successful response', async () => {
    service({ retain: true });
    render(<DesktopAccessPage session={session} account={other} />);
    fireEvent.click(await screen.findByRole('button', { name: 'Revoke desktop access' }));
    fireEvent.click(screen.getByRole('button', { name: 'Confirm revocation on all devices' }));
    expect(await screen.findByRole('alert')).toHaveTextContent('still active');
    fireEvent.click(screen.getByRole('button', { name: 'Check again' }));
    expect(await screen.findByRole('button', { name: 'Revoke desktop access' })).toBeVisible();
  });
});
