import { useState } from 'react';
import {
  BLACKOUT_DB_REASON,
  NoteSchema,
  clockToMinutes,
  minutesToClock,
} from '@squadlogic/core/fieldAdmin/index.js';
import Button from '../ui/Button.jsx';
import Modal from '../ui/Modal.jsx';
import { useDesktopAction } from './useDesktopAction.js';

const weekdays = ['mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun'];
const empty = (value) => value === '' || value == null;
const numberOrNull = (value) => (empty(value) ? null : Number(value));
const textOrNull = (value) => String(value ?? '').trim() || null;

function initial(kind) {
  const shared = { kind, id: null };
  if (kind === 'location')
    return {
      ...shared,
      name: '',
      address: null,
      effective_to: null,
      latitude: '',
      longitude: '',
      lighting_available: null,
    };
  if (kind === 'field')
    return {
      ...shared,
      name: '',
      location_id: '',
      surface_type: 'Grass',
      equipment: undefined,
      size: '11v11',
      max_age: null,
      effective_to: null,
      supports_halves: false,
      priority_rating: 1,
      active: true,
    };
  if (kind === 'blackout')
    return {
      ...shared,
      scope: 'field',
      scopeId: '',
      blackoutFrom: '',
      blackoutUntil: '',
      allDay: true,
      startMinutes: null,
      endMinutes: null,
      reason: 'closed',
      note: null,
    };
  const slot = {
    ...shared,
    field_id: '',
    division_id: null,
    field_subunit_id: null,
    start_time: '',
    end_time: '',
    capacity: 1,
  };
  return kind === 'practiceSlot'
    ? { ...slot, label: null, day_of_week: 'mon', valid_from: null, valid_until: null }
    : { ...slot, slot_date: '', week_index: null };
}

function normalize(draft) {
  if (draft.kind === 'location')
    return {
      ...draft,
      name: draft.name.trim(),
      latitude: numberOrNull(draft.latitude),
      address: textOrNull(draft.address),
      effective_to: textOrNull(draft.effective_to),
      longitude: numberOrNull(draft.longitude),
    };
  if (draft.kind === 'field')
    return {
      ...draft,
      name: draft.name.trim(),
      surface_type: textOrNull(draft.surface_type),
      size: textOrNull(draft.size),
      max_age: textOrNull(draft.max_age),
      effective_to: textOrNull(draft.effective_to),
      priority_rating: numberOrNull(draft.priority_rating),
    };
  if (draft.kind === 'blackout') {
    const note = textOrNull(draft.note);
    if (note) {
      const valid = NoteSchema.safeParse(note);
      if (!valid.success) throw new Error('Use a short operational note without personal details.');
    }
    return {
      ...draft,
      note,
      startMinutes: draft.allDay ? null : draft.startMinutes,
      endMinutes: draft.allDay ? null : draft.endMinutes,
    };
  }
  const slot = {
    ...draft,
    division_id: textOrNull(draft.division_id),
    field_subunit_id: textOrNull(draft.field_subunit_id),
    capacity: numberOrNull(draft.capacity),
  };
  return draft.kind === 'practiceSlot'
    ? {
        ...slot,
        valid_from: textOrNull(draft.valid_from),
        label: textOrNull(draft.label),
        valid_until: textOrNull(draft.valid_until),
      }
    : { ...slot, week_index: numberOrNull(draft.week_index) };
}

