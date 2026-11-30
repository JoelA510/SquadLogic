import { lazy, Suspense, useCallback, useEffect, useMemo, useRef, useState } from 'react';
import Button from '../ui/Button.jsx';
import DesktopRegistrationImport from './DesktopRegistrationImport.jsx';
import DesktopRosterEditor from './DesktopRosterEditor.jsx';
import DesktopFacilities from './DesktopFacilities.jsx';
import DesktopSeasonSettings from './DesktopSeasonSettings.jsx';
import DesktopLeagueFiles from './DesktopLeagueFiles.jsx';
import DesktopSyncStatus from './DesktopSyncStatus.jsx';
import DesktopLeagueAccess from './DesktopLeagueAccess.jsx';
const DesktopSchedule = lazy(() => import('./DesktopSchedule.jsx'));
const DesktopPeople = lazy(() => import('./DesktopPeople.jsx'));
const DesktopTerminalOperations = lazy(() => import('./DesktopTerminalOperations.jsx'));
const DesktopReports = lazy(() => import('./DesktopReports.jsx'));

export default function DesktopLeagueSeason({
  client,
  facilityClient,
  scheduleClient = undefined,
  scheduleImportClient = undefined,
  historyClient = undefined,
  terminalClient = undefined,
  peopleClient = undefined,
  permitClient = undefined,
  reportClient = undefined,
  publicationClient = undefined,
  preferenceClient = undefined,
  occurrenceClient = undefined,
  sharingClient = undefined,
  archive = undefined,
  leagueId,
  profile,
  onClose,
  onSync = undefined,
  connections = undefined,
  syncClient = undefined,
}) {
  const [snapshot, setSnapshot] = useState(null);
  const [attempt, setAttempt] = useState(0);
  const [error, setError] = useState('');
  const [notice, setNotice] = useState('');
  const [showAccess, setShowAccess] = useState(false);
  const [divisionChoice, setDivisionChoice] = useState(null);
  const [selectedTeamId, setSelectedTeamId] = useState(null);
  const focusAfterTeamEdit = useRef(null);
  const [practiceCalendar, setPracticeCalendar] = useState(null);
  const [reportSelection, setReportSelection] = useState(null);
  const [page, setPage] = useState('Registration and teams');
  const seasonId = snapshot?.league.seasonId;
  const seasonClient = useMemo(
    () => (seasonId ? client.forSeason(seasonId) : client),
    [client, seasonId]
  );
  const reload = useCallback((message) => {
    setNotice(message);
    setSnapshot(null);
    setError('');
    setAttempt((n) => n + 1);
  }, []);
  useEffect(() => {
    let live = true;
    client
      .readLeague(leagueId)
      .then((value) => {
        if (value.league.id !== leagueId)
          throw new Error('The saved league did not match your selection.');
        if (live) setSnapshot(value);
      })
      .catch((cause) => {
        if (live) setError(cause.message || 'The league could not be opened.');
      });
    return () => {
      live = false;
    };
  }, [client, leagueId, attempt]);
  return (
    <main className="local-main">
      <Button variant="ghost" onClick={onClose}>
        Local leagues
      </Button>
      <h1 data-league-id={leagueId}>
        {snapshot ? snapshot.league.displayName || snapshot.league.name : 'Opening league'}
      </h1>
      {notice && <p role="status">{notice}</p>}
      {error && (
        <>
          <p role="alert">{error}</p>
          <Button variant="secondary" onClick={() => reload(notice)}>
            Retry
          </Button>
        </>
      )}
      {snapshot && (
        <>
          <p className="local-season-caption">
            {snapshot.league.seasonName} · {snapshot.league.seasonYear} · {snapshot.players.length}{' '}
            registered players{snapshot.league.status ? ' · ' + snapshot.league.status : ''}
          </p>
          {snapshot.league.status === 'completed' && (
            <p role="status">
              This season is complete. You can review records, export files, or start the next
              season in Season settings.
            </p>
          )}
          {connections && syncClient && (
            <DesktopSyncStatus
              key={snapshot.league.id}
              league={snapshot.league}
              connections={connections}
              client={syncClient}
              onSync={onSync}
            />
          )}
          <nav aria-label="Season administration" className="local-actions">
            {onSync && (
              <Button variant="secondary" onClick={() => onSync(snapshot.league)}>
                Organization sync
              </Button>
            )}
            {[
              'Registration and teams',
              ...(peopleClient ? ['Coaches and evaluations'] : []),
              'Fields and availability',
              'Practices',
              'Games',
              'Season settings',
              ...(reportClient ? ['Reports and exports'] : []),
              ...(terminalClient ? ['Operation history'] : []),
            ].map((label) => (
              <Button
                key={label}
                variant={page === label ? 'primary' : 'secondary'}
                aria-current={page === label ? 'page' : undefined}
                onClick={() => setPage(label)}
              >
                {label}
              </Button>
            ))}
          </nav>
          {sharingClient && (
            <Button variant="secondary" onClick={() => setShowAccess(true)}>
              Local league access
            </Button>
          )}
          {showAccess && sharingClient && (
            <DesktopLeagueAccess
              league={snapshot.league}
              client={sharingClient}
              onClose={() => setShowAccess(false)}
              onSaved={(message) => {
                setShowAccess(false);
                reload(message);
              }}
            />
          )}
          {archive && (
            <DesktopLeagueFiles
              archive={archive}
              league={snapshot.league}
              profile={profile}
              onImported={(_id, note) => reload(note)}
            />
          )}
          {page === 'Registration and teams' && (
            <div className="local-grid">
              <DesktopRegistrationImport
                client={seasonClient}
                snapshot={snapshot}
                profile={profile}
                onSaved={reload}
              />
              <DesktopRosterEditor
                historyClient={historyClient}
                client={seasonClient}
                snapshot={snapshot}
                onSaved={reload}
                divisionChoice={divisionChoice}
                onChooseDivision={setDivisionChoice}
                selectedTeamId={selectedTeamId}
                onChooseTeam={setSelectedTeamId}
                onTeamSaved={(message) => {
                  focusAfterTeamEdit.current = selectedTeamId;
                  reload(message);
                }}
                teamHeadingRef={(element) => {
                  if (element && focusAfterTeamEdit.current === selectedTeamId) {
                    focusAfterTeamEdit.current = null;
                    element.focus();
                  }
                }}
              />
            </div>
          )}
          {page === 'Fields and availability' && (
            <DesktopFacilities
              client={facilityClient}
              permitClient={permitClient}
              league={snapshot.league}
              divisions={snapshot.divisions}
              onSaved={reload}
            />
          )}
          {page === 'Operation history' && (
            <Suspense fallback={<p role="status">Opening operation history…</p>}>
              <DesktopTerminalOperations
                key={snapshot.league.seasonId}
                league={snapshot.league}
                profile={profile}
                client={terminalClient}
                onSaved={reload}
              />
            </Suspense>
          )}
          {page === 'Coaches and evaluations' && (
            <Suspense fallback={<p role="status">Opening coaching directory…</p>}>
              <DesktopPeople
                client={peopleClient}
                snapshot={snapshot}
                profile={profile}
                onSaved={reload}
              />
            </Suspense>
          )}
          {page === 'Reports and exports' && (
            <Suspense fallback={<p role="status">Opening reports…</p>}>
              <DesktopReports
                selection={reportSelection}
                onSelectionChange={setReportSelection}
                publicationClient={publicationClient}
                profile={profile}
                reportClient={reportClient}
                peopleClient={peopleClient}
                facilityClient={facilityClient}
                scheduleClient={scheduleClient}
                snapshot={snapshot}
                onReload={reload}
              />
            </Suspense>
          )}
          {page === 'Season settings' && (
            <DesktopSeasonSettings
              playerCount={snapshot.players.length}
              client={facilityClient}
              scheduleClient={scheduleClient}
              league={snapshot.league}
              divisions={snapshot.divisions}
              onSaved={reload}
            />
          )}
          {(page === 'Practices' || page === 'Games') && (
            <Suspense fallback={<p role="status">Opening scheduling…</p>}>
              <DesktopSchedule
                calendarSelection={practiceCalendar}
                onCalendarChange={setPracticeCalendar}
                preferenceClient={preferenceClient}
                occurrenceClient={occurrenceClient}
                profile={profile}
                peopleClient={peopleClient}
                historyClient={historyClient}
                importClient={scheduleImportClient}
                key={page}
                kind={page === 'Games' ? 'games' : 'practices'}
                snapshot={snapshot}
                client={scheduleClient}
                facilityClient={facilityClient}
                onSaved={reload}
              />
            </Suspense>
          )}
        </>
      )}
    </main>
  );
}
