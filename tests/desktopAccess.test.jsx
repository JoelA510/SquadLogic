import React from 'react';
import { MemoryRouter } from 'react-router-dom';
import { fireEvent, render, screen, waitFor } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import Login from '../frontend/src/components/Login.jsx';
import App from '../frontend/src/App.jsx';
import InvitesSettings from '../frontend/src/components/settings/InvitesSettings.jsx';
import { AuthProvider } from '../frontend/src/contexts/AuthContext.jsx';
import { openPermitFile } from '../frontend/src/utils/permitFile.js';

const build = vi.hoisted(() => ({
  revision: '',
  hosted: false,
  resetPasswordForEmail: vi.fn(),
  createInvite: vi.fn(),
}));

vi.mock('../frontend/src/env.js', async (importOriginal) => ({
  ...(await importOriginal()),
  APP_VERSION: '1.2.3',
  get DESKTOP_REVISION() {
    return build.revision;
  },
  get DESKTOP_HOSTED_WORKSPACE() {
    return build.hosted;
  },
  OFFICIAL_SITE_URL: 'https://club.example.test/',
}));

vi.mock('../frontend/src/contexts/OrganizationContext.jsx', () => ({
  OrganizationProvider() {
    throw new Error('The hosted launcher mounted a local league provider.');
  },
  useOrganization: () => ({ currentOrganization: { id: 'club' } }),
}));

vi.mock('../frontend/src/lib/supabaseClient.js', () => ({
  supabase: {
    auth: {
      getSession: async () => ({ data: { session: null } }),
      onAuthStateChange: () => ({ data: { subscription: { unsubscribe() {} } } }),
      resetPasswordForEmail: build.resetPasswordForEmail,
    },
    from: () => ({ select: () => ({ eq: () => ({ order: async () => ({ data: [] }) }) }) }),
    rpc: build.createInvite,
  },
}));

function showLogin() {
  render(
    <MemoryRouter>
      <AuthProvider>
        <Login />
      </AuthProvider>
    </MemoryRouter>
  );
}

beforeEach(() => {
  build.revision = '12abcd34';
  build.hosted = false;
  build.resetPasswordForEmail.mockReset().mockResolvedValue({ error: null });
  build.createInvite.mockReset().mockResolvedValue({ data: { code: 'ABC /?#' } });
});
afterEach(() => vi.restoreAllMocks());

describe('installed and browser entry points', () => {
  it('opens the hosted workspace without a local password or challenge', async () => {
    build.hosted = true;
    render(<App />);
    expect(screen.getByRole('heading', { name: 'SquadLogic Desktop' })).toBeVisible();
    expect(screen.getByText(/internet connection/i)).toBeVisible();
    expect(await screen.findByText('Desktop 1.2.3 (12abcd34)')).toBeVisible();
    const workspace = screen.getByRole('link', { name: 'Open league workspace' });
    expect(workspace).toHaveAttribute('href', 'https://club.example.test/');
    expect(workspace).not.toHaveAttribute('target');
    const hosted = screen.getByRole('link', { name: 'Open SquadLogic in your browser' });
    expect(hosted).toHaveAttribute('href', 'https://club.example.test/');
    expect(hosted).toHaveAttribute('target', '_blank');
    expect(screen.queryByLabelText('Password')).toBeNull();
    expect(screen.queryByRole('group', { name: /verification/i })).toBeNull();
  });

  it('keeps the configured local sign-in on the QA build', async () => {
    showLogin();
    expect(await screen.findByText('Desktop 1.2.3 (12abcd34)')).toBeVisible();
    expect(screen.getByRole('button', { name: 'Sign In' })).toBeVisible();
    expect(screen.queryByRole('link', { name: 'Open league workspace' })).toBeNull();
    expect(screen.queryByRole('link', { name: 'Open SquadLogic in your browser' })).toBeNull();
  });

  it('keeps the ordinary browser sign-in free of installer information', async () => {
    build.revision = '';
    showLogin();
    expect(await screen.findByRole('button', { name: 'Sign In' })).toBeVisible();
    expect(screen.queryByText(/^Desktop /)).toBeNull();
    expect(screen.queryByRole('link', { name: 'Open SquadLogic in your browser' })).toBeNull();
  });

  it.each([
    ['installed', '12abcd34', 'https://club.example.test'],
    ['browser', '', window.location.origin],
  ])(
    '%s password recovery directs the recipient to the correct web app',
    async (_name, revision, origin) => {
      build.revision = revision;
      showLogin();
      fireEvent.click(screen.getByRole('button', { name: 'Forgot Password?' }));
      fireEvent.change(screen.getByLabelText('Email'), { target: { value: 'qa@example.test' } });
      fireEvent.click(screen.getByRole('button', { name: 'Send Reset Link' }));
      await waitFor(() =>
        expect(build.resetPasswordForEmail).toHaveBeenCalledWith('qa@example.test', {
          redirectTo: `${origin}/auth/reset-password`,
        })
      );
    }
  );

  it.each([
    ['installed', '12abcd34', 'https://club.example.test'],
    ['browser', '', window.location.origin],
  ])(
    '%s invite shows the shareable URL with the complete code',
    async (_name, revision, origin) => {
      build.revision = revision;
      render(<InvitesSettings />);
      fireEvent.submit(await screen.findByRole('form', { name: 'Create new invite' }));
      expect(await screen.findByText(`${origin}/invite/ABC%20%2F%3F%23`)).toBeVisible();
    }
  );

  it('hands the signed permit URL to the desktop shell and leaves the app open', async () => {
    const win = { open: vi.fn(), location: { assign: vi.fn() } };
    const click = vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(() => {});
    const permit = 'https://storage.example.test/storage/v1/object/sign/permits/qa.pdf';
    await openPermitFile(async () => permit, { path: 'permits/qa.pdf' }, win);
    expect(win.open).not.toHaveBeenCalled();
    expect(win.location.assign).not.toHaveBeenCalled();
    expect(click).toHaveBeenCalledTimes(1);
    const link = /** @type {HTMLAnchorElement} */ (click.mock.contexts[0]);
    expect(link.href).toBe(permit);
    expect(link.target).toBe('_blank');
    expect(link.rel).toContain('noopener');
    expect(link.isConnected).toBe(false);
  });

  it('does not dispatch a permit when its signed link cannot be produced', async () => {
    const win = { open: vi.fn(), location: { assign: vi.fn() } };
    const click = vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(() => {});
    const error = new Error('Permit link expired');
    await expect(
      openPermitFile(async () => Promise.reject(error), { path: 'permit' }, win)
    ).rejects.toBe(error);
    expect(win.open).not.toHaveBeenCalled();
    expect(click).not.toHaveBeenCalled();
  });
});
