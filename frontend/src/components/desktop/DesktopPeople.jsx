import { useEffect, useState } from 'react';
import Button from '../ui/Button.jsx';
import DesktopPeopleImport from './DesktopPeopleImport.jsx';
import { useDesktopAction } from './useDesktopAction.js';

function TeamCoaches({ team, coaches, league, client, onSaved }) {
  const [lead, setLead] = useState(team.leadCoachId ?? '');
  const [assistants, setAssistants] = useState(team.assistantCoachIds ?? []);
  const [op, setOp] = useState(() => crypto.randomUUID());
  const [confirm, setConfirm] = useState(false);
  const action = useDesktopAction();
  const names = (ids) =>
    ids.map((id) => coaches.find((c) => c.id === id)?.fullName ?? id).join(', ') || 'None';
  const dirty =
    lead !== (team.leadCoachId ?? '') ||
    JSON.stringify([...assistants].sort()) !==
      JSON.stringify([...(team.assistantCoachIds ?? [])].sort());
  function change() {
    setConfirm(false);
    setOp(crypto.randomUUID());
    action.clearError();
  }
  function save(e) {
    e.preventDefault();
    if (!confirm) {
      setConfirm(true);
      return;
    }
    void action.run(async () => {
      await client.setTeamCoaches(
        league.id,
        league.seasonId,
        league.revision,
        { teamId: team.id, leadCoachId: lead || null, assistantCoachIds: assistants },
        op
      );
      onSaved('Coaching assignments saved for ' + team.name + '.');
    });
  }
  return (
    <form onSubmit={save} className="local-fields">
      <fieldset className="local-fields" disabled={action.busy || team.locked}>
        <legend>Coaching assignments for {team.name}</legend>
        <label>
          Head coach
          <select
            value={lead}
            onChange={(e) => {
              const id = e.target.value;
              change();
              setLead(id);
              setAssistants((a) => a.filter((v) => v !== id));
            }}
          >
            <option value="">No head coach</option>
            {coaches.map((c) => (
              <option key={c.id} value={c.id}>
                {c.fullName} · {c.email}
              </option>
            ))}
          </select>
        </label>
        <fieldset>
          <legend>Assistant coaches</legend>
          {coaches
            .filter((c) => c.id !== lead)
            .map((c) => (
              <label key={c.id} className="local-check">
                <input
                  type="checkbox"
                  checked={assistants.includes(c.id)}
                  onChange={(e) => {
                    change();
                    setAssistants(
                      e.target.checked
                        ? [...assistants, c.id]
                        : assistants.filter((id) => id !== c.id)
                    );
                  }}
                />
                {c.fullName} · {c.email}
              </label>
            ))}
        </fieldset>
        {confirm && (
          <p role="alert">
            Replace the head coach ({names(team.leadCoachId ? [team.leadCoachId] : [])} →{' '}
            {names(lead ? [lead] : [])}) and assistant coaches (
            {names(team.assistantCoachIds ?? [])} → {names(assistants)}) for {team.name}?
          </p>
        )}
        <div className="local-actions">
          <Button type="submit" disabled={!dirty}>
            {confirm ? 'Confirm coaching changes' : 'Review coaching changes'}
          </Button>
          {confirm && (
            <Button variant="secondary" onClick={() => setConfirm(false)}>
              Cancel review
            </Button>
          )}
        </div>
      </fieldset>
      {team.locked && <p>Unlock this roster in Registration and teams to change its coaches.</p>}
      {action.error && <p role="alert">{action.error}</p>}
    </form>
  );
}
export default function DesktopPeople({ client, snapshot, profile, onSaved }) {
  const { league } = snapshot;
  const [coaches, setCoaches] = useState(null);
  const [error, setError] = useState('');
  const [read, setRead] = useState(0);
  const [teamId, setTeamId] = useState('');
  useEffect(() => {
    let live = true;
    client
      .readCoaches(league.id, league.seasonId)
      .then((data) => {
        if (data.revision !== league.revision)
          throw Error(
            'The coaching directory changed. Reload the season to review current assignments.'
          );
        if (live) setCoaches(data.coaches);
      })
      .catch((cause) => {
        if (live) setError(cause.message || 'Could not read the coaching directory.');
      });
    return () => {
      live = false;
    };
  }, [client, league.id, league.seasonId, league.revision, read]);
  const team = snapshot.teams.find((t) => t.id === teamId);
  return (
    <>
      <div className="local-grid">
        {['coaches', 'evaluations'].map((kind) => (
          <DesktopPeopleImport
            key={kind}
            kind={kind}
            client={client}
            league={league}
            profile={profile}
            onSaved={onSaved}
          />
        ))}
      </div>
      <section className="card local-panel">
        <h2>Coaching directory</h2>
        {error ? (
          <>
            <p role="alert">{error}</p>
            <Button
              variant="secondary"
              onClick={() => {
                setError('');
                setRead((n) => n + 1);
              }}
            >
              Retry directory
            </Button>
            <Button variant="ghost" onClick={() => onSaved('League reloaded.')}>
              Reload season
            </Button>
          </>
        ) : coaches === null ? (
          <p role="status">Reading coaches…</p>
        ) : (
          <>
            {coaches.length ? (
              <ul>
                {coaches.map((c) => (
                  <li key={c.id}>
                    {c.fullName} · {c.email} · {c.status}
                  </li>
                ))}
              </ul>
            ) : (
              <p>No coaches registered for this season.</p>
            )}
            {snapshot.teams.length > 0 && (
              <label>
                Team to staff
                <select value={teamId} onChange={(e) => setTeamId(e.target.value)}>
                  <option value="">Choose a team</option>
                  {snapshot.teams.map((t) => (
                    <option key={t.id} value={t.id}>
                      {t.name}
                    </option>
                  ))}
                </select>
              </label>
            )}
            {team && (
              <TeamCoaches
                key={team.id}
                team={team}
                coaches={coaches}
                league={league}
                client={client}
                onSaved={onSaved}
              />
            )}
          </>
        )}
      </section>
    </>
  );
}
