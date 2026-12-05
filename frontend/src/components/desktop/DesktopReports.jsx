import { useState } from 'react';
import Button from '../ui/Button.jsx';
import { useDesktopAction } from './useDesktopAction.js';
import { buildLocalSeasonReport } from '../../lib/localSeasonReports.js';
import DesktopPublicationBaselines from './DesktopPublicationBaselines.jsx';

const reports = {
  schedule: 'Season schedule',
  equipment: 'Field setup and teardown',
  roster: 'Team rosters',
  calendar: 'Season calendar',
};
const descriptions = {
  schedule: 'Game and practice times and locations for league administrators and coaches.',
  equipment: 'Opening and closing field assignments for the coaches on duty.',
  roster: 'Team assignments for coaches and league administrators.',
  calendar: 'Games and practices for families to import into their calendars.',
};
export default function DesktopReports({
  snapshot,
  facilityClient,
  scheduleClient,
  peopleClient,
  reportClient,
  profile = undefined,
  publicationClient = undefined,
  onReload,
  selection = undefined,
  onSelectionChange = undefined,
}) {
  const savedSelection = selection?.seasonId === snapshot.league.seasonId ? selection : null;
  const [kind, setKind] = useState(savedSelection?.kind ?? 'schedule'),
    [team, setTeam] = useState(
      snapshot.teams.some((t) => t.id === savedSelection?.team) ? savedSelection.team : ''
    ),
    [side, setSide] = useState(savedSelection?.side ?? 'home'),
    [message, setMessage] = useState('');
  const [review, setReview] = useState(null);
  const action = useDesktopAction();
  const { league } = snapshot;
  function change(set, key, value) {
    set(value);
    onSelectionChange?.({ seasonId: league.seasonId, kind, team, side, [key]: value });
    setReview(null);
    setMessage('');
    action.clearError();
  }
  function generate() {
    void action.run(async () => {
      const scope = [league.id, league.seasonId];
      const [facilities, schedule, people] = await Promise.all([
        facilityClient.readFacilities(...scope),
        scheduleClient.readSchedule(...scope),
        kind === 'equipment' ? peopleClient.readCoaches(...scope) : null,
      ]);
      if (people && people.revision !== league.revision)
        throw Error('The coaching assignments changed. Reload the season.');
      const result = buildLocalSeasonReport(
        kind,
        people ? { ...snapshot, coaches: people.coaches } : snapshot,
        facilities,
        schedule,
        team,
        new Date(),
        side
      );
      setReview({
        ...result,
        context: {
          leagueId: league.id,
          seasonId: league.seasonId,
          expectedRevision: league.revision,
          operationId: crypto.randomUUID(),
          reportKind: kind === 'schedule' ? (team ? 'team' : 'master') : kind,
        },
      });
      setMessage('');
    });
  }
  function save() {
    void action.run(async () => {
      const teamName = snapshot.teams.find((t) => t.id === team)?.name;
      const res = await reportClient.save(
        review,
        [league.name, league.seasonName, teamName, reports[kind]].filter(Boolean).join(' - '),
        review.context
      );
      const notice =
        res.status === 'saved'
          ? 'Saved ' +
            res.fileName +
            ' · ' +
            res.byteLength.toLocaleString() +
            ' bytes · SHA-256 ' +
            res.sha256 +
            (res.historyWarning ? ' · ' + res.historyWarning : '')
          : 'Save canceled.';
      setMessage(notice);
      if (res.status === 'saved') {
        setReview(null);
        if (res.historyId || res.historyWarning) onReload(notice);
      }
    });
  }
  return (
    <section className="card local-panel">
      <h2>Season reports</h2>
      <fieldset className="local-fields" disabled={action.busy}>
        <fieldset className="local-grid">
          <legend>Report</legend>
          {Object.entries(reports).map(([value, name]) => (
            <label key={value} className="card local-panel">
              <span>
                <input
                  type="radio"
                  name="season-report"
                  value={value}
                  checked={kind === value}
                  aria-label={name}
                  aria-describedby={'report-purpose-' + value}
                  onChange={() => change(setKind, 'kind', value)}
                />{' '}
                {name}
              </span>
              <span id={'report-purpose-' + value}>{descriptions[value]}</span>
            </label>
          ))}
        </fieldset>
        <label>
          Teams in report
          <select value={team} onChange={(e) => change(setTeam, 'team', e.target.value)}>
            <option value="">All teams</option>
            {snapshot.teams.map((t) => (
              <option key={t.id} value={t.id}>
                {t.name}
              </option>
            ))}
          </select>
        </label>
        {kind === 'equipment' && (
          <label>
            Responsible side at the first and last kickoff
            <select value={side} onChange={(e) => change(setSide, 'side', e.target.value)}>
              <option value="home">Home team leads, away assists</option>
              <option value="away">Away team leads, home assists</option>
            </select>
          </label>
        )}
        {kind === 'roster' && <p>The roster export includes player names and team assignments.</p>}
        <Button variant="secondary" onClick={generate}>
          Prepare report
        </Button>
        {review && (
          <>
            <p role="status">
              {review.count} {kind === 'calendar' ? 'calendar items' : 'report rows'} ·{' '}
              {review.format.toUpperCase()}
            </p>
            {review.undated > 0 && (
              <p>
                {review.undated}{' '}
                {kind === 'equipment'
                  ? 'unplaced games have no field duty yet.'
                  : kind === 'calendar'
                    ? 'undated items are saved as calendar tasks.'
                    : 'items have no confirmed date.'}
              </p>
            )}
            <Button disabled={!review.count} onClick={save}>
              Save {review.format.toUpperCase()} file
            </Button>
          </>
        )}
      </fieldset>
      {action.error && (
        <>
          <p role="alert">{action.error}</p>
          <Button variant="secondary" onClick={() => onReload('League reloaded.')}>
            Reload season
          </Button>
        </>
      )}
      {message && <p role="status">{message}</p>}
      {publicationClient && (
        <DesktopPublicationBaselines
          key={league.id + '/' + league.seasonId}
          snapshot={snapshot}
          profile={profile}
          client={publicationClient}
          facilityClient={facilityClient}
          scheduleClient={scheduleClient}
          peopleClient={peopleClient}
          onReload={onReload}
        />
      )}
    </section>
  );
}
