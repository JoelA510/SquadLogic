import { useEffect, useState } from 'react';
import Button from '../ui/Button.jsx';
import DesktopFacilityEditor from './DesktopFacilityEditor.jsx';
import DesktopAvailabilitySharing, { sharingReasons } from './DesktopAvailabilitySharing.jsx';
import DesktopPermits from './DesktopPermits.jsx';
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
  const retirement = row.effective_to ? 'Available through ' + row.effective_to : '';
  const field = (id) => facilities.fields.find((item) => item.id === id)?.name ?? 'Unknown field';
  const venue = (id) =>
    facilities.locations.find((item) => item.id === id)?.name ?? 'Unknown venue';
  switch (row.kind) {
    case 'location':
      return [
        row.name,
        [
          row.address,
          row.lighting_available === true
            ? 'Lit'
            : row.lighting_available === false
              ? 'Unlit'
              : 'Lighting unknown',
          retirement,
        ]
          .filter(Boolean)
          .join(' · '),
      ];
    case 'field':
      return [
        row.name,
        [
          venue(row.location_id),
          row.size,
          row.surface_type,
          row.max_age ? 'Age limit ' + row.max_age : '',
          row.active ? 'Active' : 'Inactive',
          retirement,
        ]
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
          row.label,
          row.start_time + '–' + row.end_time,
          'Capacity ' + row.capacity,
        ]
          .filter(Boolean)
          .join(' · '),
      ];
  }
}

