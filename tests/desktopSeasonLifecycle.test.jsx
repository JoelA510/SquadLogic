import { describe, it, vi, expect } from 'vitest';
import { render, fireEvent, screen, waitFor } from '@testing-library/react';
import DesktopSeasonLifecycle, {
  DesktopSeasonRules,
} from '../frontend/src/components/desktop/DesktopSeasonLifecycle.jsx';
const league = {
  id: crypto.randomUUID(),
  seasonId: crypto.randomUUID(),
  seasonName: 'Autumn',
  seasonYear: 2026,
  status: 'draft',
  revision: 4,
  ageCutoffMode: 'birth_year',
};
const token = 'a'.repeat(64);
describe('installed season lifecycle', () => {
  it('names the season being completed and requires explicit activation of the target', async () => {
    const client = {
      previewActivation: vi.fn().mockResolvedValue({
        target: { id: league.seasonId, name: 'Autumn' },
        previous: { id: crypto.randomUUID(), name: 'Spring' },
        revision: 4,
        previewToken: token,
      }),
      activateSeason: vi.fn().mockResolvedValue({}),
    };
    const saved = vi.fn();
    render(<DesktopSeasonLifecycle league={league} client={client} onSaved={saved} />);
    fireEvent.click(screen.getByRole('button', { name: 'Review activation' }));
    expect(await screen.findByText(/Spring will be completed and become read-only/)).toBeVisible();
    expect(client.activateSeason).not.toHaveBeenCalled();
    fireEvent.click(screen.getByRole('button', { name: 'Cancel activation' }));
    expect(screen.queryByRole('button', { name: 'Confirm season activation' })).toBeNull();
    fireEvent.click(screen.getByRole('button', { name: 'Review activation' }));
    fireEvent.click(await screen.findByRole('button', { name: 'Confirm season activation' }));
    await waitFor(() => expect(saved).toHaveBeenCalledWith('Autumn is now active.'));
    expect(client.activateSeason).toHaveBeenCalledWith(
      league.id,
      league.seasonId,
      4,
      token,
      expect.any(String)
    );
  });
  it('reviews shared grounds and excluded records, and invalidates review when the draft name changes', async () => {
    const preview = {
      source: { name: 'Autumn' },
      draft: { name: 'Spring', seasonYear: 2027, ageCutoffMode: 'birth_year' },
      shared: { venues: 2, fields: 3 },
      divisions: [],
      excluded: { players: 24, gameScores: 1 },
      previewToken: token,
    };
    const client = {
      previewRollover: vi.fn().mockResolvedValue(preview),
      createSeasonFrom: vi.fn(),
    };
    render(<DesktopSeasonLifecycle league={league} client={client} onSaved={vi.fn()} />);
    fireEvent.change(screen.getByLabelText('Draft season name'), { target: { value: 'Spring' } });
    fireEvent.click(screen.getByRole('button', { name: 'Preview next season' }));
    expect(await screen.findByText(/2 venues and 3 fields/)).toBeVisible();
    expect(screen.getByText('Game scores · 1')).toBeVisible();
    fireEvent.change(screen.getByLabelText('Draft season name'), { target: { value: 'Later' } });
    expect(screen.queryByRole('button', { name: 'Create reviewed draft' })).toBeNull();
    expect(client.createSeasonFrom).not.toHaveBeenCalled();
  });
  it('refuses an invalid custom calendar day and locks the cutoff after registration', async () => {
    const client = { saveSeasonCutoff: vi.fn() };
    const p = { league, client, playerCount: 0, onSaved: vi.fn() };
    const view = render(<DesktopSeasonRules {...p} />);
    fireEvent.change(screen.getByLabelText('Age rule'), { target: { value: 'custom' } });
    fireEvent.change(screen.getByLabelText('Cutoff month'), { target: { value: '2' } });
    fireEvent.change(screen.getByLabelText('Cutoff day'), { target: { value: '31' } });
    fireEvent.click(screen.getByRole('button', { name: 'Save age cutoff' }));
    expect(await screen.findByRole('alert')).toHaveTextContent(/month does not have/);
    expect(client.saveSeasonCutoff).not.toHaveBeenCalled();
    view.rerender(<DesktopSeasonRules {...p} playerCount={1} />);
    expect(screen.getByRole('button', { name: 'Save age cutoff' })).toBeDisabled();
  });
});
