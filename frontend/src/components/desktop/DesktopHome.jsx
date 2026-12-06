import { useEffect, useMemo, useState } from 'react';
import { Link, useNavigate } from 'react-router-dom';
import { assessTeamCount, DEFAULT_ROSTER_LIMITS } from '@squadlogic/core/rosterSizing.js';
import { localDivisionEnrollment } from '../../lib/localLeagueTeaming.js';
import SetupChecklistView from '../setup/SetupChecklistView.jsx';
import Button from '../ui/Button.jsx';
import { operationNames, statusNames } from './DesktopTerminalOperations.jsx';

function teamWarnings(snapshot) {
  const enrollment = localDivisionEnrollment(snapshot);
  const saved = new Map();
  for (const team of snapshot.teams) {
    if (!saved.has(team.divisionId)) saved.set(team.divisionId, []);
    saved.get(team.divisionId).push(team);
  }
  const warnings = [];
  for (const division of snapshot.divisions) {
    const teams = saved.get(division.id) ?? [];
    const counts = enrollment.get(division.id);
    if (!counts?.eligible && !teams.length) continue;
    const limits = division.rosterLimits ?? DEFAULT_ROSTER_LIMITS;
    const assessment = assessTeamCount({
      ...limits,
      playerCount: counts.eligible,
      coachCount: counts.coaches,
      minTeams: Math.max(1, teams.length),
      teamCountOverride: teams.length || null,
    });
    for (const warning of assessment.warnings)
      warnings.push(division.name + ': ' + warning.message);
    for (const team of teams) {
      const size = team.playerIds.length;
      if (size < limits.minRosterSize || size > limits.maxRosterSize)
        warnings.push(
          team.name +
            ' has ' +
            size +
            ' players. The roster range is ' +
            limits.minRosterSize +
            '–' +
            limits.maxRosterSize +
            '.'
        );
    }
  }
  return warnings;
}

export default function DesktopHome({ snapshot, facilityClient, scheduleClient, terminalClient }) {
  const navigate = useNavigate();
  const { id, seasonId, revision } = snapshot.league;
  const [loaded, setResult] = useState(null);
  const [attempt, setAttempt] = useState(0);
  const key = [id, seasonId, revision, attempt].join('/');
  const result = loaded?.key === key ? loaded : null;
  useEffect(() => {
    let active = true;
    async function read() {
      async function local(readSource) {
        try {
          return { value: await readSource(), error: null };
        } catch (error) {
          return { value: null, error: error.message || 'Local data is unavailable.' };
        }
      }
      const [facilities, schedule, history] = await Promise.all([
        local(() => facilityClient.readFacilities(id, seasonId)),
        local(() => scheduleClient.readSchedule(id, seasonId)),
        local(() => terminalClient.list(id, seasonId, 0)),
      ]);
      if (active) setResult({ key, facilities, schedule, history });
    }
    void read();
    return () => {
      active = false;
    };
  }, [id, seasonId, key, facilityClient, scheduleClient, terminalClient]);

  const rostered = useMemo(
    () => new Set(snapshot.teams.flatMap((t) => t.playerIds)),
    [snapshot.teams]
  );
  const unplaced = snapshot.players.filter(
    (p) => !['inactive', 'pending', 'waitlist'].includes(p.status) && !rostered.has(p.id)
  ).length;
  const warnings = useMemo(() => teamWarnings(snapshot), [snapshot]);
  const facilities = result?.facilities?.value;
  const schedule = result?.schedule?.value;
  const history = result?.history?.value;
  const metrics = [
    ['Players', snapshot.players.length, '/import'],
    ['Teams', snapshot.teams.length, '/teams'],
    ['Practice slots', facilities?.practiceSlots?.length, '/fields'],
    ['Games scheduled', schedule?.games?.filter((g) => g.slotId).length, '/games'],
  ];
  const steps = [
    {
      id: 'players',
      title: 'Import players',
      description: 'Review season registrations.',
      done: snapshot.players.length > 0,
      route: '/import',
    },
    {
      id: 'teams',
      title: 'Save team rosters',
      description: 'Review player assignments.',
      done: snapshot.teams.length > 0 && unplaced === 0,
      route: '/teams',
    },
    {
      id: 'fields',
      title: 'Set field availability',
      description: 'Add practice or game windows.',
      done: Boolean(facilities?.practiceSlots?.length || facilities?.gameSlots?.length),
      route: '/fields',
    },
    {
      id: 'practices',
      title: 'Schedule practices',
      description: 'Review saved practice assignments.',
      done: Boolean(schedule?.practices?.length),
      route: '/practices',
    },
    {
      id: 'games',
      title: 'Schedule games',
      description: 'Review saved game assignments.',
      done: Boolean(schedule?.games?.some((g) => g.slotId)),
      route: '/games',
    },
  ];
  const doneCount = steps.filter((s) => s.done).length;
  const missing =
    result && ['facilities', 'schedule', 'history'].filter((key) => result[key].error);
  return (
    <div className="local-stack">
      <section aria-label="Season totals" className="local-grid">
        {metrics.map(([label, value, path]) => (
          <Link key={label} className="card local-panel" to={path}>
            <strong>{label}</strong> <span>{value ?? (result ? 'Unavailable' : 'Loading…')}</span>
          </Link>
        ))}
      </section>
      {missing?.length > 0 && (
        <div role="alert">
          Could not read the local {missing.join(', ')}.{' '}
          <Button onClick={() => setAttempt((n) => n + 1)}>Retry</Button>
        </div>
      )}
      <section className="card local-panel" aria-label="Season setup">
        <h2>Season setup</h2>
        {facilities && schedule ? (
          <SetupChecklistView
            progress={{
              steps,
              doneCount,
              total: steps.length,
              percent: Math.round((doneCount * 100) / steps.length),
              nextStep: steps.find((s) => !s.done),
              error: null,
            }}
            onNavigate={navigate}
          />
        ) : (
          <p>{result ? 'Setup progress is unavailable.' : 'Reading setup progress…'}</p>
        )}
      </section>
      <section className="card local-panel" aria-label="Needs attention">
        <h2>Needs attention</h2>
        {unplaced > 0 && (
          <p>
            <Link to="/teams">
              {unplaced} {unplaced === 1 ? 'player needs' : 'players need'} a roster assignment
            </Link>
          </p>
        )}
        {warnings.length > 0 && (
          <ul>
            {warnings.map((message, i) => (
              <li key={i}>
                <Link to="/teams">{message}</Link>
              </li>
            ))}
          </ul>
        )}
        {!unplaced && !warnings.length && <p>No player placement or roster-size warnings.</p>}
      </section>
      <section className="card local-panel" aria-label="Recent activity">
        <h2>Recent activity</h2>
        {history ? (
          history.receipts.length ? (
            <ul>
              {history.receipts.slice(0, 5).map((r) => (
                <li key={r.id}>
                  {operationNames[r.operationKind]} · {statusNames[r.status]} ·{' '}
                  <time dateTime={r.completedAt ?? r.createdAt}>
                    {new Date(r.completedAt ?? r.createdAt).toLocaleString()}
                  </time>
                </li>
              ))}
            </ul>
          ) : (
            <p>No operations recorded this season.</p>
          )
        ) : (
          <p>{result ? 'Activity is unavailable.' : 'Reading activity…'}</p>
        )}
        {terminalClient && <Link to="/history">View operation history</Link>}
      </section>
    </div>
  );
}
