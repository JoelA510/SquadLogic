import React, { useState } from 'react';
import { useAuth } from '../../contexts/AuthContext.jsx';
import { supabase } from '../../lib/supabaseClient.js';
import Button from '../ui/Button.jsx';

export default function ChangePasswordForm({ organizationId, confirmLabel = 'Confirm Password' }) {
  const { updatePassword } = useAuth();
  const [current, setCurrent] = useState('');
  const [password, setPassword] = useState('');
  const [confirm, setConfirm] = useState('');
  const [nonce, setNonce] = useState('');
  const [needsCode, setNeedsCode] = useState(false);
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState(null);

  async function sendCode() {
    const { error } = await supabase.auth.reauthenticate();
    if (error) throw error;
    setMessage({ text: 'Check your email for a verification code.' });
  }

  async function submit(event) {
    event.preventDefault();
    if (busy) return;
    if (password !== confirm) {
      setMessage({ error: true, text: 'Passwords do not match.' });
      return;
    }
    if (password.length < 12) {
      setMessage({ error: true, text: 'Password must be at least 12 characters.' });
      return;
    }
    setBusy(true);
    try {
      const { error } = await updatePassword(password, {
        currentPassword: current,
        organizationId,
        ...(needsCode && { nonce: nonce.trim() }),
      });
      if (error?.code === 'reauthentication_needed') {
        setNeedsCode(true);
        await sendCode();
        return;
      }
      if (error) throw error;
      setCurrent('');
      setPassword('');
      setConfirm('');
      setNonce('');
      setNeedsCode(false);
      setMessage({ text: 'Password updated.' });
    } catch (error) {
      setMessage({
        error: true,
        text:
          error.code === 'current_password_invalid'
            ? 'The current password is incorrect.'
            : error.message || 'Could not update password.',
      });
    } finally {
      setBusy(false);
    }
  }

  async function resend() {
    setBusy(true);
    try {
      await sendCode();
    } catch (error) {
      setMessage({ error: true, text: error.message || 'Could not send a verification code.' });
    } finally {
      setBusy(false);
    }
  }

  return (
    <form onSubmit={submit} className="grid grid-cols-1 md:grid-cols-2 gap-4">
      <Field
        id="account-current-password"
        label="Current Password"
        autoComplete="current-password"
        value={current}
        onChange={setCurrent}
        error={message?.error}
      />
      <Field
        id="account-new-password"
        label="New Password"
        value={password}
        onChange={setPassword}
        error={message?.error}
      />
      <Field
        id="account-confirm-password"
        label={confirmLabel}
        value={confirm}
        onChange={setConfirm}
        error={message?.error}
      />
      {needsCode && (
        <>
          <Field
            id="account-verification-code"
            label="Email verification code"
            autoComplete="one-time-code"
            type="text"
            value={nonce}
            onChange={setNonce}
            error={message?.error}
          />
          <Button type="button" variant="secondary" onClick={resend} disabled={busy}>
            Resend code
          </Button>
        </>
      )}
      <div className="md:col-span-2 flex flex-col sm:flex-row sm:items-center gap-3">
        <Button
          type="submit"
          disabled={busy || !current || !password || !confirm || (needsCode && !nonce.trim())}
        >
          {busy ? 'Updating Password...' : 'Update Password'}
        </Button>
        {message && (
          <p id="account-password-message" role={message.error ? 'alert' : 'status'}>
            {message.text}
          </p>
        )}
      </div>
    </form>
  );
}

function Field({
  id,
  label,
  autoComplete = 'new-password',
  type = 'password',
  value,
  onChange,
  error,
}) {
  return (
    <div className="space-y-2">
      <label htmlFor={id} className="block text-sm font-medium text-text-secondary">
        {label}
      </label>
      <input
        id={id}
        type={type}
        required
        autoComplete={autoComplete}
        value={value}
        onChange={(event) => onChange(event.target.value)}
        aria-describedby={error ? 'account-password-message' : undefined}
        className="w-full glass-input"
      />
    </div>
  );
}
