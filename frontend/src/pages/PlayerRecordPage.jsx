import React, { useCallback, useEffect, useRef, useState } from 'react';
import { Link, useNavigate, useParams } from 'react-router-dom';
import { Calendar, ChevronRight, Clock, Flag, Shield, Star } from 'lucide-react';
import Page from '../components/chrome/Page.jsx';
import Tabs from '../components/ui/Tabs.jsx';
import Badge from '../components/ui/Badge.jsx';
import Button from '../components/ui/Button.jsx';
import LeagueVersionHistory from '../components/scheduling/LeagueVersionHistory.jsx';
import Avatar from '../components/ui/Avatar.jsx';
import InlineField from '../components/ui/InlineField.jsx';
import { useToast } from '../components/ui/ToastHost.jsx';
import { supabase } from '../lib/supabaseClient.js';
import { fetchTeamSavedGames } from '../utils/savedGamesClient.js';
import { useOrganization } from '../contexts/OrganizationContext.jsx';
import { useFeatures } from '../hooks/useFeatures.js';
import { FEATURE_FLAGS } from '../constants/featureFlags.js';
import { divisionDisplayName } from '../utils/divisions.js';
import { isAdminRole } from '../constants/permissions.js';
import { STATUS_TONE } from '../constants/playerStatus.js';
import { skillTierLabel } from '../constants/skillTier.js';
import { logger } from '../lib/logger.js';
import { canEditPlayerField, isDemoOrganization } from '../lib/demo.js';
import LoadingScreen from '../components/LoadingScreen.jsx';

function Stars({ n = 0 }) {
  if (!n) return <span className="muted">Unrated</span>;
  return (
    <span style={{ display: 'inline-flex', gap: 1, color: 'var(--accent-amber)' }}>
      {Array.from({ length: n }, (_, index) => (
        <Star key={index} size={14} fill="currentColor" aria-hidden="true" />
      ))}
    </span>
  );
}

/**
 * Player record — hero + tabs (Overview / Team & Schedule).
 * Inline edits persist through admin_update_player. No guardians tab: guardian
 * contacts are not stored (20261025010000; leagues keep them on their
 * registration platform).
 */
/** How many of the team's games the Schedule tab lists. */
const PLAYER_GAMES_SHOWN = 10;

