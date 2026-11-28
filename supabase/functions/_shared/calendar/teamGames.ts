import type { TeamFeedClient } from './teamFeed.ts';

interface Sides {
  home_team_id?: string | null;
  away_team_id?: string | null;
}

export class TeamCalendarReadError extends Error {}

interface TeamGameShortage extends Sides {
  id: string;
  game_date?: string | null;
  reason: string;
}

function opponentOf(teamId: string, game: Sides) {
  if (game.home_team_id === teamId) return { id: game.away_team_id, role: 'Home' };
  if (game.away_team_id === teamId) return { id: game.home_team_id, role: 'Away' };
  return { id: null, role: null };
}

/** The master export's game shortages, narrowed to this team. Practice deficits are a different contract. */
export async function readTeamGameShortages(
  client: TeamFeedClient,
  teamId: string,
  organizationId: string,
  seasonId: string
) {
  const rows: TeamGameShortage[] = [];
  const size = 500;
  for (let offset = 0; ; offset += size) {
    const { data, error } = await client
      .from('schedule_tbd')
      .select('id, home_team_id, away_team_id, game_date, reason')
      .eq('organization_id', organizationId)
      .eq('season_settings_id', seasonId)
      .eq('kind', 'game')
      .or(`home_team_id.eq.${teamId},away_team_id.eq.${teamId}`)
      .order('id', { ascending: true })
      .range(offset, offset + size - 1);
    if (error) throw new TeamCalendarReadError(error.message);
    rows.push(...data);
    if (data.length < size) break;
  }
  return rows.map((row) => ({
    id: `shortage-${row.id}`,
    home_team_id: row.home_team_id,
    away_team_id: row.away_team_id,
    shortage: { date: row.game_date ?? null, reason: row.reason },
  }));
}

/** Only the other side's label is public in a team feed. The service-role read scopes both relations. */
export async function withGameOpponents<T extends Sides>(
  client: TeamFeedClient,
  teamId: string,
  organizationId: string,
  seasonId: string,
  games: T[]
) {
  const names = new Map<string, string>();
  const ids = [...new Set(games.map((game) => opponentOf(teamId, game).id).filter((id) => !!id))];
  for (let i = 0; i < ids.length; i += 100) {
    const { data, error } = await client
      .from('teams')
      .select('id, name, divisions!inner(season_settings_id)')
      .eq('organization_id', organizationId)
      .eq('divisions.organization_id', organizationId)
      .eq('divisions.season_settings_id', seasonId)
      .in('id', ids.slice(i, i + 100));
    if (error) throw new TeamCalendarReadError(error.message);
    for (const row of data)
      if (typeof row.name === 'string' && row.name.trim()) names.set(row.id, row.name);
  }
  return games.map((game) => {
    const opponent = opponentOf(teamId, game);
    return {
      ...game,
      opponent: opponent.id ? (names.get(opponent.id) ?? null) : null,
      role: opponent.role,
    };
  });
}
