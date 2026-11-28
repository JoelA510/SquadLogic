import React from 'react';
import { fireEvent, render, screen, waitFor } from '@testing-library/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import InvitesSettings from '../frontend/src/components/settings/InvitesSettings.jsx';
import { MOCK_ORG_ID } from '../frontend/src/lib/mockSeedIds.js';

const mocks = vi.hoisted(() => ({
  from: vi.fn(),
  rpc: vi.fn(),
  invites: [],
}));

vi.mock('../frontend/src/contexts/OrganizationContext.jsx', () => ({
  useOrganization: () => ({
    currentOrganization: { id: MOCK_ORG_ID },
  }),
}));

vi.mock('../frontend/src/lib/supabaseClient.js', () => ({
  supabase: {
    from: mocks.from,
    rpc: mocks.rpc,
  },
}));

const makeInviteQuery = () => {
  const query = {
    select: vi.fn(() => query),
    eq: vi.fn(() => query),
    order: vi.fn(() => Promise.resolve({ data: mocks.invites, error: null })),
  };
  return query;
};

describe('InvitesSettings', () => {
  beforeEach(() => {
    vi.clearAllMocks();
    mocks.invites = [
      {
        id: 'invite-1',
        code: 'ABCD-1234',
        organization_id: MOCK_ORG_ID,
        role: 'staff',
        created_at: '2026-05-01T00:00:00.000Z',
        expires_at: '2099-05-08T00:00:00.000Z',
        used_at: null,
      },
    ];
    mocks.from.mockImplementation(() => makeInviteQuery());
    mocks.rpc.mockResolvedValue({ data: 'invite-1', error: null });
  });

  it('selects the existing invite link for manual copy when the clipboard is denied and clears it after a successful retry', async () => {
    const original = Object.getOwnPropertyDescriptor(navigator, 'clipboard');
    const writeText = vi
      .fn()
      .mockRejectedValueOnce(new DOMException('Denied', 'NotAllowedError'))
      .mockResolvedValueOnce(undefined);
    Object.defineProperty(navigator, 'clipboard', { configurable: true, value: { writeText } });
    try {
      render(<InvitesSettings />);
      const button = await screen.findByRole('button', { name: 'Copy invite link' });
      fireEvent.click(button);
      const field = await screen.findByRole('textbox', { name: 'Invite link to copy manually' });
      if (!(field instanceof HTMLInputElement))
        throw new Error('Expected a selectable invite link input');
      const expected = new URL('/invite/ABCD-1234', window.location.origin).href;
      expect(writeText).toHaveBeenCalledWith(expected);
      expect(field).toHaveValue(expected);
      expect(field).toHaveFocus();
      expect([field.selectionStart, field.selectionEnd]).toEqual([0, expected.length]);
      expect(screen.getByRole('status')).toHaveTextContent('Clipboard unavailable');
      fireEvent.click(button);
      await waitFor(() => expect(button).toHaveTextContent('Copied'));
      expect(field).not.toBeInTheDocument();
    } finally {
      if (original) Object.defineProperty(navigator, 'clipboard', original);
      else Reflect.deleteProperty(navigator, 'clipboard');
    }
  });

  it('revokes active invites through the org-scoped RPC', async () => {
    let resolveRpc = (_value) => {};
    mocks.rpc.mockImplementation(
      () =>
        new Promise((resolve) => {
          resolveRpc = resolve;
        })
    );
    render(<InvitesSettings />);

    const revokeButton = await screen.findByRole('button', { name: 'Revoke invite' });
    fireEvent.click(revokeButton);

    await waitFor(() => {
      expect(mocks.rpc).toHaveBeenCalledWith('revoke_org_invite', {
        p_organization_id: MOCK_ORG_ID,
        p_invite_id: 'invite-1',
      });
    });
    expect(revokeButton).toBeDisabled();

    resolveRpc({ data: 'invite-1', error: null });
    await waitFor(() => expect(revokeButton).not.toBeDisabled());
  });

  // Only league admins sign in (docs/changes/2026-10-27-admin-only.md): an invite is for an admin or
  // a staff member, who is an admin too, and never a coach.
  it('offers exactly the Admin and Staff roles, Staff first chosen, and sends the chosen one', async () => {
    mocks.invites = [];
    render(<InvitesSettings />);

    const role = await screen.findByLabelText('Role');
    const options = Array.from(role.querySelectorAll('option')).map((option) => ({
      value: option.getAttribute('value'),
      label: option.textContent,
    }));
    expect(options).toEqual([
      { value: 'admin', label: 'Admin' },
      { value: 'staff', label: 'Staff' },
    ]);
    expect(role).toHaveValue('staff');

    fireEvent.change(role, { target: { value: 'admin' } });
    fireEvent.submit(screen.getByRole('form', { name: 'Create new invite' }));
    await waitFor(() =>
      expect(mocks.rpc).toHaveBeenCalledWith(
        'create_org_invite',
        expect.objectContaining({ p_org_id: MOCK_ORG_ID, p_role: 'admin' })
      )
    );
  });
});
