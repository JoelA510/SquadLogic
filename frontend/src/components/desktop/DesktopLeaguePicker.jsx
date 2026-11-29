import { useEffect, useState } from 'react';
import Button from '../ui/Button.jsx';
import DesktopLeagueFiles from './DesktopLeagueFiles.jsx';
import { useDesktopAction } from './useDesktopAction.js';

const fresh = () => ({
  name: '',
  seasonName: '',
  seasonYear: new Date().getFullYear(),
  operationId: crypto.randomUUID(),
});

function leagueLabel(league, leagues) {
  const name = league.displayName || league.name;
  const matches = leagues.filter(
    (other) =>
      other.id !== league.id &&
      (other.displayName || other.name) === name &&
      other.seasonName === league.seasonName &&
      other.seasonYear === league.seasonYear
  );
  if (!matches.length) return name;
  const shortId = league.id.slice(-6);
  const identifier = matches.some((other) => other.id.endsWith(shortId)) ? league.id : shortId;
  return `${name} · ${identifier}`;
}

export default function DesktopLeaguePicker({
  client,
  onOpen,
  archive = undefined,
  profile = undefined,
}) {
  const [leagues, setLeagues] = useState(null);
  const [draft, setDraft] = useState(null);
  const [readAttempt, setReadAttempt] = useState(0);
  const [listError, setListError] = useState('');
  const action = useDesktopAction();

  useEffect(() => {
    let live = true;
    client.listLeagues().then(
      (rows) => {
        if (live) setLeagues(rows);
      },
      (error) => {
        if (live) setListError(error.message || 'Could not read local leagues.');
      }
    );
    return () => {
      live = false;
    };
  }, [client, readAttempt]);

  function change(field, value) {
    setDraft((previous) => ({ ...previous, [field]: value, operationId: crypto.randomUUID() }));
    action.clearError();
  }

  function save(event) {
    event.preventDefault();
    void action.run(async () => {
      const league = await client.createLeague({
        ...draft,
        name: draft.name.trim(),
        seasonName: draft.seasonName.trim(),
        seasonYear: Number(draft.seasonYear),
      });
      onOpen(league.id);
    });
  }

  return (
    <main className="local-main local-narrow">
      <h1>Local leagues</h1>
      {draft ? (
        <form className="card local-panel" onSubmit={save}>
          <h2>Create league</h2>
          <fieldset disabled={action.busy} className="local-fields">
            <label>
              League name
              <input
                required
                maxLength={120}
                value={draft.name}
                onChange={(e) => change('name', e.target.value)}
              />
            </label>
            <label>
              Season name
              <input
                required
                maxLength={120}
                value={draft.seasonName}
                onChange={(e) => change('seasonName', e.target.value)}
              />
            </label>
            <label>
              Season year
              <input
                required
                type="number"
                min="1900"
                max="2200"
                value={draft.seasonYear}
                onChange={(e) => change('seasonYear', e.target.value)}
              />
            </label>
            <div className="local-actions">
              <Button type="submit">Save league</Button>
              <Button
                variant="secondary"
                onClick={() => {
                  setDraft(null);
                  action.clearError();
                }}
              >
                Cancel
              </Button>
            </div>
          </fieldset>
          {action.error && <p role="alert">{action.error}</p>}
        </form>
      ) : (
        <section className="card local-panel" aria-label="Choose a local league">
          {listError ? (
            <>
              <p role="alert">{listError}</p>
              <Button
                variant="secondary"
                onClick={() => {
                  setListError('');
                  setReadAttempt((n) => n + 1);
                }}
              >
                Retry
              </Button>
            </>
          ) : leagues === null ? (
            <p role="status">Reading leagues…</p>
          ) : (
            <>
              {leagues.length ? (
                <ul className="local-list">
                  {leagues.map((league) => (
                    <li className="local-row" key={league.id}>
                      <Button
                        variant="secondary"
                        data-league-id={league.id}
                        onClick={() => onOpen(league.id)}
                      >
                        {leagueLabel(league, leagues)}
                      </Button>
                      <span>
                        {league.seasonName} · {league.seasonYear}
                      </span>
                    </li>
                  ))}
                </ul>
              ) : (
                <p>Create a league and its first season to import registrations.</p>
              )}
              <Button onClick={() => setDraft(fresh())}>Create league</Button>
              {archive && (
                <DesktopLeagueFiles
                  archive={archive}
                  league={null}
                  profile={profile}
                  onImported={(id) => onOpen(id)}
                />
              )}
            </>
          )}
        </section>
      )}
    </main>
  );
}
