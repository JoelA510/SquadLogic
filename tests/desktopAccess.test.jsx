import React from 'react';
import { MemoryRouter } from 'react-router-dom';
import { fireEvent, render, screen, waitFor } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import WindowsDownload from '../frontend/src/components/chrome/WindowsDownload.jsx';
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
    expect(screen.queryByText('Work offline on Windows')).toBeNull();
    expect(screen.queryByRole('link', { name: 'Open SquadLogic in your browser' })).toBeNull();
  });

  it('offers offline setup before browser sign-in without showing an installed version', async () => {
    build.revision = '';
    showLogin();
    expect(await screen.findByRole('button', { name: 'Sign In' })).toBeVisible();
    expect(screen.queryByText(/^Desktop /)).toBeNull();
    expect(screen.getByText('Work offline on Windows')).toBeVisible();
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

it('offers the Store first and associates the unsigned warning with GitHub alone', () => {
  build.revision = '';
  render(<WindowsDownload />);
  fireEvent.click(screen.getByText('Work offline on Windows'));
  const store = screen.getByRole('link', { name: 'Get it from Microsoft Store' });
  expect(store).toHaveAttribute('href', 'https://apps.microsoft.com/detail/9NVJVN0CZ8CP');
  expect(store).toHaveAccessibleDescription(/files your Windows account can access/i);
  expect(store).not.toHaveAccessibleDescription(/unsigned|unknown publisher/i);
  const download = screen.getByRole('link', { name: 'Download from GitHub' });
  expect(store).toAppearBefore(download);
  expect(download).toHaveAccessibleDescription(/unsigned.*unknown publisher/i);
  expect(download).toHaveAccessibleDescription(/files your Windows account can access/i);
  for (const [name, file] of [
    ['Windows privacy policy', 'windows-privacy.md'],
    ['Check offline operation', 'windows-offline-check.md'],
  ]) {
    expect(screen.getByRole('link', { name })).toHaveAttribute(
      'href',
      'https://github.com/JoelA510/SquadLogic/blob/main/docs/' + file
    );
  }
  expect(download).toHaveAttribute(
    'href',
    'https://github.com/JoelA510/SquadLogic/releases/download/v1.3.0/SquadLogic_1.3.0_x64-setup.exe'
  );
  expect(
    screen.getByText('B929360D1315A02FCD629761928CBC6DFB381238F67EFE6CA3E253EEFB3AAE5C')
  ).toBeVisible();
});

it('links to the exact Windows release independently of the browser version', () => {
  build.revision = '';
  const sha256 = '0123456789abcdef'.repeat(4);
  render(<WindowsDownload installer={{ version: '2.4.1', sha256 }} />);
  fireEvent.click(screen.getByText('Work offline on Windows'));
  expect(screen.getByRole('link', { name: 'Download from GitHub' })).toHaveAttribute(
    'href',
    'https://github.com/JoelA510/SquadLogic/releases/download/v2.4.1/SquadLogic_2.4.1_x64-setup.exe'
  );
  expect(screen.getByText(sha256)).toBeVisible();
  expect(screen.queryByText(/not yet available/)).toBeNull();
});

it.each([null, { version: '../file', sha256: 'a'.repeat(64) }, { version: '1.3.0', sha256: '' }])(
  'keeps a missing or invalid installer out of the download links (%j)',
  (installer) => {
    build.revision = '';
    render(<WindowsDownload installer={installer} />);
    fireEvent.click(screen.getByText('Work offline on Windows'));
    expect(screen.getByText(/not yet available/)).toBeVisible();
    expect(screen.queryByRole('link', { name: 'Download from GitHub' })).toBeNull();
    expect(screen.getByRole('link', { name: 'Get it from Microsoft Store' })).toHaveAttribute(
      'href',
      'https://apps.microsoft.com/detail/9NVJVN0CZ8CP'
    );
    expect(screen.getByRole('link', { name: 'Check releases' })).toHaveAttribute(
      'href',
      'https://github.com/JoelA510/SquadLogic/releases'
    );
  }
);