export default function PlayerRecordPage() {
  const { playerId } = useParams();
  const navigate = useNavigate();
  const {
    currentOrganization,
    currentSeasonSetting,
    availableSeasons,
    seasonSettingsLoading,
    orgMember,
  } = useOrganization();
  const { isEnabled, genderModel } = useFeatures();
  // A demo's people are read-only except where they play and how they are rated (D3 fences, D4
  // hides the controls the server would refuse): names, gender and the buddy request are shown, not
  // editable.
  const inDemo = isDemoOrganization(currentOrganization);
  const toast = useToast();
  const [player, setPlayer] = useState(null);
  const [divisions, setDivisions] = useState([]);
  const [teams, setTeams] = useState([]);
  const [practices, setPractices] = useState([]);
  const [practicesFailed, setPracticesFailed] = useState(false);
  const [gamesFailed, setGamesFailed] = useState(false);
  const [games, setGames] = useState([]);
  const [loading, setLoading] = useState(true);
  const [tab, setTab] = useState('overview');
  const [readVersion, setReadVersion] = useState(0);
  const [savingAgeException, setSavingAgeException] = useState(false);
  const loadedRecord = useRef(null);
  const [loadError, setLoadError] = useState('');

  const orgId = currentOrganization?.id;
  // A bookmark can open a player whose season differs from the header selection.
  const playerSeason =
    currentSeasonSetting?.id === player?.season_settings_id
      ? currentSeasonSetting
      : availableSeasons?.find((season) => season.id === player?.season_settings_id);
  const canEditRecord =
    !seasonSettingsLoading &&
    player?.id === playerId &&
    (playerSeason?.status === 'active' || playerSeason?.status === 'draft');

  useEffect(() => {
    let cancelled = false;
    (async () => {
      if (!orgId || !playerId) return;
      const identity = `${orgId}/${playerId}`;
      if (loadedRecord.current !== identity) setLoading(true);
      setLoadError('');
      // Per load: a failure flag or rows from the previous player must not
      // carry over to one with no team.
      setPracticesFailed(false);
      setGamesFailed(false);
      setPractices([]);
      setGames([]);
      try {
        const [playerRes, divisionsRes, teamsRes] = await Promise.all([
          supabase.from('players').select('*').eq('id', playerId),
          supabase.from('divisions').select('*').eq('organization_id', orgId),
          supabase.from('teams').select('*').eq('organization_id', orgId),
        ]);
        if (cancelled) return;
        if (playerRes.error || divisionsRes.error || teamsRes.error) {
          throw playerRes.error || divisionsRes.error || teamsRes.error;
        }
        const found = (playerRes.data || [])[0] || null;
        loadedRecord.current = identity;
        setPlayer(found);
        setDivisions(divisionsRes.data || []);
        setTeams(teamsRes.data || []);
        if (found?.team_id) {
          const [practicesRes, gamesRes] = await Promise.all([
            // Team ownership of practices lives on practice_assignments
            // (practice_slots has no team_id column).
            supabase
              .from('practice_assignments')
              .select(
                'id, slot:practice_slots!practice_slot_id (day_of_week, start_time, end_time)'
              )
              .eq('team_id', found.team_id)
              .limit(10),
            // The team's games in the saved schedule, with their scores (F11-3): the first ten by start. A failed
            // read is said on the page, as the practices' is.
            fetchTeamSavedGames(found.team_id).then(
              (rows) => ({
                data: rows
                  .sort((a, b) => Date.parse(a.start) - Date.parse(b.start))
                  .slice(0, PLAYER_GAMES_SHOWN),
                error: null,
              }),
              (error) => ({ data: null, error })
            ),
          ]);
          if (!cancelled) {
            if (practicesRes.error) {
              logger.error('[PlayerRecord] practices read failed:', practicesRes.error);
            }
            if (gamesRes.error) {
              logger.error('[PlayerRecord] games read failed:', gamesRes.error);
            }
            setPracticesFailed(Boolean(practicesRes.error));
            setGamesFailed(Boolean(gamesRes.error));
            setPractices(practicesRes.data || []);
            setGames(gamesRes.data || []);
          }
        }
      } catch (err) {
        if (cancelled) return;
        logger.error('[PlayerRecord] load failed:', err);
        setLoadError('Could not read the current player record.');
      } finally {
        if (!cancelled) setLoading(false);
      }
    })();
    return () => {
      cancelled = true;
    };
  }, [orgId, playerId, readVersion]);

  const save = useCallback(
    async (patch) => {
      if (!canEditRecord) return;
      const previous = player;
      setPlayer((current) => ({ ...current, ...patch }));
      const { error } = await supabase.rpc('admin_update_player', {
        p_player_id: playerId,
        p_patch: patch,
      });
      if (error) {
        logger.error('[PlayerRecord] save failed:', error);
        setPlayer(previous);
        toast(error.message || 'Save failed', 'warning');
      } else {
        toast('Saved', 'success');
      }
    },
    [canEditRecord, player, playerId, toast]
  );

  async function changeAgeException() {
    if (savingAgeException || !canEditRecord || inDemo || !isAdminRole(orgMember?.role)) return;
    const enabled = !player.age_exception;
    setSavingAgeException(true);
    try {
      const { data, error } = await supabase.rpc('admin_set_player_age_exception', {
        p_organization_id: orgId,
        p_season_id: player.season_settings_id,
        p_player_id: playerId,
        p_division_id: player.division_id,
        p_enabled: enabled,
      });
      if (error) throw error;
      if (data !== enabled) throw new Error('The age exception could not be confirmed.');
      setReadVersion((value) => value + 1);
      toast(enabled ? 'Age exception granted' : 'Age exception removed', 'success');
    } catch (error) {
      logger.error('[PlayerRecord] age exception update failed:', error);
      toast(error.message || 'Could not update the age exception.', 'warning');
    } finally {
      setSavingAgeException(false);
    }
  }

  if (loading) return <LoadingScreen />;
  if (loadError) {
    return (
      <Page>
        <p role="alert">{loadError}</p>
        <button type="button" className="btn" onClick={() => setReadVersion((n) => n + 1)}>
          Retry player record
        </button>
      </Page>
    );
  }
  if (!player) {
    return (
      <Page>
        <div className="empty">Player not found</div>
      </Page>
    );
  }

  const name = `${player.first_name || ''} ${player.last_name || ''}`.trim() || 'Unnamed player';
  const team = teams.find((entry) => entry.id === player.team_id);
  const division = divisions.find((entry) => entry.id === player.division_id);
  const divisionLabel = division ? divisionDisplayName(division.name, genderModel) : null;
  const status = player.status || 'active';

  // Rosters are per-division: only offer teams from the player's division
  // (the admin RPC rejects cross-division assignments).
  const teamOptions = [
    { value: '', label: 'Unassigned' },
    ...teams
      .filter((entry) => entry.division_id === player.division_id)
      .map((entry) => ({ value: entry.id, label: entry.name })),
  ];
  const statusOptions = ['active', 'pending', 'inactive']
    .concat(isEnabled(FEATURE_FLAGS.WAITLIST) ? ['waitlist'] : [])
    .map((value) => ({ value, label: value[0].toUpperCase() + value.slice(1) }));

  const tabs = [
    { id: 'overview', label: 'Overview' },
    { id: 'schedule', label: 'Team & Schedule' },
  ];

  return (
    <Page
      header={
        <div className="page-head" style={{ paddingBottom: 0 }}>
          <nav className="crumbs" aria-label="Breadcrumb">
            <Link to="/players">Players</Link>
            <ChevronRight size={12} aria-hidden="true" />
            <span style={{ color: 'var(--text-secondary)', fontWeight: 600 }}>{name}</span>
          </nav>
          <div
            className="record-hero"
            style={{ border: 'none', padding: '8px 0 0', background: 'transparent' }}
          >
            <Avatar name={name} />
            <div style={{ flex: 1, minWidth: 0, marginLeft: 4 }}>
              <div style={{ display: 'flex', alignItems: 'center', gap: 10 }}>
                <h1 className="page-title">{name}</h1>
                <Badge tone={STATUS_TONE[status] || 'neutral'} dot>
                  {status}
                </Badge>
              </div>
              <div style={{ display: 'flex', alignItems: 'center', gap: 10, marginTop: 6 }}>
                {divisionLabel && <Badge tone="info">{divisionLabel}</Badge>}
                {team ? (
                  <Link className="linklike" to={`/team/${team.id}`} style={{ fontSize: 13 }}>
                    <Shield size={13} style={{ verticalAlign: -2 }} aria-hidden="true" />{' '}
                    {team.name}
                  </Link>
                ) : (
                  <span className="muted" style={{ fontSize: 13 }}>
                    Unassigned
                  </span>
                )}
                <span className="muted">·</span>
                <span className="muted" style={{ fontSize: 13 }}>
                  #{player.jersey_number ?? '—'}
                </span>
              </div>
            </div>
            {team && (
              <Button variant="secondary" size="sm" onClick={() => navigate(`/team/${team.id}`)}>
                Open team
              </Button>
            )}
          </div>
          <Tabs tabs={tabs} activeTab={tab} onChange={setTab} label="Player record sections" />
        </div>
      }
    >
      <div style={{ maxWidth: 860 }}>
        {!canEditRecord && (
          <p
            role="note"
            className="mb-4 rounded-lg border border-border-subtle bg-bg-surface px-4 py-2 text-sm text-text-secondary"
          >
            {playerSeason?.status === 'completed'
              ? 'This player’s season is completed. The record is read-only.'
              : 'This record is read-only until the player’s season is verified.'}
          </p>
        )}
        {tab === 'overview' && (
          <div className="card">
            <div className="card-body">
              <div className="rf-grid">
                <InlineField
                  label="First name"
                  value={player.first_name}
                  editable={canEditRecord && canEditPlayerField(inDemo, 'first_name')}
                  onSave={(v) => save({ first_name: v })}
                />
                <InlineField
                  label="Last name"
                  value={player.last_name}
                  editable={canEditRecord && canEditPlayerField(inDemo, 'last_name')}
                  onSave={(v) => save({ last_name: v })}
                />
                <InlineField
                  label="Gender"
                  value={player.gender}
                  type="select"
                  options={[
                    { value: 'm', label: 'Male' },
                    { value: 'f', label: 'Female' },
                  ]}
                  editable={canEditRecord && canEditPlayerField(inDemo, 'gender')}
                  onSave={(v) => save({ gender: v })}
                  render={(v) => (v === 'm' ? 'Male' : v === 'f' ? 'Female' : null)}
                />
                {/* The natural age the import stored; no birth date is (R5). */}
                <InlineField
                  label="Age group"
                  value={player.natural_age}
                  editable={false}
                  render={(v) => (Number.isFinite(v) ? `U${v}` : null)}
                />
                <InlineField
                  label="Division"
                  value={divisionLabel}
                  editable={false}
                  render={() => (divisionLabel ? <Badge tone="info">{divisionLabel}</Badge> : null)}
                />
                {division && typeof player.age_exception === 'boolean' && (
                  <div className="form-field">
                    <span>Age exception</span>
                    <span>{player.age_exception ? `Granted for ${divisionLabel}` : 'None'}</span>
                    {canEditRecord && !inDemo && isAdminRole(orgMember?.role) && (
                      <>
                        <Button
                          variant="secondary"
                          disabled={savingAgeException}
                          onClick={changeAgeException}
                        >
                          {player.age_exception
                            ? 'Remove age exception'
                            : `Allow age exception for ${divisionLabel}`}
                        </Button>
                        <small>
                          Applies to future team proposals for this player this season. Existing
                          rosters keep their assignments.
                        </small>
                      </>
                    )}
                  </div>
                )}
                <InlineField
                  label="Team"
                  editable={canEditRecord}
                  value={player.team_id || ''}
                  type="select"
                  options={teamOptions}
                  onSave={(v) => save({ team_id: v || null })}
                  render={() => (team ? team.name : <span className="muted">Unassigned</span>)}
                />
                <InlineField
                  label="Jersey #"
                  editable={canEditRecord}
                  value={player.jersey_number}
                  type="number"
                  onSave={(v) => save({ jersey_number: v })}
                />
                <InlineField
                  label="Status"
                  editable={canEditRecord}
                  value={status}
                  type="select"
                  options={statusOptions}
                  onSave={(v) => save({ status: v })}
                  render={(v) => (
                    <Badge tone={STATUS_TONE[v] || 'neutral'} dot>
                      {v}
                    </Badge>
                  )}
                />
                <InlineField
                  label="Play-up requested"
                  value={player.play_up_requested ? 'true' : 'false'}
                  editable={canEditRecord && canEditPlayerField(inDemo, 'play_up_requested')}
                  type="select"
                  options={[
                    { value: 'true', label: 'Yes' },
                    { value: 'false', label: 'No' },
                  ]}
                  onSave={(v) => save({ play_up_requested: v === 'true' })}
                  render={() => (
                    <Badge tone={player.play_up_requested ? 'info' : 'neutral'}>
                      {player.play_up_requested ? 'Yes' : 'No'}
                    </Badge>
                  )}
                />
                {isEnabled(FEATURE_FLAGS.YEARS_PLAYED) && (
                  <InlineField
                    label="Years played"
                    editable={canEditRecord}
                    value={player.years_played}
                    type="number"
                    onSave={(v) => save({ years_played: v })}
                  />
                )}
                {isEnabled(FEATURE_FLAGS.PLAYER_RATING) && (
                  <InlineField
                    label="Rating"
                    editable={canEditRecord}
                    value={player.rating}
                    type="select"
                    options={[1, 2, 3, 4, 5].map((n) => ({
                      value: String(n),
                      label: '★'.repeat(n),
                    }))}
                    onSave={(v) => save({ rating: Number(v) })}
                    render={(v) => <Stars n={Number(v) || 0} />}
                  />
                )}
                {isEnabled(FEATURE_FLAGS.SKILL_TIER) && (
                  // Shown, not edited here: the admin RPCs take no skill tier; the Evaluations
                  // import writes it.
                  <InlineField
                    label="Skill tier"
                    value={player.skill_tier}
                    editable={false}
                    render={(v) => skillTierLabel(v) ?? <span className="muted">—</span>}
                  />
                )}
                {isEnabled(FEATURE_FLAGS.BUDDY_REQUESTS) && (
                  <InlineField
                    label="Buddy request"
                    value={player.buddy_request}
                    editable={canEditRecord && canEditPlayerField(inDemo, 'buddy_request')}
                    onSave={(v) => save({ buddy_request: v })}
                    placeholder="None"
                  />
                )}
                {isEnabled(FEATURE_FLAGS.COACHING_INTEREST) && (
                  <InlineField
                    label="Guardian will coach"
                    editable={canEditRecord}
                    value={player.willing_to_coach ? 'true' : 'false'}
                    type="select"
                    options={[
                      { value: 'true', label: 'Yes' },
                      { value: 'false', label: 'No' },
                    ]}
                    onSave={(v) => save({ willing_to_coach: v === 'true' })}
                    render={() => (
                      <Badge tone={player.willing_to_coach ? 'success' : 'neutral'}>
                        {player.willing_to_coach ? 'Yes' : 'No'}
                      </Badge>
                    )}
                  />
                )}
              </div>
            </div>
          </div>
        )}

        {tab === 'schedule' && (
          <div style={{ display: 'flex', flexDirection: 'column', gap: 16 }}>
            <LeagueVersionHistory
              key={orgId + playerId}
              organizationId={orgId}
              subject="player"
              recordId={playerId}
              label="player team history"
              onRestored={() => setReadVersion((n) => n + 1)}
            />
            {team ? (
              <div className="card">
                <div
                  className="card-body"
                  style={{ display: 'flex', alignItems: 'center', gap: 12 }}
                >
                  <Shield size={18} style={{ color: 'var(--primary)' }} aria-hidden="true" />
                  <div style={{ flex: 1 }}>
                    <div style={{ fontWeight: 700, fontSize: 15 }}>{team.name}</div>
                    <div className="muted" style={{ fontSize: 12.5 }}>
                      {divisionLabel || 'No division'}
                    </div>
                  </div>
                  <Button
                    variant="secondary"
                    size="sm"
                    onClick={() => navigate(`/team/${team.id}`)}
                  >
                    Open team
                  </Button>
                </div>
              </div>
            ) : (
              <div className="card">
                <div className="card-body">
                  <span className="muted">Not yet assigned to a team. </span>
                  <Link className="linklike" to="/teams/builder">
                    Open Team Builder
                  </Link>
                </div>
              </div>
            )}
            <div className="card">
              <div className="card-head">
                <Calendar size={17} aria-hidden="true" />
                <h3>Practices</h3>
              </div>
              <div className="card-body flush">
                {practicesFailed ? (
                  <div style={{ padding: 16 }} className="muted" role="alert">
                    Practices could not be loaded.
                  </div>
                ) : practices.length ? (
                  practices.map((assignment, index) => (
                    <div
                      key={assignment.id}
                      style={{
                        display: 'flex',
                        alignItems: 'center',
                        gap: 12,
                        padding: '11px 16px',
                        borderBottom:
                          index < practices.length - 1 ? '1px solid var(--border-soft)' : 'none',
                      }}
                    >
                      <Clock size={15} className="muted" aria-hidden="true" />
                      <span style={{ fontWeight: 600 }}>{assignment.slot?.day_of_week}</span>
                      <span>
                        {assignment.slot?.start_time} – {assignment.slot?.end_time}
                      </span>
                    </div>
                  ))
                ) : (
                  <div style={{ padding: 16 }} className="muted">
                    No practices scheduled.
                  </div>
                )}
              </div>
            </div>
            <div className="card">
              <div className="card-head">
                <Flag size={17} aria-hidden="true" />
                <h3>Games</h3>
              </div>
              <div className="card-body flush">
                {gamesFailed ? (
                  <div style={{ padding: 16 }} className="muted" role="alert">
                    Games could not be loaded.
                  </div>
                ) : games.length ? (
                  games.map((game, index) => (
                    <div
                      key={game.id}
                      style={{
                        display: 'flex',
                        alignItems: 'center',
                        gap: 12,
                        padding: '11px 16px',
                        borderBottom:
                          index < games.length - 1 ? '1px solid var(--border-soft)' : 'none',
                      }}
                    >
                      <b style={{ width: 88 }}>
                        {game.start ? new Date(game.start).toLocaleDateString() : '—'}
                      </b>
                      <span>
                        {game.home_team?.name} <span className="muted">vs</span>{' '}
                        {game.away_team?.name}
                      </span>
                      {game.score_home != null && game.score_away != null && (
                        <span style={{ marginLeft: 'auto' }}>
                          <Badge>
                            {game.score_home}–{game.score_away}
                          </Badge>
                        </span>
                      )}
                    </div>
                  ))
                ) : (
                  <div style={{ padding: 16 }} className="muted">
                    No games scheduled.
                  </div>
                )}
              </div>
            </div>
          </div>
        )}
      </div>
    </Page>
  );
}
