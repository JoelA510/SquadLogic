import { isCoachingLeadAnswer } from '@squadlogic/core/coachingLeads.js';
import { DEFAULT_ROSTER_LIMITS } from '@squadlogic/core/rosterSizing.js';
import { normalizeGender } from '@squadlogic/core/coedTransition.js';
import { teamBalanceMetrics } from '@squadlogic/core/balanceSignals.js';
import BalanceBoard from '../teaming/BalanceBoard.jsx';

function observed(value) {
  return value !== null && value !== undefined && value !== '' && Number.isFinite(Number(value));
}

export function summarizeRosterBalance(teams, players, limits) {
  const bounds = limits ?? DEFAULT_ROSTER_LIMITS;
  const warnings = [];
  const byTeam = new Map();
  const ratings = [],
    experience = [],
    sizes = [];
  for (const team of teams) {
    const roster = team.playerIds.map(
      (id) => players.get(id) ?? { id, first_name: 'Player unavailable', last_name: '(' + id + ')' }
    );
    const boardPlayers = roster.map((p) => ({
      ...p,
      gender: normalizeGender(p.gender),
      willing_to_coach: isCoachingLeadAnswer(p.willing_to_coach),
    }));
    byTeam.set(team.id, boardPlayers);
    const size = roster.length;
    sizes.push(size);
    const label = team.name + ' has ' + size + (size === 1 ? ' player' : ' players');
    if (size < bounds.minRosterSize)
      warnings.push(label + ', below the minimum of ' + bounds.minRosterSize + '.');
    if (size > bounds.maxRosterSize)
      warnings.push(label + ', above the maximum of ' + bounds.maxRosterSize + '.');
    const rated = roster.filter((p) => observed(p.rating) && Number(p.rating) > 0);
    const experienced = roster.filter((p) => observed(p.years_played));
    if (rated.length) ratings.push(teamBalanceMetrics(rated).avgRating);
    if (experienced.length) experience.push(teamBalanceMetrics(experienced).avgYears);
  }
  const low = Math.min(...sizes),
    high = Math.max(...sizes);
  if (high - low >= 2) warnings.push('Team sizes range from ' + low + ' to ' + high + ' players.');
  for (const { label, values } of [
    { label: 'Average rating', values: ratings },
    { label: 'Average years played', values: experience },
  ]) {
    if (values.length < 2) continue;
    const min = Math.min(...values).toFixed(1),
      max = Math.max(...values).toFixed(1);
    if (min !== max)
      warnings.push(
        label + ' ranges from ' + min + ' to ' + max + ' across teams with recorded values.'
      );
  }
  const assigned = [...byTeam.values()].flat();
  const signal =
    assigned.length && assigned.every((p) => observed(p.rating) && Number(p.rating) > 0)
      ? 'rating'
      : assigned.length && assigned.every((p) => observed(p.years_played))
        ? 'years'
        : 'size';
  return { warnings, byTeam, signal, bounds };
}

export default function DesktopRosterBalance({ teams, players, limits }) {
  if (!teams.length) return null;
  const { warnings, byTeam, signal, bounds } = summarizeRosterBalance(teams, players, limits);
  return (
    <section aria-label="Roster balance">
      <h4>Roster balance</h4>
      {warnings.length > 0 && (
        <ul>
          {warnings.map((warning) => (
            <li key={warning}>{warning}</li>
          ))}
        </ul>
      )}
      <BalanceBoard
        teams={teams.map((team) => ({ ...team, capacity: bounds.maxRosterSize }))}
        playersByTeam={byTeam}
        pool={[]}
        signalKind={signal}
      />
    </section>
  );
}
