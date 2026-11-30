import { useCallback, useEffect, useMemo, useState } from 'react';
import { MemoryRouter, useNavigate } from 'react-router-dom';
import { KeyRound, Link2, Lock, Trophy } from 'lucide-react';
import { createLocalLeagueClient } from '../../lib/localLeagueClient.js';
import { createLocalLeagueSharingClient } from '../../lib/localLeagueSharingClient.js';
import { createLocalFacilityClient } from '../../lib/localFacilityClient.js';
import { createLocalScheduleClient } from '../../lib/localScheduleClient.js';
import { createLocalScheduleImportClient } from '../../lib/localScheduleImportClient.js';
import { createLocalHistoryClient } from '../../lib/localHistoryClient.js';
import { createLocalTerminalClient } from '../../lib/localTerminalClient.js';
import { createLocalArchiveClient } from '../../lib/localArchiveClient.js';
import { createLocalPeopleClient } from '../../lib/localPeopleClient.js';
import { createLocalPermitClient } from '../../lib/localPermitClient.js';
import { createDesktopReportClient } from '../../lib/desktopReportClient.js';
import { createLocalPublicationClient } from '../../lib/localPublicationClient.js';
import { createLocalPracticePreferenceClient } from '../../lib/localPracticePreferenceClient.js';
import { createLocalPracticeOccurrenceClient } from '../../lib/localPracticeOccurrenceClient.js';
import Button from '../ui/Button.jsx';
import Badge from '../ui/Badge.jsx';
import { initialsOf } from '../ui/Avatar.jsx';
import TopBarView from '../chrome/TopBarView.jsx';
import DesktopBuildInfo from '../chrome/DesktopBuildInfo.jsx';
import { useTheme } from '../../contexts/ThemeContext.jsx';
import { DESKTOP_START_PATH } from '../../constants/desktopNavigation.js';
import DesktopLeaguePicker from './DesktopLeaguePicker.jsx';
import DesktopLeagueSeason from './DesktopLeagueSeason.jsx';
import DesktopProfileSettings from './DesktopProfileSettings.jsx';
import DesktopConnections from './DesktopConnections.jsx';
import { createDesktopConnectionClient } from '../../lib/desktopConnectionClient.js';
import { createDesktopSyncClient } from '../../lib/desktopSyncClient.js';
import DesktopLeagueSync from './DesktopLeagueSync.jsx';

const COLLAPSE_KEY = 'sl-nav-collapsed';

/**
 * The unlocked local profile: the web workspace's shell around the league list or one open
 * league. The router lives in memory: the desktop window has no address bar, and a league always
 * opens at its first section.
 */
export default function DesktopLocalWorkspace(props) {
  return (
    <MemoryRouter initialEntries={[DESKTOP_START_PATH]}>
      <Workspace {...props} />
    </MemoryRouter>
  );
}

