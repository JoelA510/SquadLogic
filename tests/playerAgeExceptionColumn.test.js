import { it, expect, vi } from 'vitest';
import { withPlayerAgeExceptionColumn } from '../frontend/src/lib/playerAgeException.js';
it('reads an old deployment during rollout and propagates unrelated failures', async () => {
  const read = vi
    .fn()
    .mockRejectedValueOnce({
      code: '42703',
      message: 'column players.age_exception does not exist',
    })
    .mockResolvedValueOnce([{ id: 'older' }]);
  await expect(withPlayerAgeExceptionColumn(read)).resolves.toEqual([{ id: 'older' }]);
  expect(read.mock.calls).toEqual([[true], [false]]);
  const error = { code: '42501', message: 'Permission denied reading age_exception' };
  const refused = vi.fn().mockRejectedValue(error);
  await expect(withPlayerAgeExceptionColumn(refused)).rejects.toBe(error);
  expect(refused).toHaveBeenCalledTimes(1);
});
