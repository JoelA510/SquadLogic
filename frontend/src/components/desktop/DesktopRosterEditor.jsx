import DesktopRosterBalance from './DesktopRosterBalance.jsx';
import TeamSizeOutcomeList from '../teaming/TeamSizeOutcomeList.jsx';
import DesktopDivisionSizing, { sizeLocalDivision } from './DesktopDivisionSizing.jsx';
import { useMemo, useState } from 'react';
import {
  localDivisionEnrollment,
  prepareLocalTeams,
  restoreLocalRosterReview,
} from '../../lib/localLeagueTeaming.js';
import DesktopPlacementReview from './DesktopPlacementReview.jsx';
import PlacementReviewList from '../teaming/PlacementReviewList.jsx';
import PlayUpList from '../teaming/PlayUpList.jsx';
import Button from '../ui/Button.jsx';
import { useDesktopAction } from './useDesktopAction.js';
import DesktopUnassignedPlayers from './DesktopUnassignedPlayers.jsx';
import DesktopRosterLimits from './DesktopRosterLimits.jsx';
import DesktopTeamActions from './DesktopTeamActions.jsx';
import DesktopRecordHistory from './DesktopRecordHistory.jsx';
import DesktopPlayerStatus from './DesktopPlayerStatus.jsx';

function suggestedTeamName(team, division) {
  for (const alias of [division.name, ...(division.importAliases ?? [])]) {
    const prefix = alias + ' Team ';
    if (team.name.slice(0, prefix.length).toLowerCase() === prefix.toLowerCase()) {
      const number = team.name.slice(prefix.length);
      const suggestion = division.name + ' Team ' + number;
      if (suggestion !== team.name && /^(?:0[1-9]|[1-9]\d+)$/.test(number)) return suggestion;
    }
  }
  return null;
}

