import { useMemo, useState } from 'react';
import { DEFAULT_ROSTER_LIMITS } from '@squadlogic/core/rosterSizing.js';
import { TEAM_GENERATION } from '@squadlogic/core/constants.js';
import { previewLocalAgeBand } from '../../lib/localLeagueTeaming.js';
import PlacementReviewList from '../teaming/PlacementReviewList.jsx';
import Button from '../ui/Button.jsx';

const capacityReasons = new Set([
  TEAM_GENERATION.REASON_InsufficientCapacity,
  TEAM_GENERATION.REASON_CoachCapacity,
  TEAM_GENERATION.REASON_BuddyTargetCapacity,
]);

export default function DesktopPlacementReview({
  snapshot,
  division,
  draft,
  teamCount,
  client,
  facilityClient,
  playerName,
  busy,
  onConfirm,
}) {
  const [choice, setChoice] = useState(null);
  const bands = useMemo(() => {
    const byAge = new Map();
    if (!facilityClient?.saveDivisionAgeBand) return byAge;
    for (const group of draft.unplaced) {
      if (group.reason !== TEAM_GENERATION.REASON_EligibilityBlocked) continue;
      for (const { naturalAge } of group.players) {
        if (!byAge.has(naturalAge))
          byAge.set(naturalAge, previewLocalAgeBand(snapshot, division, naturalAge));
      }
    }
    return byAge;
  }, [division, draft, facilityClient, snapshot]);
  const limits = division.rosterLimits ?? DEFAULT_ROSTER_LIMITS;
  const maximum = limits.maxRosterSize;
  const placed = draft.teams.reduce((n, team) => n + team.playerIds.length, 0);
  const overflow = draft.unplaced
    .filter((entry) => capacityReasons.has(entry.reason))
    .reduce((n, entry) => n + entry.players.length, 0);
  const capacity = useMemo(() => {
    const actions = new Map();
    const open = (draft.reviewResults.teamsByDivision[division.id] ?? []).filter(
      (team) => !team.locked
    );
    const average = Math.ceil((placed + overflow) / teamCount);
    for (const group of draft.unplaced) {
      if (!capacityReasons.has(group.reason) || group.metadata?.locked) continue;
      const size = group.players.length;
      const target = open.find((team) =>
        group.reason === TEAM_GENERATION.REASON_CoachCapacity
          ? team.coachId === group.metadata?.coachId
          : group.reason === TEAM_GENERATION.REASON_BuddyTargetCapacity &&
            team.id === group.metadata?.targetTeamId
      );
      const occupied =
        target?.players.length ?? Math.min(...open.map((team) => team.players.length));
      const nextMax = Math.max(maximum + 1, average, occupied + size);
      const add =
        group.reason === TEAM_GENERATION.REASON_InsufficientCapacity &&
        size <= maximum &&
        teamCount < 1000;
      for (const player of group.players) actions.set(player.id, { add, nextMax });
    }
    return actions;
  }, [division.id, draft, maximum, overflow, placed, teamCount]);
  const nameOf = (id) =>
    snapshot.divisions.find((item) => item.id === id)?.name ?? 'No eligible division';
  function choose(type, entry, band = undefined) {
    setChoice({ type, entry, band, operationId: crypto.randomUUID() });
  }
  async function apply() {
    const { league } = snapshot;
    if (choice.type === 'exception') {
      const receipt = await client.setPlayerAgeException(
        league.id,
        league.seasonId,
        league.revision,
        choice.entry.playerId,
        division.id,
        true,
        choice.operationId
      );
      return {
        count: teamCount,
        receipt,
        message: 'Age exception saved for ' + playerName(choice.entry.playerId) + '.',
      };
    }
    if (choice.type === 'team') return { count: teamCount + 1 };
    if (choice.type === 'maximum') {
      const receipt = await client.saveDivisionRosterLimits(
        league.id,
        league.revision,
        division.id,
        { ...limits, maxRosterSize: capacity.get(choice.entry.playerId).nextMax },
        choice.operationId
      );
      return {
        count: teamCount,
        receipt,
        message: 'Roster maximum saved for ' + division.name + '.',
      };
    }
    const receipt = await facilityClient.saveDivisionAgeBand(
      league.id,
      league.seasonId,
      league.revision,
      division.id,
      {
        minAge: choice.band.minAge,
        maxAge: choice.band.maxAge,
        birthdateStart: division.birthdate_start ?? null,
        birthdateEnd: division.birthdate_end ?? null,
        genderPolicy: division.gender_policy ?? null,
      },
      choice.operationId
    );
    return { count: teamCount, receipt, message: 'Eligibility saved for ' + division.name + '.' };
  }
  function actions(entry, moved = false) {
    const band =
      entry.reason === TEAM_GENERATION.REASON_EligibilityBlocked && bands.get(entry.naturalAge);
    const widen = band?.changes?.some(
      (change) => change.playerId === entry.playerId && change.to === division.id
    );
    const { add, nextMax } = capacity.get(entry.playerId) ?? {};
    const raise = nextMax <= 10000 && Boolean(client.saveDivisionRosterLimits);
    const exception =
      (moved || entry.reason === TEAM_GENERATION.REASON_EligibilityBlocked) &&
      Boolean(client.setPlayerAgeException) &&
      snapshot.players.some(
        (p) => p.id === entry.playerId && p.division_id === division.id && !p.ageExceptionDivisionId
      );
    if (!widen && !add && !raise && !exception) return null;
    const selected = choice?.entry.playerId === entry.playerId;
    return (
      <div className="local-fields">
        <div className="local-actions">
          {exception && (
            <Button variant="secondary" disabled={busy} onClick={() => choose('exception', entry)}>
              Include in {division.name}
            </Button>
          )}
          {widen && (
            <Button variant="secondary" disabled={busy} onClick={() => choose('age', entry, band)}>
              Widen {division.name} to include age {entry.naturalAge} ({band.changes.length}{' '}
              {band.changes.length === 1 ? 'player' : 'players'})
            </Button>
          )}
          {add && (
            <Button variant="secondary" disabled={busy} onClick={() => choose('team', entry)}>
              Add a team
            </Button>
          )}
          {raise && (
            <Button variant="secondary" disabled={busy} onClick={() => choose('maximum', entry)}>
              Raise the maximum to {nextMax}
            </Button>
          )}
        </div>
        {selected && (
          <section aria-label={'Review placement change for ' + entry.name}>
            {choice.type === 'age' && (
              <>
                <p>
                  Save ages {choice.band.minAge}–{choice.band.maxAge} for {division.name}.
                  Eligibility changes for these players.
                </p>
                <ul>
                  {choice.band.changes.map((change) => (
                    <li key={change.playerId}>
                      {playerName(change.playerId)} ·{' '}
                      {change.from === change.to
                        ? nameOf(change.to) +
                          ' (' +
                          change.previousPlacement.replaceAll('_', ' ') +
                          ' → ' +
                          change.placement.replaceAll('_', ' ') +
                          ')'
                        : nameOf(change.from) + ' → ' + nameOf(change.to)}
                    </li>
                  ))}
                </ul>
              </>
            )}
            {choice.type === 'exception' && (
              <p>
                Allow {playerName(entry.playerId)} to play outside the age range for {division.name}{' '}
                this season. Other players keep their existing eligibility.
              </p>
            )}
            {choice.type === 'maximum' && (
              <p>
                Save a maximum of {nextMax} players per team in {division.name}. The current maximum
                is {maximum}.
              </p>
            )}
            {choice.type === 'team' && (
              <p>
                Preview {teamCount + 1} teams for {division.name}. The current proposal has{' '}
                {teamCount}.
              </p>
            )}
            <p>Review the new proposal before saving the roster.</p>
            <div className="local-actions">
              <Button disabled={busy} onClick={() => onConfirm(apply)}>
                {choice.type === 'team' ? 'Preview added team' : 'Save setting and regenerate'}
              </Button>
              <Button variant="secondary" disabled={busy} onClick={() => setChoice(null)}>
                Cancel change
              </Button>
            </div>
          </section>
        )}
      </div>
    );
  }
  const moved = (draft.reviewResults.playUpByDivision[division.id] ?? []).filter(
    (entry) =>
      client.setPlayerAgeException &&
      !entry.heldSeat &&
      entry.registeredDivision === division.id &&
      entry.playedDivision &&
      entry.playedDivision !== division.id &&
      (entry.kind === 'play-up' || entry.kind === 'play-down')
  );
  return (
    <>
      <PlacementReviewList results={draft.reviewResults} renderAction={(entry) => actions(entry)} />
      {moved.length > 0 && (
        <section aria-label="Age exceptions for registrations placed elsewhere">
          <h4>Registrations placed in another division</h4>
          <ul>
            {moved.map((entry) => (
              <li key={entry.playerId}>
                {playerName(entry.playerId)} · Currently placed in {nameOf(entry.playedDivision)}
                {actions(entry, true)}
              </li>
            ))}
          </ul>
        </section>
      )}
    </>
  );
}
