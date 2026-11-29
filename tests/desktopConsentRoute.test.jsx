import { fireEvent, render, screen } from '@testing-library/react';
import { afterEach, expect, it, vi } from 'vitest';
import App from '../frontend/src/App.jsx';

const loginState = vi.hoisted(() => ({
  session: { user: { id: 'guest', is_anonymous: true } },
  clientId: crypto.randomUUID(),
  signIn: vi.fn(),
  getDetails: vi.fn(),
}));
vi.mock('../frontend/src/lib/desktopAuthorization.js', async (importOriginal) => ({
  ...(await importOriginal()),
  readDesktopDescriptor: async () => ({ clientId: loginState.clientId }),
}));
vi.mock('../frontend/src/contexts/AuthContext.jsx', () => ({
  AuthProvider: ({ children }) => children,
  useAuth: () => ({ session: loginState.session, isConfigured: true, loading: false }),
}));
vi.mock('../frontend/src/contexts/OrganizationContext.jsx', () => ({
  OrganizationProvider: ({ children }) => children,
  useOrganization: () => ({ organizations: [], permissions: [] }),
}));
vi.mock('../frontend/src/contexts/ImportContext.jsx', () => ({
  ImportProvider: ({ children }) => children,
}));
vi.mock('../frontend/src/lib/supabaseClient.js', () => ({
  supabase: {
    auth: {
      signInWithPassword: loginState.signIn,
      oauth: { getAuthorizationDetails: loginState.getDetails },
    },
  },
}));
afterEach(() => window.history.replaceState(null, '', '/'));
it('keeps the desktop request while a demo visitor signs in with an organization account', async () => {
  const requestId = crypto.randomUUID();
  window.history.replaceState(null, '', '/desktop/authorize?authorization_id=' + requestId);
  loginState.signIn.mockResolvedValue({ error: null });
  const app = render(<App />);
  fireEvent.change(await screen.findByLabelText('Email', { exact: true }), {
    target: { value: 'admin@example.test' },
  });
  fireEvent.change(screen.getByLabelText('Password', { exact: true }), {
    target: { value: crypto.randomUUID() },
  });
  fireEvent.click(screen.getByRole('button', { name: 'Sign In' }));
  await vi.waitFor(() => expect(loginState.signIn).toHaveBeenCalledOnce());
  loginState.session = { user: { id: crypto.randomUUID(), is_anonymous: false } };
  loginState.getDetails.mockResolvedValue({
    data: {
      authorization_id: requestId,
      redirect_uri: 'http://127.0.0.1:47963/desktop/callback',
      scope: 'openid email',
      client: { id: loginState.clientId, name: 'SquadLogic Desktop' },
      user: { id: loginState.session.user.id, email: 'admin@example.test' },
    },
    error: null,
  });
  app.rerender(<App />);
  expect(await screen.findByRole('button', { name: 'Allow desktop sign-in' })).toBeEnabled();
  expect(loginState.getDetails).toHaveBeenCalledWith(requestId);
  expect(new URLSearchParams(window.location.search).get('authorization_id')).toBe(requestId);
});
