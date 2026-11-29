import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import Button from '../ui/Button.jsx';
import DesktopRegistrationImport from './DesktopRegistrationImport.jsx';
import DesktopRosterEditor from './DesktopRosterEditor.jsx';
import DesktopFacilities from './DesktopFacilities.jsx';
import DesktopSeasonSettings from './DesktopSeasonSettings.jsx';
import DesktopSchedule from './DesktopSchedule.jsx';
import DesktopLeagueFiles from './DesktopLeagueFiles.jsx';

export default function DesktopLeagueSeason({
  client,
  facilityClient,
  scheduleClient = undefined,
  archive = undefined,
  leagueId,
  profile,
  onClose,
}) {
  const [snapshot, setSnapshot] = useState(null);
  const [attempt, setAttempt] = useState(0);
  const [error, setError] = useState('');
  const [notice, setNotice] = useState('');
  const [divisionChoice, setDivisionChoice] = useState(null);
  const [selectedTeamId, setSelectedTeamId] = useState(null);
  const focusAfterTeamEdit = useRef(null);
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
      <h1 data-league-id={leagueId}>{snapshot ? snapshot.league.name : 'Opening league'}</h1>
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
            registered players
          </p>
          <nav aria-label="Season administration" className="local-actions">
            {[
              'Registration and teams',
              'Fields and availability',
              'Practices',
              'Games',
              'Season settings',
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
              league={snapshot.league}
              divisions={snapshot.divisions}
              onSaved={reload}
            />
          )}
          {page === 'Season settings' && (
            <DesktopSeasonSettings
              client={facilityClient}
              scheduleClient={scheduleClient}
              league={snapshot.league}
              divisions={snapshot.divisions}
              onSaved={reload}
            />
          )}
          {(page === 'Practices' || page === 'Games') && (
            <DesktopSchedule
              key={page}
              kind={page === 'Games' ? 'games' : 'practices'}
              snapshot={snapshot}
              client={scheduleClient}
              facilityClient={facilityClient}
              onSaved={reload}
            />
          )}
        </>
      )}
    </main>
  );
}
