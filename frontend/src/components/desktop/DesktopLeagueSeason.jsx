import { lazy, Suspense, useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { Link, Navigate, Route, Routes, useLocation } from 'react-router-dom';
import { ExternalLink } from 'lucide-react';
import Button from '../ui/Button.jsx';
import Page from '../chrome/Page.jsx';
import PageHeader from '../chrome/PageHeader.jsx';
import SideNavView from '../chrome/SideNavView.jsx';
import {
  DESKTOP_NAV,
  DESKTOP_SECTIONS,
  DESKTOP_START_PATH,
} from '../../constants/desktopNavigation.js';
import { OFFICIAL_SITE_URL } from '../../env.js';
import DesktopHome from './DesktopHome.jsx';
import DesktopImports from './DesktopImports.jsx';
import DesktopRosterEditor from './DesktopRosterEditor.jsx';
import DesktopFacilities from './DesktopFacilities.jsx';
import DesktopSeasonSettings from './DesktopSeasonSettings.jsx';
import DesktopLeagueFiles from './DesktopLeagueFiles.jsx';
import DesktopSyncStatus from './DesktopSyncStatus.jsx';
import DesktopLeagueAccess from './DesktopLeagueAccess.jsx';
const DesktopSchedule = lazy(() => import('./DesktopSchedule.jsx'));
const DesktopPeople = lazy(() => import('./DesktopPeople.jsx'));
const DesktopTerminalOperations = lazy(() => import('./DesktopTerminalOperations.jsx'));
const DesktopReports = lazy(() => import('./DesktopReports.jsx'));

const sectionAt = (path) => DESKTOP_SECTIONS.find((section) => section.path === path);

/**
 * One open league: the navigation drawer and the routed sections of its selected season.
 * Rendered inside the workspace's `.app` grid and its router.
 */
export default function DesktopLeagueSeason({
  client,
  facilityClient,
  scheduleClient = undefined,
  scheduleImportClient = undefined,
  historyClient = undefined,
  terminalClient = undefined,
  peopleClient = undefined,
  permitClient = undefined,
  reportClient = undefined,
  publicationClient = undefined,
  preferenceClient = undefined,
  occurrenceClient = undefined,
  sharingClient = undefined,
  archive = undefined,
  leagueId,
  profile,
  onSync = undefined,
  connections = undefined,
  syncClient = undefined,
  onLeague = undefined,
  banner = null,
  navCollapsed = false,
  onToggleNavCollapsed = undefined,
  navMobileOpen = false,
  onNavMobileClose = undefined,
}) {
  const [snapshot, setSnapshot] = useState(null);
  const [attempt, setAttempt] = useState(0);
  const [error, setError] = useState('');
  const [notice, setNotice] = useState('');
  const [showAccess, setShowAccess] = useState(false);
  const [divisionChoice, setDivisionChoice] = useState(null);
  const [selectedTeamId, setSelectedTeamId] = useState(null);
  const focusAfterTeamEdit = useRef(null);
  const [practiceCalendar, setPracticeCalendar] = useState(null);
  const [reportSelection, setReportSelection] = useState(null);
  const seasonId = snapshot?.league.seasonId;
  const seasonClient = useMemo(
    () => (seasonId ? client.forSeason(seasonId) : client),
    [client, seasonId]
  );
  const reload = useCallback((message) => {
    setNotice(message);
    setSnapshot(null);
    setError('');
    setAttempt((n) => n + 1);
  }, []);
  useEffect(() => {
    let live = true;
    client
      .readLeague(leagueId)
      .then((value) => {
        if (value.league.id !== leagueId)
          throw new Error('The saved league did not match your selection.');
        if (live) {
          setSnapshot(value);
          onLeague?.(value.league);
        }
      })
      .catch((cause) => {
        if (live) setError(cause.message || 'The league could not be opened.');
      });
    return () => {
      live = false;
    };
  }, [client, leagueId, attempt, onLeague]);

  const available = { peopleClient, reportClient, archive, onSync, sharingClient, terminalClient };
  const offered = (item) => !item.needs || Boolean(available[item.needs]);

  // One page for the whole league: its heading follows the route, while the league, its season
  // and the last saved message stay where they are as sections change or the league reloads.
  const location = useLocation();
  const heading = snapshot
    ? (sectionAt(location.pathname) || sectionAt(DESKTOP_START_PATH)).label
    : 'Opening league';

  const schedule = (kind) => (
    <Suspense fallback={<p role="status">Opening scheduling…</p>}>
      <DesktopSchedule
        calendarSelection={practiceCalendar}
        onCalendarChange={setPracticeCalendar}
        preferenceClient={preferenceClient}
        occurrenceClient={occurrenceClient}
        profile={profile}
        peopleClient={peopleClient}
        historyClient={historyClient}
        importClient={scheduleImportClient}
        key={kind}
        kind={kind}
        snapshot={snapshot}
        client={scheduleClient}
        facilityClient={facilityClient}
        onSaved={reload}
      />
    </Suspense>
  );

  return (
    <>
      <SideNavView
        nav={DESKTOP_NAV}
        visible={offered}
        collapsed={navCollapsed}
        onToggleCollapsed={onToggleNavCollapsed}
        mobileOpen={navMobileOpen}
        onMobileClose={onNavMobileClose}
        extra={
          OFFICIAL_SITE_URL && (
            <a
              href={OFFICIAL_SITE_URL}
              target="_blank"
              rel="noopener noreferrer"
              className="nav-item"
              style={{ marginTop: 12 }}
            >
              <ExternalLink size={16} className="ni-icon" aria-hidden="true" />
              <span className="ni-label">Open SquadLogic in your browser</span>
            </a>
          )
        }
      />
      <div className="main">
        <Page
          header={
            <PageHeader
              title={heading}
              crumbs={[heading]}
              subtitle={
                snapshot && (
                  <span className="local-season-caption">
                    <span data-league-id={leagueId}>
                      {snapshot.league.displayName || snapshot.league.name}
                    </span>{' '}
                    · {snapshot.league.seasonName} · {snapshot.league.seasonYear} ·{' '}
                    {snapshot.players.length} registered players
                    {snapshot.league.status ? ' · ' + snapshot.league.status : ''}
                  </span>
                )
              }
            />
          }
        >
          {banner}
          {notice && <p role="status">{notice}</p>}
          {!snapshot && error && (
            <>
              <p role="alert">{error}</p>
              <Button variant="secondary" onClick={() => reload(notice)}>
                Retry
              </Button>
            </>
          )}
          {!snapshot && !error && <p role="status">Opening the saved league…</p>}
          {snapshot && snapshot.league.status === 'completed' && (
            <p role="status">
              This season is complete. You can review records, export files, or start the next
              season in Season settings.
            </p>
          )}
          {snapshot && connections && syncClient && (
            <DesktopSyncStatus
              key={snapshot.league.id}
              league={snapshot.league}
              connections={connections}
              client={syncClient}
              onSync={onSync}
            />
          )}
          {snapshot && (
            <Routes>
              <Route
                path="/home"
                element={
                  <DesktopHome
                    snapshot={snapshot}
                    facilityClient={facilityClient}
                    scheduleClient={scheduleClient}
                    terminalClient={terminalClient}
                  />
                }
              />
              <Route
                path="/import"
                element={
                  <DesktopImports
                    snapshot={snapshot}
                    profile={profile}
                    client={seasonClient}
                    peopleClient={peopleClient}
                    scheduleImportClient={scheduleImportClient}
                    facilityClient={facilityClient}
                    preferenceClient={preferenceClient}
                    archive={archive}
                    onSaved={reload}
                  />
                }
              />
              <Route
                path="/teams"
                element={
                  <div className="local-grid">
                    <Link to="/import">Import player registrations</Link>
                    <DesktopRosterEditor
                      historyClient={historyClient}
                      facilityClient={facilityClient}
                      onPlacementSaved={async (message) => {
                        const fresh = await seasonClient.readLeague(leagueId);
                        if (fresh.league.id !== leagueId || fresh.league.seasonId !== seasonId)
                          throw new Error('Reload the season to review the saved setting.');
                        setSnapshot((current) => (current === snapshot ? fresh : current));
                        setNotice(message);
                        return fresh;
                      }}
                      client={seasonClient}
                      snapshot={snapshot}
                      onSaved={reload}
                      divisionChoice={divisionChoice}
                      onChooseDivision={setDivisionChoice}
                      selectedTeamId={selectedTeamId}
                      onChooseTeam={setSelectedTeamId}
                      onTeamSaved={(message) => {
                        focusAfterTeamEdit.current = selectedTeamId;
                        reload(message);
                      }}
                      teamHeadingRef={(element) => {
                        if (element && focusAfterTeamEdit.current === selectedTeamId) {
                          focusAfterTeamEdit.current = null;
                          element.focus();
                        }
                      }}
                    />
                  </div>
                }
              />
              {peopleClient && (
                <Route
                  path="/coaches"
                  element={
                    <Suspense fallback={<p role="status">Opening coaching directory…</p>}>
                      <DesktopPeople
                        client={peopleClient}
                        snapshot={snapshot}
                        profile={profile}
                        onSaved={reload}
                      />
                    </Suspense>
                  }
                />
              )}
              <Route path="/practices" element={schedule('practices')} />
              <Route path="/games" element={schedule('games')} />
              <Route
                path="/fields"
                element={
                  <DesktopFacilities
                    client={facilityClient}
                    permitClient={permitClient}
                    league={snapshot.league}
                    divisions={snapshot.divisions}
                    onSaved={reload}
                  />
                }
              />
              {reportClient && (
                <Route
                  path="/reports"
                  element={
                    <Suspense fallback={<p role="status">Opening reports…</p>}>
                      <DesktopReports
                        selection={reportSelection}
                        onSelectionChange={setReportSelection}
                        publicationClient={publicationClient}
                        profile={profile}
                        reportClient={reportClient}
                        peopleClient={peopleClient}
                        facilityClient={facilityClient}
                        scheduleClient={scheduleClient}
                        snapshot={snapshot}
                        onReload={reload}
                      />
                    </Suspense>
                  }
                />
              )}
              {archive && (
                <Route
                  path="/league-file"
                  element={
                    <DesktopLeagueFiles
                      archive={archive}
                      league={snapshot.league}
                      profile={profile}
                      onImported={(_id, note) => reload(note)}
                    />
                  }
                />
              )}
              {onSync && (
                <Route
                  path="/sync"
                  element={
                    <section className="card local-panel" aria-labelledby="local-sync-heading">
                      <h2 id="local-sync-heading">Send or receive this league</h2>
                      <p>
                        Send this league to an organization, or bring an organization&apos;s changes
                        to this PC. Nothing is transferred until you review and confirm it.
                      </p>
                      <Button variant="secondary" onClick={() => onSync(snapshot.league)}>
                        Open organization sync
                      </Button>
                    </section>
                  }
                />
              )}
              {sharingClient && (
                <Route
                  path="/access"
                  element={
                    <section className="card local-panel" aria-labelledby="local-access-heading">
                      <h2 id="local-access-heading">Who can open this league</h2>
                      <p>Choose which local profiles on this PC can open this league.</p>
                      <Button variant="secondary" onClick={() => setShowAccess(true)}>
                        Manage local league access
                      </Button>
                      {showAccess && (
                        <DesktopLeagueAccess
                          league={snapshot.league}
                          client={sharingClient}
                          onClose={() => setShowAccess(false)}
                          onSaved={(message) => {
                            setShowAccess(false);
                            reload(message);
                          }}
                        />
                      )}
                    </section>
                  }
                />
              )}
              {terminalClient && (
                <Route
                  path="/history"
                  element={
                    <Suspense fallback={<p role="status">Opening operation history…</p>}>
                      <DesktopTerminalOperations
                        key={snapshot.league.seasonId}
                        league={snapshot.league}
                        profile={profile}
                        client={terminalClient}
                        onSaved={reload}
                      />
                    </Suspense>
                  }
                />
              )}
              <Route
                path="/settings"
                element={
                  <DesktopSeasonSettings
                    playerCount={snapshot.players.length}
                    client={facilityClient}
                    scheduleClient={scheduleClient}
                    league={snapshot.league}
                    divisions={snapshot.divisions}
                    onSaved={reload}
                  />
                }
              />
              <Route path="*" element={<Navigate to={DESKTOP_START_PATH} replace />} />
            </Routes>
          )}
        </Page>
      </div>
    </>
  );
}
