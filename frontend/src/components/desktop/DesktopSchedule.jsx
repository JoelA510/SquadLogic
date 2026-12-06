import { useEffect, useState } from 'react';
import { seasonCalendarDate } from '@squadlogic/core/timing/seasonClock.js';
import { prepareLocalSchedule } from '../../lib/localSchedulePlanner.js';
import DesktopPracticePreferences, {
  describeDesktopPreference,
} from './DesktopPracticePreferences.jsx';
import { DIMENSION_LABEL } from '../../utils/coachPreferencePreview.js';
import DesktopPracticeDates from './DesktopPracticeDates.jsx';
import Button from '../ui/Button.jsx';
import DesktopScheduleFileImport from './DesktopScheduleFileImport.jsx';
import DesktopFixtureDetails, { describeLocalSlot } from './DesktopFixtureDetails.jsx';
import { useDesktopAction } from './useDesktopAction.js';

const fieldFindingLabels = {
  'ground-availability-ended': 'The field or venue is unavailable after its last date',
  'field-age-limit': 'The division exceeds the field’s age limit',
  'field-age-review-needed': 'Review the field age limit and division age band',
  'field-age-reservation-needed': 'Reserve this slot for an eligible division',
};

function Fixtures({ rows, kind, teamName, facilities, onSelect }) {
  const [page, setPage] = useState(0);
  const pages = Math.max(1, Math.ceil(rows.length / 25));
  const current = Math.min(page, pages - 1);
  return (
    <>
      {rows.length ? (
        <ul className="local-list">
          {rows.slice(current * 25, (current + 1) * 25).map((row) => {
            const game = kind === 'games';
            const name = game
              ? teamName(row.homeTeamId) + ' vs ' + teamName(row.awayTeamId)
              : teamName(row.teamId);
            const slot = (game ? facilities.gameSlots : facilities.practiceSlots).find(
              (s) => s.id === row.slotId
            );
            return (
              <li key={row.id}>
                <strong>{name}</strong> · {describeLocalSlot(slot, facilities)}
                <p>
                  {game
                    ? 'Week ' +
                      row.weekIndex +
                      (row.published ? ' · Published' : '') +
                      (row.score
                        ? ' · Score ' + row.score.homeScore + '–' + row.score.awayScore
                        : '')
                    : row.firstDate + ' – ' + row.lastDate + (row.locked ? ' · Locked' : '')}
                </p>
                {onSelect && (
                  <Button
                    variant="ghost"
                    size="sm"
                    onClick={() => onSelect(row)}
                    aria-label={'Open fixture ' + name + ' ' + describeLocalSlot(slot, facilities)}
                  >
                    Open fixture
                  </Button>
                )}
              </li>
            );
          })}
        </ul>
      ) : (
        <p>No placed {kind}.</p>
      )}
      {pages > 1 && (
        <nav className="local-actions" aria-label="Fixture pages">
          <Button variant="secondary" disabled={current === 0} onClick={() => setPage(current - 1)}>
            Previous fixtures
          </Button>
          Page {current + 1} of {pages}
          <Button
            variant="secondary"
            disabled={current === pages - 1}
            onClick={() => setPage(current + 1)}
          >
            Next fixtures
          </Button>
        </nav>
      )}
    </>
  );
}
function ScheduleNotes({
  unplaced,
  byes,
  findings,
  teamName,
  facilities,
  ruleName,
  onSelect = null,
}) {
  function preferenceNotes(row) {
    if (!row.rules?.length && !row.dimensions?.length) return null;
    return (
      <ul>
        {row.dimensions?.length > 0 && (
          <li>{row.dimensions.map((key) => DIMENSION_LABEL[key] ?? key).join(', ')}</li>
        )}
        {row.rules?.map((id) => (
          <li key={id}>{ruleName(id)}</li>
        ))}
      </ul>
    );
  }
  return (
    <>
      {unplaced.length > 0 && (
        <details open>
          <summary>Time TBD · {unplaced.length}</summary>
          <ul>
            {unplaced.map((row) => (
              <li key={row.id}>
                {row.teamId
                  ? teamName(row.teamId)
                  : teamName(row.homeTeamId) + ' vs ' + teamName(row.awayTeamId)}{' '}
                · {row.reason}
                {row.weekIndex ? ' · Week ' + row.weekIndex : ''}
                {preferenceNotes(row)}
                {onSelect && (
                  <Button variant="ghost" size="sm" onClick={() => onSelect(row)}>
                    Assign a slot
                  </Button>
                )}
              </li>
            ))}
          </ul>
        </details>
      )}
      {byes.length > 0 && (
        <details>
          <summary>Byes · {byes.length}</summary>
          <ul>
            {byes.map((row) => (
              <li key={row.teamId + '-' + row.weekIndex}>
                {teamName(row.teamId)} · Week {row.weekIndex}
              </li>
            ))}
          </ul>
        </details>
      )}
      {findings.length > 0 && (
        <details open>
          <summary>Scheduling findings · {findings.length}</summary>
          <ul>
            {findings.map((f, i) => {
              const slot = [...facilities.gameSlots, ...facilities.practiceSlots].find(
                (s) => s.id === f.slotId
              );
              return (
                <li key={i}>
                  {fieldFindingLabels[f.code] ?? f.code}
                  {f.teamId ? ' · ' + teamName(f.teamId) : ''}
                  {slot ? ' · ' + describeLocalSlot(slot, facilities) : ''}
                  {preferenceNotes(f)}
                </li>
              );
            })}
          </ul>
        </details>
      )}
    </>
  );
}

