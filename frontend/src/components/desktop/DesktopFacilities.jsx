import { useEffect, useState } from 'react';
import Button from '../ui/Button.jsx';
import DesktopFacilityEditor from './DesktopFacilityEditor.jsx';
import Modal from '../ui/Modal.jsx';
import { useDesktopAction } from './useDesktopAction.js';

const collections = [
  { key: 'locations', kind: 'location', label: 'Venue', plural: 'Venues' },
  { key: 'fields', kind: 'field', label: 'Field', plural: 'Fields' },
  {
    key: 'practiceSlots',
    kind: 'practiceSlot',
    label: 'Practice slot',
    plural: 'Weekly practice slots',
  },
  { key: 'gameSlots', kind: 'gameSlot', label: 'Game slot', plural: 'Dated game slots' },
  { key: 'closures', kind: 'blackout', label: 'Blackout', plural: 'Blackouts' },
];

function describe(row, facilities) {
  const field = (id) => facilities.fields.find((item) => item.id === id)?.name ?? 'Unknown field';
  const venue = (id) =>
    facilities.locations.find((item) => item.id === id)?.name ?? 'Unknown venue';
  switch (row.kind) {
    case 'location':
      return [
        row.name,
        row.lighting_available === true
          ? 'Lit'
          : row.lighting_available === false
            ? 'Unlit'
            : 'Lighting unknown',
      ];
    case 'field':
      return [
        row.name,
        [venue(row.location_id), row.size, row.surface_type, row.active ? 'Active' : 'Inactive']
          .filter(Boolean)
          .join(' · '),
      ];
    case 'blackout':
      return [
        row.scope === 'field' ? field(row.scopeId) : venue(row.scopeId),
        [
          row.blackoutFrom + ' – ' + row.blackoutUntil,
          row.reason,
          row.allDay ? 'All day' : 'Timed closure',
        ].join(' · '),
      ];
    default:
      return [
        field(row.field_id),
        [
          row.slot_date || row.day_of_week,
          row.start_time + '–' + row.end_time,
          'Capacity ' + row.capacity,
        ].join(' · '),
      ];
  }
}

export default function DesktopFacilities({ client, league, divisions, onSaved }) {
  const [data, setData] = useState(null);
  const [error, setError] = useState('');
  const [attempt, setAttempt] = useState(0);
  const [editing, setEditing] = useState(null);
  const [removing, setRemoving] = useState(null);
  const action = useDesktopAction();
  useEffect(() => {
    let current = true;
    client
      .readFacilities(league.id, league.seasonId)
      .then((result) => {
        if (result.leagueId !== league.id || result.seasonId !== league.seasonId)
          throw new Error('Facility records did not match the selected season.');
        if (result.revision !== league.revision)
          throw new Error(
            'The league changed while its facilities were opening. Reload the league to see the current fields.'
          );
        if (current) setData(result);
      })
      .catch((cause) => {
        if (current) setError(cause.message || 'Could not read facilities.');
      });
    return () => {
      current = false;
    };
  }, [client, league.id, league.seasonId, league.revision, attempt]);
  if (error)
    return (
      <section className="card local-panel">
        <p role="alert">{error}</p>
        <Button
          variant="secondary"
          onClick={() => {
            setError('');
            setAttempt((n) => n + 1);
          }}
        >
          Retry facilities
        </Button>
        <Button variant="ghost" onClick={() => onSaved('League reloaded.')}>
          Reload league
        </Button>
      </section>
    );
  if (!data) return <p role="status">Reading fields and availability…</p>;
  return (
    <>
      <div className="local-grid">
        {collections.map((group) => {
          const records = data[group.key];
          const needs =
            group.kind === 'field' && !data.locations.length
              ? 'Add a venue first.'
              : ['practiceSlot', 'gameSlot'].includes(group.kind) &&
                  !data.fields.some((field) => field.active)
                ? 'Add an active field first.'
                : group.kind === 'blackout' && !data.locations.length
                  ? 'Add a venue or field first.'
                  : '';
          return (
            <section className="card local-panel" aria-label={group.plural} key={group.key}>
              <div className="local-row">
                <h2>{group.plural}</h2>
                <Button
                  variant="secondary"
                  disabled={Boolean(needs)}
                  onClick={() => setEditing({ group, record: null })}
                >
                  Add {group.label.toLowerCase()}
                </Button>
              </div>
              {needs && <p className="local-caption">{needs}</p>}
              {records.length ? (
                <ul className="local-list">
                  {records.map((record) => {
                    const [title, summary] = describe(record, data);
                    return (
                      <li className="local-row" key={record.id}>
                        <div>
                          <strong>{title}</strong>
                          <p>{summary}</p>
                        </div>
                        <Button
                          variant="ghost"
                          size="sm"
                          aria-label={
                            'Edit ' + group.label.toLowerCase() + ' ' + title + ' ' + summary
                          }
                          onClick={() => setEditing({ group, record })}
                        >
                          Edit
                        </Button>
                        {group.kind === 'blackout' && (
                          <Button
                            variant="ghost"
                            size="sm"
                            aria-label={'Remove blackout ' + title + ' ' + summary}
                            onClick={() => {
                              action.clearError();
                              setRemoving({
                                record,
                                title,
                                summary,
                                operationId: crypto.randomUUID(),
                              });
                            }}
                          >
                            Remove
                          </Button>
                        )}
                      </li>
                    );
                  })}
                </ul>
              ) : (
                <p className="local-caption">No {group.plural.toLowerCase()} saved.</p>
              )}
            </section>
          );
        })}
      </div>
      {editing && (
        <DesktopFacilityEditor
          key={editing.record?.id ?? editing.group.kind}
          kind={editing.group.kind}
          kindLabel={editing.group.label}
          record={editing.record}
          facilities={data}
          divisions={divisions}
          client={client}
          onClose={() => setEditing(null)}
          onSaved={onSaved}
        />
      )}
      {removing && (
        <Modal
          open
          title={'Remove blackout for ' + removing.title + '?'}
          onClose={() => {
            if (!action.busy) setRemoving(null);
          }}
        >
          <p>{removing.summary}</p>
          <p>Removing this blackout makes these dates available to future scheduling runs.</p>
          {action.error && <p role="alert">{action.error}</p>}
          <div className="local-actions">
            <Button variant="secondary" disabled={action.busy} onClick={() => setRemoving(null)}>
              Keep blackout
            </Button>
            <Button
              disabled={action.busy}
              onClick={() =>
                void action.run(async () => {
                  await client.removeBlackout(
                    data.leagueId,
                    data.seasonId,
                    data.revision,
                    removing.record.id,
                    removing.operationId
                  );
                  onSaved('Blackout removed for ' + removing.title + '.');
                })
              }
            >
              Confirm removal
            </Button>
          </div>
        </Modal>
      )}
    </>
  );
}
