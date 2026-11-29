import { describe, expect, it, vi } from 'vitest';
import {
  eligibleSeasonRows,
  loadSeasonAvailability,
} from '../frontend/src/lib/seasonAvailability.js';

describe('availability in the selected league season', () => {
  it('filters each resource type against the signed-in season and keeps independent closure sources', async () => {
    const id = crypto.randomUUID();
    const server = {
      rpc: vi.fn().mockResolvedValue({
        data: { gameSlots: [id], practiceSlots: [], blackouts: [id] },
        error: null,
      }),
    };
    const limits = await loadSeasonAvailability(server, 'league', 'second');
    expect(server.rpc).toHaveBeenCalledWith('get_season_availability_exclusions', {
      p_organization_id: 'league',
      p_season_settings_id: 'second',
    });
    expect(eligibleSeasonRows([{ id }], limits, 'gameSlots')).toEqual([]);
    expect(eligibleSeasonRows([{ id }], limits, 'practiceSlots')).toEqual([{ id }]);
    const imported = { id, source: 'field_blackout_windows' };
    expect(
      eligibleSeasonRows([{ id, source: 'field_blackouts' }, imported], limits, 'blackouts')
    ).toEqual([imported]);
  });
  it('accepts the deploy-before-migration interval and surfaces malformed or unauthorized responses', async () => {
    const rpc = vi
      .fn()
      .mockResolvedValueOnce({
        error: { code: 'PGRST202', message: 'Missing public.get_season_availability_exclusions' },
      })
      .mockResolvedValueOnce({ data: { gameSlots: [], blackouts: [] } })
      .mockResolvedValueOnce({
        error: { code: '42501', message: 'Organization membership required' },
      });
    expect(await loadSeasonAvailability({ rpc }, 'league', 'season')).toEqual({
      gameSlots: [],
      practiceSlots: [],
      blackouts: [],
    });
    await expect(loadSeasonAvailability({ rpc }, 'league', 'season')).rejects.toThrow('unreadable');
    await expect(loadSeasonAvailability({ rpc }, 'league', 'season')).rejects.toThrow('membership');
  });
});