export default function DesktopSchedule({
  kind,
  snapshot,
  facilityClient,
  client,
  importClient = undefined,
  historyClient = undefined,
  preferenceClient = undefined,
  occurrenceClient = undefined,
  calendarSelection = undefined,
  onCalendarChange = undefined,
  profile = undefined,
  peopleClient = undefined,
  onSaved,
}) {
  const { league } = snapshot;
  const [data, setData] = useState(null);
  const [error, setError] = useState('');
  const [draft, setDraft] = useState(null);
  const [record, setRecord] = useState(null);
  const [asOf, setAsOf] = useState(() =>
    league.timeZone ? seasonCalendarDate(Date.now(), league.timeZone) : ''
  );
  const [op, setOp] = useState(() => crypto.randomUUID());
  const [authorize, setAuthorize] = useState(false);
  const action = useDesktopAction();
  const game = kind === 'games';
  const teamName = (id) =>
    [...snapshot.teams, ...(snapshot.externalTeams ?? [])].find((team) => team.id === id)?.name ??
    'Team ' + id;
  useEffect(() => {
    let current = true;
    Promise.all([
      facilityClient.readFacilities(league.id, league.seasonId),
      client.readSchedule(league.id, league.seasonId),
      !game && preferenceClient && peopleClient
        ? preferenceClient.readPracticePreferences(league.id, league.seasonId)
        : null,
      !game && preferenceClient && peopleClient
        ? peopleClient.readCoaches(league.id, league.seasonId)
        : null,
    ])
      .then(([facilities, schedule, preferences, people]) => {
        if (
          [facilities, schedule, preferences, people]
            .filter(Boolean)
            .some(
              (v) =>
                v.leagueId !== league.id ||
                v.seasonId !== league.seasonId ||
                v.revision !== league.revision
            )
        )
          throw new Error('The league changed. Reload the season before scheduling.');
        if (current) setData({ facilities, schedule, preferences, people });
      })
      .catch((cause) => {
        if (current) setError(cause.message || 'Could not open the schedule.');
      });
    return () => {
      current = false;
    };
  }, [
    client,
    facilityClient,
    league.id,
    league.seasonId,
    league.revision,
    game,
    preferenceClient,
    peopleClient,
  ]);
  if (error)
    return (
      <section>
        <p role="alert">{error}</p>
        <Button variant="secondary" onClick={() => onSaved('Season reloaded.')}>
          Reload season
        </Button>
      </section>
    );
  if (!data) return <p role="status">Reading {kind}…</p>;
  const { schedule, facilities } = data;
  const locationNames = new Map(facilities.locations.map((v) => [v.id, v.name]));
  function ruleName(id) {
    const rule = data.preferences?.rules.find((r) => r.id === id);
    if (!rule) return 'Historical rule ' + id;
    const coach =
      data.people.coaches.find((c) => c.id === rule.coachId)?.fullName ?? 'Former coach';
    return coach + ' · ' + describeDesktopPreference(rule, teamName(rule.teamId), locationNames);
  }
  const staged = schedule.staged[kind];
  const review = draft || staged?.review;
  const saved = game ? schedule.games : schedule.practices;
  const staleStage = staged && staged.stageRevision !== league.revision;
  const configured = Boolean(league.timeZone && league.startDate && league.endDate);
  async function generate() {
    const review = await prepareLocalSchedule({
      kind,
      snapshot,
      facilities,
      schedule,
      asOf: asOf || undefined,
    });
    setDraft(review);
    setAuthorize(false);
    setOp(crypto.randomUUID());
  }
  return (
    <div className="local-grid">
      {!game && occurrenceClient && profile && (
        <DesktopPracticeDates
          calendarSelection={calendarSelection}
          onCalendarChange={onCalendarChange}
          snapshot={snapshot}
          facilities={facilities}
          schedule={schedule}
          client={occurrenceClient}
          profile={profile}
          onSaved={onSaved}
        />
      )}
      {data.preferences && (
        <DesktopPracticePreferences
          snapshot={{ ...snapshot, coaches: data.people.coaches }}
          facilities={facilities}
          preferences={data.preferences}
          today={asOf}
          client={preferenceClient}
          onSaved={onSaved}
        />
      )}
      <section className="card local-panel">
        <h2>{game ? 'Game schedule' : 'Practice schedule'}</h2>
        <Fixtures
          rows={saved}
          kind={kind}
          teamName={teamName}
          facilities={facilities}
          onSelect={setRecord}
        />
        <ScheduleNotes
          unplaced={schedule.unplaced[kind]}
          ruleName={ruleName}
          byes={game ? schedule.byes : []}
          findings={[]}
          teamName={teamName}
          facilities={facilities}
          onSelect={setRecord}
        />
      </section>
      <section className="card local-panel">
        <h2>{game ? 'Generate games' : 'Generate practices'}</h2>
        {!configured && <p>Set the season dates and league time zone in Season settings.</p>}
        {!snapshot.teams.length && <p>Save a roster before scheduling.</p>}
        {!game && (
          <label>
            Schedule practices from
            <input
              type="date"
              required
              value={asOf}
              onChange={(e) => {
                setAsOf(e.target.value);
                setDraft(null);
                setAuthorize(false);
              }}
            />
          </label>
        )}
        <Button
          disabled={action.busy || !configured || !snapshot.teams.length || (!game && !asOf)}
          onClick={() => void action.run(generate)}
        >
          Generate preview
        </Button>
        {review && (
          <>
            <h3>
              {draft ? 'Generated preview' : 'Saved preview'} · {review.assignments.length} placed
            </h3>
            <Fixtures
              key={draft ? 'draft' : 'staged'}
              rows={review.assignments}
              kind={kind}
              teamName={teamName}
              facilities={facilities}
              onSelect={null}
            />
            <ScheduleNotes
              {...review}
              ruleName={ruleName}
              findings={review.findings}
              teamName={teamName}
              facilities={facilities}
            />
            {draft ? (
              <Button
                disabled={action.busy}
                onClick={() =>
                  void action.run(async () => {
                    await client.stageSchedule(
                      league.id,
                      league.seasonId,
                      league.revision,
                      draft,
                      op
                    );
                    onSaved('Schedule preview saved.');
                  })
                }
              >
                Save preview
              </Button>
            ) : staleStage ? (
              <p role="status">
                The league changed after this preview. Generate it again before applying.
              </p>
            ) : authorize ? (
              <>
                <p>
                  Apply this preview to {league.seasonName} {league.seasonYear}? Existing published
                  games and fixed practices keep their placements.
                </p>
                <div className="local-actions">
                  <Button
                    variant="secondary"
                    disabled={action.busy}
                    onClick={() => setAuthorize(false)}
                  >
                    Keep current schedule
                  </Button>
                  <Button
                    disabled={action.busy}
                    onClick={() =>
                      void action.run(async () => {
                        await client.applySchedule(
                          league.id,
                          league.seasonId,
                          league.revision,
                          staged.id,
                          op
                        );
                        onSaved('Reviewed schedule applied.');
                      })
                    }
                  >
                    Confirm schedule
                  </Button>
                </div>
              </>
            ) : (
              <Button disabled={action.busy} onClick={() => setAuthorize(true)}>
                Apply saved preview
              </Button>
            )}
          </>
        )}
        {action.error && <p role="alert">{action.error}</p>}
      </section>
      {record && (
        <DesktopFixtureDetails
          historyClient={historyClient}
          key={record.id}
          record={record}
          kind={kind}
          facilities={facilities}
          league={league}
          client={client}
          teamName={teamName}
          onClose={() => setRecord(null)}
          onSaved={onSaved}
        />
      )}
      {importClient && (
        <DesktopScheduleFileImport
          kind={kind}
          snapshot={snapshot}
          facilityClient={facilityClient}
          client={importClient}
          onSaved={onSaved}
        />
      )}
    </div>
  );
}