export default function DesktopFacilityEditor({
  kind,
  kindLabel,
  record,
  facilities,
  divisions,
  client,
  reviewSharedEdit = undefined,
  onClose,
  onSaved,
}) {
  const [draft, setDraft] = useState(() => {
    const blank = initial(kind);
    return Object.fromEntries(
      Object.entries(blank).map(([key, defaultValue]) => [
        key,
        record?.[key] === undefined ? defaultValue : record[key],
      ])
    );
  });
  const [op, setOp] = useState(() => crypto.randomUUID());
  const action = useDesktopAction();
  function set(key, value, extra = {}) {
    setDraft((previous) => ({ ...previous, [key]: value, ...extra }));
    setOp(crypto.randomUUID());
    action.clearError();
  }
  function input(label, key, type = 'text', props = {}) {
    return (
      <label>
        {label}
        <input
          type={type}
          value={draft[key] ?? ''}
          onChange={(event) => set(key, event.target.value)}
          {...props}
        />
      </label>
    );
  }
  function select(label, key, values, required = true, extra = {}, disabled = false) {
    return (
      <label>
        {label}
        <select
          required={required}
          disabled={disabled}
          value={draft[key] ?? ''}
          onChange={(event) => set(key, event.target.value, extra)}
        >
          <option value="">{required ? 'Choose…' : 'Any'}</option>
          {values.map(({ id, name }) => (
            <option key={id} value={id}>
              {name}
            </option>
          ))}
        </select>
      </label>
    );
  }
  function checkbox(label, key) {
    return (
      <label className="local-check">
        <input
          type="checkbox"
          checked={Boolean(draft[key])}
          onChange={(event) => set(key, event.target.checked)}
        />
        {label}
      </label>
    );
  }
  const simple = (items) => items.map((id) => ({ id, name: id }));
  const fields = facilities.fields.filter((row) => row.active || row.id === draft.field_id);
  function save(event) {
    event.preventDefault();
    void action.run(async () => {
      if (reviewSharedEdit) {
        reviewSharedEdit(normalize(draft));
        return;
      }
      await client.saveFacility(
        facilities.leagueId,
        facilities.seasonId,
        facilities.revision,
        normalize(draft),
        op
      );
      onSaved(kindLabel + ' saved.');
    });
  }
  return (
    <Modal
      open
      title={(record ? 'Edit ' : 'Add ') + kindLabel.toLowerCase()}
      onClose={() => {
        if (!action.busy) onClose();
      }}
    >
      <form onSubmit={save} className="local-panel">
        <fieldset disabled={action.busy} className="local-fields">
          {kind === 'location' && (
            <>
              {input('Venue name', 'name', 'text', { required: true, maxLength: 160 })}
              {input('Venue address', 'address', 'text', { maxLength: 500 })}
              {input('Last available date (inclusive)', 'effective_to', 'date')}
              <label>
                Field lighting
                <select
                  value={
                    draft.lighting_available === null ? 'unknown' : String(draft.lighting_available)
                  }
                  onChange={(e) =>
                    set(
                      'lighting_available',
                      e.target.value === 'unknown' ? null : e.target.value === 'true'
                    )
                  }
                >
                  <option value="unknown">Unknown</option>
                  <option value="true">Lit</option>
                  <option value="false">Unlit</option>
                </select>
              </label>
              {input('Latitude', 'latitude', 'number', { min: -90, max: 90, step: 'any' })}
              {input('Longitude', 'longitude', 'number', { min: -180, max: 180, step: 'any' })}
            </>
          )}
          {kind === 'field' && (
            <>
              {select('Venue', 'location_id', facilities.locations)}
              {input('Field name', 'name', 'text', { required: true, maxLength: 160 })}
              {input('Surface', 'surface_type', 'text', { maxLength: 80 })}
              {input('Field size', 'size', 'text', { maxLength: 80 })}
              {input('Maximum playing age', 'max_age', 'text', {
                maxLength: 80,
                placeholder: 'e.g. U12',
              })}
              {input('Last available date (inclusive)', 'effective_to', 'date')}
              {input('Priority', 'priority_rating', 'number', { min: 1, max: 10, required: true })}
              <label>
                Field equipment
                <select
                  value={draft.equipment ?? ''}
                  onChange={(event) => set('equipment', event.target.value)}
                >
                  <option value="" disabled>
                    Unspecified
                  </option>
                  <option value="game">Game equipment</option>
                  <option value="practice_only">Practice only</option>
                </select>
              </label>
              {checkbox('Supports half fields', 'supports_halves')}
              {checkbox('Active field', 'active')}
            </>
          )}
          {(kind === 'practiceSlot' || kind === 'gameSlot') && (
            <>
              {select('Field', 'field_id', fields, true, { field_subunit_id: null })}
              {select(
                'Field section',
                'field_subunit_id',
                facilities.fieldSubunits
                  .filter((row) => row.field_id === draft.field_id)
                  .map((row) => ({ id: row.id, name: row.label })),
                false
              )}
              {select('Division reservation', 'division_id', divisions, false)}
              {kind === 'practiceSlot' ? (
                <>
                  {input('Practice slot label', 'label', 'text', { maxLength: 160 })}
                  {select(
                    'Weekday',
                    'day_of_week',
                    weekdays.map((id, index) => ({
                      id,
                      name: [
                        'Monday',
                        'Tuesday',
                        'Wednesday',
                        'Thursday',
                        'Friday',
                        'Saturday',
                        'Sunday',
                      ][index],
                    }))
                  )}
                  {input('Available from', 'valid_from', 'date')}
                  {input('Available through', 'valid_until', 'date')}
                </>
              ) : (
                <>
                  {input('Game date', 'slot_date', 'date', { required: true })}
                  {input('Week index', 'week_index', 'number', { min: 1, max: 65535 })}
                </>
              )}
              {input('Start time', 'start_time', 'time', { required: true })}
              {input('End time', 'end_time', 'time', { required: true })}
              {input('Capacity', 'capacity', 'number', { required: true, min: 1, max: 65535 })}
            </>
          )}
          {kind === 'blackout' && (
            <>
              <label>
                Close a
                <select
                  disabled={Boolean(record)}
                  value={draft.scope}
                  onChange={(e) => set('scope', e.target.value, { scopeId: '' })}
                >
                  <option value="field">Field</option>
                  <option value="location">Venue</option>
                </select>
              </label>
              {select(
                draft.scope === 'field' ? 'Field' : 'Venue',
                'scopeId',
                draft.scope === 'field' ? facilities.fields : facilities.locations,
                true,
                {},
                Boolean(record)
              )}
              {input('First closed day', 'blackoutFrom', 'date', { required: true })}
              {input('Last closed day', 'blackoutUntil', 'date', { required: true })}
              {checkbox('All day', 'allDay')}
              {!draft.allDay && (
                <>
                  {[
                    ['Start time', 'startMinutes'],
                    ['End time', 'endMinutes'],
                  ].map(([label, key]) => (
                    <label key={key}>
                      {label}
                      <input
                        type="time"
                        required
                        value={draft[key] == null ? '' : minutesToClock(draft[key])}
                        onChange={(e) =>
                          set(key, e.target.value ? clockToMinutes(e.target.value) : null)
                        }
                      />
                    </label>
                  ))}
                </>
              )}
              {select('Closure reason', 'reason', simple(BLACKOUT_DB_REASON))}
              {input('Operational note (optional)', 'note', 'text', { maxLength: 200 })}
            </>
          )}
          <div className="local-actions">
            <Button type="submit">
              {reviewSharedEdit ? 'Review shared changes' : 'Save ' + kindLabel.toLowerCase()}
            </Button>
            <Button variant="secondary" onClick={onClose}>
              Cancel
            </Button>
          </div>
        </fieldset>
        {action.error && <p role="alert">{action.error}</p>}
      </form>
    </Modal>
  );
}