export default function DesktopFacilities({
  client,
  permitClient = undefined,
  league,
  divisions,
  onSaved,
}) {
  const [data, setData] = useState(null);
  const [error, setError] = useState('');
  const [attempt, setAttempt] = useState(0);
  const [editing, setEditing] = useState(null);
  const [removing, setRemoving] = useState(null);
  const [sharing, setSharing] = useState(null);
  const [section, setSection] = useState(null);
  const action = useDesktopAction();
  useEffect(() => {
    let current = true;
    Promise.all([
      client.readFacilities(league.id, league.seasonId),
      client.previewAvailabilitySharing ? client.listSeasons(league.id) : null,
    ])
      .then(([result, seasonList]) => {
        if (result.leagueId !== league.id || result.seasonId !== league.seasonId)
          throw new Error('Facility records did not match the selected season.');
        if (
          result.revision !== league.revision ||
          (seasonList &&
            (seasonList.revision !== league.revision || seasonList.leagueId !== league.id))
        )
          throw new Error(
            'The league changed while its facilities were opening. Reload the league to see the current fields.'
          );
        if (current) setData({ ...result, seasons: seasonList?.seasons ?? [] });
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
  const seasonName = (id) => data.seasons.find((s) => s.id === id)?.name ?? id;
  const completed = league.status === 'completed';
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
                  disabled={completed || Boolean(needs)}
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
                    const scope = data.sharedAvailability?.find((row) => row.id === record.id);
                    return (
                      <li className="local-row" key={record.id}>
                        <div>
                          <strong>{title}</strong>
                          <p>{summary}</p>
                          {scope && (
                            <p>
                              {scope.mode === 'organization'
                                ? 'Shared with all seasons'
                                : 'Shared with ' + scope.seasons.map((s) => s.name).join(', ')}
                            </p>
                          )}
                          {data.otherSeasonBookings
                            ?.filter((b) => b.slotId === record.id)
                            .map((b) => (
                              <p key={b.seasonId + '/' + b.firstDate + '/' + b.lastDate}>
                                Booked by {seasonName(b.seasonId)} · {b.firstDate} – {b.lastDate}
                                {b.units ? ' · ' + b.units + ' capacity used' : ''}
                              </p>
                            ))}
                        </div>
                        <Button
                          variant="ghost"
                          size="sm"
                          aria-label={
                            'Edit ' + group.label.toLowerCase() + ' ' + title + ' ' + summary
                          }
                          disabled={completed}
                          onClick={() =>
                            setEditing({ group, record, summary: title + ' · ' + summary, scope })
                          }
                        >
                          Edit
                        </Button>
                        {client.previewAvailabilitySharing &&
                          ['practiceSlot', 'gameSlot', 'blackout'].includes(group.kind) && (
                            <Button
                              variant="ghost"
                              size="sm"
                              disabled={completed}
                              aria-label={
                                'Share across seasons: ' +
                                group.label.toLowerCase() +
                                ' ' +
                                title +
                                ' ' +
                                summary
                              }
                              onClick={() =>
                                setSharing({ record, summary: title + ' · ' + summary })
                              }
                            >
                              Share across seasons
                            </Button>
                          )}
                        {group.kind === 'blackout' && !scope && (
                          <Button
                            variant="ghost"
                            size="sm"
                            disabled={completed}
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
      {data.fieldSubunits.length > 0 && (
        <section className="card local-panel" aria-label="Field sections">
          <h2>Field sections</h2>
          <ul className="local-list">
            {data.fieldSubunits.map((unit) => {
              const fieldName = data.fields.find((field) => field.id === unit.field_id)?.name;
              const name = [fieldName, unit.label].filter(Boolean).join(' · ');
              return (
                <li className="local-row" key={unit.id}>
                  <span>
                    {name} ·{' '}
                    {unit.effective_to ? 'Available through ' + unit.effective_to : 'No end date'}
                  </span>
                  <Button
                    variant="secondary"
                    disabled={completed}
                    onClick={() => {
                      action.clearError();
                      setSection({
                        id: unit.id,
                        name,
                        date: unit.effective_to ?? '',
                        op: crypto.randomUUID(),
                      });
                    }}
                    aria-label={'Edit availability for ' + name}
                  >
                    Edit availability
                  </Button>
                </li>
              );
            })}
          </ul>
        </section>
      )}
      {section && (
        <Modal
          open
          title={'Availability for ' + section.name}
          onClose={() => {
            if (!action.busy) setSection(null);
          }}
        >
          <form
            className="local-fields"
            onSubmit={(event) => {
              event.preventDefault();
              void action.run(async () => {
                await client.setSubfieldEnd(
                  league.id,
                  league.seasonId,
                  league.revision,
                  section.id,
                  section.date || null,
                  section.op
                );
                onSaved('Availability saved for ' + section.name + '.');
              });
            }}
          >
            <label>
              Last available day
              <input
                type="date"
                value={section.date}
                onChange={(event) => {
                  action.clearError();
                  setSection({ ...section, date: event.target.value, op: crypto.randomUUID() });
                }}
              />
            </label>
            <p>Leave blank for no end date. This limit applies to bookings for this section.</p>
            {action.error && <p role="alert">{action.error}</p>}
            <Button type="submit" disabled={action.busy}>
              Save section availability
            </Button>
          </form>
        </Modal>
      )}
      {data.unavailableShared?.length > 0 && (
        <section className="card local-panel">
          <h2>Shared availability outside this season</h2>
          <ul>
            {data.unavailableShared.map((row) => (
              <li key={row.id}>
                {collections.find((group) => group.kind === row.kind)?.label} from{' '}
                {seasonName(row.originSeasonId)} · {sharingReasons[row.reason]}
              </li>
            ))}
          </ul>
        </section>
      )}
      {sharing && (
        <DesktopAvailabilitySharing
          divisions={divisions}
          item={sharing}
          facilities={data}
          seasons={data.seasons}
          client={client}
          onClose={() => setSharing(null)}
          onSaved={onSaved}
        />
      )}
      {editing && (
        <DesktopFacilityEditor
          key={editing.record?.id ?? editing.group.kind}
          kind={editing.group.kind}
          kindLabel={editing.group.label}
          record={editing.record}
          facilities={data}
          divisions={divisions}
          client={client}
          reviewSharedEdit={
            editing.scope
              ? (updated) => {
                  setSharing({ record: editing.record, summary: editing.summary, updated });
                  setEditing(null);
                }
              : undefined
          }
          onClose={() => setEditing(null)}
          onSaved={onSaved}
        />
      )}
      {permitClient && (
        <DesktopPermits client={permitClient} league={league} facilities={data} onSaved={onSaved} />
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
