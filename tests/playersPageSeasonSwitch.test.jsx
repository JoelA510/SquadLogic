// The Players page after a season switch (Phase E3a; migration 20261108010000): the rows selected
// in one season are not carried into the next, so a bulk Waitlist or Delete sends only the ids of
// the players shown. The page and `usePlayersData` are real; the database is a fake that answers an
// equality filter as PostgREST does and records the bulk RPC.
import React from 'react';
import { MemoryRouter } from 'react-router-dom';
import { act, fireEvent, render, renderHook, screen, waitFor } from '@testing-library/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';

const FALL = 'season-fall';
const SPRING = 'season-spring';

const mocks = vi.hoisted(() => ({
  tables: /** @type {Record<string, any[]>} */ ({}),
  seasonId: 'season-fall',
  seasonStatus: 'active',
  rpc: vi.fn(),
}));

vi.mock('../frontend/src/lib/supabaseClient.js', () => ({
  supabase: {
    from: (table) => {
      const eqs = [];
      const builder = new Proxy(
        {},
        {
          get: (_target, method) => {
            if (method === 'then') {
              return (resolve, reject) => {
                const data = (mocks.tables[table] || []).filter((row) =>
                  eqs.every(([column, value]) => String(row[column]) === String(value))
                );
                return Promise.resolve({ data, error: null }).then(resolve, reject);
              };
            }
            if (method === 'eq') return (column, value) => (eqs.push([column, value]), builder);
            return () => builder;
          },
        }
      );
      return builder;
    },
    rpc: (...args) => mocks.rpc(...args),
  },
}));
vi.mock('../frontend/src/contexts/OrganizationContext.jsx', () => ({
  useOrganization: () => ({
    currentOrganization: { id: 'org-1' },
    currentSeasonSetting: { id: mocks.seasonId, status: mocks.seasonStatus },
    seasonSettingsLoading: false,
  }),
}));
vi.mock('../frontend/src/hooks/useDemo.js', () => ({
  useDemo: () => ({ isDemo: false, expiresAtMs: null }),
}));
vi.mock('../frontend/src/hooks/useFeatures.js', () => ({
  useFeatures: () => ({
    features: {},
    isEnabled: () => true,
    genderModel: 'split',
    loading: false,
  }),
}));
vi.mock('../frontend/src/components/ui/ToastHost.jsx', () => ({
  __esModule: true,
  default: ({ children }) => children,
  useToast: () => vi.fn(),
}));

const { default: PlayersPage } = await import('../frontend/src/pages/PlayersPage.jsx');

const { usePlayersData } = await import('../frontend/src/hooks/usePlayersData.js');

const player = (id, first, season) => ({
  id,
  organization_id: 'org-1',
  season_settings_id: season,
  first_name: first,
  last_name: 'Player',
  status: 'active',
});

const page = () => (
  <MemoryRouter initialEntries={['/players']}>
    <PlayersPage />
  </MemoryRouter>
);

describe('PlayersPage across a season switch', () => {
  beforeEach(() => {
    mocks.seasonId = FALL;
    mocks.seasonStatus = 'active';
    mocks.rpc.mockReset();
    mocks.rpc.mockResolvedValue({ data: 1, error: null });
    mocks.tables = {
      players: [
        player('fall-1', 'Fran', FALL),
        player('fall-2', 'Fay', FALL),
        player('spring-1', 'Sam', SPRING),
        player('spring-2', 'Sid', SPRING),
      ],
      divisions: [],
    };
  });

  it('clears only exceptions whose player actually moves in a bulk assignment', async () => {
    Object.assign(mocks.tables.players[0], { division_id: 'first', age_exception: true });
    Object.assign(mocks.tables.players[1], { division_id: 'second', age_exception: true });
    const { result } = renderHook(() => usePlayersData());
    await waitFor(() => expect(result.current.players).toHaveLength(2));
    await act(async () => {
      await result.current.bulkUpdatePlayers(['fall-1', 'fall-2'], { division_id: 'second' });
    });
    expect(result.current.players.map((row) => [row.division_id, row.age_exception])).toEqual([
      ['second', false],
      ['second', true],
    ]);
    expect(mocks.rpc).toHaveBeenCalledWith('admin_bulk_update_players', {
      p_player_ids: ['fall-1', 'fall-2'],
      p_patch: { division_id: 'second' },
    });
  });

  it('closes an open editor and removes bulk actions when this season becomes completed', async () => {
    const { rerender } = render(page());
    const name = await screen.findByText('Fran Player');
    fireEvent.click(screen.getAllByRole('checkbox', { name: 'Select row' })[0]);
    expect(screen.getByRole('button', { name: 'Waitlist' })).toBeInTheDocument();
    fireEvent.doubleClick(name);
    fireEvent.change(screen.getByRole('textbox', { name: 'Player' }), {
      target: { value: 'Uncommitted change' },
    });
    mocks.seasonStatus = 'completed';
    rerender(page());
    expect(screen.queryByRole('textbox', { name: 'Player' })).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Waitlist' })).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Delete' })).not.toBeInTheDocument();
    expect(screen.getByText('Fran Player')).toBeInTheDocument();
    expect(mocks.rpc).not.toHaveBeenCalled();
  });

  it("sends only the shown season's ids from a bulk action after the header is switched", async () => {
    const { rerender } = render(page());
    await screen.findByText('Fran Player');
    // Select both of the first season's players.
    for (const box of screen.getAllByRole('checkbox', { name: 'Select row' })) fireEvent.click(box);

    mocks.seasonId = SPRING;
    rerender(page());
    await screen.findByText('Sam Player');
    expect(screen.queryByText('Fran Player')).not.toBeInTheDocument();

    // Select one player of the season now shown and run the bulk action.
    // The first row is Sam's.
    fireEvent.click(screen.getAllByRole('checkbox', { name: 'Select row' })[0]);
    fireEvent.click(screen.getByRole('button', { name: /^Waitlist$/ }));
    await waitFor(() => expect(mocks.rpc).toHaveBeenCalled());
    expect(mocks.rpc).toHaveBeenCalledWith('admin_bulk_update_players', {
      p_player_ids: ['spring-1'],
      p_patch: { status: 'waitlist' },
    });
  });

  it('carries no selection into the next season: a bulk action with nothing selected there names no id', async () => {
    const { rerender } = render(page());
    await screen.findByText('Fran Player');
    for (const box of screen.getAllByRole('checkbox', { name: 'Select row' })) fireEvent.click(box);
    mocks.seasonId = SPRING;
    rerender(page());
    await screen.findByText('Sam Player');
    expect(screen.queryByText(/selected/i)).not.toBeInTheDocument();
    for (const box of screen.getAllByRole('checkbox', { name: 'Select row' })) {
      expect(box).not.toBeChecked();
    }
  });
});