function Workspace({ profile, session, lock, changeLock }) {
  const navigate = useNavigate();
  const { themeMode, toggleThemeMode } = useTheme();
  const client = useMemo(() => createLocalLeagueClient(session), [session]);
  const sharingClient = useMemo(() => createLocalLeagueSharingClient(session), [session]);
  const publicationClient = useMemo(() => createLocalPublicationClient(session), [session]);
  const preferenceClient = useMemo(() => createLocalPracticePreferenceClient(session), [session]);
  const occurrenceClient = useMemo(() => createLocalPracticeOccurrenceClient(session), [session]);
  const facilityClient = useMemo(() => createLocalFacilityClient(session), [session]);
  const scheduleClient = useMemo(() => createLocalScheduleClient(session), [session]);
  const scheduleImportClient = useMemo(() => createLocalScheduleImportClient(session), [session]);
  const historyClient = useMemo(() => createLocalHistoryClient(session), [session]);
  const terminalClient = useMemo(() => createLocalTerminalClient(session), [session]);
  const peopleClient = useMemo(() => createLocalPeopleClient(session), [session]);
  const permitClient = useMemo(() => createLocalPermitClient(session), [session]);
  const reportClient = useMemo(() => createDesktopReportClient(session), [session]);
  const archive = useMemo(() => createLocalArchiveClient(session), [session]);
  const connections = useMemo(() => createDesktopConnectionClient(session), [session]);
  const syncClient = useMemo(() => createDesktopSyncClient(session), [session]);
  const [sync, setSync] = useState(null);
  const [generation, setGeneration] = useState(0);
  const [showConnections, setShowConnections] = useState(false);
  const [leagueId, setLeagueId] = useState(null);
  const [leagueName, setLeagueName] = useState('');
  const [settings, setSettings] = useState(false);
  const [notice, setNotice] = useState('');
  const [collapsed, setCollapsed] = useState(() => localStorage.getItem(COLLAPSE_KEY) === '1');
  const [mobileNavOpen, setMobileNavOpen] = useState(false);
  useEffect(() => {
    localStorage.setItem(COLLAPSE_KEY, collapsed ? '1' : '0');
  }, [collapsed]);

  // Stable: the open league reads again whenever this identity changes.
  const nameLeague = useCallback((league) => setLeagueName(league.displayName || league.name), []);
  const startSync = useCallback((league, connection) => setSync({ league, connection }), []);

  function openLeague(id) {
    setLeagueName('');
    setLeagueId(id);
    navigate(DESKTOP_START_PATH, { replace: true });
  }
  function closeLeague() {
    setMobileNavOpen(false);
    setLeagueId(null);
    setLeagueName('');
  }
  const noticeBanner = notice ? (
    <p className="local-notice" role="status">
      {notice}
    </p>
  ) : null;

  return (
    <div
      className={
        'app' + (leagueId ? '' : ' local-no-nav') + (leagueId && collapsed ? ' nav-collapsed' : '')
      }
    >
      <TopBarView
        navToggle={Boolean(leagueId)}
        onToggleNav={() => setMobileNavOpen((open) => !open)}
        mobileNavOpen={mobileNavOpen}
        onHome={() => navigate(DESKTOP_START_PATH)}
        brandNote={<DesktopBuildInfo />}
        switchers={
          leagueId
            ? [
                {
                  label: 'League',
                  icon: Trophy,
                  value: leagueName || 'Opening league',
                  items: [{ id: 'all', label: 'All local leagues', onSelect: closeLeague }],
                },
              ]
            : []
        }
        actions={
          !leagueId && (
            <Button variant="secondary" size="sm" onClick={() => setSync({ league: null })}>
              Sync a league
            </Button>
          )
        }
        themeMode={themeMode}
        onToggleTheme={toggleThemeMode}
        account={{
          name: profile.name,
          initials: initialsOf(profile.name) || '?',
          header: (
            <span style={{ textTransform: 'none', letterSpacing: 0 }}>
              <span style={{ display: 'block', fontWeight: 700, fontSize: 13 }}>
                {profile.name}
              </span>
              <span style={{ display: 'inline-block', marginTop: 6 }}>
                <Badge tone="info" dot>
                  Local profile
                </Badge>
              </span>
            </span>
          ),
          items: [
            {
              id: 'connections',
              label: 'Organization connections',
              icon: Link2,
              onSelect: () => setShowConnections(true),
            },
            {
              id: 'profile-settings',
              label: 'Profile settings',
              icon: KeyRound,
              onSelect: () => {
                setNotice('');
                setSettings(true);
              },
            },
            {
              id: 'lock',
              label: 'Lock profile',
              icon: Lock,
              separatorAbove: true,
              onSelect: lock,
            },
          ],
        }}
      />
      {settings && (
        <DesktopProfileSettings
          profile={profile}
          changeLock={changeLock}
          onClose={(message) => {
            setNotice(message);
            setSettings(false);
          }}
        />
      )}
      {showConnections && (
        <DesktopConnections
          client={connections}
          profile={profile}
          onKeepOffline={(connection) => {
            setShowConnections(false);
            setSync({ league: null, connection });
          }}
          onClose={() => setShowConnections(false)}
        />
      )}
      {sync && (
        <DesktopLeagueSync
          client={syncClient}
          connections={connections}
          profile={profile}
          league={sync.league}
          initialConnection={sync.connection}
          onClose={() => setSync(null)}
          onConnect={() => {
            setSync(null);
            setShowConnections(true);
          }}
          onSaved={(id, message) => {
            setSync(null);
            openLeague(id);
            setGeneration((n) => n + 1);
            setNotice(message);
          }}
        />
      )}
      {leagueId ? (
        <DesktopLeagueSeason
          key={leagueId + '-' + generation}
          onSync={startSync}
          onLeague={nameLeague}
          banner={noticeBanner}
          navCollapsed={collapsed}
          onToggleNavCollapsed={() => setCollapsed((value) => !value)}
          navMobileOpen={mobileNavOpen}
          onNavMobileClose={() => setMobileNavOpen(false)}
          connections={connections}
          syncClient={syncClient}
          client={client}
          facilityClient={facilityClient}
          scheduleClient={scheduleClient}
          scheduleImportClient={scheduleImportClient}
          historyClient={historyClient}
          terminalClient={terminalClient}
          peopleClient={peopleClient}
          permitClient={permitClient}
          reportClient={reportClient}
          publicationClient={publicationClient}
          preferenceClient={preferenceClient}
          occurrenceClient={occurrenceClient}
          sharingClient={sharingClient}
          archive={archive}
          profile={profile}
          leagueId={leagueId}
        />
      ) : (
        <div className="main local-scroll">
          {noticeBanner}
          <DesktopLeaguePicker
            client={client}
            archive={archive}
            profile={profile}
            onOpen={openLeague}
          />
        </div>
      )}
    </div>
  );
}
