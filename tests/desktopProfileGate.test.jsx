import { fireEvent, render, screen } from '@testing-library/react';
import { describe, expect, it, vi } from 'vitest';
import DesktopProfileGate from '../frontend/src/components/desktop/DesktopProfileGate.jsx';

const first = { id: '7611f206-d5b1-485f-b05b-ca38b1e40aa1', name: 'Robin', protected: true };
const second = { id: 'cd7f1bdd-3760-4993-80c3-1ab8448896c0', name: 'Casey', protected: false };

function renderGate(invoke) {
  return render(
    <DesktopProfileGate invoke={invoke}>
      {({ profile }, lock) => (
        <section>
          <h1>{profile.name} workspace</h1>
          <button onClick={lock}>Lock profile</button>
        </section>
      )}
    </DesktopProfileGate>
  );
}

describe('local desktop profiles', () => {
  it('offers a local privacy and restart check before unlock without reading a league', async () => {
    const invoke = vi.fn().mockResolvedValue([first]);
    renderGate(invoke);
    await screen.findByRole('button', { name: 'Robin' });
    fireEvent.click(screen.getByText('Windows permissions and offline use'));
    expect(screen.getByText(/files your Windows account can access/)).toBeVisible();
    expect(screen.getByText(/disconnect this PC/i)).toBeVisible();
    expect(screen.getByText(/outgoing review/i)).toBeVisible();
    expect(invoke.mock.calls.map(([name]) => name)).toEqual(['list_local_profiles']);
  });

  it('creates a local user with no credential and locks the active session', async () => {
    const invoke = vi.fn(async (command, args) => {
      if (command === 'list_local_profiles') return [];
      if (command === 'create_local_profile')
        return { profile: { ...second, id: args.requestId }, session: 'casey-session' };
      if (command === 'lock_local_profile') return null;
      throw new Error('Unexpected profile request');
    });
    renderGate(invoke);
    fireEvent.click(await screen.findByRole('button', { name: 'Create local profile' }));
    fireEvent.change(screen.getByLabelText('Profile name'), { target: { value: 'Casey' } });
    expect(screen.getByLabelText('Profile lock')).toHaveValue('none');
    fireEvent.click(screen.getByRole('button', { name: 'Create profile' }));
    expect(await screen.findByRole('heading', { name: 'Casey workspace' })).toBeVisible();
    expect(invoke).toHaveBeenCalledWith('create_local_profile', {
      name: 'Casey',
      secret: null,
      requestId: expect.any(String),
    });
    fireEvent.click(screen.getByRole('button', { name: 'Lock profile' }));
    expect(await screen.findByRole('heading', { name: 'SquadLogic Desktop' })).toBeVisible();
    expect(screen.queryByText('Casey workspace')).toBeNull();
    expect(invoke).toHaveBeenCalledWith('lock_local_profile', { session: 'casey-session' });
  });

  it('keeps the profile picker locked after an incorrect password, then opens only the selected user', async () => {
    const invoke = vi.fn(async (command, args) => {
      if (command === 'list_local_profiles') return [first, second];
      if (
        command === 'unlock_local_profile' &&
        args.id === first.id &&
        args.secret === 'robin-code'
      )
        return { profile: first, session: 'robin-session' };
      throw new Error('Could not unlock this profile.');
    });
    renderGate(invoke);
    fireEvent.click(await screen.findByRole('button', { name: 'Robin' }));
    fireEvent.change(screen.getByLabelText('PIN or password'), { target: { value: 'incorrect' } });
    fireEvent.click(screen.getByRole('button', { name: 'Unlock profile' }));
    expect(await screen.findByRole('alert')).toHaveTextContent('Could not unlock');
    expect(screen.queryByText('Robin workspace')).toBeNull();
    fireEvent.change(screen.getByLabelText('PIN or password'), { target: { value: 'robin-code' } });
    fireEvent.click(screen.getByRole('button', { name: 'Unlock profile' }));
    expect(await screen.findByText('Robin workspace')).toBeVisible();
    expect(screen.queryByText('Casey workspace')).toBeNull();
  });

  it('hides the workspace during lock and recovers a lost confirmation without reopening it', async () => {
    const unanswered = Promise.withResolvers();
    const lockNative = vi
      .fn()
      .mockImplementationOnce(() => unanswered.promise)
      .mockRejectedValueOnce(new Error('LOCAL_LOCKED: Unlock the local profile again.'));
    const invoke = vi.fn(async (command) => {
      if (command === 'list_local_profiles') return [first];
      if (command === 'unlock_local_profile') return { profile: first, session: 'robin-session' };
      if (command === 'lock_local_profile') return lockNative();
      throw new Error('Unexpected command');
    });
    renderGate(invoke);
    fireEvent.click(await screen.findByRole('button', { name: first.name }));
    fireEvent.change(screen.getByLabelText('PIN or password'), { target: { value: 'robin-code' } });
    fireEvent.click(screen.getByRole('button', { name: 'Unlock profile' }));
    fireEvent.click(await screen.findByRole('button', { name: 'Lock profile' }));
    expect(screen.queryByText('Robin workspace')).toBeNull();
    unanswered.reject(new Error('The store did not reply.'));
    expect(await screen.findByRole('alert')).toHaveTextContent('did not reply');
    expect(screen.queryByText('Robin workspace')).toBeNull();
    fireEvent.click(screen.getByRole('button', { name: 'Retry lock' }));
    fireEvent.click(await screen.findByRole('button', { name: first.name }));
    expect(screen.getByLabelText('PIN or password')).toHaveValue('');
    expect(lockNative).toHaveBeenCalledTimes(2);
    expect(screen.queryByText('Robin workspace')).toBeNull();
  });

  it('recovers the original requested profile after a lost acknowledgment', async () => {
    let firstId;
    const invoke = vi.fn(async (command, args) => {
      if (command === 'list_local_profiles') return [];
      if (!firstId) {
        firstId = args.requestId;
        throw new Error('The store did not reply.');
      }
      if (firstId !== args.requestId) throw new Error('Created a different profile.');
      return { profile: { ...second, id: firstId }, session: 'recovered' };
    });
    renderGate(invoke);
    fireEvent.click(await screen.findByRole('button', { name: 'Create local profile' }));
    fireEvent.change(screen.getByLabelText('Profile name'), { target: { value: 'Casey' } });
    fireEvent.click(screen.getByRole('button', { name: 'Create profile' }));
    expect(await screen.findByRole('alert')).toHaveTextContent('did not reply');
    fireEvent.click(screen.getByRole('button', { name: 'Create profile' }));
    expect(await screen.findByText('Casey workspace')).toBeVisible();
  });

  it('shows an unavailable profile without hiding the healthy profile beside it', async () => {
    const invoke = vi.fn().mockResolvedValue([first, { ...second, unavailable: true }]);
    renderGate(invoke);
    expect(await screen.findByRole('button', { name: 'Robin' })).toBeEnabled();
    expect(screen.getByRole('button', { name: 'Casey' })).toBeDisabled();
    expect(screen.getByText(/could not be opened/)).toBeVisible();
  });
});
