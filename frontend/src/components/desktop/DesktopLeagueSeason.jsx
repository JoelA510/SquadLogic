import { useCallback, useEffect, useState } from 'react';
import Button from '../ui/Button.jsx';
import DesktopRegistrationImport from './DesktopRegistrationImport.jsx';
import DesktopRosterEditor from './DesktopRosterEditor.jsx';

export default function DesktopLeagueSeason({ client, leagueId, profile, onClose }) {
  const [snapshot, setSnapshot] = useState(null);
  const [attempt, setAttempt] = useState(0);
  const [error, setError] = useState('');
  const [notice, setNotice] = useState('');
  const [divisionChoice, setDivisionChoice] = useState(null);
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
          <div className="local-grid">
            <DesktopRegistrationImport
              client={client}
              snapshot={snapshot}
              profile={profile}
              onSaved={reload}
            />
            <DesktopRosterEditor
              client={client}
              snapshot={snapshot}
              onSaved={reload}
              divisionChoice={divisionChoice}
              onChooseDivision={setDivisionChoice}
            />
          </div>
        </>
      )}
    </main>
  );
}