export default function DesktopRosterEditor({
  client,
  facilityClient = undefined,
  onPlacementSaved = undefined,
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
  const [proposal, setDraft] = useState(null);
  const draft =
    proposal?.sourceRevision === snapshot.league.revision &&
    proposal?.seasonId === snapshot.league.seasonId &&
    proposal?.leagueId === snapshot.league.id &&
    proposal?.divisionId === divisionId
      ? proposal
      : null;
  const [historyPlayer, setHistoryPlayer] = useState('');
  const action = useDesktopAction();
  const players = new Map(snapshot.players.map((player) => [player.id, player]));
  const saved = snapshot.teams.filter((team) => team.divisionId === divisionId);
  const enrollment = useMemo(() => localDivisionEnrollment(snapshot), [snapshot]);
  const counts = useMemo(() => {
    const result = new Map();
    for (const team of snapshot.teams)
      result.set(team.divisionId, (result.get(team.divisionId) ?? 0) + 1);
    return result;
  }, [snapshot.teams]);
  const [editLimits, setEditLimits] = useState(null);
  const limits = editLimits?.divisionId === divisionId ? editLimits.values : undefined;
  const limitsChanged = Boolean(
    limits &&
    ((limits.playFormat !== undefined &&
      (limits.playFormat || null) !== (division.rosterLimits.playFormat || null)) ||
      ['minRosterSize', 'maxRosterSize', 'targetTeamSize'].some(
        (key) => Number(limits[key]) !== Number(division.rosterLimits[key])
      ))
  );
  const override = requestedCount?.divisionId === divisionId ? requestedCount.value : null;
  const assessment = useMemo(() => {
    const savedCount = counts.get(divisionId) ?? 0;
    return (
      division &&
      sizeLocalDivision(
        snapshot,
        division,
        enrollment.get(divisionId),
        savedCount,
        override ?? (savedCount || null),
        limits
      )
    );
  }, [division, snapshot, counts, enrollment, divisionId, override, limits]);
  const teamCount = override ?? String(saved.length || assessment?.recommendedTeamCount || 1);
  const selectedTeam = saved.find((team) => team.id === selectedTeamId);
  const lastRun = snapshot.runs.find((run) => run.divisionId === divisionId);
  const savedReview = lastRun && restoreLocalRosterReview(snapshot, lastRun);

  function preview(source, count, proposal = null) {
    const result = proposal ?? prepareLocalTeams(source, { divisionId, teamCount: Number(count) });
    setRequestedCount({ divisionId: result.divisionId, value: String(count) });
    setDraft({
      ...result,
      operationId: crypto.randomUUID(),
      sourceRevision: source.league.revision,
      seasonId: source.league.seasonId,
      leagueId: source.league.id,
    });
  }
  function generate(event) {
    event.preventDefault();
    setDraft(null);
    void action.run(async () => {
      preview(snapshot, teamCount, assessment?.proposal);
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
  const undivided = snapshot.players.filter((row) => !row.division_id);
  const playerName = (id) => {
    const row = players.get(id);
    return row ? row.first_name + ' ' + row.last_name : 'Player unavailable (' + id + ')';
  };

  return (
    <section className="card local-panel" aria-labelledby="local-teams">
      <h2 id="local-teams">Teams</h2>
      <DesktopUnassignedPlayers
        players={undivided}
        divisions={snapshot.divisions}
        busy={action.busy}
        clearError={action.clearError}
        onAssign={
          client.setPlayerDivision &&
          (({ playerId, divisionId: chosen, operationId }) =>
            void action.run(async () => {
              const receipt = await client.setPlayerDivision(
                snapshot.league.id,
                snapshot.league.seasonId,
                snapshot.league.revision,
                playerId,
                chosen,
                operationId
              );
              setDraft(null);
              const target = snapshot.divisions.find((d) => d.id === receipt.divisionId);
              const fresh = await onPlacementSaved(
                'Division assignment saved for ' + playerName(receipt.id) + '.'
              );
              if (fresh.league.revision !== receipt.revision) {
                throw new Error(
                  'The season changed again. Review the saved assignment and generate teams again.'
                );
              }
              if (target.id === divisionId && limitsChanged) return;
              const savedCount = fresh.teams.filter((team) => team.divisionId === target.id).length;
              const count =
                target.id === divisionId &&
                Number.isInteger(Number(teamCount)) &&
                Number(teamCount) >= Math.max(1, savedCount)
                  ? Number(teamCount)
                  : savedCount ||
                    sizeLocalDivision(
                      fresh,
                      target,
                      localDivisionEnrollment(fresh).get(target.id),
                      0,
                      null
                    )?.recommendedTeamCount ||
                    1;
              const next = prepareLocalTeams(fresh, { divisionId: target.id, teamCount: count });
              onChooseDivision(target.id);
              onChooseTeam(null);
              preview(fresh, count, next);
            }))
        }
      />
      {snapshot.divisions.length ? (
        <>
          <form onSubmit={generate} className="local-fields">
            <fieldset className="local-fields" disabled={action.busy}>
              <label>
                Division
                <select
                  value={divisionId}
                  onChange={(e) => {
                    setEditLimits(null);
                    change(onChooseDivision, e.target.value);
                  }}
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
              <DesktopDivisionSizing
                snapshot={snapshot}
                selected={divisionId}
                enrollment={enrollment}
                counts={counts}
                assessment={assessment}
                onUseRecommendation={(value) => change(setRequestedCount, { divisionId, value })}
              />
              {limitsChanged && (
                <p>Save the new roster limits before generating teams with them.</p>
              )}
              {saved.length > 0 && (
                <p id="local-team-count-hint">
                  Keep the {saved.length} saved {saved.length === 1 ? 'team' : 'teams'} or increase
                  the count to add teams. Existing players keep their seats.
                </p>
              )}
              <div>
                <Button type="submit" disabled={limitsChanged}>
                  Generate teams
                </Button>
              </div>
            </fieldset>
          </form>
          {division.rosterLimits && (
            <DesktopRosterLimits
              key={[
                divisionId,
                division.rosterLimits.minRosterSize,
                division.rosterLimits.targetTeamSize,
                division.rosterLimits.maxRosterSize,
                division.rosterLimits.playFormat,
              ].join(':')}
              disabled={action.busy}
              teams={draft?.teams ?? saved}
              onPreview={(values) => {
                setEditLimits({ divisionId, values });
                setDraft(null);
              }}
              division={division}
              league={snapshot.league}
              client={client}
              onSaved={onSaved}
            />
          )}
          {draft && (
            <section aria-labelledby="review-local-roster" className="local-fields">
              <h3 id="review-local-roster">Review roster</h3>
              <DesktopRosterBalance
                teams={draft.teams}
                players={players}
                limits={division.rosterLimits}
              />
              <TeamSizeOutcomeList results={draft.reviewResults} />
              {!draft.teams.length && (
                <p role="status">
                  No teams could be generated. Review player eligibility and roster settings for
                  this division.
                </p>
              )}
              <DesktopPlacementReview
                key={draft.operationId}
                snapshot={snapshot}
                division={division}
                draft={draft}
                teamCount={draft.teams.length || Number(teamCount)}
                client={client}
                facilityClient={facilityClient}
                playerName={playerName}
                busy={action.busy}
                onConfirm={(operation) =>
                  void action.run(async () => {
                    const result = await operation();
                    if (!result.receipt) {
                      const next = prepareLocalTeams(snapshot, {
                        divisionId,
                        teamCount: result.count,
                      });
                      if (next.teams.length <= draft.teams.length)
                        throw new Error(
                          'The roster limits keep this proposal at ' +
                            draft.teams.length +
                            ' teams. Review the minimum or raise the roster maximum.'
                        );
                      preview(snapshot, result.count, next);
                      return;
                    }
                    setDraft(null);
                    const fresh = await onPlacementSaved(result.message);
                    if (fresh.league.revision !== result.receipt.revision)
                      throw new Error(
                        'The season changed again. Review the updated settings and generate teams again.'
                      );
                    preview(fresh, result.count);
                  })
                }
              />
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
                <Button
                  disabled={action.busy || limitsChanged || !draft.teams.length}
                  onClick={save}
                >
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
              {saved.some((team) => suggestedTeamName(team, division)) && (
                <details>
                  <summary>Review generated team names</summary>
                  <ul>
                    {saved.map((team) => {
                      const name = suggestedTeamName(team, division);
                      if (!name) return null;
                      return (
                        <li key={team.id}>
                          <Button
                            variant="secondary"
                            disabled={action.busy}
                            onClick={() =>
                              void action.run(async () => {
                                await client.renameTeam(
                                  snapshot.league.id,
                                  snapshot.league.seasonId,
                                  snapshot.league.revision,
                                  { teamId: team.id, name },
                                  crypto.randomUUID()
                                );
                                onSaved('Team renamed to ' + name + '.');
                              })
                            }
                          >
                            Rename {team.name} to {name}
                          </Button>
                        </li>
                      );
                    })}
                  </ul>
                </details>
              )}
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
                      {players.get(id)?.ageExceptionDivisionId === division.id &&
                        ' · Age exception'}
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
      {division && snapshot.players.some((p) => p.ageExceptionDivisionId === division.id) && (
        <section aria-label="Age exceptions">
          <h3>Age exceptions for {division.name}</h3>
          <ul>
            {snapshot.players
              .filter((p) => p.ageExceptionDivisionId === division.id)
              .map((p) => (
                <li key={p.id}>
                  {playerName(p.id)} · Age exception{' '}
                  <Button
                    variant="secondary"
                    disabled={action.busy}
                    onClick={() =>
                      void action.run(async () => {
                        await client.setPlayerAgeException(
                          snapshot.league.id,
                          snapshot.league.seasonId,
                          snapshot.league.revision,
                          p.id,
                          division.id,
                          false
                        );
                        onSaved('Age exception removed for ' + playerName(p.id) + '.');
                      })
                    }
                  >
                    Remove exception for {playerName(p.id)}
                  </Button>
                </li>
              ))}
          </ul>
        </section>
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
