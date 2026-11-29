import { useMemo, useState } from 'react';
import { createLocalLeagueClient } from '../../lib/localLeagueClient.js';
import { createLocalFacilityClient } from '../../lib/localFacilityClient.js';
import { createLocalScheduleClient } from '../../lib/localScheduleClient.js';
import { createLocalArchiveClient } from '../../lib/localArchiveClient.js';
import Button from '../ui/Button.jsx';
import DesktopLeaguePicker from './DesktopLeaguePicker.jsx';
import DesktopLeagueSeason from './DesktopLeagueSeason.jsx';
import DesktopProfileSettings from './DesktopProfileSettings.jsx';

export default function DesktopLocalWorkspace({ profile, session, lock, changeLock }) {
  const client = useMemo(() => createLocalLeagueClient(session), [session]);
  const facilityClient = useMemo(() => createLocalFacilityClient(session), [session]);
  const scheduleClient = useMemo(() => createLocalScheduleClient(session), [session]);
  const archive = useMemo(() => createLocalArchiveClient(session), [session]);
  const [leagueId, setLeagueId] = useState(null);
  const [settings, setSettings] = useState(false);
  const [notice, setNotice] = useState('');
  return (
    <>
      <header className="local-bar">
        <span className="local-brand">SquadLogic</span>
        <span>{profile.name} · Local profile</span>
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
      {leagueId ? (
        <DesktopLeagueSeason
          key={leagueId}
          client={client}
          facilityClient={facilityClient}
          scheduleClient={scheduleClient}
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
