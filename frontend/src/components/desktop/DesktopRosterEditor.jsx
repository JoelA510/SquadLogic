import { useState } from 'react';
import { prepareLocalTeams, restoreLocalRosterReview } from '../../lib/localLeagueTeaming.js';
import PlacementReviewList from '../teaming/PlacementReviewList.jsx';
import PlayUpList from '../teaming/PlayUpList.jsx';
import Button from '../ui/Button.jsx';
import { useDesktopAction } from './useDesktopAction.js';
import DesktopRosterLimits from './DesktopRosterLimits.jsx';
import DesktopTeamActions from './DesktopTeamActions.jsx';
import DesktopRecordHistory from './DesktopRecordHistory.jsx';
import DesktopPlayerStatus from './DesktopPlayerStatus.jsx';

export default function DesktopRosterEditor({
  client,
  historyClient = undefined,
  snapshot,
  onSaved,
  divisionChoice,
  onChooseDivision,
  selectedTeamId,
  onChooseTeam,
  onTeamSaved,
  teamHeadingRef,
}) {
  const division =
    snapshot.divisions.find((row) => row.id === divisionChoice) ?? snapshot.divisions[0];
  const divisionId = division?.id || '';
  const [requestedCount, setRequestedCount] = useState(null);
  const [draft, setDraft] = useState(null);
  const [historyPlayer, setHistoryPlayer] = useState('');
  const action = useDesktopAction();
  const players = new Map(snapshot.players.map((player) => [player.id, player]));
  const saved = snapshot.teams.filter((team) => team.divisionId === divisionId);
  const teamCount =
    requestedCount?.divisionId === divisionId ? requestedCount.value : String(saved.length || 2);
  const selectedTeam = saved.find((team) => team.id === selectedTeamId);
  const lastRun = snapshot.runs.find((run) => run.divisionId === divisionId);
  const savedReview = lastRun && restoreLocalRosterReview(snapshot, lastRun);

  function generate(event) {
    event.preventDefault();
    setDraft(null);
    void action.run(async () => {
      const result = prepareLocalTeams(snapshot, { divisionId, teamCount: Number(teamCount) });
      setDraft({ ...result, operationId: crypto.randomUUID() });
    });
  }
  function change(field, value) {
    field(value);
    setDraft(null);
    onChooseTeam(null);
    action.clearError();
  }
  function save() {
    void action.run(async () => {
      await client.saveRoster(
        snapshot.league.id,
        snapshot.league.revision,
        draft,
        draft.operationId
      );
      onSaved(
        'Roster saved for ' + snapshot.divisions.find((item) => item.id === divisionId).name + '.'
      );
    });
  }
  const playerName = (id) => {
    const row = players.get(id);
    return row ? row.first_name + ' ' + row.last_name : 'Player unavailable (' + id + ')';
  };

  return (
    <section className="card local-panel" aria-labelledby="local-teams">
      <h2 id="local-teams">Teams</h2>
      {snapshot.divisions.length ? (
        <>
          <form onSubmit={generate} className="local-fields">
            <fieldset className="local-fields" disabled={action.busy}>
              <label>
                Division
                <select
                  value={divisionId}
                  onChange={(e) => change(onChooseDivision, e.target.value)}
                >
                  {snapshot.divisions.map((division) => (
                    <option value={division.id} key={division.id}>
                      {division.name}
                    </option>
                  ))}
                </select>
              </label>
              <label>
                Number of teams
                <input
                  type="number"
                  min={Math.max(1, saved.length)}
                  aria-describedby={saved.length ? 'local-team-count-hint' : undefined}
                  max="1000"
                  required
                  value={teamCount}
                  onChange={(e) => change(setRequestedCount, { divisionId, value: e.target.value })}
                />
              </label>
              {saved.length > 0 && (
                <p id="local-team-count-hint">
                  Keep the {saved.length} saved {saved.length === 1 ? 'team' : 'teams'} or increase
                  the count to add teams. Existing players keep their seats.
                </p>
              )}
              <div>
                <Button type="submit">Generate teams</Button>
              </div>
            </fieldset>
          </form>
          {division.rosterLimits && (
            <DesktopRosterLimits
              key={divisionId}
              division={division}
              league={snapshot.league}
              client={client}
              onSaved={onSaved}
            />
          )}
          {draft && (
            <section aria-labelledby="review-local-roster" className="local-fields">
              <h3 id="review-local-roster">Review roster</h3>
              <ul className="local-list">
                {draft.teams.map((team) => (
                  <li key={team.id}>
                    <details>
                      <summary>
                        {team.name} · {team.playerIds.length} players
                      </summary>
                      <ul>
                        {team.playerIds.map((id) => (
                          <li key={id}>{playerName(id)}</li>
                        ))}
                      </ul>
                    </details>
                  </li>
                ))}
              </ul>
              {!draft.teams.length && (
                <p role="status">
                  No teams could be generated. Review player eligibility and roster settings for
                  this division.
                </p>
              )}
              <PlacementReviewList results={draft.reviewResults} />
              <PlayUpList results={draft.reviewResults} divisions={snapshot.divisions} />
              {draft.enrollmentReview?.length > 0 && (
                <section>
                  <h4>Inactive and pending registrations</h4>
                  <ul>
                    {draft.enrollmentReview.map((p) => (
                      <li key={p.playerId}>
                        {p.name} · {p.status} ·{' '}
                        {p.teamId
                          ? 'Retains seat on ' +
                            (saved.find((t) => t.id === p.teamId)?.name ?? p.teamId)
                          : 'No seat assigned'}
                      </li>
                    ))}
                  </ul>
                </section>
              )}
              <div className="local-actions">
                <Button disabled={action.busy || !draft.teams.length} onClick={save}>
                  Save roster
                </Button>
                <Button variant="secondary" disabled={action.busy} onClick={() => setDraft(null)}>
                  Discard proposal
                </Button>
              </div>
            </section>
          )}
          {saved.length > 0 && (
            <section className="local-fields" aria-labelledby="saved-rosters">
              <h3 id="saved-rosters">Saved teams</h3>
              <ul className="local-list">
                {saved.map((team) => (
                  <li className="local-row" key={team.id}>
                    <Button
                      variant="secondary"
                      data-team-id={team.id}
                      aria-pressed={team.id === selectedTeamId}
                      onClick={() => onChooseTeam(team.id)}
                    >
                      {team.name}
                    </Button>
                    <span>{team.playerIds.length} players</span>
                  </li>
                ))}
              </ul>
              {lastRun && !draft && (
                <details>
                  <summary>Saved placement review</summary>
                  {savedReview ? (
                    <>
                      {!savedReview.recordedSeatFacts && (
                        <p>This run did not record eligibility for seated players.</p>
                      )}
                      <PlacementReviewList results={savedReview} />
                      <PlayUpList results={savedReview} divisions={snapshot.divisions} />
                    </>
                  ) : (
                    <p>This saved run did not record placement details.</p>
                  )}
                </details>
              )}
            </section>
          )}
          {selectedTeam && (
            <section aria-labelledby="saved-roster-name">
              <h3 id="saved-roster-name" tabIndex={-1} ref={teamHeadingRef}>
                {selectedTeam.name}
              </h3>
              {historyClient && (
                <DesktopRecordHistory
                  key={selectedTeam.id}
                  client={historyClient}
                  league={snapshot.league}
                  kind="roster"
                  entityId={selectedTeam.id}
                  name={selectedTeam.name}
                  onSaved={onSaved}
                />
              )}
              <DesktopTeamActions
                key={selectedTeam.id}
                team={selectedTeam}
                league={snapshot.league}
                client={client}
                onSaved={onTeamSaved}
              />
              {selectedTeam.playerIds.length ? (
                <ul>
                  {selectedTeam.playerIds.map((id) => (
                    <li data-player-id={id} key={id}>
                      {playerName(id)}
                    </li>
                  ))}
                </ul>
              ) : (
                <p>No players assigned.</p>
              )}
            </section>
          )}
        </>
      ) : (
        <p>Import registrations with a division to generate teams.</p>
      )}
      {action.error && (
        <>
          <p role="alert">{action.error}</p>
          <Button
            variant="secondary"
            onClick={() => onSaved('Review the current roster before saving again.')}
          >
            Reload season
          </Button>
        </>
      )}
      {(historyClient || client.setPlayerStatus) && snapshot.players.length > 0 && (
        <section className="local-fields">
          <h3>Player registration and team history</h3>
          <label>
            Player
            <select value={historyPlayer} onChange={(e) => setHistoryPlayer(e.target.value)}>
              <option value="">Choose a player</option>
              {snapshot.players.map((p) => (
                <option key={p.id} value={p.id}>
                  {playerName(p.id)} ·{' '}
                  {snapshot.divisions.find((d) => d.id === p.division_id)?.name ||
                    'Division unassigned'}
                </option>
              ))}
            </select>
          </label>
          {historyPlayer && client.setPlayerStatus && (
            <DesktopPlayerStatus
              key={historyPlayer}
              player={players.get(historyPlayer)}
              league={snapshot.league}
              client={client}
              team={snapshot.teams.find((t) => t.playerIds.includes(historyPlayer))}
              onSaved={onSaved}
            />
          )}
          {historyClient && historyPlayer && (
            <DesktopRecordHistory
              key={historyPlayer}
              client={historyClient}
              league={snapshot.league}
              kind="playerAssignment"
              entityId={historyPlayer}
              name={playerName(historyPlayer)}
              onSaved={onSaved}
            />
          )}
        </section>
      )}
    </section>
  );
}
