import { cleanup, fireEvent, render, screen } from '@testing-library/react';
import { describe, expect, it, vi } from 'vitest';
import DesktopConnections from '../frontend/src/components/desktop/DesktopConnections.jsx';
import { createDesktopConnectionClient } from '../frontend/src/lib/desktopConnectionClient.js';

const attemptId = '632eeec5-4b21-40d1-b6d7-5709ad72ced5';
const connectionId = '7cd75ded-1953-4cb5-80e3-be16f7ba1d44';
const organizationId = 'bee318fb-7b07-438f-a469-978cb803b7d3';
const row = {
  organizationId,
  organizationName: 'River league',
  connectionId,
  role: 'admin',
  remembered: true,
  connected: true,
  renewable: true,
  apiOrigin: 'https://fixture.example',
  authOrigin: 'https://league.example',
};
function view(invoke, onClose = vi.fn()) {
  const client = createDesktopConnectionClient('local-session', invoke);
  render(<DesktopConnections client={client} profile={{ name: 'Robin' }} onClose={onClose} />);
  return onClose;
}
describe('organization connections', () => {
  it('reads locally first, then uses explicit browser consent and profile-specific remember choice', async () => {
    const invoke = vi.fn(async (_, { session, request }) => {
      expect(session).toBe('local-session');
      switch (request.type) {
        case 'list':
          return { connections: [] };
        case 'beginOfficial':
          return { status: 'waiting', attemptId };
        case 'poll':
          return {
            status: 'chooseOrganization',
            organizations: [{ organizationId, name: row.organizationName, role: 'admin' }],
          };
        case 'selectOrganization':
          return { connection: row };
        default:
          throw Error('Unexpected command');
      }
    });
    view(invoke);
    await screen.findByRole('button', { name: 'Sign in to official SquadLogic' });
    expect(invoke.mock.calls.map((c) => c[1].request.type)).toEqual(['list']);
    fireEvent.click(screen.getByRole('button', { name: 'Sign in to official SquadLogic' }));
    const org = await screen.findByLabelText('Organization');
    expect(screen.getByRole('button', { name: 'Use selected organization' })).toBeDisabled();
    expect(screen.getByLabelText('Remember this sign-in for Robin')).not.toBeChecked();
    fireEvent.change(org, { target: { value: organizationId } });
    fireEvent.click(screen.getByLabelText('Remember this sign-in for Robin'));
    fireEvent.click(screen.getByRole('button', { name: 'Use selected organization' }));
    expect(await screen.findByText('Connected to River league.')).toBeVisible();
    expect(invoke.mock.calls.map((c) => c[1].request)).toContainEqual({
      type: 'selectOrganization',
      attemptId,
      organizationId,
      remember: true,
    });
  });
  it('opens the deployment website to manage a remembered account while working offline', async () => {
    const invoke = vi.fn(async (_, { request }) => {
      if (request.type === 'list') return { connections: [{ ...row, connected: false }] };
      if (request.type === 'openAccessManagement') return { status: 'opened' };
      throw Error('Unexpected command');
    });
    view(invoke);
    fireEvent.click(
      await screen.findByRole('button', { name: 'Manage desktop access in browser' })
    );
    expect(
      await screen.findByText('Opened desktop access settings in your browser.')
    ).toBeVisible();
    expect(invoke.mock.calls.at(-1)[1].request).toEqual({
      type: 'openAccessManagement',
      connectionId,
    });
  });

  it('requires a second decision before forgetting and verifies the native receipt', async () => {
    let attempts = 0;
    const invoke = vi.fn(async (_, { request }) => {
      if (request.type === 'list') return { connections: [row] };
      if (request.type === 'forget')
        return { status: ++attempts === 1 ? 'disconnected' : 'forgotten' };
      throw Error('Unexpected command');
    });
    view(invoke);
    fireEvent.click(await screen.findByRole('button', { name: 'Forget sign-in' }));
    fireEvent.click(screen.getByRole('button', { name: 'Keep connection' }));
    expect(attempts).toBe(0);
    fireEvent.click(screen.getByRole('button', { name: 'Forget sign-in' }));
    fireEvent.click(screen.getByRole('button', { name: 'Confirm forget' }));
    expect(await screen.findByRole('alert')).toHaveTextContent('could not verify');
    expect(screen.queryByText('Saved sign-in forgotten.')).toBeNull();
    fireEvent.click(screen.getByRole('button', { name: 'Confirm forget' }));
    expect(await screen.findByText('Saved sign-in forgotten.')).toBeVisible();
  });
  it('offers a fresh sign-in after the service rejects a used authorization code', async () => {
    const invoke = vi.fn(async (_, { request }) => {
      if (request.type === 'list') return { connections: [] };
      if (request.type === 'beginOfficial') return { status: 'waiting', attemptId };
      if (request.type === 'poll')
        return { status: 'restartRequired', message: 'The service could not issue a session.' };
      throw Error('Unexpected command');
    });
    view(invoke);
    const start = () => screen.getByRole('button', { name: 'Sign in to official SquadLogic' });
    fireEvent.click(start());
    expect(await screen.findByText(/The service could not issue a session/)).toBeVisible();
    expect(screen.queryByRole('button', { name: 'Retry connection check' })).toBeNull();
    expect(screen.queryByRole('button', { name: 'Cancel sign-in' })).toBeNull();
    fireEvent.click(start());
    await screen.findByText(/The service could not issue a session/);
    expect(
      invoke.mock.calls.filter(([, args]) => args.request.type === 'beginOfficial')
    ).toHaveLength(2);
  });

  it('lets the user cancel an in-flight request after a polling error', async () => {
    const invoke = vi.fn(async (_, { request }) => {
      if (request.type === 'list') return { connections: [] };
      if (request.type === 'beginOfficial') return { status: 'waiting', attemptId };
      if (request.type === 'poll') throw Error('Network unavailable');
      if (request.type === 'cancel') return { status: 'canceled' };
      throw Error('Unexpected command');
    });
    view(invoke);
    fireEvent.click(await screen.findByRole('button', { name: 'Sign in to official SquadLogic' }));
    expect(await screen.findByText('Network unavailable')).toBeVisible();
    fireEvent.click(screen.getByRole('button', { name: 'Cancel sign-in' }));
    expect(await screen.findByText('Sign-in canceled.')).toBeVisible();
    expect(invoke.mock.calls.at(-1)[1].request).toEqual({ type: 'cancel', attemptId });
  });
  it('reconnects a temporary sign-in the unlocked profile can still renew, and stops once it cannot', async () => {
    // A session-only sign-in whose access token expired: not remembered, not connected, but the
    // profile still holds its refresh grant, so the native layer reports it as renewable.
    const expired = { ...row, connected: false, remembered: false, renewable: true };
    const invoke = vi.fn(async (_, { request }) => {
      if (request.type === 'list') return { connections: [expired] };
      if (request.type === 'resume') return { connection: { ...expired, connected: true } };
      throw Error('Unexpected command');
    });
    view(invoke);
    expect(
      await screen.findByText(/sign-in can be renewed until this profile locks/)
    ).toBeVisible();
    // Nothing is remembered, so there is no saved sign-in to forget.
    expect(screen.queryByRole('button', { name: 'Forget sign-in' })).toBeNull();
    fireEvent.click(screen.getByRole('button', { name: 'Reconnect' }));
    expect(await screen.findByText('Organization connection resumed.')).toBeVisible();
    expect(invoke.mock.calls.map((c) => c[1].request)).toContainEqual({
      type: 'resume',
      connectionId,
    });
    // The grant is held in memory only: after a lock or a process exit the same row comes back
    // with nothing to renew, and Reconnect is gone.
    const locked = vi.fn(async (_, { request }) => {
      if (request.type === 'list') return { connections: [{ ...expired, renewable: false }] };
      throw Error('Unexpected command');
    });
    cleanup();
    view(locked);
    expect((await screen.findAllByText(/This session/)).length).toBeGreaterThan(0);
    expect(screen.queryByRole('button', { name: 'Reconnect' })).toBeNull();
  });
  it('binds reconnect to the chosen connection and distinguishes local disconnect from provider revocation', async () => {
    const invoke = vi
      .fn()
      .mockResolvedValueOnce({ connection: { ...row, connectionId: attemptId } })
      .mockResolvedValueOnce({ status: 'disconnected' })
      .mockResolvedValueOnce({ status: 'forgotten' });
    const client = createDesktopConnectionClient('local-session', invoke);
    await expect(client.manage('resume', connectionId)).rejects.toThrow('could not be confirmed');
    await expect(client.manage('disconnect', connectionId)).resolves.toEqual({
      status: 'disconnected',
    });
    await expect(client.manage('revoke', connectionId)).rejects.toThrow('could not verify');
  });
});
