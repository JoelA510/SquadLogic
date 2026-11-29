import { useRef, useState } from 'react';
import Button from '../ui/Button.jsx';
import Modal from '../ui/Modal.jsx';
import DesktopRecordHistory from './DesktopRecordHistory.jsx';
import { useDesktopAction } from './useDesktopAction.js';

export function describeLocalSlot(slot, facilities) {
  if (!slot) return 'Slot unavailable';
  const field = facilities.fields.find((f) => f.id === slot.field_id);
  return [
    field?.name || 'Field unavailable',
    slot.label,
    slot.slot_date || slot.day_of_week,
    slot.start_time + '–' + slot.end_time,
  ]
    .filter(Boolean)
    .join(' · ');
}

export default function DesktopFixtureDetails({
  record,
  kind,
  teamName,
  league,
  facilities,
  historyClient = undefined,
  client,
  onSaved,
  onClose,
}) {
  const game = kind === 'games';
  const title = game
    ? teamName(record.homeTeamId) + ' vs ' + teamName(record.awayTeamId)
    : teamName(record.teamId) + ' practice';
  const unplaced = !record.slotId;
  const [slotId, setSlot] = useState(record.slotId ?? '');
  const [firstDate, setFirstDate] = useState(record.firstDate ?? league.startDate ?? '');
  const [lastDate, setLastDate] = useState(record.lastDate ?? league.endDate ?? '');
  const [locked, setLocked] = useState(Boolean(record.locked));
  const [home, setHome] = useState(record.score?.homeScore ?? '');
  const [away, setAway] = useState(record.score?.awayScore ?? '');
  const operation = useRef({ signature: '', id: '' });
  const [clearConfirmation, setClearConfirmation] = useState(false);
  const [publishConfirmation, setPublishConfirmation] = useState(false);
  const action = useDesktopAction();
  function changed() {
    action.clearError();
  }
  function save(method, payload, message) {
    void action.run(async () => {
      const signature = JSON.stringify([method, payload]);
      if (signature !== operation.current.signature)
        operation.current = { signature, id: crypto.randomUUID() };
      await client[method](
        league.id,
        league.seasonId,
        league.revision,
        payload,
        operation.current.id
      );
      onSaved(message);
    });
  }
  const slots = (game ? facilities.gameSlots : facilities.practiceSlots).filter(
    (slot) =>
      slot.id === record.slotId || !slot.division_id || slot.division_id === record.divisionId
  );
  const held = game && (record.published || record.scored);
  return (
    <Modal
      open
      title={title}
      onClose={() => {
        if (!action.busy) onClose();
      }}
    >
      <div className="local-fields">
        <p>
          {unplaced
            ? 'Time TBD · ' + record.reason
            : describeLocalSlot(
                slots.find((s) => s.id === record.slotId),
                facilities
              )}
        </p>
        {!unplaced &&
          (game ? (
            <p>
              Week {record.weekIndex} · {record.published ? 'Published' : 'Unpublished'}
              {record.score
                ? ' · Score ' + record.score.homeScore + '–' + record.score.awayScore
                : ''}
            </p>
          ) : (
            <p>
              {record.firstDate} – {record.lastDate} · {record.locked ? 'Locked' : 'Flexible'}
            </p>
          ))}
        <form
          className="local-fields"
          onSubmit={(e) => {
            e.preventDefault();
            if (game) save('editGame', { gameId: record.id, slotId }, 'Game rescheduled.');
            else
              save(
                'editPractice',
                {
                  practiceId: record.id,
                  slotId,
                  locked,
                  firstDate,
                  lastDate,
                },
                'Practice updated.'
              );
          }}
        >
          <fieldset disabled={action.busy || held} className="local-fields">
            <legend>Schedule</legend>
            <label>
              Scheduled slot
              <select
                value={slotId}
                disabled={!game && Boolean(record.locked)}
                required
                onChange={(e) => {
                  setSlot(e.target.value);
                  changed();
                }}
              >
                {unplaced && <option value="">Choose a slot</option>}
                {slots.map((slot) => (
                  <option value={slot.id} key={slot.id}>
                    {describeLocalSlot(slot, facilities)}
                  </option>
                ))}
              </select>
            </label>
            {!game && (
              <>
                <label>
                  First practice date
                  <input
                    type="date"
                    required
                    min={league.startDate}
                    max={league.endDate}
                    value={firstDate}
                    disabled={Boolean(record.locked)}
                    onChange={(e) => {
                      setFirstDate(e.target.value);
                      changed();
                    }}
                  />
                </label>
                <label>
                  Last practice date
                  <input
                    type="date"
                    required
                    min={firstDate}
                    max={league.endDate}
                    value={lastDate}
                    disabled={Boolean(record.locked)}
                    onChange={(e) => {
                      setLastDate(e.target.value);
                      changed();
                    }}
                  />
                </label>
              </>
            )}
            {!game && (
              <label className="local-check">
                <input
                  type="checkbox"
                  checked={locked}
                  onChange={(e) => {
                    setLocked(e.target.checked);
                    changed();
                  }}
                />
                Keep this practice fixed during generation
              </label>
            )}
            <Button
              type="submit"
              variant="secondary"
              disabled={
                !slotId ||
                (slotId === record.slotId &&
                  (game ||
                    (locked === record.locked &&
                      firstDate === record.firstDate &&
                      lastDate === record.lastDate)))
              }
            >
              Save fixture change
            </Button>
          </fieldset>
          {held && (
            <p>
              {record.scored
                ? 'A scored game keeps its scheduled placement.'
                : 'Allow changes to this published game before moving it.'}
            </p>
          )}
        </form>
        {game && !unplaced && (
          <>
            <div className="local-fields">
              {publishConfirmation ? (
                <>
                  <p>
                    {record.published
                      ? 'Other administrators may reschedule this game after you allow changes.'
                      : 'Scheduling will keep this game in its current slot once published.'}
                  </p>
                  <div className="local-actions">
                    <Button
                      variant="secondary"
                      disabled={action.busy}
                      onClick={() => setPublishConfirmation(false)}
                    >
                      Cancel
                    </Button>
                    <Button
                      disabled={action.busy}
                      onClick={() =>
                        save(
                          'setGamePublished',
                          { gameId: record.id, published: !record.published },
                          record.published ? 'Game made editable.' : 'Game published.'
                        )
                      }
                    >
                      {record.published ? 'Confirm allow changes' : 'Confirm publication'}
                    </Button>
                  </div>
                </>
              ) : (
                <Button
                  variant="secondary"
                  onClick={() => {
                    changed();
                    setPublishConfirmation(true);
                  }}
                >
                  {record.published ? 'Allow changes' : 'Publish game'}
                </Button>
              )}
            </div>
            <form
              className="local-fields"
              onSubmit={(e) => {
                e.preventDefault();
                save(
                  'recordScore',
                  { gameId: record.id, homeScore: Number(home), awayScore: Number(away) },
                  'Game score saved.'
                );
              }}
            >
              <fieldset disabled={action.busy} className="local-fields">
                <legend>Game score</legend>
                <label>
                  {teamName(record.homeTeamId)} score
                  <input
                    type="number"
                    required
                    min="0"
                    max="32767"
                    value={home}
                    onChange={(e) => {
                      setHome(e.target.value);
                      changed();
                    }}
                  />
                </label>
                <label>
                  {teamName(record.awayTeamId)} score
                  <input
                    type="number"
                    required
                    min="0"
                    max="32767"
                    value={away}
                    onChange={(e) => {
                      setAway(e.target.value);
                      changed();
                    }}
                  />
                </label>
                <Button type="submit" variant="secondary">
                  Save score
                </Button>
              </fieldset>
            </form>
            {record.score &&
              (clearConfirmation ? (
                <div>
                  <p>
                    Clear the recorded {record.score.homeScore}–{record.score.awayScore} score for
                    this game?
                  </p>
                  <Button
                    variant="secondary"
                    disabled={action.busy}
                    onClick={() => setClearConfirmation(false)}
                  >
                    Keep score
                  </Button>
                  <Button
                    variant="danger"
                    disabled={action.busy}
                    onClick={() =>
                      save(
                        'recordScore',
                        { gameId: record.id, homeScore: null, awayScore: null },
                        'Game score cleared.'
                      )
                    }
                  >
                    Confirm clear score
                  </Button>
                </div>
              ) : (
                <Button
                  variant="ghost"
                  disabled={action.busy}
                  onClick={() => setClearConfirmation(true)}
                >
                  Clear score
                </Button>
              ))}
          </>
        )}
        {action.error && <p role="alert">{action.error}</p>}
        {historyClient && (
          <DesktopRecordHistory
            client={historyClient}
            league={league}
            entityId={record.id}
            kind={game ? 'game' : 'practice'}
            name={title}
            onSaved={onSaved}
          />
        )}
        <Button variant="ghost" disabled={action.busy} onClick={onClose}>
          Close fixture
        </Button>
      </div>
    </Modal>
  );
}
