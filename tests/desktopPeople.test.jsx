import { fireEvent, render, screen, within } from '@testing-library/react';
import { describe, expect, it, vi } from 'vitest';
import DesktopPeople from '../frontend/src/components/desktop/DesktopPeople.jsx';

const league = {
  id: 'sample-league',
  seasonId: 'fall',
  name: 'River League',
  seasonName: 'Fall',
  revision: 3,
};
const team = { id: 'water', name: 'Water', leadCoachId: 'autumn', assistantCoachIds: [] };
const coaches = [
  { id: 'autumn', fullName: 'Autumn Coach', email: 'autumn@example.test', status: 'active' },
  { id: 'robin', fullName: 'Robin Coach', email: 'robin@example.test', status: 'active' },
];
const profile = { id: 'local-actor', name: 'Morgan' };
function view(client, teams = [team]) {
  const onSaved = vi.fn();
  render(
    <DesktopPeople
      client={{ readCoaches: async () => ({ revision: 3, coaches }), ...client }}
      snapshot={{ league, teams }}
      profile={profile}
      onSaved={onSaved}
    />
  );
  return onSaved;
}
function file(name, text) {
  return { name, size: text.length, text: async () => text };
}
describe('local coaching and evaluations', () => {
  it.each([
    ['Coach file', 'first_name,last_name,email,status\nSample,Coach,sample@example.test,active'],
    ['Evaluation file', 'external_registration_id,rating\nPLAYER-ONE,4'],
  ])('explains a multiple-file drop and clears the old review for %s', async (label, csv) => {
    const preview = vi.fn().mockResolvedValue({
      created: 1,
      updated: 0,
      unchanged: 0,
      unmatched: 0,
      warnings: [],
      changes: [],
    });
    view({ previewCoaches: preview, previewEvaluations: preview });
    const source = file('one.csv', csv);
    const input = screen.getByLabelText(label);
    fireEvent.change(input, { target: { files: [source] } });
    expect(await screen.findByRole('heading', { name: 'Review one.csv' })).toBeVisible();
    fireEvent.drop(screen.getByLabelText(label), { dataTransfer: { files: [source, source] } });
    expect(screen.getByRole('alert')).toHaveTextContent('Choose one file at a time.');
    expect(screen.queryByRole('heading', { name: 'Review one.csv' })).toBeNull();
    expect(preview).toHaveBeenCalledTimes(1);
    fireEvent.change(screen.getByLabelText(label), { target: { files: [source] } });
    expect(await screen.findByRole('heading', { name: 'Review one.csv' })).toBeVisible();
    expect(screen.queryByText('Choose one file at a time.')).toBeNull();
  });
  it('reviews permitted coach details and requires confirmation to replace a previous edit', async () => {
    const review = {
      created: 0,
      updated: 1,
      unchanged: 0,
      unmatched: 0,
      previewToken: 'checked',
      warnings: [],
      changes: [
        {
          id: 'robin',
          name: 'Robin Coach',
          previousActor: profile.id,
          previousAt: '2026-08-01T14:00:00Z',
          fields: [{ field: 'status', before: 'inactive', after: 'active' }],
        },
      ],
    };
    const previewCoaches = vi.fn().mockResolvedValue(review),
      applyCoaches = vi
        .fn()
        .mockRejectedValueOnce(new Error('Save not confirmed.'))
        .mockResolvedValue(review);
    const saved = view({ previewCoaches, applyCoaches });
    const source = file(
      'coaches.csv',
      'first_name,last_name,email,status,guardian_phone\nRobin,Coach,robin@example.test,active,555-0100'
    );
    fireEvent.change(screen.getByLabelText('Coach file'), { target: { files: [source] } });
    expect(await screen.findByText(/Previous edit by Morgan/)).toBeVisible();
    fireEvent.click(screen.getByRole('button', { name: 'Import coaches' }));
    expect(applyCoaches).not.toHaveBeenCalled();
    expect(screen.getByRole('alert')).toHaveTextContent('River League, Fall');
    fireEvent.click(screen.getByRole('button', { name: 'Confirm changes' }));
    expect(await screen.findByText('Save not confirmed.')).toBeVisible();
    fireEvent.click(screen.getByRole('button', { name: 'Confirm changes' }));
    await vi.waitFor(() =>
      expect(saved).toHaveBeenCalledWith(
        'Coach registrations saved. Added 0, updated 1 and left 0 unmatched.'
      )
    );
    expect(applyCoaches.mock.calls[0].at(-1)).toBe(source.name);
    expect(applyCoaches.mock.calls[0]).toEqual(applyCoaches.mock.calls[1]);
    expect(JSON.stringify(previewCoaches.mock.calls)).not.toContain('555-0100');
  });
  it('keeps unmatched evaluations visible without enabling a no-op write', async () => {
    const previewEvaluations = vi.fn().mockResolvedValue({
      created: 0,
      updated: 0,
      unchanged: 0,
      unmatched: 1,
      warnings: [{ row: 1, code: 'unmatched-player' }],
      changes: [],
    });
    view({ previewEvaluations });
    fireEvent.change(screen.getByLabelText('Evaluation file'), {
      target: {
        files: [file('evaluations.csv', 'external_registration_id,rating\nPLAYER-NOT-HERE,4')],
      },
    });
    expect(await screen.findByText(/Player registration was not matched/)).toBeVisible();
    expect(screen.getByRole('button', { name: 'Import evaluations' })).toBeDisabled();
  });
  it('names the old and proposed lead and assistants before persisting the selected team', async () => {
    const setTeamCoaches = vi.fn().mockResolvedValue({ id: team.id, revision: 4 });
    const saved = view({ setTeamCoaches });
    fireEvent.change(await screen.findByLabelText('Team to staff'), { target: { value: team.id } });
    fireEvent.change(screen.getByLabelText('Head coach'), { target: { value: 'robin' } });
    fireEvent.click(
      within(screen.getByRole('group', { name: 'Assistant coaches' })).getByLabelText(/Autumn/)
    );
    fireEvent.click(screen.getByRole('button', { name: 'Review coaching changes' }));
    expect(screen.getByRole('alert')).toHaveTextContent('Autumn Coach → Robin Coach');
    expect(setTeamCoaches).not.toHaveBeenCalled();
    fireEvent.click(screen.getByRole('button', { name: 'Confirm coaching changes' }));
    await vi.waitFor(() => expect(saved).toHaveBeenCalled());
    expect(setTeamCoaches).toHaveBeenCalledWith(
      league.id,
      league.seasonId,
      3,
      { teamId: team.id, leadCoachId: 'robin', assistantCoachIds: ['autumn'] },
      expect.any(String)
    );
  });
});
