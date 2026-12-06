import { assessTeamCount, DEFAULT_ROSTER_LIMITS } from '@squadlogic/core/rosterSizing.js';
import { useMemo, useState } from 'react';
import { prepareLocalTeams } from '../../lib/localLeagueTeaming.js';
import Button from '../ui/Button.jsx';

export function sizeLocalDivision(
  snapshot,
  division,
  enrollment,
  savedCount,
  override,
  limits = division.rosterLimits ?? DEFAULT_ROSTER_LIMITS
) {
  const values = [limits.minRosterSize, limits.targetTeamSize, limits.maxRosterSize].map(Number);
  if (
    values.some((n) => !Number.isSafeInteger(n) || n < 1) ||
    values[0] > values[1] ||
    values[1] > values[2]
  )
    return null;
  const base = {
    ...limits,
    playerCount: enrollment.eligible,
    coachCount: enrollment.coaches,
    minTeams: Math.max(1, savedCount),
  };
  const fresh = assessTeamCount({ ...base, teamCountOverride: override });
  if (!savedCount) return { ...fresh, proposal: null };
  const teamCount = Number(override ?? savedCount);
  if (!Number.isSafeInteger(teamCount) || teamCount < savedCount || teamCount > 1000) return null;
  const rosterLimits = {
    minRosterSize: values[0],
    targetTeamSize: values[1],
    maxRosterSize: values[2],
  };
  const source =
    limits === division.rosterLimits
      ? snapshot
      : {
          ...snapshot,
          divisions: snapshot.divisions.map((item) =>
            item.id === division.id ? { ...item, rosterLimits } : item
          ),
        };
  // A reviewed roster follows different count and seating rules. Generate the proposal once
  // and reuse it when the administrator opens the review.
  const proposal = prepareLocalTeams(source, { divisionId: division.id, teamCount });
  const sizes = proposal.teams.map((team) => team.playerIds.length);
  const smallestTeam = Math.min(...sizes),
    largestTeam = Math.max(...sizes);
  const unplaced = proposal.unplaced.reduce((n, group) => n + group.players.length, 0);
  const warnings = [];
  if (unplaced)
    warnings.push({
      code: 'UNPLACED',
      message:
        division.name +
        ': ' +
        unplaced +
        (unplaced === 1 ? ' player would remain unplaced.' : ' players would remain unplaced.'),
    });
  if (smallestTeam < rosterLimits.minRosterSize)
    warnings.push({
      code: 'BELOW_MINIMUM',
      message:
        division.name +
        ': the smallest roster would have ' +
        smallestTeam +
        ' players, below the minimum of ' +
        rosterLimits.minRosterSize +
        '.',
    });
  if (largestTeam > rosterLimits.maxRosterSize)
    warnings.push({
      code: 'ABOVE_MAXIMUM',
      message:
        division.name +
        ': the largest roster would have ' +
        largestTeam +
        ' players, above the maximum of ' +
        rosterLimits.maxRosterSize +
        '.',
    });
  return {
    ...fresh,
    proposal,
    recommendedTeamCount: fresh.recommendedTeamCount ?? savedCount,
    teamCount: proposal.teams.length,
    smallestTeam,
    largestTeam,
    warnings,
  };
}

export default function DesktopDivisionSizing({
  snapshot,
  selected,
  enrollment,
  counts,
  assessment,
  onUseRecommendation,
}) {
  const selectedCount = enrollment.get(selected);
  const [expanded, setExpanded] = useState(false);
  const others = useMemo(() => {
    const result = new Map();
    if (expanded)
      for (const division of snapshot.divisions) {
        if (division.id !== selected)
          result.set(
            division.id,
            sizeLocalDivision(
              snapshot,
              division,
              enrollment.get(division.id),
              counts.get(division.id) ?? 0,
              null
            )
          );
      }
    return result;
  }, [expanded, snapshot, counts, enrollment, selected]);
  return (
    <section aria-label="Division sizing" className="local-fields">
      <p>
        {selectedCount.registered} registered · {selectedCount.eligible} eligible for this division
      </p>
      {assessment?.recommendedTeamCount ? (
        <>
          <p>
            Recommended: {assessment.recommendedTeamCount}{' '}
            {assessment.recommendedTeamCount === 1 ? 'team' : 'teams'}. Estimated roster sizes:{' '}
            {assessment.smallestTeam}–{assessment.largestTeam}.
          </p>
          <Button
            variant="secondary"
            onClick={() => onUseRecommendation(String(assessment.recommendedTeamCount))}
          >
            Use {assessment.recommendedTeamCount}{' '}
            {assessment.recommendedTeamCount === 1 ? 'team' : 'teams'}
          </Button>
          {assessment.warnings.map((w) => (
            <p key={w.code}>{w.message}</p>
          ))}
        </>
      ) : (
        <p>
          {assessment
            ? 'No eligible players to size teams for.'
            : 'Enter valid roster limits and a team count that includes every saved team.'}
        </p>
      )}
      <details onToggle={(event) => setExpanded(event.currentTarget.open)}>
        <summary>Compare all divisions</summary>
        {expanded && (
          <table>
            <caption>Team sizing by division</caption>
            <thead>
              <tr>
                {[
                  'Division',
                  'Registered',
                  'Eligible',
                  'Recommended teams',
                  'Saved teams',
                  'Players per team',
                  'Status',
                ].map((name) => (
                  <th scope="col" key={name}>
                    {name}
                  </th>
                ))}
              </tr>
            </thead>
            <tbody>
              {snapshot.divisions.map((division) => {
                const group = enrollment.get(division.id);
                const savedCount = counts.get(division.id) ?? 0;
                const size = division.id === selected ? assessment : others.get(division.id);
                return (
                  <tr key={division.id}>
                    <th scope="row">{division.name}</th>
                    <td>{group.registered}</td>
                    <td>{group.eligible}</td>
                    <td>{size?.recommendedTeamCount ?? '—'}</td>
                    <td>{savedCount}</td>
                    <td>{size?.teamCount ? size.smallestTeam + '–' + size.largestTeam : '—'}</td>
                    <td>
                      {!size
                        ? 'Check roster limits'
                        : size.warnings.length
                          ? size.warnings.map((w) => w.message).join(' ')
                          : !group.eligible
                            ? 'No eligible players'
                            : savedCount
                              ? 'Roster saved'
                              : 'Ready to generate'}
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        )}
      </details>
    </section>
  );
}
