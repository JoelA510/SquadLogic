import { useCallback, useRef, useState } from 'react';

/** Keep a second activation from repeating an operation while the first is unconfirmed. */
export function useDesktopAction() {
  const active = useRef(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const run = useCallback(async (operation) => {
    if (active.current) return;
    active.current = true;
    setBusy(true);
    setError('');
    try {
      await operation();
    } catch (cause) {
      const message = cause instanceof Error ? cause.message : cause?.message;
      setError(message || 'The local operation could not be completed. Try again.');
    } finally {
      active.current = false;
      setBusy(false);
    }
  }, []);
  return { busy, error, run, clearError: () => setError('') };
}
