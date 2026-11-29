import { fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import { expect, it, vi } from 'vitest';
import DesktopPracticePreferences from '../frontend/src/components/desktop/DesktopPracticePreferences.jsx';

const [leagueId, seasonId, team, coach, id] = Array.from({ length: 5 }, () => crypto.randomUUID());
const league = { id: leagueId, seasonId, revision: 8 };
const snapshot = {
  league,
  divisions: [],
  teams: [{ id: team, name: 'West', leadCoachId: coach }],
  coaches: [{ id: coach, fullName: 'Robin Sample', status: 'active' }],
};
const rule = {
  id,
  teamId: team,
  coachId: coach,
  level: 'prefer',
  requestedLevel: 'must',
  weekdays: ['TUE'],
  source: 'import',
  status: 'in_force',
  mustDecision: 'pending',
};
const accepted = { ...rule, level: 'must', mustDecision: 'accepted' };
const facilities = { leagueId, seasonId, revision: 8, locations: [] };
function open(client, onSaved, content = [rule]) {
  return render(
    <DesktopPracticePreferences
      snapshot={snapshot}
      facilities={facilities}
      preferences={{ leagueId, seasonId, revision: 8, rules: content }}
      today="2026-09-01"
      client={client}
      onSaved={onSaved}
    />
  );
}
it('keeps an imported must pending until the reviewed named change is confirmed', async () => {
  const client = {
    previewPracticePreferences: vi
      .fn()
      .mockResolvedValue({ previewToken: 'v', changes: [{ id, before: rule, after: accepted }] }),
    applyPracticePreferences: vi.fn().mockResolvedValue({ revision: 9 }),
  };
  const saved = vi.fn();
  open(client, saved);
  expect(screen.getByText(/Pending must/)).toBeVisible();
  fireEvent.click(screen.getByRole('button', { name: 'Accept as must' }));
  let dialog = await screen.findByRole('dialog');
  expect(within(dialog).getByText('Robin Sample · West')).toBeVisible();
  expect(within(dialog).getByText(/After · /)).toHaveTextContent('Accepted as must');
  expect(client.applyPracticePreferences).not.toHaveBeenCalled();
  fireEvent.click(within(dialog).getByRole('button', { name: 'Back' }));
  expect(screen.queryByRole('dialog')).toBeNull();
  fireEvent.click(screen.getByRole('button', { name: 'Accept as must' }));
  dialog = await screen.findByRole('dialog');
  fireEvent.click(within(dialog).getByRole('button', { name: 'Confirm practice preferences' }));
  await waitFor(() => expect(saved).toHaveBeenCalledWith('Practice preferences saved.'));
  expect(client.applyPracticePreferences).toHaveBeenCalledWith(
    leagueId,
    seasonId,
    8,
    { type: 'decideMust', id, decision: 'accept' },
    'v',
    expect.any(String)
  );
});
it('lets an admin review a manually entered preference for a current team and coach', async () => {
  const client = {
    previewPracticePreferences: vi
      .fn()
      .mockRejectedValue(new Error('Review the changed practice season.')),
  };
  open(client, vi.fn(), []);
  fireEvent.click(screen.getByRole('button', { name: 'Add practice preference' }));
  const dialog = screen.getByRole('dialog');
  fireEvent.change(within(dialog).getByLabelText('Team'), { target: { value: team } });
  fireEvent.change(within(dialog).getByLabelText('Assigned coach'), { target: { value: coach } });
  fireEvent.click(within(dialog).getByRole('checkbox', { name: /Tuesday/i }));
  fireEvent.click(within(dialog).getByRole('button', { name: 'Preview rule changes' }));
  expect(await within(dialog).findByRole('alert')).toHaveTextContent('changed practice season');
  expect(client.previewPracticePreferences).toHaveBeenCalledWith(
    leagueId,
    seasonId,
    8,
    expect.objectContaining({
      type: 'add',
      rule: expect.objectContaining({ coachId: coach, teamId: team, weekdays: ['TUE'] }),
    })
  );
});
