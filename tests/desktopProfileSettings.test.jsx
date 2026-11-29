import { fireEvent, render, screen } from '@testing-library/react';
import { describe, expect, it, vi } from 'vitest';
import DesktopProfileSettings from '../frontend/src/components/desktop/DesktopProfileSettings.jsx';

describe('local profile settings', () => {
  it('keeps the selected profile open and requests the current password before removing its lock', async () => {
    const change = vi
      .fn()
      .mockRejectedValueOnce(new Error('Current credential is incorrect.'))
      .mockResolvedValue(undefined);
    const close = vi.fn();
    render(
      <DesktopProfileSettings
        profile={{ name: 'Robin', protected: true }}
        changeLock={change}
        onClose={close}
      />
    );
    fireEvent.change(screen.getByLabelText('New profile lock'), { target: { value: 'none' } });
    expect(screen.getByText(/Anyone using this Windows account/)).toBeVisible();
    fireEvent.change(screen.getByLabelText('Current PIN or password'), {
      target: { value: 'incorrect' },
    });
    fireEvent.click(screen.getByRole('button', { name: 'Save profile lock' }));
    expect(await screen.findByRole('alert')).toHaveTextContent('incorrect');
    expect(close).not.toHaveBeenCalled();
    fireEvent.change(screen.getByLabelText('Current PIN or password'), {
      target: { value: 'original-pass' },
    });
    fireEvent.click(screen.getByRole('button', { name: 'Save profile lock' }));
    await vi.waitFor(() => expect(close).toHaveBeenCalledWith('Profile lock updated.'));
    expect(change).toHaveBeenLastCalledWith('original-pass', null, expect.any(String));
    expect(change.mock.calls[0][2]).not.toEqual(change.mock.calls[1][2]);
  });

  it('refuses a mismatched confirmation and retries a PIN update with the same identifier', async () => {
    const change = vi
      .fn()
      .mockRejectedValueOnce(new Error('Lost acknowledgment.'))
      .mockResolvedValue(undefined);
    const close = vi.fn();
    render(
      <DesktopProfileSettings
        profile={{ name: 'Casey', protected: false }}
        changeLock={change}
        onClose={close}
      />
    );
    fireEvent.change(screen.getByLabelText('New PIN (at least 6 digits)'), {
      target: { value: '975310' },
    });
    fireEvent.change(screen.getByLabelText('Confirm new PIN'), { target: { value: '975311' } });
    fireEvent.click(screen.getByRole('button', { name: 'Save profile lock' }));
    expect(await screen.findByRole('alert')).toHaveTextContent('do not match');
    expect(change).not.toHaveBeenCalled();
    fireEvent.change(screen.getByLabelText('Confirm new PIN'), { target: { value: '975310' } });
    fireEvent.click(screen.getByRole('button', { name: 'Save profile lock' }));
    expect(await screen.findByRole('alert')).toHaveTextContent('Lost acknowledgment');
    fireEvent.click(screen.getByRole('button', { name: 'Save profile lock' }));
    await vi.waitFor(() => expect(close).toHaveBeenCalledWith('Profile lock updated.'));
    const [first, retried] = change.mock.calls;
    expect(first).toEqual([null, '975310', expect.any(String)]);
    expect(retried).toEqual(first);
  });
});
