import { useState } from 'react';
import Button from '../ui/Button.jsx';
import Modal from '../ui/Modal.jsx';
import { useDesktopAction } from './useDesktopAction.js';

export const sharingReasons = {
  'reserved-division': 'Reserved for a division in the original season.',
  'missing-season-settings': 'Both seasons need dates and a time zone.',
  'different-time-zone': 'The seasons use different time zones.',
  'outside-season-dates': 'The availability falls outside the season dates.',
};

const properties = {
  field_id: 'Field',
  field_subunit_id: 'Field section',
  division_id: 'Reserved division',
  start_time: 'Start time',
  end_time: 'End time',
  capacity: 'Capacity',
  slot_date: 'Game date',
  day_of_week: 'Weekday',
  week_index: 'Week',
  valid_from: 'First date',
  valid_until: 'Last date',
  scope: 'Closure applies to',
  scopeId: 'Venue or field',
  blackoutFrom: 'First closed date',
  blackoutUntil: 'Last closed date',
  allDay: 'All day',
  startMinutes: 'Closure starts',
  endMinutes: 'Closure ends',
  reason: 'Reason',
  note: 'Operational note',
};

export default function DesktopAvailabilitySharing({
  item,
  facilities,
  seasons,
  client,
  divisions = [],
  onClose,
  onSaved,
}) {
  const { record, summary, updated } = item;
  const existing = facilities.sharedAvailability?.find((row) => row.id === record.id);
  const origin = existing?.originSeasonId ?? facilities.seasonId;
  const [mode, setMode] = useState(existing?.mode ?? 'selected');
  const [selected, setSelected] = useState(existing?.seasons.map((s) => s.id) ?? [origin]);
  const [review, setReview] = useState(null);
  const action = useDesktopAction();
  const args = [facilities.leagueId, facilities.seasonId, facilities.revision];
  function display(field, value) {
    if (value == null) return 'Unspecified';
    if (typeof value === 'boolean') return value ? 'Yes' : 'No';
    if (field === 'startMinutes' || field === 'endMinutes')
      return [Math.floor(value / 60), value % 60].map((n) => String(n).padStart(2, '0')).join(':');
    const names = {
      field_id: facilities.fields,
      field_subunit_id: facilities.fieldSubunits,
      division_id: divisions,
      scopeId: [...facilities.locations, ...facilities.fields],
    };
    const named = names[field]?.find((row) => row.id === value);
    return named?.name ?? named?.label ?? String(value);
  }
  function preview() {
    void action.run(async () => {
      const change = {
        kind: record.kind,
        recordId: record.id,
        mode,
        seasonIds: mode === 'selected' ? selected : [],
        ...(updated && { record: updated }),
      };
      const receipt = await client.previewAvailabilitySharing(...args, change);
      setReview({ receipt, change, operation: crypto.randomUUID() });
    });
  }
  function apply() {
    void action.run(async () => {
      await client.applyAvailabilitySharing(
        ...args,
        review.change,
        review.receipt.previewToken,
        review.operation
      );
      onSaved('Field availability saved for the reviewed seasons.');
    });
  }
  return (
    <Modal
      open
      title={review ? 'Review affected seasons' : 'Share field availability'}
      onClose={() => {
        if (!action.busy) onClose();
      }}
    >
      <p>{summary}</p>
      {review ? (
        <>
          <p>
            {review.receipt.after.mode === 'organization'
              ? 'This applies to every season, including future seasons.'
              : 'This applies to the selected seasons.'}
          </p>
          {updated && (
            <ul aria-label="Changes to shared availability">
              {Object.entries(properties)
                .filter(
                  ([key]) => review.receipt.previousRecord[key] !== review.receipt.record[key]
                )
                .map(([key, label]) => (
                  <li key={key}>
                    {label} · {display(key, review.receipt.previousRecord[key])} →{' '}
                    {display(key, review.receipt.record[key])}
                  </li>
                ))}
            </ul>
          )}
          <ul>
            {review.receipt.affectedSeasons.map((s) => (
              <li key={s.id}>
                <strong>{s.name}</strong> ·{' '}
                {s.willBeShared ? (s.wasShared ? 'Retained' : 'Added') : 'Removed'}
                {s.unavailableReason && ' · ' + sharingReasons[s.unavailableReason]}
              </li>
            ))}
          </ul>
          <div className="local-actions">
            <Button onClick={apply} disabled={action.busy}>
              Confirm availability changes
            </Button>
            <Button
              variant="secondary"
              disabled={action.busy}
              onClick={() => {
                setReview(null);
                action.clearError();
              }}
            >
              Back
            </Button>
          </div>
        </>
      ) : (
        <fieldset disabled={action.busy} className="local-fields">
          <legend>Availability applies to</legend>
          <label>
            <input
              type="radio"
              name="scope"
              checked={mode === 'selected'}
              onChange={() => setMode('selected')}
            />{' '}
            Selected seasons
          </label>
          <label>
            <input
              type="radio"
              name="scope"
              checked={mode === 'organization'}
              onChange={() => setMode('organization')}
            />{' '}
            All current and future seasons
          </label>
          {mode === 'selected' &&
            seasons.map((s) => (
              <label key={s.id}>
                <input
                  type="checkbox"
                  checked={selected.includes(s.id)}
                  disabled={s.id === origin || s.status === 'completed'}
                  onChange={(event) =>
                    setSelected(
                      event.target.checked
                        ? [...selected, s.id]
                        : selected.filter((id) => id !== s.id)
                    )
                  }
                />
                {s.name} · {s.seasonYear}
                {s.id === origin ? ' (original season)' : ''}
                {s.status === 'completed' ? ' (completed)' : ''}
              </label>
            ))}
          <Button onClick={preview}>Preview affected seasons</Button>
        </fieldset>
      )}
      {action.error && <p role="alert">{action.error}</p>}
      <Button variant="ghost" disabled={action.busy} onClick={onClose}>
        Cancel
      </Button>
    </Modal>
  );
}
