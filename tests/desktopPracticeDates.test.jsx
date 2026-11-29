import { fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import { expect, it, vi } from 'vitest';
import DesktopPracticeDates from '../frontend/src/components/desktop/DesktopPracticeDates.jsx';

function fixture() {
  const [leagueId, seasonId, teamId, practiceId, slot, otherSlot, field, profileId] = Array.from(
    { length: 8 },
    () => crypto.randomUUID()
  );
  const scope = { leagueId, seasonId, revision: 3 };
  const snapshot = {
    league: { id: leagueId, seasonId, revision: 3, status: 'active' },
    teams: [{ id: teamId, name: 'North' }],
  };
  const facilities = {
    ...scope,
    fields: [{ id: field, name: 'West field' }],
    practiceSlots: [
      { id: slot, field_id: field, day_of_week: 'mon', start_time: '17:00', end_time: '18:00' },
      {
        id: otherSlot,
        field_id: field,
        day_of_week: 'tue',
        start_time: '18:00',
        end_time: '19:00',
      },
    ],
  };
  const schedule = {
    ...scope,
    practices: [
      { id: practiceId, teamId, slotId: slot, firstDate: '2026-09-01', lastDate: '2026-09-30' },
    ],
    practiceExceptions: [],
    lightingOverrides: [
      {
        id: crypto.randomUUID(),
        slotId: slot,
        firstDate: '2026-09-01',
        lastDate: '2026-09-30',
        requestedBy: profileId,
        status: 'requested',
      },
    ],
  };
  const client = {
    previewPracticeOverride: vi.fn(async (_l, _s, _r, change) => ({
      previewToken: 'reviewed',
      before: null,
      after: { ...change, teamId },
    })),
    applyPracticeOverride: vi.fn().mockResolvedValue({ revision: 4 }),
  };
  return {
    teamId,
    practiceId,
    otherSlot,
    scope,
    props: { snapshot, facilities, schedule, client, profile: { id: profileId }, onSaved: vi.fn() },
  };
}
it('shows the named replacement and keeps the original series until the dated review is confirmed', async () => {
  const { teamId, practiceId, otherSlot, scope, props } = fixture();
  render(<DesktopPracticeDates {...props} />);
  fireEvent.change(screen.getByLabelText('Team calendar'), { target: { value: teamId } });
  fireEvent.change(screen.getByLabelText('Practice series'), { target: { value: practiceId } });
  fireEvent.change(screen.getByLabelText('Replacement slot'), { target: { value: otherSlot } });
  fireEvent.change(screen.getByLabelText('First affected date'), {
    target: { value: '2026-09-07' },
  });
  fireEvent.change(screen.getByLabelText('Last affected date'), {
    target: { value: '2026-09-08' },
  });
  fireEvent.click(screen.getByRole('button', { name: 'Review dated change' }));
  let dialog = await screen.findByRole('dialog');
  expect(within(dialog).getByText(/After · North/)).toHaveTextContent(
    'West field · tue · 18:00–19:00'
  );
  fireEvent.click(within(dialog).getByRole('button', { name: 'Back' }));
  expect(props.client.applyPracticeOverride).not.toHaveBeenCalled();
  fireEvent.click(screen.getByRole('button', { name: 'Review dated change' }));
  dialog = await screen.findByRole('dialog');
  fireEvent.click(within(dialog).getByRole('button', { name: 'Confirm dated change' }));
  await waitFor(() => expect(props.onSaved).toHaveBeenCalled());
  expect(props.client.applyPracticeOverride).toHaveBeenCalledWith(
    scope.leagueId,
    scope.seasonId,
    3,
    expect.objectContaining({
      type: 'recordException',
      kind: 'relocated',
      practiceId,
      slotId: otherSlot,
      firstDate: '2026-09-07',
      lastDate: '2026-09-08',
    }),
    'reviewed',
    expect.any(String)
  );
});
it('leaves a lighting decision for a second profile and exposes its review to that profile', () => {
  const { props } = fixture();
  const mounted = render(<DesktopPracticeDates {...props} />);
  expect(screen.getByText('A different administrator must review this request.')).toBeVisible();
  expect(screen.queryByRole('button', { name: 'Approve lighting' })).toBeNull();
  mounted.rerender(<DesktopPracticeDates {...props} profile={{ id: crypto.randomUUID() }} />);
  expect(screen.getByRole('button', { name: 'Approve lighting' })).toBeEnabled();
  expect(screen.getByRole('button', { name: 'Reject lighting' })).toBeEnabled();
});

it('reopens the selected team calendar on refresh and drops a selection from a different season', () => {
  const { props, teamId } = fixture();
  const onCalendarChange = vi.fn();
  const form = render(<DesktopPracticeDates {...props} onCalendarChange={onCalendarChange} />);
  fireEvent.change(screen.getByLabelText('Team calendar'), { target: { value: teamId } });
  const details = screen.getByText(/Practice calendar ·/).closest('details');
  details.open = true;
  fireEvent(details, new Event('toggle'));
  const selection = onCalendarChange.mock.lastCall[0];
  expect(selection).toEqual({ seasonId: props.snapshot.league.seasonId, teamId, expanded: true });
  form.unmount();
  const refreshed = render(<DesktopPracticeDates {...props} calendarSelection={selection} />);
  expect(screen.getByLabelText('Team calendar')).toHaveValue(teamId);
  expect(screen.getByText(/Practice calendar ·/).closest('details')).toHaveAttribute('open');
  refreshed.unmount();
  render(
    <DesktopPracticeDates
      {...props}
      calendarSelection={{ ...selection, seasonId: crypto.randomUUID() }}
    />
  );
  expect(screen.getByLabelText('Team calendar')).toHaveValue('');
});
