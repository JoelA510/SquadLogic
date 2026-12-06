import { lazy, Suspense } from 'react';
import { Link, useSearchParams } from 'react-router-dom';
import DesktopRegistrationImport from './DesktopRegistrationImport.jsx';
import DesktopPeopleImport from './DesktopPeopleImport.jsx';

const WeeklyFieldImport = lazy(() => import('../WeeklyFieldImport.jsx'));
const ScheduleFileImport = lazy(() => import('./DesktopScheduleFileImport.jsx'));

export default function DesktopImports({
  snapshot,
  profile,
  client,
  peopleClient,
  scheduleImportClient,
  facilityClient,
  preferenceClient,
  archive,
  onSaved,
}) {
  const [query, setQuery] = useSearchParams();
  const choices = [
    ['players', 'Player registrations'],
    ...(facilityClient?.previewFieldTemplate
      ? [['weekly-fields', 'Weekly field availability']]
      : []),
    ...(peopleClient
      ? [
          ['coaches', 'Coach registrations'],
          ['evaluations', 'Player evaluations'],
        ]
      : []),
    ...(scheduleImportClient && facilityClient
      ? [
          ['practices', 'Practice schedule'],
          ['games', 'Game schedule'],
        ]
      : []),
  ];
  const kind = choices.find(([value]) => value === query.get('kind'))?.[0] ?? 'players';
  return (
    <>
      <label className="local-fields">
        What are you importing?
        <select value={kind} onChange={(event) => setQuery({ kind: event.target.value })}>
          {choices.map(([value, label]) => (
            <option key={value} value={value}>
              {label}
            </option>
          ))}
        </select>
      </label>
      {kind === 'players' ? (
        <DesktopRegistrationImport
          client={client}
          snapshot={snapshot}
          profile={profile}
          onSaved={onSaved}
        />
      ) : kind === 'weekly-fields' ? (
        <Suspense fallback={<p role="status">Opening weekly field import…</p>}>
          <WeeklyFieldImport
            key={snapshot.league.id + '-' + snapshot.league.seasonId}
            snapshot={snapshot}
            client={facilityClient}
            onSaved={onSaved}
          />
        </Suspense>
      ) : kind === 'coaches' || kind === 'evaluations' ? (
        <DesktopPeopleImport
          key={kind}
          kind={kind}
          client={peopleClient}
          league={snapshot.league}
          profile={profile}
          onSaved={onSaved}
        />
      ) : (
        <Suspense fallback={<p role="status">Opening schedule import…</p>}>
          <ScheduleFileImport
            kind={kind}
            snapshot={snapshot}
            facilityClient={facilityClient}
            client={scheduleImportClient}
            onSaved={onSaved}
          />
        </Suspense>
      )}
      {preferenceClient && (
        <p>
          <Link to="/practices">Import coach practice preferences from the practice planner</Link>
        </p>
      )}
      {archive && (
        <p>
          <Link to="/league-file">Merge records from an encrypted league file</Link>
        </p>
      )}
    </>
  );
}
