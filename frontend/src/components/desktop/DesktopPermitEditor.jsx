import { useState } from 'react';
import Button from '../ui/Button.jsx';
import Modal from '../ui/Modal.jsx';
import { useDesktopAction } from './useDesktopAction.js';

export default function DesktopPermitEditor({
  permit,
  facilities,
  league,
  client,
  onClose,
  onSaved,
}) {
  const [form, setForm] = useState(() => ({
    issuer: '',
    permitNumber: '',
    notes: '',
    validFrom: '',
    validTo: '',
    locationIds: [],
    fieldIds: [],
    ...permit,
  }));
  const [op, setOp] = useState(() => crypto.randomUUID());
  const action = useDesktopAction();
  function change(key, value) {
    setForm((f) => ({ ...f, [key]: value }));
    setOp(crypto.randomUUID());
    action.clearError();
  }
  function save(e) {
    e.preventDefault();
    void action.run(async () => {
      const { issuer, permitNumber, notes, validFrom, validTo, locationIds, fieldIds } = form;
      await client.save(
        league.id,
        league.revision,
        {
          id: permit?.id,
          issuer,
          permitNumber: permitNumber?.trim() || null,
          notes: notes?.trim() || null,
          validFrom,
          validTo,
          locationIds,
          fieldIds,
        },
        op
      );
      onSaved('Facility permit saved for ' + issuer.trim() + '.');
    });
  }
  return (
    <Modal
      open
      title={permit ? 'Edit facility permit' : 'Add facility permit'}
      onClose={() => {
        if (!action.busy) onClose();
      }}
    >
      <form onSubmit={save} className="local-fields">
        <fieldset disabled={action.busy} className="local-fields">
          <label>
            Issuing authority
            <input
              required
              maxLength={200}
              value={form.issuer}
              onChange={(e) => change('issuer', e.target.value)}
            />
          </label>
          <label>
            Permit number
            <input
              maxLength={100}
              value={form.permitNumber ?? ''}
              onChange={(e) => change('permitNumber', e.target.value)}
            />
          </label>
          <label>
            Valid from
            <input
              required
              type="date"
              value={form.validFrom}
              onChange={(e) => change('validFrom', e.target.value)}
            />
          </label>
          <label>
            Valid through
            <input
              required
              type="date"
              min={form.validFrom}
              value={form.validTo}
              onChange={(e) => change('validTo', e.target.value)}
            />
          </label>
          {[
            ['Venues', 'locationIds', facilities.locations],
            ['Fields', 'fieldIds', facilities.fields],
          ].map(([label, key, rows]) => (
            <fieldset key={key}>
              <legend>{label}</legend>
              {rows.map((row) => (
                <label key={row.id} className="local-check">
                  <input
                    type="checkbox"
                    checked={form[key].includes(row.id)}
                    onChange={(e) =>
                      change(
                        key,
                        e.target.checked
                          ? [...form[key], row.id]
                          : form[key].filter((id) => id !== row.id)
                      )
                    }
                  />
                  {row.name}
                </label>
              ))}
            </fieldset>
          ))}
          <label>
            Permit notes
            <textarea
              maxLength={2000}
              value={form.notes ?? ''}
              onChange={(e) => change('notes', e.target.value)}
            />
          </label>
          <div className="local-actions">
            <Button type="submit">Save permit</Button>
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
