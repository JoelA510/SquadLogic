import { describe, expect, it } from 'vitest';
import { validateClientEnv } from '../frontend/src/envRules.js';

describe('the production local desktop entry', () => {
  const options = { production: true, localWorkspace: true };

  it('can start without cloud credentials and selects real local persistence', () => {
    const { env, problems } = validateClientEnv({}, options);
    expect(problems).toEqual([]);
    expect(env.isMockMode).toBe(false);
    expect(env.supabaseUrl).toBeUndefined();
  });

  it('refuses an accidental development mock in an offline installer', () => {
    const result = validateClientEnv({ VITE_USE_MOCK_SUPABASE: 'true' }, options);
    expect(result.problems.map((item) => item.name)).toContain('VITE_USE_MOCK_SUPABASE');
  });

  it('still requires the backend for the hosted web application', () => {
    const { problems } = validateClientEnv({}, { production: true });
    expect(problems.map((item) => item.name)).toEqual(
      expect.arrayContaining(['VITE_SUPABASE_URL', 'VITE_SUPABASE_ANON_KEY'])
    );
  });
});
