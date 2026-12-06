import { readFile } from 'node:fs/promises';
import { fireEvent, render, screen, within } from '@testing-library/react';
import { expect, it, vi } from 'vitest';
import DesktopWeeklyFieldImport from '../frontend/src/components/WeeklyFieldImport.jsx';
import { createLocalFacilityClient } from '../frontend/src/lib/localFacilityClient.js';

it('reviews the sample before writing and validates a receipt spanning several native revisions', async () => {
  const id = crypto.randomUUID(),
    seasonId = crypto.randomUUID();
  const snapshot = {
    league: { id, seasonId, revision: 3, startDate: '2027-04-01', endDate: '2027-04-12' },
    divisions: [],
  };
  const token = 'a'.repeat(64);
  const changes = [];
  const invoke = vi.fn(async (_command, { request }) => {
    if (request.type === 'previewFieldTemplate')
      return { revision: 3, blocked: [], previewToken: token };
    if (request.type === 'applyFieldTemplate') {
      changes.push(request);
      return { applied: request.edits.length, revision: 3 + request.edits.length };
    }
    throw new Error('Unexpected command');
  });
  const client = {
    ...createLocalFacilityClient('session', invoke),
    readFacilities: vi.fn().mockResolvedValue({
      leagueId: id,
      seasonId,
      revision: 3,
      locations: [],
      fields: [],
      gameSlots: [],
      practiceSlots: [],
    }),
  };
  const onSaved = vi.fn();
  render(<DesktopWeeklyFieldImport snapshot={snapshot} client={client} onSaved={onSaved} />);
  const sample = new Blob([
    new Uint8Array(await readFile('frontend/public/templates/squadlogic-weekly-fields.csv')),
  ]);
  fireEvent.change(screen.getByLabelText('Weekly field file'), {
    target: { files: [new File([sample], 'field-windows.csv')] },
  });
  const review = within(await screen.findByRole('region', { name: 'Weekly field import review' }));
  expect(review.getByText('Row 4')).toBeVisible();
  expect(review.getAllByText('Field equipment · Game equipment').length).toBeGreaterThan(0);
  expect(review.getAllByText('Field equipment · Practice only').length).toBeGreaterThan(0);
  expect(review.getAllByText('Division · All divisions').length).toBeGreaterThan(0);
  expect(review.getAllByText('Half fields · No').length).toBeGreaterThan(0);
  const button = review.getByRole('button', { name: 'Apply field import' });
  expect(button).toBeDisabled();
  expect(changes).toHaveLength(0);
  fireEvent.click(review.getByRole('checkbox'));
  fireEvent.click(button);
  await vi.waitFor(() => expect(onSaved).toHaveBeenCalledWith('Field import saved 9 changes.'));
  expect(changes).toHaveLength(1);
  expect(
    changes[0].edits.filter((e) => e.record.kind === 'gameSlot').map((e) => e.record.slot_date)
  ).toEqual(['2027-04-03', '2027-04-10']);
  const saved = changes[0].edits.map(({ newId, record }) => ({ ...record, id: newId }));
  client.readFacilities.mockResolvedValue({
    leagueId: id,
    seasonId,
    revision: 3,
    locations: saved.filter((r) => r.kind === 'location'),
    fields: saved.filter((r) => r.kind === 'field'),
    gameSlots: saved.filter((r) => r.kind === 'gameSlot'),
    practiceSlots: saved.filter((r) => r.kind === 'practiceSlot'),
  });
  const revised = (
    await readFile('frontend/public/templates/squadlogic-weekly-fields.csv', 'utf8')
  ).replace('Monday,16:00,18:00', 'Monday,16:30,18:00');
  fireEvent.change(screen.getByLabelText('Weekly field file'), {
    target: { files: [new File([revised], 'revised.csv')] },
  });
  const single = within(await screen.findByRole('region', { name: 'Weekly field import review' }));
  expect(single.getByText('1 change to save. 0 rows excluded.')).toBeVisible();
  fireEvent.click(single.getByRole('checkbox'));
  fireEvent.click(single.getByRole('button', { name: 'Apply field import' }));
  await vi.waitFor(() => expect(onSaved).toHaveBeenCalledWith('Field import saved 1 change.'));
});
