import { useMemo, useState } from 'react';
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
import DesktopLeaguePicker from './DesktopLeaguePicker.jsx';
import DesktopLeagueSeason from './DesktopLeagueSeason.jsx';
import DesktopProfileSettings from './DesktopProfileSettings.jsx';
import DesktopConnections from './DesktopConnections.jsx';
import { createDesktopConnectionClient } from '../../lib/desktopConnectionClient.js';
import { createDesktopSyncClient } from '../../lib/desktopSyncClient.js';
import DesktopLeagueSync from './DesktopLeagueSync.jsx';

export default function DesktopLocalWorkspace({ profile, session, lock, changeLock }) {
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
  const [settings, setSettings] = useState(false);
  const [notice, setNotice] = useState('');
  return (
    <>
      <header className="local-bar">
        <span className="local-brand">SquadLogic</span>
        <span>{profile.name} · Local profile</span>
        <Button variant="secondary" size="sm" onClick={() => setShowConnections(true)}>
          Organization connections
        </Button>
        {!leagueId && (
          <Button variant="secondary" size="sm" onClick={() => setSync({ league: null })}>
            Sync a league
          </Button>
        )}
        <Button
          variant="ghost"
          size="sm"
          onClick={() => {
            setNotice('');
            setSettings(true);
          }}
        >
          Profile settings
        </Button>
        <Button variant="secondary" size="sm" onClick={lock}>
          Lock profile
        </Button>
      </header>
      {notice && (
        <p className="local-bar" role="status">
          {notice}
        </p>
      )}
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
            setLeagueId(id);
            setGeneration((n) => n + 1);
            setNotice(message);
          }}
        />
      )}
      {leagueId ? (
        <DesktopLeagueSeason
          key={leagueId + '-' + generation}
          onSync={(league, connection) => setSync({ league, connection })}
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
          onClose={() => setLeagueId(null)}
        />
      ) : (
        <DesktopLeaguePicker
          client={client}
          archive={archive}
          profile={profile}
          onOpen={setLeagueId}
        />
      )}
    </>
  );
}
