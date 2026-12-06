import { useState } from 'react';
import Button from './ui/Button.jsx';
import WeeklyFieldImport from './WeeklyFieldImport.jsx';
import { hostedWeeklyFieldClient } from '../lib/hostedWeeklyFieldClient.js';
import { useDesktopAction } from './desktop/useDesktopAction.js';

export default function HostedWeeklyFieldImport({ organizationId, seasonId, onSaved }) {
  const [snapshot, setSnapshot] = useState(null);
  const [notice, setNotice] = useState('');
  const action = useDesktopAction();
  function load() {
    setNotice('');
    void action.run(async () => {
      const current = await hostedWeeklyFieldClient.readFacilities(organizationId, seasonId);
      if (current.league.status === 'completed')
        throw new Error('Choose an editable season to import weekly fields.');
      setSnapshot({
        league: { ...current.league, revision: current.revision },
        divisions: current.divisions,
      });
    });
  }
  return (
    <div>
      {snapshot ? (
        <>
          <p>
            These changes affect fields in your shared organization. Check each current value before
            confirming.
          </p>
          <WeeklyFieldImport
            snapshot={snapshot}
            client={hostedWeeklyFieldClient}
            onSaved={(message) => {
              setSnapshot(null);
              setNotice(message);
              onSaved?.();
            }}
          />
          <Button variant="secondary" onClick={() => setSnapshot(null)}>
            Close weekly template
          </Button>
        </>
      ) : (
        <Button variant="secondary" disabled={action.busy} onClick={load}>
          Open weekly field template
        </Button>
      )}
      {action.error && <p role="alert">{action.error}</p>}
      {notice && <p role="status">{notice}</p>}
    </div>
  );
}
