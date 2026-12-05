import { assessTeamCount, DEFAULT_ROSTER_LIMITS } from '@squadlogic/core/rosterSizing.js';
import Button from '../ui/Button.jsx';

export function sizeLocalDivision(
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
  return assessTeamCount({ ...base, teamCountOverride: override });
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
            : 'Enter valid roster limits to see a recommendation.'}
        </p>
      )}
      <details>
        <summary>Compare all divisions</summary>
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
              const size =
                division.id === selected
                  ? assessment
                  : sizeLocalDivision(division, group, savedCount, null);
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
      </details>
    </section>
  );
}
