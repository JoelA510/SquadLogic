import { expect, it, vi } from 'vitest';
import { render, screen, fireEvent, waitFor } from '@testing-library/react';
import DesktopFacilityEditor from '../frontend/src/components/desktop/DesktopFacilityEditor.jsx';

it.each([
  ['practice_only', 'practice_only'],
  ['game', 'game'],
  [undefined, ''],
])(
  'opens a field with equipment %s and preserves it when its surface changes',
  async (equipment, displayed) => {
    const record = {
      kind: 'field',
      id: crypto.randomUUID(),
      location_id: crypto.randomUUID(),
      name: 'North',
      surface_type: 'Grass',
      equipment,
    };
    const client = { saveFacility: vi.fn().mockResolvedValue({}) };
    render(
      <DesktopFacilityEditor
        kind="field"
        kindLabel="Field"
        record={record}
        facilities={{
          leagueId: crypto.randomUUID(),
          seasonId: crypto.randomUUID(),
          revision: 3,
          fields: [],
          locations: [{ id: record.location_id, name: 'Park' }],
        }}
        divisions={[]}
        client={client}
        onClose={vi.fn()}
        onSaved={vi.fn()}
      />
    );
    expect(screen.getByLabelText('Field equipment')).toHaveValue(displayed);
    fireEvent.change(screen.getByLabelText('Surface'), { target: { value: 'Turf' } });
    fireEvent.click(screen.getByRole('button', { name: 'Save field' }));
    await waitFor(() => expect(client.saveFacility).toHaveBeenCalledOnce());
    const saved = client.saveFacility.mock.calls[0][3];
    expect(saved.surface_type).toBe('Turf');
    expect(JSON.parse(JSON.stringify(saved)).equipment).toBe(equipment);
  }
);
